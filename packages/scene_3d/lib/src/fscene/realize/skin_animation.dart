/// Realizes a document's skins and animation clips onto a live node graph.
///
/// Skins bind live joint [Node]s and their inverse-bind matrices (from a
/// payload chunk) and attach to the skinned node via [Node.skin]; animation
/// clip resources become engine [engine.Animation]s parsed onto the root,
/// ready for [Node.createAnimationClip]. This layer is GPU-free; the joints
/// texture is built later by the renderer from the bound skin.
library;

import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/animation.dart' as engine;
import 'package:scene/scene.dart';
import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/declarative_codec.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/skin.dart';
import 'package:scene_3d/src/fscene/realize/material_animation.dart';

/// Builds the document's skins and animation clips and wires them onto the
/// live graph: skins onto their nodes, clips onto [root] as parsed
/// animations (the code-first `findAnimationByName` surface; player
/// components build their own bound copies).
void realizeSkinsAndAnimations(
  SceneDocument document,
  Node root,
  Map<LocalId, Node> nodes,
) {
  final skins = <LocalId, Skin>{
    for (final spec in document.skins.values)
      spec.id: buildSkin(document, spec, nodes),
  };
  for (final nodeSpec in document.nodes.values) {
    final skinId = nodeSpec.skin;
    if (skinId == null) continue;
    final node = nodes[nodeSpec.id];
    final skin = skins[skinId];
    if (node != null && skin != null) node.skin = skin;
  }

  for (final clip
      in document.resources.values.whereType<AnimationClipResource>()) {
    final animation = buildAnimationClip(document, clip, (id) => nodes[id]);
    if (animation != null) root.addParsedAnimation(animation);
  }
}

/// Builds [spec] as a live [Skin] bound to the [nodes] joints (marking them
/// as joints). Also used by scene hot reload to rebuild a changed skin.
Skin buildSkin(
  SceneDocument document,
  SkinSpec spec,
  Map<LocalId, Node> nodes,
) {
  final skin = Skin();
  for (final jointId in spec.joints) {
    final node = nodes[jointId];
    if (node != null) node.isJoint = true;
    // A null joint renders as identity, matching Node.clone's skin handling.
    skin.joints.add(node);
  }
  final isLegacyLeftHanded =
      spec.legacyLeftHanded || document.formatVersion < 6;
  final matrices = _matrices(
    document.payload(spec.inverseBindMatrices),
    legacyLeftHanded: isLegacyLeftHanded,
  );
  for (var i = 0; i < spec.joints.length; i++) {
    skin.inverseBindMatrices.add(
      i < matrices.length ? matrices[i] : Matrix4.identity(),
    );
  }
  return skin;
}

/// Builds [clip] as an engine [engine.Animation]. Transform and morph
/// tracks bind by node name (resolved from the track's target id when it
/// lives in [nodes], else the track's stored path); property tracks carry
/// their paths for the player to resolve at bind time. Returns null when
/// the clip has no unmuted tracks and no events. Also used by scene hot
/// reload to rebuild changed clips.
engine.Animation? buildAnimationClip(
  SceneDocument document,
  AnimationClipResource clip,
  Node? Function(LocalId id) resolveNode,
) {
  final channels = <engine.AnimationChannel>[];
  final propertyTracks = <engine.PropertyTrack>[];
  for (final track in clip.tracks) {
    if (track.muted) continue;
    final transformProperty = switch (track.property) {
      AnimationTrackProperties.translation =>
        engine.AnimationProperty.translation,
      AnimationTrackProperties.rotation => engine.AnimationProperty.rotation,
      AnimationTrackProperties.scale => engine.AnimationProperty.scale,
      AnimationTrackProperties.weights => engine.AnimationProperty.weights,
      _ => null,
    };
    if (transformProperty != null) {
      final resolver = _transformResolver(
        document,
        track,
        transformProperty,
        clip.frameRate,
      );
      if (resolver == null) continue;
      channels.add(
        engine.AnimationChannel(
          bindTarget: engine.BindKey(
            nodeName: _bindName(track, resolveNode),
            property: transformProperty,
          ),
          resolver: resolver,
        ),
      );
      continue;
    }
    final pathChannel = _pathChannel(document, track, resolveNode);
    if (pathChannel != null) {
      channels.add(pathChannel);
      continue;
    }
    final propertyTrack = _propertyTrack(
      document,
      track,
      resolveNode,
      clip.frameRate,
    );
    if (propertyTrack != null) propertyTracks.add(propertyTrack);
  }
  if (channels.isEmpty && propertyTracks.isEmpty && clip.events.isEmpty) {
    return null;
  }
  final animation = engine.Animation(
    name: clip.name,
    channels: channels,
    propertyTracks: propertyTracks,
    duration: clip.durationSeconds,
    events: [
      for (final event in clip.events)
        engine.AnimationEventMarker(
          clip.frameRate.secondsAt(event.frame),
          event.name,
          payload: event.payload,
        ),
    ],
  );
  _clipSources[animation] = clip.id;
  _clipFrameRates[animation] = clip.frameRate;
  return animation;
}

/// A sampled `path.*` track as an engine path channel, which drives the
/// pointer through [engine.resolveAnimatedPath]. Null for any other track.
///
/// TODO(animation-path-keyframes): keyframed path tracks fall through to the
/// property-track route, whose binder does not resolve pointers, so they
/// report as unresolved. Bind them by wrapping [engine.resolveAnimatedPath]
/// in an [engine.AnimationPropertyHandle].
engine.AnimationChannel? _pathChannel(
  SceneDocument document,
  AnimationTrackSpec track,
  Node? Function(LocalId id) resolveNode,
) {
  if (!track.property.startsWith(AnimationTrackProperties.pathPrefix)) {
    return null;
  }
  if (track.data case final SampledTrackData data) {
    final pointer = track.property.substring(
      AnimationTrackProperties.pathPrefix.length,
    );
    final times = _floats(document.payload(data.timeline)).toList();
    final values = _floats(document.payload(data.keyframes));
    // Same trailing-float rule as weights.
    final componentCount = times.isEmpty ? 0 : values.length ~/ times.length;
    if (componentCount == 0) return null;
    final length = times.length * componentCount;
    final c = _curve(document, data, length);
    return engine.AnimationChannel(
      bindTarget: engine.BindKey(
        nodeName: _bindName(track, resolveNode),
        property: engine.AnimationProperty.path,
        path: pointer,
      ),
      resolver: engine.PropertyResolver.makePathTimeline(
        pointer,
        times,
        Float32List.sublistView(values, 0, length),
        componentCount: componentCount,
        interpolation: c.interpolation,
        inTangents: c.inTangents,
        outTangents: c.outTangents,
      ),
    );
  }
  return null;
}

// The clip resource each built animation came from. Realize builds one copy
// per clip for the root's parsed animations and another per player, so
// identity alone would serialize a clip once per copy.
final Expando<LocalId> _clipSources = Expando('clipSource');
final Expando<FrameRate> _clipFrameRates = Expando('clipFrameRate');

/// The frame grid [animation] was authored on, or 60 a second for one built
/// in code.
FrameRate animationFrameRate(engine.Animation animation) =>
    _clipFrameRates[animation] ?? FrameRate.fps60;

/// The key serialization dedupes [animation] by: the clip resource it was
/// built from, or the animation itself when it wasn't built from one.
Object animationSerializeKey(engine.Animation animation) =>
    _clipSources[animation] ?? animation;

/// The engine loop behavior for a clip resource's default loop mode.
engine.AnimationLoopBehavior loopBehaviorOf(AnimationLoopMode mode) =>
    switch (mode) {
      AnimationLoopMode.once => engine.AnimationLoopBehavior.once,
      AnimationLoopMode.loop => engine.AnimationLoopBehavior.loop,
      AnimationLoopMode.pingPong => engine.AnimationLoopBehavior.pingPong,
    };

/// The animation property binder over a component [registry]: resolves
/// `components.<type>.<prop>` paths to declarative-codec handles on the
/// node's live components. Installed on a player by the animationPlayer
/// component (the engine resolves `visible` itself).
engine.AnimationPropertyBinder componentPropertyBinder(
  FsceneComponentRegistry registry,
) {
  final materials = materialPropertyBinder();
  return (Node node, String property, engine.TrackValueKind kind) {
    // Materials are resources realized onto mesh primitives, not components,
    // so they bind through their own resolver.
    final material = materials(node, property, kind);
    if (material != null) return material;
    const prefix = 'components.';
    if (!property.startsWith(prefix)) return null;
    final rest = property.substring(prefix.length);
    final dot = rest.indexOf('.');
    if (dot <= 0 || dot >= rest.length - 1) return null;
    final type = rest.substring(0, dot);
    final name = rest.substring(dot + 1);
    final codec = registry.codecFor(type);
    if (codec is! DeclarativeComponentCodec) return null;
    for (final component in node.getComponents<Component>()) {
      if (!codec.claims(component)) continue;
      return codec.animationPropertyHandle(component, name, kind);
    }
    return null;
  };
}

// The single-segment bind name for a transform track: the live target
// node's name when the id resolves, else the last stored path segment.
// Name-based binding is what lets a clip retarget onto any matching
// subtree.
String _bindName(
  AnimationTrackSpec track,
  Node? Function(LocalId id) resolveNode,
) {
  final target = track.target;
  if (target != null) {
    final name = resolveNode(target)?.name;
    if (name != null && name.isNotEmpty) return name;
  }
  final path = track.targetPath;
  final slash = path.lastIndexOf('/');
  return slash < 0 ? path : path.substring(slash + 1);
}

engine.PropertyResolver? _transformResolver(
  SceneDocument document,
  AnimationTrackSpec track,
  engine.AnimationProperty property,
  FrameRate rate,
) {
  switch (track.data) {
    case final SampledTrackData data:
      final times = _floats(document.payload(data.timeline)).toList();
      final values = _floats(document.payload(data.keyframes));
      // Payloads from a document older than format 6 are left-handed.
      final legacy = data.legacyLeftHanded || document.formatVersion < 6;
      switch (property) {
        case engine.AnimationProperty.translation:
          final c = _curve(document, data, values.length);
          return engine.PropertyResolver.makeTranslationTimeline(
            times,
            _vec3List(values, negateZ: legacy),
            interpolation: c.interpolation,
            inTangents: _vec3ListOrNull(c.inTangents, negateZ: legacy),
            outTangents: _vec3ListOrNull(c.outTangents, negateZ: legacy),
          );
        case engine.AnimationProperty.rotation:
          final c = _curve(document, data, values.length);
          return engine.PropertyResolver.makeRotationTimeline(
            times,
            _quaternionList(values, reflectZ: legacy),
            interpolation: c.interpolation,
            inTangents: _quaternionListOrNull(c.inTangents, reflectZ: legacy),
            outTangents: _quaternionListOrNull(c.outTangents, reflectZ: legacy),
          );
        case engine.AnimationProperty.scale:
          final c = _curve(document, data, values.length);
          return engine.PropertyResolver.makeScaleTimeline(
            times,
            _vec3List(values),
            interpolation: c.interpolation,
            inTangents: _vec3ListOrNull(c.inTangents),
            outTangents: _vec3ListOrNull(c.outTangents),
          );
        case engine.AnimationProperty.weights:
          // The keyframes payload is the flattened glTF shape, one weight
          // per target per keyframe. Trailing floats past a whole keyframe
          // are dropped rather than trusted.
          final targetCount = times.isEmpty ? 0 : values.length ~/ times.length;
          final length = times.length * targetCount;
          final c = _curve(document, data, length);
          return engine.PropertyResolver.makeMorphWeightsTimeline(
            times,
            Float32List.sublistView(values, 0, length),
            targetCount: targetCount,
            interpolation: c.interpolation,
            inTangents: c.inTangents,
            outTangents: c.outTangents,
          );
        case engine.AnimationProperty.path:
          return null; // Path tracks build through _pathChannel.
      }
    case KeyframedTrackData(:final lanes):
      switch (property) {
        case engine.AnimationProperty.translation ||
            engine.AnimationProperty.scale:
          engine.ScalarCurve? x, y, z;
          for (final lane in lanes) {
            if (lane is! ScalarCurveLane) continue;
            final curve = compileScalarLane(lane, rate);
            switch (lane.lane) {
              case 'x':
                x = curve;
              case 'y':
                y = curve;
              case 'z':
                z = curve;
            }
          }
          if (x == null && y == null && z == null) return null;
          return engine.CurveVectorResolver(
            property == engine.AnimationProperty.translation
                ? engine.AnimationProperty.translation
                : engine.AnimationProperty.scale,
            x: x,
            y: y,
            z: z,
          );
        case engine.AnimationProperty.rotation:
          for (final lane in lanes) {
            if (lane is RotationCurveLane) {
              return engine.CurveRotationResolver(
                compileRotationLane(lane, rate),
              );
            }
          }
          return null;
        case engine.AnimationProperty.weights:
          engine.ScalarCurve? laneAt(int index) {
            for (final lane in lanes) {
              if (lane is ScalarCurveLane && lane.lane == '$index') {
                return compileScalarLane(lane, rate);
              }
            }
            return null;
          }

          var maxIndex = -1;
          for (final lane in lanes) {
            if (lane is! ScalarCurveLane) continue;
            final index = int.tryParse(lane.lane);
            if (index != null && index > maxIndex) maxIndex = index;
          }
          if (maxIndex < 0) return null;
          return engine.CurveWeightsResolver([
            for (var i = 0; i <= maxIndex; i++) laneAt(i),
          ]);
        case engine.AnimationProperty.path:
          return null;
      }
  }
}

engine.PropertyTrack? _propertyTrack(
  SceneDocument document,
  AnimationTrackSpec track,
  Node? Function(LocalId id) resolveNode,
  FrameRate rate,
) {
  // Property tracks bind by path at player bind time; a resolvable target id
  // collapses to the live node's name (single-segment, retarget-friendly).
  var path = track.targetPath;
  final target = track.target;
  if (target != null) {
    final name = resolveNode(target)?.name;
    if (name != null) path = name;
  }
  switch (track.data) {
    case final SampledTrackData data:
      return _sampledPropertyTrack(document, path, track.property, data);
    case KeyframedTrackData(:final lanes):
      for (final lane in lanes) {
        if (lane is RotationCurveLane) {
          return engine.PropertyTrack(
            targetPath: path,
            property: track.property,
            kind: engine.TrackValueKind.quaternion,
            evaluator: engine.QuaternionEvaluator(
              compileRotationLane(lane, rate),
            ),
          );
        }
        if (lane is DiscreteCurveLane) {
          return engine.PropertyTrack(
            targetPath: path,
            property: track.property,
            kind: engine.TrackValueKind.discrete,
            evaluator: engine.DiscreteEvaluator(
              compileDiscreteLane(lane, rate),
            ),
          );
        }
      }
      final scalarLanes = lanes.whereType<ScalarCurveLane>().toList();
      if (scalarLanes.isEmpty) return null;
      final names = {for (final lane in scalarLanes) lane.lane};
      final (kind, order) = _laneShape(names);
      engine.ScalarCurve? named(String name) {
        for (final lane in scalarLanes) {
          if (lane.lane == name) return compileScalarLane(lane, rate);
        }
        return null;
      }

      return engine.PropertyTrack(
        targetPath: path,
        property: track.property,
        kind: kind,
        evaluator: engine.LanesEvaluator([
          for (final name in order) named(name),
        ]),
      );
  }
}

/// Builds a property track from dense samples by compiling each component
/// into a [engine.ScalarCurve], so sampled and authored property tracks share
/// one evaluator.
///
/// The value kind comes from the payload stride (floats per keyframe), since
/// sampled data carries no lane names. Stride 4 is read as a vec4; sampled
/// quaternion and discrete property tracks are not expressible and are the
/// reason the authored form exists.
engine.PropertyTrack? _sampledPropertyTrack(
  SceneDocument document,
  String path,
  String property,
  SampledTrackData data,
) {
  final times = _floats(document.payload(data.timeline)).toList();
  final values = _floats(document.payload(data.keyframes));
  if (times.isEmpty || values.isEmpty) return null;
  final stride = values.length ~/ times.length;
  if (stride < 1 || stride > 4) return null;
  final curve = _curve(document, data, times.length * stride);
  final mode = switch (curve.interpolation) {
    AnimationInterpolation.step => engine.CurveKeyMode.constant,
    AnimationInterpolation.linear => engine.CurveKeyMode.linear,
    AnimationInterpolation.cubicSpline => engine.CurveKeyMode.bezier,
  };
  final kind = switch (stride) {
    1 => engine.TrackValueKind.scalar,
    2 => engine.TrackValueKind.vec2,
    3 => engine.TrackValueKind.vec3,
    _ => engine.TrackValueKind.vec4,
  };

  engine.ScalarCurve laneCurve(int component) {
    final inTangents = curve.inTangents;
    final outTangents = curve.outTangents;
    Float32List? tangents;
    if (inTangents != null && outTangents != null) {
      tangents = Float32List(times.length * 4);
      for (var i = 0; i < times.length; i++) {
        final prevDt = i > 0 ? times[i] - times[i - 1] : 0.0;
        final nextDt = i < times.length - 1 ? times[i + 1] - times[i] : 0.0;
        // Spline tangents are per second; the curve stores bezier handle
        // offsets a third of the segment out.
        tangents[i * 4] = -prevDt / 3;
        tangents[i * 4 + 1] = -inTangents[i * stride + component] * prevDt / 3;
        tangents[i * 4 + 2] = nextDt / 3;
        tangents[i * 4 + 3] = outTangents[i * stride + component] * nextDt / 3;
      }
    }
    return engine.ScalarCurve.fromKeys(
      times: times,
      values: [
        for (var i = 0; i < times.length; i++) values[i * stride + component],
      ],
      modes: [for (var i = 0; i < times.length; i++) mode],
      autoModes: [for (var i = 0; i < times.length; i++) false],
      tangents: tangents,
    );
  }

  return engine.PropertyTrack(
    targetPath: path,
    property: property,
    kind: kind,
    evaluator: engine.LanesEvaluator([
      for (var c = 0; c < stride; c++) laneCurve(c),
    ]),
  );
}

(engine.TrackValueKind, List<String>) _laneShape(Set<String> names) {
  if (names.any(const {'r', 'g', 'b', 'a'}.contains)) {
    return (engine.TrackValueKind.color, const ['r', 'g', 'b', 'a']);
  }
  if (names.contains('w')) {
    return (engine.TrackValueKind.vec4, const ['x', 'y', 'z', 'w']);
  }
  if (names.contains('z')) {
    return (engine.TrackValueKind.vec3, const ['x', 'y', 'z']);
  }
  if (names.contains('x') || names.contains('y')) {
    return (engine.TrackValueKind.vec2, const ['x', 'y']);
  }
  return (engine.TrackValueKind.scalar, const ['']);
}

engine.CurveKeyMode _modeOf(AnimationKeyInterp interp) => switch (interp) {
  AnimationKeyInterp.autoClamped => engine.CurveKeyMode.bezier,
  AnimationKeyInterp.linear => engine.CurveKeyMode.linear,
  AnimationKeyInterp.constant => engine.CurveKeyMode.constant,
  AnimationKeyInterp.bezier => engine.CurveKeyMode.bezier,
};

/// Compiles an authored scalar lane into an engine curve (auto-clamped
/// tangents resolved from neighbors). [rate] turns the lane's frames into
/// the seconds the engine evaluates.
engine.ScalarCurve compileScalarLane(ScalarCurveLane lane, FrameRate rate) {
  final keys = lane.keys;
  final tangents = Float32List(keys.length * 4);
  for (var i = 0; i < keys.length; i++) {
    final key = keys[i];
    if (key.inTangent != null) {
      tangents[i * 4] = rate.secondsAt(key.inTangent!.df);
      tangents[i * 4 + 1] = key.inTangent!.dv;
    }
    if (key.outTangent != null) {
      tangents[i * 4 + 2] = rate.secondsAt(key.outTangent!.df);
      tangents[i * 4 + 3] = key.outTangent!.dv;
    }
  }
  return engine.ScalarCurve.fromKeys(
    times: [for (final key in keys) rate.secondsAt(key.frame)],
    values: [for (final key in keys) key.v],
    modes: [for (final key in keys) _modeOf(key.interp)],
    autoModes: [
      for (final key in keys) key.interp == AnimationKeyInterp.autoClamped,
    ],
    tangents: tangents,
  );
}

/// Compiles an authored rotation lane into an engine curve. Auto-clamped
/// keys slerp linearly (easing only applies when explicitly beziered).
engine.RotationCurve compileRotationLane(
  RotationCurveLane lane,
  FrameRate rate,
) {
  final keys = lane.keys;
  final tangents = Float32List(keys.length * 4);
  for (var i = 0; i < keys.length; i++) {
    final key = keys[i];
    if (key.inTangent != null) {
      tangents[i * 4] = rate.secondsAt(key.inTangent!.df);
      tangents[i * 4 + 1] = key.inTangent!.dv;
    }
    if (key.outTangent != null) {
      tangents[i * 4 + 2] = rate.secondsAt(key.outTangent!.df);
      tangents[i * 4 + 3] = key.outTangent!.dv;
    }
  }
  return engine.RotationCurve(
    [for (final key in keys) rate.secondsAt(key.frame)],
    [for (final key in keys) Quaternion.copy(key.q)],
    [
      for (final key in keys)
        key.interp == AnimationKeyInterp.autoClamped
            ? engine.CurveKeyMode.linear
            : _modeOf(key.interp),
    ],
    tangents,
  );
}

/// Compiles an authored discrete lane, unwrapping primitive property values
/// to the raw payloads the engine's stepped curves carry.
engine.DiscreteCurve compileDiscreteLane(
  DiscreteCurveLane lane,
  FrameRate rate,
) {
  Object unwrap(PropertyValue value) => switch (value) {
    BoolValue(:final value) => value,
    IntValue(:final value) => value,
    DoubleValue(:final value) => value,
    StringValue(:final value) => value,
    _ => value,
  };
  return engine.DiscreteCurve(
    [for (final key in lane.keys) rate.secondsAt(key.frame)],
    [for (final key in lane.keys) unwrap(key.value)],
  );
}

typedef _Curve = ({
  AnimationInterpolation interpolation,
  Float32List? inTangents,
  Float32List? outTangents,
});

// A track's interpolation with its tangents cut to [length] floats each. A
// cubic spline whose tangents are missing or short plays linear.
_Curve _curve(SceneDocument document, SampledTrackData data, int length) {
  const linear = (
    interpolation: AnimationInterpolation.linear,
    inTangents: null,
    outTangents: null,
  );
  final interpolation = data.interpolation;
  if (interpolation != AnimationInterpolation.cubicSpline) {
    return (interpolation: interpolation, inTangents: null, outTangents: null);
  }
  final inTangents = data.inTangents;
  final outTangents = data.outTangents;
  if (inTangents == null || outTangents == null) return linear;
  final inFloats = _floats(document.payload(inTangents));
  final outFloats = _floats(document.payload(outTangents));
  if (inFloats.length < length || outFloats.length < length) return linear;
  return (
    interpolation: interpolation,
    inTangents: Float32List.sublistView(inFloats, 0, length),
    outTangents: Float32List.sublistView(outFloats, 0, length),
  );
}

List<Matrix4> _matrices(PayloadSpec? payload, {bool legacyLeftHanded = false}) {
  final floats = _floats(payload);
  final count = floats.length ~/ 16;
  return [
    for (var i = 0; i < count; i++)
      _buildMatrix4(
        floats.sublist(i * 16, i * 16 + 16),
        legacyLeftHanded: legacyLeftHanded,
      ),
  ];
}

Matrix4 _buildMatrix4(Float32List slice, {required bool legacyLeftHanded}) {
  final copy = Float32List.fromList(slice);
  if (legacyLeftHanded) {
    for (var col = 0; col < 4; col++) {
      for (var row = 0; row < 4; row++) {
        if ((row == 2) != (col == 2)) {
          final idx = col * 4 + row;
          copy[idx] = -copy[idx];
        }
      }
    }
  }
  return Matrix4.fromFloat32List(copy);
}

// Reads a payload's bytes as native-endian float32s, matching how the emitter
// (and the engine's vertex buffers) store them.
Float32List _floats(PayloadSpec? payload) {
  final bytes = payload?.bytes;
  if (bytes == null) return Float32List(0);
  if (bytes.offsetInBytes % 4 == 0) {
    return bytes.buffer.asFloat32List(
      bytes.offsetInBytes,
      bytes.lengthInBytes ~/ 4,
    );
  }
  final aligned = Uint8List.fromList(bytes);
  return aligned.buffer.asFloat32List(0, aligned.lengthInBytes ~/ 4);
}

List<Vector3> _vec3List(Float32List v, {bool negateZ = false}) => [
  for (var i = 0; i + 3 <= v.length; i += 3)
    Vector3(v[i], v[i + 1], negateZ ? -v[i + 2] : v[i + 2]),
];

List<Quaternion> _quaternionList(Float32List v, {bool reflectZ = false}) => [
  for (var i = 0; i + 4 <= v.length; i += 4)
    Quaternion(
      reflectZ ? -v[i] : v[i],
      reflectZ ? -v[i + 1] : v[i + 1],
      v[i + 2],
      v[i + 3],
    ),
];

// A reflection is linear, so tangents reflect like the values they shape.
List<Vector3>? _vec3ListOrNull(Float32List? v, {bool negateZ = false}) =>
    v == null ? null : _vec3List(v, negateZ: negateZ);

List<Quaternion>? _quaternionListOrNull(
  Float32List? v, {
  bool reflectZ = false,
}) => v == null ? null : _quaternionList(v, reflectZ: reflectZ);
