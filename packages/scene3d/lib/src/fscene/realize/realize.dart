import 'dart:typed_data';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/animation.dart' as engine;

import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/light.dart' show ShadowCastingMode;
import 'package:scene3d/src/components/animation_player_component.dart';
import 'package:scene/scene.dart';
import 'package:scene3d/src/fscene/realize/builtin_codecs.dart';
import 'package:scene3d/src/fscene/realize/component_codec.dart';
import 'package:scene3d/src/fscene/realize/lazy_subtree.dart';
import 'package:scene3d/src/fscene/realize/node_identity.dart';
import 'package:scene3d/src/fscene/realize/resource_realizer.dart';
import 'package:scene3d/src/fscene/realize/skin_animation.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/skin.dart';

/// Applies [spec] to [node]'s local transform. A TRS spec keeps its
/// authored decomposition; recovering it from the composed matrix puts a
/// mirrored axis's negative scale on X, which breaks animation blending
/// on mirrored bones. Also used by scene hot reload.
void applyTransformSpec(Node node, TransformSpec spec) {
  switch (spec) {
    case TrsTransform(:final translation, :final rotation, :final scale):
      node.setLocalTransformTrs(
        engine.DecomposedTransform(
          translation: translation.clone(),
          rotation: rotation.clone(),
          scale: scale.clone(),
        ),
      );
    case MatrixTransform(:final matrix):
      node.localTransform = matrix.clone();
  }
}

/// The [ShadowCastingMode] a document's `shadowCastingMode` name realizes to.
///
/// An unknown or absent name resolves to [ShadowCastingMode.on], so a
/// document written by a newer engine still loads.
/// {@category Assets and loading}
ShadowCastingMode shadowCastingModeFromName(String name) =>
    ShadowCastingMode.values.firstWhere(
      (mode) => mode.name == name,
      orElse: () => ShadowCastingMode.on,
    );

FsceneComponentRegistry? _defaultRegistry;

/// The process-wide component registry, preloaded with the built-in codecs.
///
/// This is the registry every load and realize call uses when none is passed
/// explicitly, so a package registrar called once in `main()` (for example
/// `registerFmodComponentCodecs()`) makes its component types loadable
/// everywhere, with no per-call plumbing. Tests wanting isolation construct
/// their own [FsceneComponentRegistry] and pass it explicitly.
FsceneComponentRegistry defaultComponentRegistry() {
  final existing = _defaultRegistry;
  if (existing != null) return existing;
  final registry = FsceneComponentRegistry();
  registerBuiltinComponentCodecs(registry);
  return _defaultRegistry = registry;
}

/// Replaces the process-wide registry (null restores the built-ins on next
/// use). For tests that must not leak registrations across cases.
@visibleForTesting
void debugResetDefaultComponentRegistry() => _defaultRegistry = null;

/// Realizes [document] into a live [Node] graph.
///
/// Returns a synthesized native-space root whose children are the document's
/// root nodes. Components are built through
/// [registry] (the built-ins by default); a component whose type has no codec
/// is skipped with a debug warning.
///
/// Mesh components are realized from procedural or payload-backed geometry and
/// parameter materials; embedded `rgba8` textures realize here too. External
/// image assets, encoded image payloads, and `fmat` materials need
/// [realizeSceneAsync] (which preloads them); the synchronous path falls back
/// to placeholders. See [ResourceRealizer].
Node realizeScene(SceneDocument document, {FsceneComponentRegistry? registry}) {
  return _realizeWith(
    document,
    registry ?? defaultComponentRegistry(),
    ResourceRealizer(document),
  );
}

/// Realizes [document] into a live [Node] graph, first asynchronously loading
/// any external image assets, encoded image payloads, and `fmat` materials it
/// references (from [bundle], default `defaultAssetSource`).
///
/// Use this (over [realizeScene]) when a document may reference such
/// resources; the `.fscene` / `.fsceneb` asset loaders do.
///
/// Pass [resources] to share realized GPU resources (geometry, materials,
/// textures) across multiple realizations of the same document, instancing
/// a scene cheaply. It must wrap [document] and already be preloaded; the
/// realizer is constructed and preloaded here only when [resources] is null.
Future<Node> realizeSceneAsync(
  SceneDocument document, {
  FsceneComponentRegistry? registry,
  AssetSource? bundle,
  ResourceRealizer? resources,
}) async {
  assert(
    resources == null || identical(resources.document, document),
    'A shared ResourceRealizer must wrap the realized document',
  );
  var realizer = resources;
  if (realizer == null) {
    realizer = ResourceRealizer(document, bundle: bundle);
    await realizer.preload();
  }
  return _realizeWith(
    document,
    registry ?? defaultComponentRegistry(),
    realizer,
  );
}

Node _realizeWith(
  SceneDocument document,
  FsceneComponentRegistry reg,
  ResourceRealizer resources,
) {
  final context = RealizeContext(document, resources: resources);

  // First pass: a bare node per spec (no children, no components yet).
  final nodes = <LocalId, Node>{};
  context.resolveNode = (id) => nodes[id];
  for (final spec in document.nodes.values) {
    final node = tagNodeId(
      Node(name: spec.name)
        ..layers = spec.layers
        ..visible = spec.visible
        ..shadowCastingMode = shadowCastingModeFromName(spec.shadowCastingMode)
        ..receivesShadows = spec.receivesShadows
        ..renderOrder = spec.renderOrder,
      spec.id,
    );
    applyTransformSpec(node, spec.transform);
    final instance = spec.instance;
    if (instance != null) {
      if (instance.load == LoadPolicy.lazy) {
        // A streamed placeholder: its prefab content loads later via
        // loadSubtree.
        tagLazyInstance(node, instance);
      } else {
        debugPrint(
          'fscene: node ${spec.id} is an unexpanded eager prefab instance; '
          'run composeScene (or load via loadScene) before realizing',
        );
      }
    }
    nodes[spec.id] = node;
  }

  // Second pass: wire children and realize components now that every node
  // exists.
  for (final spec in document.nodes.values) {
    final node = nodes[spec.id]!;
    for (final childId in spec.children) {
      final child = nodes[childId];
      if (child == null) {
        debugPrint('fscene: node ${spec.id} references missing child $childId');
        continue;
      }
      node.add(child);
    }
    for (final componentSpec in spec.components) {
      final component = reg.realize(componentSpec, context);
      if (component == null) {
        debugPrint(
          coreComponentCodecsOnly &&
                  componentTypesBeyondCore.contains(componentSpec.type)
              ? 'fscene: this build leaves the "${componentSpec.type}" '
                    'component out (flutter_scene.component_codecs=core); '
                    'skipping'
              : 'fscene: no codec for component "${componentSpec.type}"; '
                    'skipping',
        );
        continue;
      }
      node.addComponent(component);
    }
  }

  // Cross-node component resolution (for example material-variant bindings
  // into mesh primitives) runs once every component exists.
  context.runAfterRealize();

  final root = Node(name: 'root')..isImportRoot = true;
  for (final rootId in document.roots) {
    final node = nodes[rootId];
    if (node == null) {
      debugPrint('fscene: missing root node $rootId');
      continue;
    }
    root.add(node);
  }

  // Bind skins and attach animations now that every node exists under the
  // root (animations resolve their targets by node name within the tree).
  realizeSkinsAndAnimations(document, root, nodes);

  return root;
}

/// Serializes the live [Node] graph rooted at [root] into a new
/// [SceneDocument].
///
/// [root] is treated as the synthesized realization root (as returned by
/// [realizeScene]) and its children become the document's root nodes. Nodes
/// realized from a document keep their identity-tag ids, so a load/edit/save
/// cycle is rename-proof and diff-friendly; untagged (hand-built) nodes mint
/// fresh ids. Skins, the root's parsed animations, and lazy prefab placeholders
/// serialize too; a loaded lazy subtree serializes as its placeholder (the
/// streamed content belongs to the referenced prefab, not this document).
/// Components are serialized through [registry] (the built-ins by default); a
/// component no codec claims is skipped with a debug warning.
///
/// With [includeRoot] set, [root] itself becomes the document's one root
/// node, which is how an arbitrary subtree is written with its own
/// transform.
SceneDocument serializeScene(
  Node root, {
  FsceneComponentRegistry? registry,
  bool includeRoot = false,
}) => serializeSceneInto(
  root,
  SerializeContext(SceneDocument()),
  registry: registry,
  includeRoot: includeRoot,
);

/// [serializeScene] writing through [context], so a caller can seed it (with
/// texture snapshots, say) or read what it collected.
SceneDocument serializeSceneInto(
  Node root,
  SerializeContext context, {
  FsceneComponentRegistry? registry,
  bool includeRoot = false,
}) {
  final reg = registry ?? defaultComponentRegistry();
  final document = context.document;
  final roots = includeRoot ? [root] : root.children;

  // First pass: assign every node its id, reusing realize-time identity tags
  // where present (skipping duplicates from app-side clones). Newly assigned
  // ids are tagged back onto the nodes so follow-up passes (`serializeViews`
  // referencing camera nodes) and future saves see stable ids.
  final ids = <Node, LocalId>{};
  final used = <LocalId>{};
  void assign(Node node) {
    final tagged = nodeFsceneId(node);
    final id = tagged != null && used.add(tagged) ? tagged : document.newId();
    ids[node] = id;
    if (id != tagged) {
      used.add(id);
      tagNodeId(node, id);
    }
    for (final child in node.children) {
      assign(child);
    }
  }

  for (final child in roots) {
    assign(child);
  }

  // Clips first: the player codec's read resolves its live animations to the
  // ids written here, so serializing a node emits references that resolve.
  _serializeAnimations(root, document, context, ids);

  for (final child in roots) {
    final spec = _serializeNode(child, document, reg, context, ids);
    document.addNode(spec, root: true);
  }
  return document;
}

NodeSpec _serializeNode(
  Node node,
  SceneDocument document,
  FsceneComponentRegistry registry,
  SerializeContext context,
  Map<Node, LocalId> ids,
) {
  final components = <ComponentSpec>[];
  for (final component in node.getComponents<Component>()) {
    final spec = registry.serialize(component, context);
    if (spec == null) {
      debugPrint(
        'fscene: no codec for ${component.runtimeType}; not serialized',
      );
      continue;
    }
    components.add(spec);
  }

  final lazyInstance = lazyInstanceOf(node);
  final trs = node.localTransformTrs;
  final spec = NodeSpec(
    id: ids[node]!,
    name: node.name,
    transform: trs != null
        ? TrsTransform(
            translation: trs.translation.clone(),
            rotation: trs.rotation.clone(),
            scale: trs.scale.clone(),
          )
        : MatrixTransform(node.localTransform.clone()),
    components: components,
    layers: node.layers,
    skin: _serializeSkin(node.skin, document, context, ids),
    instance: lazyInstance,
    visible: node.visible,
    shadowCastingMode: node.shadowCastingMode.name,
    receivesShadows: node.receivesShadows,
    renderOrder: node.renderOrder,
  );
  document.addNode(spec);

  // A loaded lazy subtree's children are the streamed prefab content; the
  // placeholder's instance reference stands in for them.
  if (lazyInstance == null) {
    for (final child in node.children) {
      if (child.isGenerated) continue;
      final childSpec = _serializeNode(child, document, registry, context, ids);
      spec.children.add(childSpec.id);
    }
  }
  return spec;
}

LocalId? _serializeSkin(
  Skin? skin,
  SceneDocument document,
  SerializeContext context,
  Map<Node, LocalId> ids,
) {
  if (skin == null) return null;
  final cached = context.serializedResources[skin];
  if (cached != null) return cached;

  final matrices = Float32List(skin.inverseBindMatrices.length * 16);
  for (var i = 0; i < skin.inverseBindMatrices.length; i++) {
    matrices.setAll(i * 16, skin.inverseBindMatrices[i].storage);
  }
  final payload = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.matrices,
      length: matrices.lengthInBytes,
      bytes: matrices.buffer.asUint8List(),
    ),
  );
  final spec = document.addSkin(
    SkinSpec(
      document.newId(),
      // A joint outside the serialized tree (or a null joint) gets a fresh
      // dangling id, which realizes back to a null (identity) joint.
      joints: [
        for (final joint in skin.joints)
          (joint == null ? null : ids[joint]) ?? document.newId(),
      ],
      inverseBindMatrices: payload.id,
    ),
  );
  context.serializedResources[skin] = spec.id;
  return spec.id;
}

void _serializeAnimations(
  Node root,
  SceneDocument document,
  SerializeContext context,
  Map<Node, LocalId> ids,
) {
  // TODO(animation-serialize-duration): an authored duration and loop mode
  // are not written back, since the engine animation keeps only its end time.
  for (final animation in _liveAnimations(root)) {
    final rate = animationFrameRate(animation);
    final tracks = <AnimationTrackSpec>[];
    for (final channel in animation.channels) {
      final resolver = channel.resolver;
      final String property;
      final AnimationTrackData? data;
      switch (resolver) {
        case engine.PathTimelineResolver():
          property = AnimationTrackProperties.path(resolver.path);
          data = _sampledData(
            document,
            resolver,
            resolver.values,
            resolver.inTangents,
            resolver.outTangents,
            Float32List.fromList,
          );
        case engine.TranslationTimelineResolver():
          property = AnimationTrackProperties.translation;
          data = _sampledData(
            document,
            resolver,
            resolver.values,
            resolver.inTangents,
            resolver.outTangents,
            _packVec3,
          );
        case engine.RotationTimelineResolver():
          property = AnimationTrackProperties.rotation;
          data = _sampledData(
            document,
            resolver,
            resolver.values,
            resolver.inTangents,
            resolver.outTangents,
            _packQuaternions,
          );
        case engine.ScaleTimelineResolver():
          property = AnimationTrackProperties.scale;
          data = _sampledData(
            document,
            resolver,
            resolver.values,
            resolver.inTangents,
            resolver.outTangents,
            _packVec3,
          );
        case engine.MorphWeightsTimelineResolver():
          property = AnimationTrackProperties.weights;
          data = _sampledData(
            document,
            resolver,
            resolver.values,
            resolver.inTangents,
            resolver.outTangents,
            Float32List.fromList,
          );
        case engine.CurveVectorResolver():
          property = resolver.property == engine.AnimationProperty.translation
              ? AnimationTrackProperties.translation
              : AnimationTrackProperties.scale;
          data = KeyframedTrackData(
            lanes: [
              if (resolver.x != null) _scalarLane('x', resolver.x!, rate),
              if (resolver.y != null) _scalarLane('y', resolver.y!, rate),
              if (resolver.z != null) _scalarLane('z', resolver.z!, rate),
            ],
          );
        case engine.CurveRotationResolver():
          property = AnimationTrackProperties.rotation;
          data = KeyframedTrackData(
            lanes: [_rotationLane(resolver.curve, rate)],
          );
        case engine.CurveWeightsResolver():
          property = AnimationTrackProperties.weights;
          data = KeyframedTrackData(
            lanes: [
              for (var i = 0; i < resolver.lanes.length; i++)
                if (resolver.lanes[i] != null)
                  _scalarLane('$i', resolver.lanes[i]!, rate),
            ],
          );
        default:
          debugPrint(
            'fscene: animation "${animation.name}" channel with a custom '
            'resolver (${resolver.runtimeType}) is not serializable; skipped',
          );
          continue;
      }
      final nodeName = channel.bindTarget.nodeName;
      final target = engine.resolveAnimationTarget(root, nodeName);
      tracks.add(
        AnimationTrackSpec(
          // An unresolved target binds through the name path at realization.
          target: target != null ? ids[target] : null,
          targetPath: nodeName,
          property: property,
          data: data,
        ),
      );
    }
    for (final track in animation.propertyTracks) {
      final data = _propertyTrackData(track, rate);
      if (data == null) continue;
      tracks.add(
        AnimationTrackSpec(
          targetPath: track.targetPath,
          property: track.property,
          data: data,
        ),
      );
    }
    if (tracks.isEmpty && animation.events.isEmpty) continue;
    final clipId = document.newId();
    document.addResource(
      AnimationClipResource(
        clipId,
        name: animation.name,
        frameRate: rate,
        tracks: tracks,
        events: [
          for (final event in animation.events)
            AnimationEventKey(
              rate.nearestFrame(event.t),
              event.name,
              payload: event.payload,
            ),
        ],
      ),
    );
    context.serializedResources[animationSerializeKey(animation)] = clipId;
  }
}

/// Every animation reachable in the live graph, in a stable order and without
/// duplicates: the ones parsed onto nodes, plus the ones player components
/// own (a component-owned clip is not in any node's `parsedAnimations`).
/// Copies built from one clip resource count once.
List<engine.Animation> _liveAnimations(Node root) {
  final seen = <Object>{};
  final result = <engine.Animation>[];
  void add(engine.Animation animation) {
    if (seen.add(animationSerializeKey(animation))) result.add(animation);
  }

  void walk(Node node) {
    for (final animation in node.parsedAnimations) {
      add(animation);
    }
    for (final player in node.getComponents<AnimationPlayerComponent>()) {
      player.animations.forEach(add);
    }
    for (final child in node.children) {
      walk(child);
    }
  }

  walk(root);
  return result;
}

// A sampled resolver's payloads, with tangents only for a cubic spline.
SampledTrackData _sampledData<T>(
  SceneDocument document,
  engine.TimelineResolver timeline,
  List<T> values,
  List<T>? inTangents,
  List<T>? outTangents,
  Float32List Function(List<T>) pack,
) => SampledTrackData(
  timeline: _floatsPayload(document, Float32List.fromList(timeline.times)),
  keyframes: _floatsPayload(document, pack(values)),
  interpolation: timeline.interpolation,
  inTangents: inTangents == null
      ? null
      : _floatsPayload(document, pack(inTangents)),
  outTangents: outTangents == null
      ? null
      : _floatsPayload(document, pack(outTangents)),
);

AnimationKeyInterp _specInterp(engine.CurveKeyMode mode) => switch (mode) {
  engine.CurveKeyMode.linear => AnimationKeyInterp.linear,
  engine.CurveKeyMode.constant => AnimationKeyInterp.constant,
  engine.CurveKeyMode.bezier => AnimationKeyInterp.bezier,
};

// Engine curves keep seconds and the document keeps frames on [rate]'s
// grid. A curve built in code with a key between frames snaps to the nearest
// one.
// TODO(animation-serialize-grid): pick a finer grid, or report the key, when
// a code-built curve does not fit the grid it is written on.
ScalarCurveLane _scalarLane(
  String name,
  engine.ScalarCurve curve,
  FrameRate rate,
) => ScalarCurveLane(
  name,
  keys: [
    for (var i = 0; i < curve.times.length; i++)
      ScalarKey(
        rate.nearestFrame(curve.times[i]),
        curve.values[i],
        interp: _specInterp(curve.modes[i]),
        inTangent: KeyTangent(
          rate.frameAt(curve.tangents[i * 4]),
          curve.tangents[i * 4 + 1],
        ),
        outTangent: KeyTangent(
          rate.frameAt(curve.tangents[i * 4 + 2]),
          curve.tangents[i * 4 + 3],
        ),
      ),
  ],
);

RotationCurveLane _rotationLane(engine.RotationCurve curve, FrameRate rate) =>
    RotationCurveLane(
      keys: [
        for (var i = 0; i < curve.times.length; i++)
          RotationKey(
            rate.nearestFrame(curve.times[i]),
            Quaternion.copy(curve.values[i]),
            interp: _specInterp(curve.modes[i]),
            inTangent: KeyTangent(
              rate.frameAt(curve.tangents[i * 4]),
              curve.tangents[i * 4 + 1],
            ),
            outTangent: KeyTangent(
              rate.frameAt(curve.tangents[i * 4 + 2]),
              curve.tangents[i * 4 + 3],
            ),
          ),
      ],
    );

AnimationTrackData? _propertyTrackData(
  engine.PropertyTrack track,
  FrameRate rate,
) => switch (track.evaluator) {
  engine.LanesEvaluator(:final lanes) => KeyframedTrackData(
    lanes: [
      for (var i = 0; i < lanes.length; i++)
        if (lanes[i] != null)
          _scalarLane(_laneNameFor(track.kind, i), lanes[i]!, rate),
    ],
  ),
  engine.QuaternionEvaluator(:final curve) => KeyframedTrackData(
    lanes: [_rotationLane(curve, rate)],
  ),
  engine.DiscreteEvaluator(:final curve) => KeyframedTrackData(
    lanes: [
      DiscreteCurveLane(
        keys: [
          for (var i = 0; i < curve.times.length; i++)
            DiscreteKey(
              rate.nearestFrame(curve.times[i]),
              _wrapDiscrete(curve.values[i]),
            ),
        ],
      ),
    ],
  ),
  // Written in code, with nothing in it a file could hold.
  engine.SampledEvaluator() => null,
};

String _laneNameFor(engine.TrackValueKind kind, int index) {
  const vector = ['x', 'y', 'z', 'w'];
  const color = ['r', 'g', 'b', 'a'];
  return switch (kind) {
    engine.TrackValueKind.scalar => '',
    engine.TrackValueKind.color => color[index],
    _ => vector[index],
  };
}

PropertyValue _wrapDiscrete(Object value) => switch (value) {
  bool b => BoolValue(b),
  int i => IntValue(i),
  double d => DoubleValue(d),
  String s => StringValue(s),
  PropertyValue v => v,
  _ => StringValue(value.toString()),
};

Float32List _packVec3(List<Vector3> values) {
  final out = Float32List(values.length * 3);
  for (var i = 0; i < values.length; i++) {
    out.setAll(i * 3, values[i].storage);
  }
  return out;
}

Float32List _packQuaternions(List<Quaternion> values) {
  final out = Float32List(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    out.setAll(i * 4, values[i].storage);
  }
  return out;
}

LocalId _floatsPayload(SceneDocument document, Float32List floats) => document
    .addPayload(
      PayloadSpec(
        document.newId(),
        encoding: PayloadEncoding.floats,
        length: floats.lengthInBytes,
        bytes: floats.buffer.asUint8List(
          floats.offsetInBytes,
          floats.lengthInBytes,
        ),
      ),
    )
    .id;
