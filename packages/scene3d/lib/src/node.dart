import 'package:meta/meta.dart' show RecordUse;

import 'dart:collection';

import 'package:collection/collection.dart';

import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/components/instanced_mesh_component.dart';
import 'package:scene3d/src/components/mesh_component.dart';
import 'package:scene3d/src/geometry/mesh_data.dart';
import 'package:scene3d/src/geometry/morph_targets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/input/pointer_callbacks.dart';
import 'package:scene3d/src/light.dart' show ShadowCastingMode;
import 'package:scene3d/src/load_control.dart';
import 'package:scene3d/src/runtime_importer/runtime_importer.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/pre_pass_epoch.dart';
import 'package:scene3d/src/render/debug_view.dart';
import 'package:scene3d/src/render/render_layers.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/skin.dart';
import 'package:scene3d/src/canvas/canvas_layer.dart'
    show CanvasDrawable, CanvasLayer;
import 'package:vector_math/vector_math.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:scene3d/src/shader_variants/scene_entry_points.dart';

/// Visits [items] in order while tolerating mutation by [visit].
///
/// Pass [index] and [justVisited] to resume after the caller visited
/// `items[index]` itself and found the list changed.
void _visitMutable<T extends Object>(
  List<T> items,
  void Function(T item) visit, {
  int index = 0,
  T? justVisited,
}) {
  HashSet<T>? visited;
  var resumed = justVisited;
  while (resumed != null || index < items.length) {
    final T item;
    if (resumed != null) {
      item = resumed;
      resumed = null;
    } else {
      item = items[index];
      final tracked = visited;
      if (tracked != null && tracked.contains(item)) {
        index++;
        continue;
      }
      visit(item);
    }
    final tracked = visited;

    // Unmutated and detachment paths stay linear and allocation-free.
    // Insertion before the cursor creates identity tracking.
    if (index < items.length && identical(items[index], item)) {
      tracked?.add(item);
      index++;
      continue;
    }

    final detached =
        (item is Component && !item.isAttached) ||
        (item is Node && item.parent == null);
    if (detached) {
      tracked?.add(item);
      continue;
    }

    final currentIndex = items.indexWhere(
      (candidate) => identical(candidate, item),
    );
    if (currentIndex <= index) {
      tracked?.add(item);
      continue;
    }

    if (tracked == null) {
      visited = HashSet<T>.identity()
        ..addAll(items.take(currentIndex + 1))
        ..add(item);
    } else {
      tracked.add(item);
    }
    index = 0;
  }
}

/// A `Node` represents a single element in a 3D scene graph.
///
/// Each node can contain a transform (position, rotation, scale), a mesh (3D geometry and material),
/// and child nodes. Nodes are used to build complex scenes by establishing relationships
/// between different elements, allowing for transformations to propagate down the hierarchy.
/// {@category Scene graph}
base class Node implements SceneGraph {
  /// Creates a node with an optional [name], [localTransform], and [mesh].
  ///
  /// When omitted, [localTransform] defaults to the identity matrix and the
  /// node has no associated geometry. A non-null [mesh] is attached as a
  /// [MeshComponent].
  Node({this.name = '', Matrix4? localTransform, Mesh? mesh})
    : _localTransform = localTransform?.clone() ?? Matrix4.identity() {
    if (mesh != null) {
      addComponent(MeshComponent(mesh));
    }
  }

  /// The name of this node, used for identification.
  String name;

  bool _visible = true;

  /// Whether this node is visible in the scene. If false, the node and its children will not be rendered.
  bool get visible => _visible;
  set visible(bool value) {
    if (_visible == value) return;
    _visible = value;
    markPrePassDirty();
    _renderScene?.notifySceneMutated();
  }

  /// A highlight/outline color (linear RGBA) for this node, or null for none.
  ///
  /// When set, the scene draws a selection-style outline around this node's
  /// geometry in that color (see `Scene.highlightStyle`). Highlighting is a
  /// per-node property, so different nodes can use different colors. Setting it
  /// does not affect the node's normal rendering.
  /// {@category Rendering}
  Vector4? get highlightColor => _highlightColor;
  set highlightColor(Vector4? value) {
    // By identity, so an equal vector still replaces the one held.
    if (identical(_highlightColor, value)) return;
    _highlightColor = value;
    markPrePassDirty();
  }

  Vector4? _highlightColor;

  /// Whether this node and its descendants should be tested against the
  /// camera frustum each frame. When `true` (the default), subtrees
  /// whose [combinedLocalBounds] don't intersect the frustum are
  /// skipped entirely. Set to `false` for procedural geometry, large
  /// terrain pieces, or anything else where the cached bound is
  /// known-stale or known-misleading.
  ///
  /// Subtrees that report no bound (skinned content, geometry without
  /// computable bounds) are treated as always visible regardless of
  /// this flag.
  bool get frustumCulled => _frustumCulled;
  set frustumCulled(bool value) {
    if (_frustumCulled == value) return;
    _frustumCulled = value;
    markPrePassDirty();
  }

  bool _frustumCulled = true;

  /// The render layers this node occupies, a 32-bit bitmask. A
  /// [RenderView] renders this node's mesh only when its
  /// [RenderView.layerMask] intersects these layers
  /// (`layers & layerMask != 0`). Defaults to [kRenderLayerDefault]
  /// (layer 0). Each node carries its own layers; the value is not
  /// inherited by children.
  int get layers => _layers;
  set layers(int value) {
    if (_layers == value) return;
    _layers = value;
    markPrePassDirty();
  }

  int _layers = kRenderLayerDefault;

  /// Where this node's meshes draw within their pass, lowest first. Draws
  /// sort by [Material.renderOrder] first and by this next, ahead of
  /// everything else: opaque ones before their state and depth sort,
  /// translucent ones before their back-to-front sort. Use it to pin the
  /// order of overlapping translucent surfaces that depth sorting gets wrong
  /// (a thing seen through glass, or parts of one object). The default 0
  /// leaves ordering to the renderer. Not inherited by children; to order a
  /// whole class of surfaces at once, set [Material.renderOrder] instead.
  double get renderOrder => _renderOrder;
  set renderOrder(double value) {
    if (_renderOrder == value) return;
    _renderOrder = value;
    markPrePassDirty();
  }

  double _renderOrder = 0.0;

  // TODO(fscene): serialize this mask (NodeSpec field + json + diff).
  /// The light channels this node's meshes occupy, an 8-bit bitmask. A light
  /// reaches them only when its own channel mask intersects this one
  /// (`light.channelMask & lightChannelMask != 0`), so a light can be aimed at
  /// a subset of the scene without a second scene graph. `0xFF` (the default)
  /// takes every channel; `0` takes none and leaves the meshes with only
  /// image-based lighting, which channels never gate. Not inherited by
  /// children; set it on each mesh-bearing node.
  ///
  /// A directional light's `shadowCasterChannelMask` tests against this same
  /// value, so a node can be lit without casting into that light's shadow map
  /// and the other way around.
  /// {@category Scene graph}
  int get lightChannelMask => _lightChannelMask;
  set lightChannelMask(int value) {
    if (_lightChannelMask == value) return;
    _lightChannelMask = value;
    markPrePassDirty();
  }

  int _lightChannelMask = 0xFF;

  /// A surface debug view for this subtree, overriding the scene's
  /// `Scene.debug.view`. Null (the default) inherits from the nearest
  /// ancestor that sets one, then the scene. [DebugView.none] excludes the
  /// subtree from an active scene view, so it shades normally.
  /// {@category Scene graph}
  DebugView? get debugView => _debugView;
  set debugView(DebugView? value) {
    markSceneEntryPoint(SceneEntryPoint.debugViews);
    if (identical(_debugView, value)) return;
    if ((_debugView == null) != (value == null)) {
      _debugViewOverrideCount += value == null ? -1 : 1;
    }
    _debugView = value;
    // Resolved per item down the whole subtree, so every node is walked.
    PrePassEpoch.bump();
  }

  DebugView? _debugView;

  /// How many nodes currently set [debugView], across every scene. Zero
  /// means the per-item resolution can be skipped this frame.
  @internal
  static int get debugViewOverrideCount => _debugViewOverrideCount;
  static int _debugViewOverrideCount = 0;

  /// The nearest [debugView] up this node's ancestry, or null when no
  /// ancestor sets one.
  @internal
  DebugView? get effectiveDebugView {
    for (Node? node = this; node != null; node = node._parent) {
      final view = node._debugView;
      if (view != null) return view;
    }
    return null;
  }

  /// Marks this node's meshes as static shadow casters: their geometry,
  /// material coverage, and world transform are promised not to change while
  /// mounted, so the engine may render them into cached shadow-map tiles that
  /// are reused across frames instead of re-encoding every caster every
  /// frame. Large static worlds become dramatically cheaper to shadow; nodes
  /// left dynamic (the default) still cast per-frame shadows on top of the
  /// cache. A static node that does change (moves, remesh, material coverage
  /// edit) shows stale shadows until its render item re-registers, so flag
  /// only genuinely static content. Not inherited by children; set it on each
  /// mesh-bearing node. Materials with a `vertex { }` displacement stage
  /// should stay dynamic, since their cached shadows would not follow a
  /// camera-dependent displacement.
  bool get shadowStatic => _shadowStatic;
  set shadowStatic(bool value) {
    if (_shadowStatic == value) return;
    _shadowStatic = value;
    markPrePassDirty();
  }

  bool _shadowStatic = false;

  /// How this node's meshes cast shadows. Defaults to [ShadowCastingMode.on].
  ///
  /// [ShadowCastingMode.off] excludes them from every shadow map (they still
  /// draw); [ShadowCastingMode.shadowsOnly] does the reverse, casting while
  /// staying out of the color image. This does not affect whether the meshes
  /// receive shadows (see [receivesShadows]). Ands with each
  /// `MeshPrimitive.castsShadow`, and is not inherited by children; set it on
  /// each mesh-bearing node.
  /// {@category Scene graph}
  ShadowCastingMode get shadowCastingMode => _shadowCastingMode;
  set shadowCastingMode(ShadowCastingMode value) {
    if (_shadowCastingMode == value) return;
    _shadowCastingMode = value;
    markPrePassDirty();
  }

  ShadowCastingMode _shadowCastingMode = ShadowCastingMode.on;

  /// Whether this node's meshes receive shadows. Defaults to true.
  ///
  /// When false they skip all shadow sampling (the directional light's
  /// cascades and its contact shadow, plus spot and point light shadows)
  /// while still casting. Built-in materials then draw with their no-shadow
  /// shaders, so a surface that never sits in shadow costs less to shade,
  /// and a shadow catcher shows no shadow. The sun's cloud shadow and a
  /// material's own parallax self-shadowing still apply. Not inherited by
  /// children; set it on each mesh-bearing node.
  /// {@category Scene graph}
  bool get receivesShadows => _receivesShadows;
  set receivesShadows(bool value) {
    if (_receivesShadows == value) return;
    _receivesShadows = value;
    markPrePassDirty();
  }

  bool _receivesShadows = true;

  /// Whether this node's meshes cast shadows.
  ///
  /// A two-state view of [shadowCastingMode]: reading reports whether the
  /// mode casts at all, and writing selects [ShadowCastingMode.on] or
  /// [ShadowCastingMode.off]. Prefer setting the mode directly, which also
  /// reaches the double-sided and shadows-only cases.
  @Deprecated('Use shadowCastingMode instead.')
  bool get castsShadows => shadowCastingMode != ShadowCastingMode.off;

  @Deprecated('Use shadowCastingMode instead.')
  set castsShadows(bool value) =>
      shadowCastingMode = value ? ShadowCastingMode.on : ShadowCastingMode.off;

  /// Whether scene raycasts (`Scene.raycast`) test this node's meshes.
  ///
  /// Disable for geometry that renders but should be transparent to rays
  /// (effects, decals); it then neither blocks nor receives picks. Distinct
  /// from [visible]: invisible nodes are already skipped by default.
  // TODO(fscene): serialize this flag (NodeSpec field + json + diff).
  bool raycastable = true;

  /// What this node does when a pointer touches it or anything below it, or
  /// null for nothing.
  ///
  /// The view showing the scene sends the events. Only what [raycastable]
  /// lets a ray hit can be touched.
  ScenePointerCallbacks? get pointerCallbacks => _pointerCallbacks;
  ScenePointerCallbacks? _pointerCallbacks;
  set pointerCallbacks(ScenePointerCallbacks? value) {
    final old = _pointerCallbacks;
    if (identical(old, value)) return;
    _pointerCallbacks = value;
    _renderScene?.countPointerCallbacks(old, -1);
    _renderScene?.countPointerCallbacks(value, 1);
  }

  Matrix4 _localTransform;
  DecomposedTransform? _localTransformTrs;

  /// The transform of this node relative to its parent: position,
  /// rotation, and scale.
  ///
  /// Prefer [position], [rotation], and [scale] for the common case, or
  /// assign a whole matrix. Both mark this node and its descendants' cached
  /// world transforms stale, and this node and its ancestors' cached bounds
  /// stale.
  ///
  /// Assigning copies the matrix, so one scratch matrix can be reused across
  /// many nodes and later edits to it do not reach them.
  ///
  /// The getter returns the live matrix, so editing it in place does NOT
  /// mark anything stale and the node silently will not move (debug builds
  /// throw on the next read). To edit in place, use [mutateLocalTransform],
  /// which dirties for you, or assign the edited matrix back
  /// (`node.localTransform = node.localTransform.clone()..translateByVector3(...)`).
  Matrix4 get localTransform => _localTransform;
  set localTransform(Matrix4 value) {
    if (!identical(value, _localTransform)) _localTransform.setFrom(value);
    _localTransformTrs = null;
    markTransformDirty();
  }

  /// Edits [localTransform] in place through [edit], then marks the node
  /// stale.
  ///
  /// The correct way to reach for the raw matrix, since a bare
  /// `localTransform.translateByVector3(...)` mutates the live matrix without
  /// dirtying the cache and the node silently will not move. [position],
  /// [rotation], and [scale] cover most edits without a matrix.
  ///
  /// ```dart
  /// node.mutateLocalTransform((m) => m.translateByVector3(Vector3(0.0, 1.0, 0.0)));
  /// ```
  /// {@category Scene graph}
  void mutateLocalTransform(void Function(Matrix4 transform) edit) {
    edit(_localTransform);
    _localTransformTrs = null;
    markTransformDirty();
  }

  /// The authored decomposition of [localTransform], when known.
  ///
  /// A matrix decompose puts a mirror's negative sign on the X scale no
  /// matter which axis the source mirrored, so animation blends anchored
  /// to a re-decomposed bind pose fade mirrored bones through zero scale.
  /// Importers record the authored decomposition here and blending
  /// anchors to it. Cleared when [localTransform] is assigned a matrix.
  @internal
  DecomposedTransform? get localTransformTrs => _localTransformTrs;

  /// Sets [localTransform] from [trs], keeping the decomposition.
  @internal
  void setLocalTransformTrs(DecomposedTransform trs) {
    _localTransform = trs.toMatrix4();
    _localTransformTrs = trs;
    markTransformDirty();
  }

  /// This node's position relative to its parent.
  ///
  /// The getter returns a copy, so editing it does not move the node, and
  /// debug builds throw on such an edit. Assign to move the node
  /// (`node.position = Vector3(0, 1, 0)`, or `node.position += ...`).
  /// Setting leaves [rotation] and [scale] alone.
  /// {@category Scene graph}
  Vector3 get position {
    assert(_debugCheckTransformHandouts());
    final trs = _localTransformTrs;
    final value = trs != null
        ? trs.translation.clone()
        : _localTransform.getTranslation();
    assert(_debugRecordHandout('position', value, value.clone()));
    return value;
  }

  set position(Vector3 value) {
    assert(_debugForgetHandout('position'));
    _localTransformTrs?.translation.setFrom(value);
    _localTransform.setTranslation(value);
    markTransformDirty();
  }

  /// This node's rotation relative to its parent.
  ///
  /// Same copy rules as [position]. Setting leaves the position and scale
  /// alone, and records the decomposition, so all three read back what was
  /// set.
  /// {@category Scene graph}
  Quaternion get rotation {
    assert(_debugCheckTransformHandouts());
    final value = _decomposedLocalTransform().rotation.clone();
    assert(_debugRecordHandout('rotation', value, value.clone()));
    return value;
  }

  set rotation(Quaternion value) {
    assert(_debugForgetHandout('rotation'));
    final trs = _decomposedLocalTransform();
    trs.rotation.setFrom(value);
    setLocalTransformTrs(trs);
  }

  /// This node's scale relative to its parent.
  ///
  /// Same copy rules as [position]. Setting leaves the position and
  /// rotation alone. A scale set here, or recorded by an importer, reads
  /// back exactly; on a node whose transform arrived as a matrix the
  /// getter decomposes it, which reports a mirror on X whichever axis the
  /// matrix actually mirrored.
  /// {@category Scene graph}
  Vector3 get scale {
    assert(_debugCheckTransformHandouts());
    final value = _decomposedLocalTransform().scale.clone();
    assert(_debugRecordHandout('scale', value, value.clone()));
    return value;
  }

  set scale(Vector3 value) {
    assert(_debugForgetHandout('scale'));
    final trs = _decomposedLocalTransform();
    trs.scale.setFrom(value);
    setLocalTransformTrs(trs);
  }

  // The decomposition of [localTransform], the authored one when the node
  // carries it and a fresh decompose otherwise. A derived result is not
  // stored, so reading never promotes a decomposed mirror to authored data.
  DecomposedTransform _decomposedLocalTransform() {
    final authored = _localTransformTrs;
    if (authored != null) return authored;
    final translation = Vector3.zero();
    final rotation = Quaternion.identity();
    final scale = Vector3.zero();
    _localTransform.decompose(translation, rotation, scale);
    return DecomposedTransform(
      translation: translation,
      rotation: rotation,
      scale: scale,
    );
  }

  // Cached world-space transform, valid while _worldTransformDirty is
  // false. Recomputed lazily by globalTransform and by the render walk.
  final Matrix4 _worldTransform = Matrix4.identity();
  bool _worldTransformDirty = true;
  int _worldTransformVersion = 0;

  // Copy of _localTransform as it stood when _worldTransform was last
  // computed, so a cache hit can catch an in-place edit that skipped
  // markTransformDirty. Only the asserts below write it, so it stays null in
  // release builds and costs nothing there.
  Matrix4? _debugLocalTransformShadow;

  // Whether this node's accumulated transform reverses triangle winding (an
  // odd number of negative-determinant transforms up the chain). Cached
  // alongside _worldTransform and invalidated by the same dirty flag.
  bool _windingFlipped = false;

  /// The skin attached to this node, used for skeletal animation. Set by
  /// importers (both the scene importer and the runtime glTF/GLB loader).
  Skin? get skin => _skin;
  set skin(Skin? value) {
    if (_skin == value) return;
    _skin = value;
    markPrePassDirty();
  }

  Skin? _skin;

  // This node instance's morph target weights, lazily seeded from the mesh's
  // defaults on first access. Per instance so clones sharing one morphed
  // geometry can hold different expressions, matching glTF's node.weights
  // override of mesh.weights.
  Float32List? _morphWeights;

  MorphTargetData? get _meshMorphTargets => mesh?.morphTargets;

  /// The number of morph targets on this node's mesh, or zero when the mesh
  /// has none.
  int get morphTargetCount => _meshMorphTargets?.targetCount ?? 0;

  /// The morph target names from the source asset (`extras.targetNames`),
  /// empty strings for unnamed targets. Empty when the mesh has no targets.
  List<String> get morphTargetNames =>
      _meshMorphTargets?.targetNames ?? const [];

  /// The mesh-authored default morph weights, or null when the mesh has no
  /// targets. Returns a copy.
  Float32List? get defaultMorphWeights {
    final defaults = _meshMorphTargets?.defaultWeights;
    return defaults == null ? null : Float32List.fromList(defaults);
  }

  /// This node's current morph target weights, or null when the mesh has no
  /// targets. Returns a copy; drive weights through [setMorphWeight] or
  /// [setMorphWeights].
  Float32List? get morphWeights {
    final live = internalMorphWeights;
    return live == null ? null : Float32List.fromList(live);
  }

  /// Sets the weight of morph target [index] on this node instance.
  ///
  /// Throws a [StateError] when the mesh has no morph targets and a
  /// [RangeError] when [index] is outside `[0, morphTargetCount)`.
  void setMorphWeight(int index, double value) {
    final live = internalMorphWeights;
    if (live == null) {
      throw StateError("This node's mesh has no morph targets");
    }
    live[index] = value;
  }

  /// Replaces morph weights on this node instance, in target order. Entries
  /// beyond the mesh's target count are ignored; missing trailing entries
  /// keep their current value.
  void setMorphWeights(List<double> values) {
    final live = internalMorphWeights;
    if (live == null) {
      throw StateError("This node's mesh has no morph targets");
    }
    for (var i = 0; i < values.length && i < live.length; i++) {
      live[i] = values[i];
    }
  }

  /// The live weight storage the renderer and animation system read and
  /// write, or null when the mesh has no morph targets.
  @internal
  Float32List? get internalMorphWeights {
    final data = _meshMorphTargets;
    if (data == null) return null;
    final live = _morphWeights;
    if (live != null && live.length == data.targetCount) return live;
    return _morphWeights = Float32List.fromList(data.defaultWeights);
  }

  /// Assigns the world-space transform of this node, automatically computing
  /// the [localTransform] needed to place the node at [transform] given the
  /// current parent transform.
  ///
  /// If the node has no parent, this is equivalent to assigning
  /// [localTransform] directly.
  set globalTransform(Matrix4 transform) {
    final parent = _parent;
    if (parent == null) {
      localTransform = transform;
    } else {
      // Solve `transform == parent.globalTransform * localTransform` for
      // localTransform. (`Matrix4.invert` returns the determinant and mutates
      // the receiver. `copyInverse` is the non-destructive version.)
      final parentInverse = Matrix4.identity();
      parentInverse.copyInverse(parent.globalTransform);
      localTransform = parentInverse * transform;
    }
  }

  /// The world-space transform of this node, with every ancestor's
  /// transform applied.
  ///
  /// Cached: O(1) when the cache is current, recomputed up the parent
  /// chain only after a transform change.
  Matrix4 get globalTransform {
    assert(_debugCheckTransformHandouts());
    if (!_worldTransformDirty) {
      assert(_debugCheckLocalTransformUnmutated());
      return _worldTransform;
    }
    final parent = _parent;
    final selfFlip = _localTransform.determinant() < 0;
    if (parent == null) {
      _worldTransform.setFrom(_localTransform);
      _windingFlipped = selfFlip;
    } else {
      _worldTransform
        ..setFrom(parent.globalTransform)
        ..multiply(_localTransform);
      // parent.globalTransform above refreshed the parent's cache, so
      // parent._windingFlipped is current.
      _windingFlipped = selfFlip != parent._windingFlipped;
    }
    _worldTransformDirty = false;
    _worldTransformVersion++;
    assert(_debugSnapshotLocalTransform());
    return _worldTransform;
  }

  /// The world-space direction this node's local `-Z` axis points along (unit
  /// length), the forward axis [lookAt] aims.
  /// {@category Scene graph}
  Vector3 get forward {
    final world = globalTransform.storage;
    return Vector3(-world[8], -world[9], -world[10]).normalized();
  }

  /// The world-space direction this node's local `+X` axis points along (unit
  /// length), pointing right when viewed along [forward] with [up] upward.
  /// {@category Scene graph}
  Vector3 get right {
    final world = globalTransform.storage;
    return Vector3(world[0], world[1], world[2]).normalized();
  }

  /// The world-space direction this node's local `+Y` axis points along (unit
  /// length).
  /// {@category Scene graph}
  Vector3 get up {
    final world = globalTransform.storage;
    return Vector3(world[4], world[5], world[6]).normalized();
  }

  /// Orients this node so its forward axis (local `-Z`) points at [target] in
  /// world space, keeping [up] as the reference up (defaults to `+Y`). Only
  /// the node's rotation changes; its world position and scale are preserved.
  ///
  /// `-Z` is the engine's forward convention: cameras look down it and
  /// directional and spot lights aim down it. Imported models face `+Z` (the
  /// glTF front, toward a camera at `+Z` looking down `-Z`), so pass
  /// [modelFront] to aim that side at [target] instead, turning a character to
  /// face it. [up] must not be parallel to the direction from the node to
  /// [target]; for a straight-down or straight-up view pass `Vector3(0, 0, -1)`
  /// or `Vector3(0, 0, 1)` instead of `Vector3(0, 1, 0)`.
  /// {@category Scene graph}
  void lookAt(Vector3 target, {Vector3? up, bool modelFront = false}) =>
      lookAtFrom(
        globalTransform.getTranslation(),
        target,
        up: up,
        modelFront: modelFront,
      );

  /// Places the node at [eye] and orients its forward axis (local `-Z`) at
  /// [target] in world space. The imperative camera one-liner, positioning and
  /// aiming in a single call; the node's world scale is preserved. See
  /// [lookAt] for the forward-axis convention, [modelFront], and the [up]
  /// constraint.
  /// {@category Scene graph}
  void lookAtFrom(
    Vector3 eye,
    Vector3 target, {
    Vector3? up,
    bool modelFront = false,
  }) {
    final world = globalTransform.storage;
    final scale = Vector3(
      Vector3(world[0], world[1], world[2]).length,
      Vector3(world[4], world[5], world[6]).length,
      Vector3(world[8], world[9], world[10]).length,
    );
    globalTransform = _lookAtMatrix(
      eye,
      target,
      up ?? Vector3(0.0, 1.0, 0.0),
      scale,
      modelFront: modelFront,
    );
  }

  /// A local transform placing an object at [eye] with its forward axis (local
  /// `-Z`) facing [target], and [up] as the reference up (defaults to `+Y`).
  ///
  /// The static counterpart to [lookAt], for the construction and declarative
  /// paths: pass it to `Node(localTransform: ...)` or a declarative node's
  /// `transform:`. See [lookAt] for the forward-axis convention, [modelFront],
  /// and the [up] constraint.
  /// {@category Scene graph}
  static Matrix4 lookAtTransform(
    Vector3 eye,
    Vector3 target, {
    Vector3? up,
    bool modelFront = false,
  }) => _lookAtMatrix(
    eye,
    target,
    up ?? Vector3(0.0, 1.0, 0.0),
    Vector3(1.0, 1.0, 1.0),
    modelFront: modelFront,
  );

  // Builds the world transform whose `-Z` (or `+Z` with [modelFront]) faces
  // [target] from [eye] with the given per-axis [scale]. A CameraComponent on
  // the node renders the same view a PerspectiveCamera(position: eye, target:
  // target) would. The modelFront basis is the same rotation turned half a turn
  // about its own Y, so it stays proper (no mirror) and keeps [up] upright.
  static Matrix4 _lookAtMatrix(
    Vector3 eye,
    Vector3 target,
    Vector3 up,
    Vector3 scale, {
    bool modelFront = false,
  }) {
    final viewDirection = target - eye;
    assert(
      viewDirection.length2 > 1e-12,
      'lookAt target equals the eye, so the direction is undefined. Move '
      'target away from eye.',
    );
    assert(
      up.cross(viewDirection).length2 > 1e-12,
      'lookAt up is parallel to the eye-to-target direction, so the basis is '
      'degenerate. Use an up that is not parallel to it; for a straight-down '
      'or straight-up view use Vector3(0, 0, -1) or Vector3(0, 0, 1).',
    );
    final forward = viewDirection.normalized();
    final right = forward.cross(up).normalized();
    final trueUp = right.cross(forward).normalized();
    final facing = modelFront ? -1.0 : 1.0;
    return Matrix4(
      right.x * facing * scale.x,
      right.y * facing * scale.x,
      right.z * facing * scale.x,
      0.0, //
      trueUp.x * scale.y,
      trueUp.y * scale.y,
      trueUp.z * scale.y,
      0.0, //
      -forward.x * facing * scale.z,
      -forward.y * facing * scale.z,
      -forward.z * facing * scale.z,
      0.0, //
      eye.x,
      eye.y,
      eye.z,
      1.0, //
    );
  }

  // Records _localTransform alongside the world transform just cached.
  bool _debugSnapshotLocalTransform() {
    (_debugLocalTransformShadow ??= Matrix4.zero()).setFrom(_localTransform);
    return true;
  }

  // Debug-only record of what each of the position/rotation/scale getters
  // last handed out, as a check that the copy still holds the value it was
  // given. Only assert-invoked helpers write it, so it stays null in release
  // builds and costs nothing there.
  Map<String, bool Function()>? _debugTransformHandouts;

  bool _debugRecordHandout(String property, Object value, Object snapshot) {
    (_debugTransformHandouts ??= {})[property] = () => value == snapshot;
    return true;
  }

  // Drops the record for [property]. Read, edit the copy, assign it back is
  // the supported way to move a node, so assigning clears the suspicion.
  bool _debugForgetHandout(String property) {
    _debugTransformHandouts?.remove(property);
    return true;
  }

  // Throws when a copy handed out by position, rotation, or scale was edited
  // in place, an edit that cannot reach the node.
  bool _debugCheckTransformHandouts() {
    final handouts = _debugTransformHandouts;
    if (handouts == null) return true;
    for (final entry in handouts.entries) {
      if (entry.value()) continue;
      final property = entry.key;
      handouts.clear();
      throw StateError(
        'Node "$name": node.$property returns a copy, and that copy was '
        'edited in place, so the node did not move. Assign the value instead '
        '(node.$property = ...), or clone it first when you want scratch.',
      );
    }
    return true;
  }

  // Throws when _localTransform changed without the cache being invalidated,
  // which only an in-place edit can do.
  bool _debugCheckLocalTransformUnmutated() {
    final shadow = _debugLocalTransformShadow;
    if (shadow == null || shadow == _localTransform) return true;
    throw StateError(
      'Node "$name": localTransform was mutated in place, so its cached world '
      'transform is stale and the node will not move. Assign a new matrix '
      '(node.localTransform = ...) or call node.markTransformDirty() after an '
      'in-place edit.',
    );
  }

  /// Changes whenever this node's world transform is recomputed.
  @internal
  int get worldTransformVersion {
    globalTransform;
    return _worldTransformVersion;
  }

  /// Whether this node's accumulated transform reverses triangle winding (a
  /// mirror / negative scale somewhere up the chain). The renderer flips cull
  /// winding for such nodes so their front faces are not culled.
  @internal
  bool get windingFlipped {
    // Touch globalTransform to refresh the cache (which sets _windingFlipped).
    globalTransform;
    return _windingFlipped;
  }

  Node? _parent;

  /// The parent node of this node in the scene graph.
  Node? get parent => _parent;
  bool _isSceneRoot = false;

  int _treeIndex = 0;
  static int _nextTreeIndex = 0;

  /// Whether the pre-pass may skip subtrees that settled on an earlier frame
  /// and have not changed since. Tests turn it off to compare against the
  /// full walk.
  @visibleForTesting
  static bool debugPrePassSkipping = true;

  /// How many nodes [scenePrePass] has walked, counted in debug builds only.
  @visibleForTesting
  static int get debugPrePassVisits => _debugPrePassVisits;
  static int _debugPrePassVisits = 0;

  // Pre-pass skipping. A subtree whose root is settled was fully walked on an
  // earlier frame, ended in a state a repeat walk would not change, and no
  // setter has touched it since; [scenePrePass] steps over it and only
  // advances the tree index. Invariant: an unsettled node has unsettled
  // ancestors, so [markPrePassDirty] stops at the first one.
  bool _prePassSettled = false;
  // Touched since the walk of this node began (read when it ends).
  bool _prePassDirty = true;
  // The next walk must visit every descendant too: their world transforms,
  // tree indices or ancestors changed.
  bool _prePassWalkAll = true;
  bool _prePassAncestorsVisible = true;
  int _prePassSubtreeSize = 0;
  // Attached components other than a plain [MeshComponent], which may do
  // per-frame work in their tick and keep this node walked every frame.
  int _prePassTickingComponents = 0;
  // On a walk root: [PrePassEpoch.value] when its last walk began.
  int _prePassSeenEpoch = -1;
  // Whether the walk is inside this node's children right now.
  bool _prePassInChildren = false;

  /// Marks this node to be walked by the next [scenePrePass], with its
  /// ancestors. Called by the setters of everything the pre-pass reads;
  /// call it after changing such state some other way.
  @internal
  void markPrePassDirty() {
    _prePassDirty = true;
    _prePassSettled = false;
    // A node new to this parent was never settled, so its ancestors are
    // marked whatever this node's own state.
    for (Node? node = _parent; node != null && node._prePassSettled;) {
      node._prePassSettled = false;
      node = node._parent;
    }
  }

  /// This node's place in its scene's pre-order walk, refreshed each frame
  /// by [scenePrePass]. Draws that otherwise sort equal keep this order, so
  /// they never swap from frame to frame.
  @internal
  int get treeIndex => _treeIndex;

  /// Whether an importer synthesized this node as an imported scene's root.
  @internal
  bool isImportRoot = false;

  /// Whether a component made this node and makes it again, so clones and saved
  /// scenes leave it out.
  @internal
  bool isGenerated = false;

  /// Whether the engine named this node (an import root or the scene root),
  /// so its name may collide with an authored one.
  @internal
  bool get hasEngineAssignedName => isImportRoot || _isSceneRoot;

  /// The collection of [MeshPrimitive] objects that represent the 3D
  /// geometry and material properties of this node.
  ///
  /// This is a convenience over the node's first [MeshComponent]. The
  /// getter returns that component's mesh, or `null` when the node has no
  /// `MeshComponent`. The setter replaces the first `MeshComponent`'s
  /// mesh (adding a `MeshComponent` when there is none), or, given
  /// `null`, removes every `MeshComponent`.
  Mesh? get mesh => _meshComponents.isEmpty ? null : _meshComponents.first.mesh;
  set mesh(Mesh? value) {
    if (value == null) {
      for (final meshComponent in _meshComponents.toList()) {
        removeComponent(meshComponent);
      }
    } else if (_meshComponents.isNotEmpty) {
      _meshComponents.first.mesh = value;
    } else {
      addComponent(MeshComponent(value));
    }
  }

  // The render scene this node is mounted into, or null when the node is
  // not part of a live scene graph.
  RenderScene? _renderScene;

  /// The render scene this node is mounted into, or `null` when the node
  /// is not part of a live scene graph. Used by engine components to
  /// register and unregister their render items.
  @internal
  RenderScene? get internalRenderScene => _renderScene;

  // Whether this node and every ancestor is visible, recomputed each
  // frame by [scenePrePass].
  bool _effectiveVisible = false;

  /// Whether this node and every ancestor is visible right now. Light
  /// collection reads it so a hidden node's lights stop contributing the
  /// way its meshes stop drawing. Walks ancestors rather than reading the
  /// pre-pass cache so it holds before the first frame too.
  @internal
  bool get internalEffectiveVisible {
    for (Node? current = this; current != null; current = current.parent) {
      if (!current.visible) return false;
    }
    return true;
  }

  // The components attached to this node, in attach order.
  final List<Component> _components = [];

  // Typed fast paths: the subsets of [_components] that feed the render
  // layer, so the per-frame pre-pass refreshes their render items
  // without scanning the full component list.
  final List<MeshComponent> _meshComponents = [];
  final List<InstancedMeshComponent> _instancedMeshComponents = [];
  final List<CanvasDrawable> _canvasDrawables = [];
  CanvasLayer? _canvasLayer;

  /// The 2D drawables attached to this node, in attach order, for the canvas
  /// walk.
  @internal
  List<CanvasDrawable> get canvasDrawables => _canvasDrawables;

  /// The first [CanvasLayer] attached to this node, which makes its subtree
  /// a layer of its own.
  @internal
  CanvasLayer? get canvasLayer => _canvasLayer;

  /// Attaches [component] to this node.
  ///
  /// The component must not already be attached to a node. This fires its
  /// [Component.onAttach] hook, and, if this node is already part of a
  /// live scene, its [Component.onMount] and [Component.onLoad] hooks.
  void addComponent(Component component) {
    if (component.isAttached) {
      throw Exception('Component is already attached to a node');
    }
    _components.add(component);
    if (component.runtimeType != MeshComponent) _prePassTickingComponents++;
    markPrePassDirty();
    if (component is MeshComponent) {
      _meshComponents.add(component);
      markBoundsDirty();
    } else if (component is InstancedMeshComponent) {
      _instancedMeshComponents.add(component);
    } else if (component is CanvasDrawable) {
      _canvasDrawables.add(component);
    } else if (component is CanvasLayer) {
      _canvasLayer ??= component;
    }
    component.attachTo(this);
    if (_renderScene != null) {
      component.mount();
    }
  }

  /// Detaches [component] from this node.
  ///
  /// Fires [Component.onUnmount] (when this node is in a live scene) and
  /// [Component.onDetach]. Throws if [component] is not attached here.
  void removeComponent(Component component) {
    if (!_components.contains(component)) {
      throw Exception('Component is not attached to this node');
    }
    if (_renderScene != null) {
      component.unmount();
    }
    component.detachFrom();
    _components.remove(component);
    if (component.runtimeType != MeshComponent) _prePassTickingComponents--;
    markPrePassDirty();
    if (component is MeshComponent) {
      _meshComponents.remove(component);
      markBoundsDirty();
    } else if (component is InstancedMeshComponent) {
      _instancedMeshComponents.remove(component);
    } else if (component is CanvasDrawable) {
      _canvasDrawables.remove(component);
    } else if (identical(component, _canvasLayer)) {
      _canvasLayer = getComponent<CanvasLayer>();
    }
  }

  /// Returns the first attached component of type [T], or `null`.
  T? getComponent<T>() {
    for (final component in _components) {
      if (component is T) return component as T;
    }
    return null;
  }

  /// Returns every attached component of type [T], in attach order.
  Iterable<T> getComponents<T>() => _components.whereType<T>();

  // Hands this node's own player to the scene's resolver while mounted, so
  // it blends with the other sources driving the same nodes.
  void _resolveAnimationPlayer() {
    final player = _animationPlayer;
    final scene = _renderScene;
    if (player == null || scene == null || player.isResolved) return;
    scene.ensureAnimationResolver().register(
      _animationSource ??= _NodeAnimationSource(this, player),
    );
  }

  _NodeAnimationSource? _animationSource;

  void _mount(RenderScene renderScene) {
    _renderScene = renderScene;
    renderScene.countPointerCallbacks(_pointerCallbacks, 1);
    _resolveAnimationPlayer();
    _visitMutable(_components, (component) => component.mount());
    _visitMutable(_childList, (child) => child._mount(renderScene));
  }

  void _unmount() {
    _visitMutable(_childList, (child) => child._unmount());
    _visitMutable(_components, (component) => component.unmount());
    final source = _animationSource;
    if (source != null) _renderScene?.animationResolver?.unregister(source);
    _renderScene?.countPointerCallbacks(_pointerCallbacks, -1);
    _renderScene = null;
  }

  // Combined local-space AABB cache. Three states:
  //   * _combinedBoundsCached == false: not yet computed (fall through
  //     to the lazy compute path on first access).
  //   * _combinedBoundsCached == true, _combinedBoundsCache == null:
  //     subtree is unbounded (skinned content, or geometry without
  //     computable bounds); treat as always visible.
  //   * _combinedBoundsCached == true, _combinedBoundsCache != null:
  //     valid cached AABB.
  vm.Aabb3? _combinedBoundsCache;
  bool _combinedBoundsCached = false;

  /// Local-space AABB covering this node's mesh and every descendant's
  /// (transformed) bounds. Returns `null` when the subtree contains
  /// skinned content or geometry without computable bounds, signalling
  /// "treat as always visible." Cached; invalidated by [markBoundsDirty].
  ///
  /// Mutating a `localTransform` matrix in place (rather than
  /// reassigning it) does not automatically invalidate the cache. Call
  /// [markBoundsDirty] after any in-place transform mutation.
  vm.Aabb3? get combinedLocalBounds {
    if (_combinedBoundsCached) return _combinedBoundsCache;
    _computeAndCacheCombinedLocalBounds();
    return _combinedBoundsCache;
  }

  void _computeAndCacheCombinedLocalBounds() {
    vm.Aabb3? result;
    bool subtreeBounded = true;

    final m = mesh;
    if (m != null) {
      final mb = m.localBounds;
      if (mb != null) {
        result = vm.Aabb3.copy(mb);
      } else if (m.primitives.isNotEmpty) {
        // Mesh with primitives but no localBounds (caller-managed
        // buffers without an override, or skinned mesh imported from a
        // file with no animation data) acts as unbounded.
        subtreeBounded = false;
      }
    }

    for (final child in _childList) {
      final childBounds = child.combinedLocalBounds;
      if (childBounds == null) {
        subtreeBounded = false;
        continue;
      }
      final transformed = vm.Aabb3.copy(childBounds)
        ..transform(child.localTransform);
      if (result == null) {
        result = transformed;
      } else {
        result.hull(transformed);
      }
    }

    _combinedBoundsCache = subtreeBounded ? result : null;
    _combinedBoundsCached = true;
  }

  /// The subtree's axis-aligned bounds in world space, or `null` when the
  /// subtree is unbounded ([combinedLocalBounds] is `null`, e.g. skinned
  /// content or caller-managed geometry).
  ///
  /// This is [combinedLocalBounds] placed into world space with this node's
  /// [globalTransform], the same bound the renderer frustum-culls against.
  /// Handy for framing a camera on a loaded model (see
  /// [PerspectiveCamera.framing]) or sizing an effect to a model's extent,
  /// without walking vertices by hand.
  vm.Aabb3? get combinedWorldBounds {
    final bounds = combinedLocalBounds;
    if (bounds == null) return null;
    return vm.Aabb3.copy(bounds)..transform(globalTransform);
  }

  /// The nodes in this subtree (this node and its descendants, depth-first)
  /// that carry a mesh with at least one primitive.
  ///
  /// The usual entry point after loading a model, when you need the drawable
  /// nodes to read geometry back, swap materials, or attach effects. Includes
  /// this node when it has a mesh.
  Iterable<Node> get meshNodes sync* {
    final m = mesh;
    if (m != null && m.primitives.isNotEmpty) yield this;
    for (final child in children) {
      yield* child.meshNodes;
    }
  }

  /// This subtree's geometry flattened into one snapshot, with every
  /// descendant transform baked into the vertices.
  ///
  /// [transform] places the result. The default identity leaves the data in
  /// this node's local space, which is the frame a collider attached to this
  /// node expects; pass [globalTransform] for world space instead, which is
  /// the frame for a collider on a node that has none of its own.
  ///
  /// Baking matters because physics does not simulate scale, so a collider
  /// can never pick up a scale from the graph the way a mesh does. Pick the
  /// frame so that whatever the collider ends up on carries only a
  /// translation and a rotation. A scaled model root is the case to watch,
  /// since its scale has to go into the vertices rather than onto the
  /// collider:
  ///
  /// ```dart
  /// final model = await Node.fromGlbAsset('assets/ground.glb');
  /// final ground = Node(name: 'ground')..add(model);
  /// ground.addComponent(
  ///   Collider(
  ///     shape: model
  ///         .extractMeshData(transform: model.localTransform)
  ///         .toTriMeshShape(),
  ///   ),
  /// );
  /// ```

  ///
  /// An attribute missing from any one primitive is dropped from the whole
  /// result, since the merged mesh carries a single attribute set. Skinned
  /// geometry contributes its bind pose.
  ///
  /// Throws a [StateError] when the subtree holds no triangles, or holds
  /// geometry this cannot read: caller-managed vertex buffers
  /// (`Geometry.isReadable` is false), non-triangle primitives, or instanced
  /// meshes, none of which can be flattened into a single mesh.
  /// {@category Geometry}
  MeshData extractMeshData({Matrix4? transform}) {
    final parts = <MeshData>[];
    _collectMeshData(transform ?? Matrix4.identity(), parts);
    if (parts.isEmpty) {
      throw StateError(
        'Node "$name" has no triangle geometry in its subtree to extract',
      );
    }
    return MeshData.merge(_reduceToSharedAttributes(parts));
  }

  void _collectMeshData(Matrix4 worldTransform, List<MeshData> parts) {
    if (_instancedMeshComponents.isNotEmpty) {
      throw StateError(
        'Node "$name" carries an instanced mesh, which extractMeshData '
        'cannot flatten; build the per-instance meshes yourself',
      );
    }
    for (final component in _meshComponents) {
      for (final primitive in component.mesh.primitives) {
        final geometry = primitive.geometry;
        if (!geometry.isReadable) {
          throw StateError(
            'Node "$name" has geometry with no readable CPU data; it was '
            'built from a caller-managed vertex buffer',
          );
        }
        final data = geometry.extractMeshData();
        if (data.primitiveType != gpu.PrimitiveType.triangle) {
          throw StateError(
            'Node "$name" has ${data.primitiveType.name} geometry; '
            'extractMeshData flattens triangles only',
          );
        }
        if (data.triangleCount == 0) continue;
        parts.add(
          worldTransform.isIdentity() ? data : data.transformed(worldTransform),
        );
      }
    }
    for (final child in children) {
      child._collectMeshData(
        worldTransform.multiplied(child.localTransform),
        parts,
      );
    }
  }

  /// Strips each part down to the attributes every part carries, so
  /// [MeshData.merge] (which requires one shared attribute set) accepts them.
  static List<MeshData> _reduceToSharedAttributes(List<MeshData> parts) {
    if (parts.length == 1) return parts;
    final normals = parts.every((p) => p.normals != null);
    final texCoords = parts.every((p) => p.texCoords != null);
    final texCoords1 = parts.every((p) => p.texCoords1 != null);
    final colors = parts.every((p) => p.colors != null);
    final tangents = parts.every((p) => p.tangents != null);
    final shared = <String, int>{};
    for (final entry in parts.first.customAttributes.entries) {
      final components = entry.value.components;
      final inAll = parts.every(
        (p) => p.customAttributes[entry.key]?.components == components,
      );
      if (inAll) shared[entry.key] = components;
    }

    if (normals &&
        texCoords &&
        texCoords1 &&
        colors &&
        tangents &&
        shared.length == parts.first.customAttributes.length &&
        parts.every((p) => p.customAttributes.length == shared.length)) {
      return parts;
    }

    return [
      for (final part in parts)
        MeshData(
          positions: part.positions,
          vertexCount: part.vertexCount,
          normals: normals ? part.normals : null,
          texCoords: texCoords ? part.texCoords : null,
          texCoords1: texCoords1 ? part.texCoords1 : null,
          colors: colors ? part.colors : null,
          tangents: tangents ? part.tangents : null,
          indices: part.indices,
          primitiveType: part.primitiveType,
          customAttributes: {
            for (final name in shared.keys) name: part.customAttributes[name]!,
          },
        ),
    ];
  }

  /// Whether this node's subtree would survive frustum culling against
  /// [camera] for a render target of the given [dimensions].
  ///
  /// Returns `true` when the node is configured to opt out of culling
  /// ([frustumCulled] is `false`), when the subtree is unbounded
  /// (skinned content, or geometry without computable bounds, both of
  /// which the renderer conservatively treats as always visible), or
  /// when the world-space AABB intersects the camera frustum. Returns
  /// `false` only when there is a sound bound and it lies entirely
  /// outside the frustum.
  ///
  /// Uses [globalTransform] to place the subtree's local-space AABB
  /// into world space.
  bool isVisibleTo(Camera camera, Size2D dimensions) {
    if (!frustumCulled) return true;
    final bounds = combinedLocalBounds;
    if (bounds == null) return true;
    final worldAabb = vm.Aabb3.copy(bounds)..transform(globalTransform);
    return camera.getFrustum(dimensions).intersectsWithAabb3(worldAabb);
  }

  /// Mark this node's [combinedLocalBounds] cache (and every ancestor's)
  /// stale. Call after replacing a mesh, mutating a child's local
  /// transform in place, or any other change that affects the bound.
  void markBoundsDirty() {
    Node? current = this;
    while (current != null && current._combinedBoundsCached) {
      current._combinedBoundsCache = null;
      current._combinedBoundsCached = false;
      current = current._parent;
    }
  }

  /// Marks this node's transform changed: its own and its descendants'
  /// cached world transforms become stale, and its own and its
  /// ancestors' cached bounds become stale.
  ///
  /// Assigning [localTransform] does this automatically. Call it
  /// manually only after mutating the [localTransform] matrix in place.
  void markTransformDirty() {
    _markWorldTransformDirty();
    // Every descendant's world transform moved with this one.
    _prePassWalkAll = true;
    markPrePassDirty();
    // Moved by a descendant's component while the walk is below this node:
    // the full walk would show the move to every descendant after the
    // current one this frame, so the rest of this walk skips nothing.
    if (_prePassInChildren) PrePassEpoch.skipping = false;
    markBoundsDirty();
    _renderScene?.notifySceneMutated();
  }

  void _markWorldTransformDirty() {
    // An already-dirty node has an already-dirty subtree, so stop.
    if (_worldTransformDirty) return;
    _worldTransformDirty = true;
    for (final child in _childList) {
      child._markWorldTransformDirty();
    }
  }

  /// Whether this node is a joint in a skeleton for animation.
  bool isJoint = false;

  final List<Animation> _animations = [];

  /// Append to the parsed animation list. Used by importers (including the
  /// runtime glTF/GLB loader).
  void addParsedAnimation(Animation animation) {
    _animations.add(animation);
  }

  /// The list of animations parsed when this node was deserialized.
  ///
  /// To instantiate an animation on a node, use [createAnimationClip].
  /// To search for an animation by name, use [findAnimationByName].
  List<Animation> get parsedAnimations => _animations;

  AnimationPlayer? _animationPlayer;

  /// Searches this node's descendants for the first child whose [Node.name]
  /// matches [name].
  ///
  /// Performs a depth-first search of the subtree rooted at this node and
  /// returns the first match, or `null` if no descendant has the given name.
  ///
  /// When [excludeAnimationPlayers] is `true`, descendants that already
  /// have an animation player attached are skipped — primarily used
  /// internally to avoid recursing into clip-attached subtrees.
  Node? getChildByName(String name, {bool excludeAnimationPlayers = false}) {
    for (var child in children) {
      if (excludeAnimationPlayers && child._animationPlayer != null) {
        continue;
      }
      if (child.name == name) {
        return child;
      }
      var result = child.getChildByName(name);
      if (result != null) {
        return result;
      }
    }
    return null;
  }

  /// Searches for an [Animation] by name.
  ///
  /// Returns `null` if no animation with the specified name is found.
  ///
  /// To enumerate all animations on this node, use [parsedAnimations].
  /// Animations can be instantiated on a nodes using [createAnimationClip].
  Animation? findAnimationByName(String name) {
    return _animations.firstWhereOrNull((element) => element.name == name);
  }

  /// Instantiates [animation] as an [AnimationClip] bound to this node.
  ///
  /// The returned clip starts paused at time 0; call [AnimationClip.play] to
  /// begin playback. Multiple clips may be created on the same node and are
  /// blended together by an internal [AnimationPlayer] each frame.
  ///
  /// To enumerate animations parsed from a model, use [parsedAnimations] or
  /// [findAnimationByName]. Pass [mask] to limit which node names the clip
  /// drives (see [AnimationClip.mask]).
  AnimationClip createAnimationClip(
    Animation animation, {
    AnimationMask? mask,
  }) {
    if (_animationPlayer == null) {
      _animationPlayer = AnimationPlayer();
      _resolveAnimationPlayer();
      markPrePassDirty();
    }
    return _animationPlayer!.createAnimationClip(animation, this, mask: mask);
  }

  /// Unregisters [clip] from this node's animation player so it no longer
  /// contributes to the blend. No-op when [clip] is not registered here.
  void removeAnimationClip(AnimationClip clip) =>
      _animationPlayer?.removeClip(clip);

  /// Load a glTF binary (GLB) model directly from raw bytes.
  ///
  /// No offline conversion is required, useful for runtime use cases such
  /// as user-uploaded models, network-loaded assets, or model editors.
  /// [onWarning], when given, receives non-fatal import issues (an
  /// unrecognized extension, an image that fell back to a placeholder);
  /// without it they print instead.
  ///
  /// [maxTextureSize], when given, caps the longest side of every texture. A
  /// larger image is scaled down as it decodes, keeping its aspect ratio, so
  /// its full-size pixels are never held. A KTX2 image (`KHR_texture_basisu`)
  /// starts at its first stored mip level that fits instead.
  ///
  /// [cancelToken] stops the load at its next step, completing with a
  /// [LoadCancelledException], and [onProgress] hears each stage and each
  /// texture as it finishes.
  ///
  /// A GLB that references images or buffers by relative URI resolves them
  /// through [resolveTexture] and [resolveUri]; see [importGlb].
  ///
  /// Example:
  /// ```dart
  /// final bytes = await defaultAssetSource.load('assets/dash.glb');
  /// final node = await Node.fromGlbBytes(bytes.buffer.asUint8List());
  /// ```
  @RecordUse()
  static Future<Node> fromGlbBytes(
    Uint8List bytes, {
    GltfResourceResolver? resolveUri,
    GltfTextureResolver? resolveTexture,
    GltfWarningCallback? onWarning,
    int? maxTextureSize,
    LoadCancelToken? cancelToken,
    LoadProgressCallback? onProgress,
  }) {
    return importGlb(
      bytes,
      resolveUri: resolveUri,
      resolveTexture: resolveTexture,
      onWarning: onWarning,
      maxTextureSize: maxTextureSize,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Convenience wrapper for [fromGlbBytes] that loads from the asset bundle.
  // The build reads the calls to this, so the engine itself calls what it
  // wraps.
  @RecordUse()
  static Future<Node> fromGlbAsset(
    String assetPath, {
    GltfResourceResolver? resolveUri,
    GltfTextureResolver? resolveTexture,
    GltfWarningCallback? onWarning,
    int? maxTextureSize,
    LoadCancelToken? cancelToken,
    LoadProgressCallback? onProgress,
  }) async {
    final byteData = await defaultAssetSource.load(assetPath);
    return importGlb(
      byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      ),
      resolveUri: resolveUri,
      resolveTexture: resolveTexture,
      onWarning: onWarning,
      maxTextureSize: maxTextureSize,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Load a multi-file glTF model from the raw bytes of its `.gltf`
  /// (JSON) file.
  ///
  /// Multi-file glTF keeps its geometry buffer and images in separate
  /// files referenced by relative URI. [resolveUri] fetches each of
  /// those resources by URI, percent-decoded — for example downloading
  /// them relative to the `.gltf`'s own URL, or reading sibling files
  /// from disk. `data:` URIs are decoded internally and never reach
  /// [resolveUri]. [resolveTexture], when given, supplies each external
  /// image's texture instead, so a caller can share textures across models.
  /// A document with more than one buffer is supported; its buffers are
  /// concatenated and rebased before use. [onWarning], when given, receives
  /// non-fatal import issues; without it they print instead.
  ///
  /// For single-file `.glb` models use [fromGlbBytes] instead.
  ///
  /// Example:
  /// ```dart
  /// final node = await Node.fromGltfBytes(
  ///   gltfJsonBytes,
  ///   resolveUri: (uri) => fetchBytes('$baseUrl/$uri'),
  /// );
  /// ```
  @RecordUse()
  static Future<Node> fromGltfBytes(
    Uint8List gltfJson, {
    required GltfResourceResolver resolveUri,
    GltfTextureResolver? resolveTexture,
    GltfWarningCallback? onWarning,
    int? maxTextureSize,
    LoadCancelToken? cancelToken,
    LoadProgressCallback? onProgress,
  }) {
    return importGltf(
      gltfJson,
      resolveUri: resolveUri,
      resolveTexture: resolveTexture,
      onWarning: onWarning,
      maxTextureSize: maxTextureSize,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// This list allows the node to act as a parent in the scene graph hierarchy. Transformations
  /// applied to this node, such as translation, rotation, and scaling, will also affect all child nodes.
  ///
  /// Attach and detach children with [add] and [remove]; reordering the list
  /// in place is fine, and the scene pre-pass sees it on the next frame.
  late final List<Node> children = PrePassList<Node>(
    _childList,
    markPrePassDirty,
  );

  // The backing list of [children], for the engine's own loops and for edits
  // that tell the pre-pass themselves.
  final List<Node> _childList = [];

  /// Registers this node as the root node of the scene graph.
  ///
  /// Throws an exception if the node is already a root or has a parent.
  void registerAsRoot(Scene scene) {
    name = 'root';
    if (_isSceneRoot) {
      throw Exception('Node is already a root');
    }
    if (_parent != null) {
      throw Exception('Node already has a parent');
    }
    _isSceneRoot = true;
    _mount(scene.renderScene);
  }

  /// Mounts this subtree into [renderScene] without a full [Scene].
  ///
  /// [Scene] construction touches the GPU context, which is unavailable
  /// in unit tests, so this seam lets render-lifecycle tests exercise
  /// the mount / unmount path (and the [RenderItem] registration it
  /// drives) against a bare [RenderScene].
  @visibleForTesting
  void debugMountInto(RenderScene renderScene) => _mount(renderScene);

  /// Undoes [debugMountInto].
  @visibleForTesting
  void debugUnmount() => _unmount();

  @override
  void add(Node child) {
    if (child._parent != null) {
      throw Exception('Child already has a parent');
    }
    _childList.add(child);
    child._parent = this;
    child._markWorldTransformDirty();
    // A new place in the tree: new tree indices and ancestors for the whole
    // subtree. Marking the child also reaches this node and its ancestors.
    child._prePassWalkAll = true;
    child.markPrePassDirty();
    final renderScene = _renderScene;
    if (renderScene != null) {
      child._mount(renderScene);
    }
    markBoundsDirty();
  }

  @override
  void addAll(Iterable<Node> children) {
    for (var child in children) {
      add(child);
    }
  }

  @override
  void addMesh(Mesh mesh) {
    final node = Node(mesh: mesh);
    add(node);
  }

  @override
  void remove(Node child) {
    if (child._parent != this) {
      throw Exception('Child is not attached to this node');
    }
    _childList.remove(child);
    child._parent = null;
    child._markWorldTransformDirty();
    child._prePassWalkAll = true;
    child.markPrePassDirty();
    markPrePassDirty();
    if (child._renderScene != null) {
      child._unmount();
    }
    markBoundsDirty();
  }

  @override
  void removeAll() {
    while (children.isNotEmpty) {
      remove(children.last);
    }
  }

  /// Returns the sequence of [Node.name] values that walks from [ancestor]
  /// down to [child] through the scene graph.
  ///
  /// Useful for serializing a stable reference to a descendant node that
  /// can later be resolved with [getChildByNamePath].
  ///
  /// Returns `null` (and prints a debug warning) if [ancestor] is not an
  /// actual ancestor of [child].
  static Iterable<String>? getNamePath(Node ancestor, Node child) {
    List<String> result = [];
    Node? current = child;
    while (current != null) {
      if (identical(current, ancestor)) {
        return result.reversed;
      }
      result.add(current.name);
      current = current._parent;
    }

    debugPrint(
      'Name path formation failed because the given ancestor was not an ancestor of the given child.',
    );
    return null;
  }

  /// Returns the sequence of child indices that walks from [ancestor] down
  /// to [child] through the scene graph.
  ///
  /// Each entry is the index into the corresponding parent's [children] at
  /// that level. Useful for re-resolving a node reference on a cloned
  /// subtree (see [clone]).
  ///
  /// Returns `null` (and prints a debug warning) if [ancestor] is not an
  /// actual ancestor of [child].
  static Iterable<int>? getIndexPath(Node ancestor, Node child) {
    List<int> result = [];
    Node? current = child;
    while (current != null) {
      if (identical(current, ancestor)) {
        return result.reversed;
      }
      if (current._parent == null) {
        break;
      }
      result.add(current._parent!.children.indexOf(current));
      current = current._parent;
    }

    debugPrint(
      'Index path formation failed because the given ancestor was not an ancestor of the given child.',
    );
    return null;
  }

  /// Resolves a [namePath] (as produced by [getNamePath]) to a descendant
  /// node, or `null` if any segment does not match.
  Node? getChildByNamePath(Iterable<String> namePath) {
    Node? current = this;
    for (var name in namePath) {
      current = current!.getChildByName(name);
      if (current == null) {
        return null;
      }
    }
    return current;
  }

  /// Resolves an [indexPath] (as produced by [getIndexPath]) to a descendant
  /// node, or `null` if any segment is out of range.
  Node? getChildByIndexPath(Iterable<int> indexPath) {
    Node? current = this;
    for (var index in indexPath) {
      if (index < 0 || index >= current!.children.length) {
        return null;
      }
      current = current.children[index];
    }
    return current;
  }

  /// Returns the root node of the graph that this node is a part of.
  Node getRoot() {
    Node? current = this;
    while (current!._parent != null) {
      current = current._parent;
    }
    return current;
  }

  /// Returns the depth of this node in the scene graph hierarchy.
  /// The root node has a depth of 0.
  int getDepth() {
    int depth = 0;
    Node? current = this;
    while (current!._parent != null) {
      current = current._parent;
      depth++;
    }
    return depth;
  }

  /// Prints the hierarchy of this node and all its children to the console.
  void debugPrintHierarchy({int depth = 0}) {
    String indent = '  ' * depth;
    debugPrint('$indent$name');
    for (var child in children) {
      child.debugPrintHierarchy(depth: depth + 1);
    }
  }

  /// Creates a copy of this node.
  ///
  /// If [recursive] is `true`, the copy will include all child nodes.
  ///
  /// The copy keeps the node's settings, so a copy of a hidden node is hidden
  /// too. [highlightColor] and [debugView] are left unset.
  Node clone({bool recursive = true}) {
    // First, clone the node tree and collect any skins that need to be re-bound.
    List<Skin> clonedSkins = [];
    Node result = _cloneAndCollectSkins(recursive, clonedSkins);

    // Then, re-bind the skins to the cloned node tree.

    // Each of the clonedSkins currently have joint references in the old tree.
    for (var clonedSkin in clonedSkins) {
      for (
        int jointIndex = 0;
        jointIndex < clonedSkin.joints.length;
        jointIndex++
      ) {
        Node? joint = clonedSkin.joints[jointIndex];
        if (joint == null) {
          clonedSkin.joints[jointIndex] = null;
          continue;
        }

        Node? newJoint;

        // Get the index path from this node to the joint.
        Iterable<int>? nodeIndexPath = Node.getIndexPath(this, joint);
        if (nodeIndexPath != null) {
          // Then, replay the path on the cloned node tree to find the cloned
          // joint reference.
          newJoint = result.getChildByIndexPath(nodeIndexPath);
        }

        // Inline replace the joint reference with the cloned joint.
        // If the joint isn't found, a null placeholder is added.
        clonedSkin.joints[jointIndex] = newJoint;
      }
    }

    return result;
  }

  Node _cloneAndCollectSkins(bool recursive, List<Skin> clonedSkins) {
    Node result = Node(name: name, localTransform: localTransform.clone());
    result.isJoint = isJoint;
    result.isImportRoot = isImportRoot;
    result.visible = visible;
    result.layers = layers;
    result.lightChannelMask = lightChannelMask;
    result.renderOrder = renderOrder;
    result.frustumCulled = frustumCulled;
    result.raycastable = raycastable;
    result.pointerCallbacks = pointerCallbacks;
    result.shadowStatic = shadowStatic;
    result.shadowCastingMode = shadowCastingMode;
    result.receivesShadows = receivesShadows;
    result._localTransformTrs = _localTransformTrs?.clone();
    result._morphWeights = _morphWeights == null
        ? null
        : Float32List.fromList(_morphWeights!);
    result._animations.addAll(_animations);
    // Components opt into cloning through [Component.cloneFor]. The node's
    // [mesh] is cloned even when the component drawing it does not opt in.
    for (final component in _components) {
      var copy = component.cloneFor(result);
      if (copy == null && identical(component, _meshComponents.firstOrNull)) {
        copy = MeshComponent(mesh!.clone());
      }
      if (copy != null) result.addComponent(copy);
    }
    if (recursive) {
      for (var child in children) {
        if (child.isGenerated) continue;
        result.add(child._cloneAndCollectSkins(recursive, clonedSkins));
      }
    }

    if (skin != null) {
      result.skin = Skin();
      for (Matrix4 inverseBindMatrix in skin!.inverseBindMatrices) {
        result.skin!.inverseBindMatrices.add(Matrix4.copy(inverseBindMatrix));
      }
      // Initially copy all the original joints. All of these will be replaced
      // with the cloned joints in Node.clone().
      result.skin!.joints.addAll(skin!.joints);
      clonedSkins.add(result.skin!);
    }

    return result;
  }

  /// Replaces this node's parsed animations with [animations] and re-binds any
  /// [AnimationClip]s created from the old set (matched by name), keeping
  /// their playback state.
  ///
  /// Used by scene hot reload when a reloaded scene's animations changed. The
  /// re-bind recaptures each bound node's rest pose from its current local
  /// transform; pass [restPoseOf] to supply the authored rest transform
  /// instead, so a node frozen mid-playback does not have its animated pose
  /// captured as the rest pose.
  void reloadParsedAnimations(
    List<Animation> animations, {
    Matrix4? Function(Node node)? restPoseOf,
  }) {
    _animations
      ..clear()
      ..addAll(animations);
    final player = _animationPlayer;
    if (player == null) return;
    if (restPoseOf != null) {
      for (final animation in _animations) {
        for (final channel in animation.channels) {
          final target = resolveAnimationTarget(
            this,
            channel.bindTarget.nodeName,
          );
          if (target == null) continue;
          final pose = restPoseOf(target);
          if (pose != null) target.localTransform = pose;
        }
      }
    }
    player.rebind(this, animations: _animations);
  }

  /// Whether this node or any descendant has an active playing animation clip
  /// or particle/custom component that advances over time.
  @internal
  bool get hasActiveWork {
    if (_animationPlayer?.hasPlayingClips ?? false) return true;
    for (final component in _components) {
      if (component.requiresContinuousTick) return true;
    }
    for (final child in _childList) {
      if (child.hasActiveWork) return true;
    }
    return false;
  }

  /// Detaches this node from its parent in the scene graph.
  ///
  /// Once detached, this node is removed from its parent's list of children, effectively
  /// disconnecting this node and its subtree (all child nodes) from the scene graph.
  /// This operation is useful for temporarily removing nodes from the scene without deleting them.
  ///
  /// Throws an exception if this is the root node of the scene graph.
  /// No action is taken if the node already has no parent.
  void detach() {
    if (_isSceneRoot) {
      throw Exception('Root node cannot be detached');
    }
    final parent = _parent;
    if (parent != null) {
      parent.remove(this);
    }
  }

  /// Walks this node's subtree once per frame to prepare it for
  /// rendering: ticks components and animation players and refreshes the
  /// [RenderItem]s the render passes iterate.
  ///
  /// A subtree whose state has not changed since its last walk is stepped
  /// over. Nodes of a subclass, and nodes with a component that ticks or an
  /// animation player, are walked every frame.
  ///
  /// Called by [Scene.update] and [Scene.render]; not normally called
  /// directly. [deltaSeconds] is the elapsed time since the previous
  /// tick. [ancestorsVisible] is whether every ancestor of this node is
  /// visible, and defaults to `true` for the root.
  void scenePrePass(double deltaSeconds, [bool ancestorsVisible = true]) {
    final walkRoot = _isSceneRoot || _parent == null;
    // A walk begun inside another one (a component pre-passing a tree of its
    // own) hands the outer walk its count back.
    final outerTreeIndex = _nextTreeIndex;
    if (walkRoot) {
      _nextTreeIndex = 0;
      // A shared input changed since the last walk (or a debug view needs
      // its per-item copy): this walk visits every node.
      PrePassEpoch.skipping =
          debugPrePassSkipping &&
          _prePassSeenEpoch == PrePassEpoch.value &&
          debugViewOverrideCount == 0;
      _prePassSeenEpoch = PrePassEpoch.value;
    }
    if (PrePassEpoch.skipping &&
        _prePassSettled &&
        !_prePassWalkAll &&
        _prePassAncestorsVisible == ancestorsVisible &&
        _treeIndex == _nextTreeIndex) {
      // Same place in the tree as last frame and nothing changed: every
      // tree index, visibility flag and render item below is current.
      assert(_debugCheckSkipped(ancestorsVisible));
      _nextTreeIndex += _prePassSubtreeSize;
      if (walkRoot) {
        PrePassEpoch.skipping = false;
        _nextTreeIndex = outerTreeIndex;
      }
      return;
    }
    assert(() {
      _debugPrePassVisits++;
      return true;
    }());
    _prePassDirty = false;
    // Keeps the invariant while the walk is below this node: a change to a
    // descendant stops marking at this node, which re-reads its children.
    _prePassSettled = false;
    _treeIndex = _nextTreeIndex++;
    // Components tick whenever the node is mounted, independent of visibility.
    // These loops stay closure-free while nothing mutates the lists; a
    // mutation hands the rest of the walk to [_visitMutable].
    for (var i = 0; i < _components.length; i++) {
      final component = _components[i];
      component.tick(deltaSeconds);
      if (i < _components.length && identical(_components[i], component)) {
        continue;
      }
      _tickComponentsFrom(i, component, deltaSeconds);
      break;
    }

    // After the tick, so a component that shows or hides its node does so
    // this frame.
    _effectiveVisible = ancestorsVisible && visible;

    var settled = _prePassTickingComponents == 0 && _animationPlayer == null;
    if (_effectiveVisible) {
      // A mounted node's player is ticked by its scene's resolver instead.
      final player = _animationPlayer;
      if (player != null && !player.isResolved) player.update(deltaSeconds);
      for (final meshComponent in _meshComponents) {
        if (!meshComponent.refreshRenderItems()) settled = false;
      }
      for (final instancedMeshComponent in _instancedMeshComponents) {
        instancedMeshComponent.refreshRenderItem();
      }
    } else {
      // Keep a hidden subtree's items out of the render passes.
      for (final meshComponent in _meshComponents) {
        meshComponent.hideRenderItems();
      }
      for (final instancedMeshComponent in _instancedMeshComponents) {
        instancedMeshComponent.hideRenderItem();
      }
    }
    // Read after the ticks, so a component that moved this node reaches its
    // descendants this frame.
    // The backing list: the same nodes without the edit-reporting wrapper.
    final children = _childList;
    if (_prePassWalkAll) {
      _prePassWalkAll = false;
      for (final child in children) {
        child._prePassWalkAll = true;
      }
    }
    _prePassInChildren = true;
    for (var i = 0; i < children.length; i++) {
      final child = children[i];
      child.scenePrePass(deltaSeconds, _effectiveVisible);
      if (i < children.length && identical(children[i], child)) continue;
      _prePassChildrenFrom(i, child, deltaSeconds);
      break;
    }
    _prePassInChildren = false;
    for (var i = 0; settled && i < children.length; i++) {
      settled = children[i]._prePassSettled;
    }
    _prePassSubtreeSize = _nextTreeIndex - _treeIndex;
    _prePassAncestorsVisible = ancestorsVisible;
    // Only a plain node settles, since a subclass may override this method
    // with work of its own for every frame.
    _prePassSettled =
        settled && !_prePassDirty && !_prePassWalkAll && runtimeType == Node;
    if (walkRoot) {
      PrePassEpoch.skipping = false;
      _nextTreeIndex = outerTreeIndex;
    }
  }

  // Debug builds re-read what the walk of a skipped subtree would have, so
  // state that changed without marking its node throws instead of drawing
  // stale.
  bool _debugCheckSkipped(bool ancestorsVisible) {
    final effectiveVisible = ancestorsVisible && visible;
    var current = effectiveVisible == _effectiveVisible;
    for (final meshComponent in _meshComponents) {
      current = current && meshComponent.debugItemsCurrent(effectiveVisible);
    }
    if (!current) {
      throw StateError(
        'Node "$name": something the scene pre-pass reads changed without '
        'marking the node, so the pre-pass skipped it and its draws are '
        'stale. Whatever makes such a change must call markPrePassDirty() '
        'on the node.',
      );
    }
    for (final child in _childList) {
      child._debugCheckSkipped(effectiveVisible);
    }
    return true;
  }

  /// Refreshes render items and visibility flags across this subtree without
  /// ticking components or animations, so offscreen captures such as
  /// `Scene.captureEnvironment` see freshly added nodes and updated transforms
  /// even before the scene has rendered a frame.
  @internal
  void syncRenderItems([bool ancestorsVisible = true]) {
    // The items change here without a walk, so the next walk visits them.
    markPrePassDirty();
    _effectiveVisible = ancestorsVisible && visible;
    if (_effectiveVisible) {
      for (final meshComponent in _meshComponents) {
        meshComponent.refreshRenderItems();
      }
      for (final instancedMeshComponent in _instancedMeshComponents) {
        instancedMeshComponent.refreshRenderItem();
      }
    } else {
      for (final meshComponent in _meshComponents) {
        meshComponent.hideRenderItems();
      }
      for (final instancedMeshComponent in _instancedMeshComponents) {
        instancedMeshComponent.hideRenderItem();
      }
    }
    for (final child in _childList) {
      child.syncRenderItems(_effectiveVisible);
    }
  }

  // The closures live here, off the per-node path, so [scenePrePass] does
  // not allocate a capture context.
  void _tickComponentsFrom(int index, Component visited, double dt) {
    _visitMutable(
      _components,
      (component) => component.tick(dt),
      index: index,
      justVisited: visited,
    );
  }

  void _prePassChildrenFrom(int index, Node visited, double dt) {
    _visitMutable(
      _childList,
      (child) => child.scenePrePass(dt, _effectiveVisible),
      index: index,
      justVisited: visited,
    );
  }

  /// Walks this node's subtree once per physics substep and dispatches
  /// [Component.fixedTick] to every component.
  ///
  /// Called by [Scene]'s fixed-step driver inside its substepping loop,
  /// before the physics world's step. Traversal order is parent before
  /// children, matching [scenePrePass].
  void sceneFixedPass(double fixedDt) {
    _visitMutable(_components, (component) => component.fixedTick(fixedDt));
    _visitMutable(_childList, (child) => child.sceneFixedPass(fixedDt));
  }
}

// A node's own player, as its scene's resolver sees it. It plays while the
// node is visible, as it does on a node outside a scene.
class _NodeAnimationSource implements AnimationSource {
  _NodeAnimationSource(this.node, this.animationPlayer);

  final Node node;

  @override
  final AnimationPlayer animationPlayer;

  @override
  int get animationLayer => 0;

  @override
  double get animationWeight => 1;

  @override
  bool advanceAnimation(double deltaSeconds) {
    if (!node.internalEffectiveVisible) return false;
    animationPlayer.evaluate(deltaSeconds);
    return true;
  }
}
