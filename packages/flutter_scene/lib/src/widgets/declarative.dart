import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/rendering.dart'
    show
        BoxConstraints,
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        Offset,
        PaintingContext,
        RenderBox,
        RenderObject;
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        Builder,
        FlutterError,
        InheritedWidget,
        MouseCursor,
        MultiChildRenderObjectWidget,
        SizedBox,
        State,
        StatefulWidget,
        StatelessWidget,
        Widget,
        WidgetBuilder;
import 'package:vector_math/vector_math.dart' show Matrix4, Quaternion, Vector3;

import 'package:scene3d/declarative.dart';
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/input/pointer_callbacks.dart';
import 'package:scene3d/src/load_control.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/mesh_edges.dart';
import 'package:scene3d/src/node.dart';
import 'package:flutter_scene/src/widgets/scene_view.dart';

/// The declarative scene layer, widgets that own and reconcile [Node]s in a
/// retained [Scene]. Widgets are immutable descriptions; each widget's state
/// holds a binding from `package:scene3d/declarative.dart`, which owns the
/// engine object and applies property diffs on rebuild, so an unchanged
/// rebuild writes nothing and structural changes are proportional to what
/// changed. The bindings hold all the retained logic, and the widgets here
/// only forward their lifecycle.
///
/// The ownership rule is that a scene widget owns the [Node] it creates. Imperative code
/// may read those nodes (raycasts, queries) but must not restructure them or
/// write properties the widget also sets; such writes are overwritten by the
/// next build. The bridges between the two worlds are [SceneNodeHost]
/// (imperative subtree mounted inside a declarative tree) and
/// [SceneNodeController] (imperative handle to a widget-owned node).

/// Provides the parent [Node] that descendant scene widgets attach to.
class _SceneParentScope extends InheritedWidget {
  const _SceneParentScope({required this.parent, required super.child});

  final Node parent;

  @override
  bool updateShouldNotify(_SceneParentScope oldWidget) =>
      !identical(parent, oldWidget.parent);
}

/// Resolves the node new scene widgets should attach under: the nearest
/// [_SceneParentScope], else the enclosing [SceneView]'s scene root.
///
/// Not exported, for the scene widgets in other files.
Node resolveSceneParent(BuildContext context) {
  final scope = context.dependOnInheritedWidgetOfExactType<_SceneParentScope>();
  if (scope != null) return scope.parent;
  final sceneScope = SceneScope.maybeOf(context);
  if (sceneScope != null) return sceneScope.scene.root;
  throw FlutterError(
    'Scene widgets must be placed below a SceneView (or a SceneSubtree with an '
    'explicit parent). No SceneScope or scene parent was found above this '
    'widget.',
  );
}

/// Hosts scene-widget children in the element tree while occupying no layout
/// space and painting nothing. Scene widgets describe engine [Node]s, not
/// pixels; this host exists so their elements live in the tree and reconcile.
class _NodeChildHost extends MultiChildRenderObjectWidget {
  const _NodeChildHost({super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNodeChildHost();
}

class _NodeHostParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderNodeChildHost extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _NodeHostParentData> {
  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! _NodeHostParentData) {
      child.parentData = _NodeHostParentData();
    }
  }

  @override
  void performLayout() {
    var child = firstChild;
    while (child != null) {
      child.layout(const BoxConstraints.tightFor(width: 0, height: 0));
      child = (child.parentData! as _NodeHostParentData).nextSibling;
    }
    size = constraints.smallest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {}

  @override
  bool hitTestSelf(Offset position) => false;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      false;
}

/// Mounts declarative scene widgets under an app-owned [Node].
///
/// This is the bridge from an imperative scene to declarative subtrees: place
/// it anywhere below a [SceneView] and its [children] attach under [parent]
/// (or the scene root when [parent] is null). The same scene widgets work
/// unchanged under either root mode.
///
/// ```dart
/// SceneView(
///   scene,
///   children: [
///     SceneSubtree(
///       parent: markerAnchor,
///       children: [SceneMesh(geometry: g, material: m)],
///     ),
///   ],
/// )
/// ```
/// {@category Widgets}
class SceneSubtree extends StatelessWidget {
  const SceneSubtree({super.key, this.parent, this.children = const []});

  /// The node the [children] attach under. When null, the enclosing scene's
  /// root.
  final Node? parent;

  /// Scene widgets describing the subtree.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return _SceneParentScope(
      parent: parent ?? resolveSceneParent(context),
      child: _NodeChildHost(children: children),
    );
  }
}

/// The shared props of the node-managing scene widgets ([SceneNode],
/// [SceneMesh], [SceneModel]), handed to the node binding as one value so a
/// new prop cannot be forgotten in one widget's diff.
abstract class _SceneNodeWidgetBase extends StatefulWidget {
  const _SceneNodeWidgetBase({
    super.key,
    this.name,
    this.position,
    this.rotation,
    this.scale,
    this.transform,
    this.visible = true,
    this.components = const [],
    this.controller,
    this.onTap,
    this.onHover,
    this.onPointerDown,
    this.onPointerMove,
    this.onPointerUp,
    this.onPointerCancel,
    this.cursor,
    this.children = const [],
  }) : assert(
         transform == null ||
             (position == null && rotation == null && scale == null),
         'Provide either transform or position/rotation/scale, not both.',
       );

  /// The node's name, for lookups and debugging. Defaults to ''.
  final String? name;

  /// Local translation. Identity when null.
  final Vector3? position;

  /// Local rotation. Identity when null.
  final Quaternion? rotation;

  /// Local scale. One when null.
  final Vector3? scale;

  /// Full local transform. Mutually exclusive with the decomposed props.
  final Matrix4? transform;

  /// Whether the node (and its subtree) renders.
  final bool visible;

  /// Engine-side behavior attached to the node. Diffed by identity: keep a
  /// component instance stable across rebuilds to keep its state.
  final List<Component> components;

  /// Imperative handle to the managed node.
  final SceneNodeController? controller;

  /// Called when the primary button or a finger is pressed and released on
  /// this node or anything below it, without becoming a drag.
  ///
  /// Like every callback here it bubbles. The nodes above hear the event too,
  /// until one calls [ScenePointerEvent.stopPropagation]. A surface in front
  /// blocks what is behind it. Add a `SemanticsComponent` with a label to
  /// make the node reachable by assistive technology, which then taps it
  /// through this callback.
  final ScenePointerCallback? onTap;

  /// Called with true when the mouse moves onto this node or anything below
  /// it, and with false when it leaves.
  final void Function(bool hovering)? onHover;

  /// Called when a button or a finger is pressed on this node, which then
  /// gets the moves and the release wherever the pointer goes. Call
  /// [ScenePointerEvent.claim] to keep the camera from following a drag.
  final ScenePointerCallback? onPointerDown;

  /// Called when a pointer pressed on this node moves, and when a mouse with
  /// no button held moves over it.
  final ScenePointerCallback? onPointerMove;

  /// Called when a press that began on this node ends.
  final ScenePointerCallback? onPointerUp;

  /// Called in place of [onPointerUp] when the press is taken away.
  final void Function()? onPointerCancel;

  /// The mouse cursor over this node. The innermost node with one wins.
  final MouseCursor? cursor;

  /// Scene widgets describing this node's children.
  final List<Widget> children;

  SceneNodeProps get _props => SceneNodeProps(
    name: name,
    position: position,
    rotation: rotation,
    scale: scale,
    transform: transform,
    visible: visible,
    components: components,
    controller: controller,
    pointer: _pointer,
  );

  ScenePointerCallbacks? get _pointer {
    if (onTap == null &&
        onHover == null &&
        onPointerDown == null &&
        onPointerMove == null &&
        onPointerUp == null &&
        onPointerCancel == null &&
        cursor == null) {
      return null;
    }
    return ScenePointerCallbacks(
      onTap: onTap,
      onHover: onHover,
      onPointerDown: onPointerDown,
      onPointerMove: onPointerMove,
      onPointerUp: onPointerUp,
      onPointerCancel: onPointerCancel,
      cursor: cursor,
    );
  }
}

/// Forwards a scene widget's lifecycle to its [SceneNodeBinding]: props on
/// creation and on every rebuild, the parent from build, a detach while off
/// the element tree, and disposal.
mixin _NodeLifecycle<T extends _SceneNodeWidgetBase> on State<T> {
  final SceneNodeBinding _binding = SceneNodeBinding();

  Node get _node => _binding.node;

  /// The hosted child widgets; [SceneModel]'s state adds its
  /// placeholder/error subtrees.
  List<Widget> get _children => widget.children;

  @override
  void initState() {
    super.initState();
    _binding.update(widget._props);
  }

  @override
  void didUpdateWidget(T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _binding.update(widget._props);
  }

  @override
  void deactivate() {
    // Leave the scene while off the element tree; build re-attaches on
    // reinsertion (GlobalKey moves), dispose follows otherwise.
    _binding.detach();
    super.deactivate();
  }

  @override
  void dispose() {
    _binding.dispose();
    super.dispose();
  }

  /// Attaches the node under the parent resolved from context, moving it if
  /// the parent changed. Called from build, where inherited dependencies are
  /// registered, so scope changes rebuild us and re-sync.
  Widget buildHost(BuildContext context) {
    _binding.attachTo(resolveSceneParent(context));
    return _SceneParentScope(
      parent: _node,
      child: _NodeChildHost(children: _children),
    );
  }
}

/// A declarative [Node]: a transform in the scene graph, described in
/// `build()`.
///
/// The widget owns a retained engine [Node]; rebuilding with changed
/// properties applies only the differences, and removing the widget detaches
/// the node. Give it [children] to describe a subtree, [components] for
/// engine-side behavior, and a [controller] for imperative access.
///
/// Provide the transform either decomposed ([position], [rotation], [scale])
/// or as a full [transform] matrix, not both. Transform props are treated as
/// immutable values; do not mutate a vector after passing it (pass a new one
/// instead). For motion every frame, prefer a [Component] or a
/// [SceneNodeController] over rebuilding, so no widgets rebuild per frame.
///
/// ```dart
/// SceneNode(
///   position: Vector3(0, 1, 0),
///   components: [SpinComponent()],
///   children: [SceneMesh(geometry: geometry, material: material)],
/// )
/// ```
/// {@category Widgets}
class SceneNode extends _SceneNodeWidgetBase {
  const SceneNode({
    super.key,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  });

  @override
  State<SceneNode> createState() => _SceneNodeState();
}

class _SceneNodeState extends State<SceneNode> with _NodeLifecycle<SceneNode> {
  @override
  Widget build(BuildContext context) => buildHost(context);
}

/// A declarative mesh node: [SceneNode] plus a [Geometry] and [Material].
///
/// The [geometry] and [material] are engine objects diffed by identity, so
/// the mesh is only reassigned when a different instance is passed. Create
/// them once (for example in `initState` or a field) rather than per build;
/// constructing new GPU resources every rebuild is the main performance
/// hazard of the declarative layer.
///
/// ```dart
/// SceneMesh(
///   geometry: CuboidGeometry(Vector3(1, 1, 1)),
///   material: PhysicallyBasedMaterial(),
///   position: Vector3(0, 1, 0),
/// )
/// ```
/// {@category Widgets}
class SceneMesh extends _SceneNodeWidgetBase {
  const SceneMesh({
    super.key,
    required this.geometry,
    required this.material,
    this.edges,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  });

  /// The vertex data to draw.
  final Geometry geometry;

  /// The material shading [geometry].
  final Material material;

  /// Lines drawn along the crease and boundary edges of [geometry], or null
  /// for none. The geometry must keep readable triangles
  /// (`Geometry.isReadable`), as meshes built from arrays and imported ones
  /// do.
  final MeshEdges? edges;

  @override
  State<SceneMesh> createState() => _SceneMeshState();
}

class _SceneMeshState extends State<SceneMesh> with _NodeLifecycle<SceneMesh> {
  @override
  void initState() {
    super.initState();
    _binding.setMesh(widget.geometry, widget.material, edges: widget.edges);
  }

  @override
  void didUpdateWidget(SceneMesh oldWidget) {
    super.didUpdateWidget(oldWidget);
    _binding.setMesh(widget.geometry, widget.material, edges: widget.edges);
  }

  @override
  Widget build(BuildContext context) => buildHost(context);
}

/// Mounts an app-owned [Node] subtree inside a declarative tree.
///
/// The inverse bridge to [SceneSubtree]: the declarative tree decides where
/// [node] hangs (wrap in a [SceneNode] to position it), while the application
/// owns everything inside it, imported models, procedurally generated
/// content, nodes shared with other systems. The widget attaches [node] on
/// mount and detaches it on removal; it never modifies or disposes the
/// node's contents.
///
/// The node must not be attached anywhere else while hosted.
/// {@category Widgets}
class SceneNodeHost extends StatefulWidget {
  const SceneNodeHost({super.key, required this.node});

  /// The app-owned subtree to mount.
  final Node node;

  @override
  State<SceneNodeHost> createState() => _SceneNodeHostState();
}

class _SceneNodeHostState extends State<SceneNodeHost> {
  final SceneNodeHostBinding _binding = SceneNodeHostBinding();

  @override
  void deactivate() {
    _binding.detach();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    _binding.attach(widget.node, resolveSceneParent(context));
    return const SizedBox.shrink();
  }
}

/// A declarative imported model: loads a `.glb` and mounts it as a node.
///
/// The widget owns a wrapper [Node] carrying the transform props; the
/// imported content attaches under it when loading completes. While loading,
/// [placeholder] (a scene-widget builder, not 2D UI) is mounted in its
/// place; on failure, [error] is mounted instead. For a single reveal of a
/// whole scene, prefer gating the enclosing [SceneView] with its `loading`
/// arguments over per-model placeholders.
///
/// [variant] selects a named `KHR_materials_variants` material variant, and
/// can change on rebuild for interactive switching (a product configurator).
/// Null keeps the model's default materials.
///
/// [animations] declares which imported animations play and how (see
/// [SceneAnimationSpec]); rebuilding with changed specs applies the
/// differences to the underlying clips.
///
/// Models are cached and shared: widgets whose sources have equal cache keys
/// load and import once, and each mounts its own clone of the shared
/// template (geometry, textures, and materials stay shared on the GPU). The
/// template is evicted when the last widget using it unmounts.
///
/// ```dart
/// SceneModel(
///   'models/shoe.glb',
///   variant: selectedColorway,
///   animations: [SceneAnimationSpec('Spin', speed: 0.5)],
///   position: Vector3(0, 1, 0),
/// )
/// ```
/// {@category Widgets}
class SceneModel extends _SceneNodeWidgetBase {
  /// Loads the model from the asset bundle at [assetPath].
  ///
  /// Not const because the source is derived; use [SceneModel.from] with a
  /// const [AssetModelSource] when const construction matters.
  SceneModel(
    String assetPath, {
    super.key,
    this.variant,
    this.animations = const [],
    this.placeholder,
    this.error,
    this.onLoaded,
    this.onProgress,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  }) : source = AssetModelSource(assetPath);

  /// Loads the model from an explicit [SceneModelSource].
  const SceneModel.from(
    this.source, {
    super.key,
    this.variant,
    this.animations = const [],
    this.placeholder,
    this.error,
    this.onLoaded,
    this.onProgress,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  });

  /// Clears the shared model template cache (tests only).
  @visibleForTesting
  static void debugClearModelTemplateCache() =>
      // ignore: invalid_use_of_visible_for_testing_member
      SceneModelBinding.debugClearTemplateCache();

  /// Evicts the shared model template cache entry for [cacheKey], as a hot
  /// reload would, without going through the asset hot-reload machinery
  /// (tests only). Live holders keep their clones; a later acquire under the
  /// same key installs a new entry alongside them.
  @visibleForTesting
  static void debugEvictModelTemplateCache(String cacheKey) =>
      // ignore: invalid_use_of_visible_for_testing_member
      SceneModelBinding.debugEvictTemplate(cacheKey);

  /// Where the model bytes come from. Diffed by [SceneModelSource.cacheKey].
  final SceneModelSource source;

  /// The animations to play, declared by name. See [SceneAnimationSpec].
  final List<SceneAnimationSpec> animations;

  /// The `KHR_materials_variants` variant to select, or null for the
  /// model's default materials. Unknown names log a warning and keep the
  /// defaults.
  final String? variant;

  /// Builds scene widgets mounted while the model loads.
  final WidgetBuilder? placeholder;

  /// Builds scene widgets mounted when loading fails.
  final Widget Function(BuildContext context, Object error)? error;

  /// Called with the imported model root after it mounts. Use it to reach
  /// imported content imperatively (play animations, look up nodes).
  final void Function(Node modelRoot)? onLoaded;

  /// Called as the model loads, with the stage it is in and how far along
  /// it is. Widgets showing the same model share one load and hear the same
  /// reports. Use it to drive a progress bar outside the scene.
  ///
  /// Loading stops by itself when the last widget showing the model is
  /// removed or given another source.
  final LoadProgressCallback? onProgress;

  SceneModelProps get _modelProps => SceneModelProps(
    source: source,
    variant: variant,
    animations: animations,
    onLoaded: onLoaded,
    onProgress: onProgress,
  );

  @override
  State<SceneModel> createState() => _SceneModelState();
}

class _SceneModelState extends State<SceneModel>
    with _NodeLifecycle<SceneModel> {
  late final SceneModelBinding _model = SceneModelBinding(
    node: _node,
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  @override
  List<Widget> get _children => [
    ...widget.children,
    if (_model.isLoading && widget.placeholder != null)
      Builder(builder: widget.placeholder!),
    if (_model.error != null && widget.error != null)
      Builder(builder: (context) => widget.error!(context, _model.error!)),
  ];

  @override
  void initState() {
    super.initState();
    _model.update(widget._modelProps);
  }

  @override
  void didUpdateWidget(SceneModel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _model.update(widget._modelProps);
  }

  @override
  void dispose() {
    _model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Ties this model's load into the enclosing SceneView's reveal gate (the
    // loading/warmUp machinery). Registered once, on first build.
    _model.registerLoadGate(SceneScope.maybeOf(context)?.internalChildLoads);
    return buildHost(context);
  }
}
