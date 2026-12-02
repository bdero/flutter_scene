/// Realizes a document's skins and animations onto a live node graph.
///
/// Skins bind live joint [Node]s and their inverse-bind matrices (from a
/// payload chunk) and attach to the skinned node via [Node.skin]; animations
/// become engine [engine.Animation]s parsed onto the root, ready for
/// [Node.createAnimationClip]. This layer is GPU-free; the joints texture is
/// built later by the renderer from the bound skin.
library;

import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/animation.dart' as engine;
import 'package:scene/scene.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/skin.dart';

/// Builds the document's skins and animations and wires them onto the live
/// graph: skins onto their nodes, animations onto [root].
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

  for (final spec in document.animations.values) {
    final animation = buildAnimation(document, spec, nodes);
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

/// Builds [spec] as an engine [engine.Animation], with channels bound by the
/// [nodes] targets' names. Returns null when the animation has no channels.
/// Also used by scene hot reload to rebuild changed animations.
engine.Animation? buildAnimation(
  SceneDocument document,
  AnimationSpec spec,
  Map<LocalId, Node> nodes,
) {
  final isLegacyLeftHanded =
      spec.legacyLeftHanded || document.formatVersion < 6;
  final channels = <engine.AnimationChannel>[];
  for (final channel in spec.channels) {
    final times = _floats(document.payload(channel.timeline)).toList();
    final values = _floats(document.payload(channel.keyframes));
    final name = nodes[channel.target]?.name ?? channel.targetName ?? '';
    _Curve curve(int length) => _curve(
      document,
      channel.interpolation,
      channel.inTangents,
      channel.outTangents,
      length,
    );

    final engine.AnimationProperty property;
    final engine.PropertyResolver resolver;
    switch (channel.property) {
      case AnimationProperty.translation:
        final c = curve(values.length);
        property = engine.AnimationProperty.translation;
        resolver = engine.PropertyResolver.makeTranslationTimeline(
          times,
          _vec3List(values, negateZ: isLegacyLeftHanded),
          interpolation: c.interpolation,
          inTangents: _vec3ListOrNull(
            c.inTangents,
            negateZ: isLegacyLeftHanded,
          ),
          outTangents: _vec3ListOrNull(
            c.outTangents,
            negateZ: isLegacyLeftHanded,
          ),
        );
      case AnimationProperty.rotation:
        final c = curve(values.length);
        property = engine.AnimationProperty.rotation;
        resolver = engine.PropertyResolver.makeRotationTimeline(
          times,
          _quaternionList(values, reflectZ: isLegacyLeftHanded),
          interpolation: c.interpolation,
          inTangents: _quaternionListOrNull(
            c.inTangents,
            reflectZ: isLegacyLeftHanded,
          ),
          outTangents: _quaternionListOrNull(
            c.outTangents,
            reflectZ: isLegacyLeftHanded,
          ),
        );
      case AnimationProperty.scale:
        final c = curve(values.length);
        property = engine.AnimationProperty.scale;
        resolver = engine.PropertyResolver.makeScaleTimeline(
          times,
          _vec3List(values),
          interpolation: c.interpolation,
          inTangents: _vec3ListOrNull(c.inTangents),
          outTangents: _vec3ListOrNull(c.outTangents),
        );
      case AnimationProperty.weights:
        // The keyframes payload is the flattened glTF shape, one weight per
        // target per keyframe. Trailing floats past a whole keyframe are
        // dropped rather than trusted.
        final targetCount = times.isEmpty ? 0 : values.length ~/ times.length;
        final length = times.length * targetCount;
        final c = curve(length);
        property = engine.AnimationProperty.weights;
        resolver = engine.PropertyResolver.makeMorphWeightsTimeline(
          times,
          Float32List.sublistView(values, 0, length),
          targetCount: targetCount,
          interpolation: c.interpolation,
          inTangents: c.inTangents,
          outTangents: c.outTangents,
        );
    }
    channels.add(
      engine.AnimationChannel(
        bindTarget: engine.BindKey(nodeName: name, property: property),
        resolver: resolver,
      ),
    );
  }
  for (final channel in spec.pathChannels) {
    final times = _floats(document.payload(channel.timeline)).toList();
    final values = _floats(document.payload(channel.keyframes));
    final name = nodes[channel.target]?.name ?? channel.targetName ?? '';
    // Same trailing-float rule as weights.
    final componentCount = times.isEmpty ? 0 : values.length ~/ times.length;
    if (componentCount == 0) continue;
    final length = times.length * componentCount;
    final c = _curve(
      document,
      channel.interpolation,
      channel.inTangents,
      channel.outTangents,
      length,
    );
    channels.add(
      engine.AnimationChannel(
        bindTarget: engine.BindKey(
          nodeName: name,
          property: engine.AnimationProperty.path,
          path: channel.path,
        ),
        resolver: engine.PropertyResolver.makePathTimeline(
          channel.path,
          times,
          Float32List.sublistView(values, 0, length),
          componentCount: componentCount,
          interpolation: c.interpolation,
          inTangents: c.inTangents,
          outTangents: c.outTangents,
        ),
      ),
    );
  }
  if (channels.isEmpty) return null;
  return engine.Animation(name: spec.name, channels: channels);
}

typedef _Curve = ({
  AnimationInterpolation interpolation,
  Float32List? inTangents,
  Float32List? outTangents,
});

// A channel's interpolation with its tangents cut to [length] floats each. A
// cubic spline whose tangents are missing or short plays linear.
_Curve _curve(
  SceneDocument document,
  AnimationInterpolation interpolation,
  LocalId? inTangents,
  LocalId? outTangents,
  int length,
) {
  const linear = (
    interpolation: AnimationInterpolation.linear,
    inTangents: null,
    outTangents: null,
  );
  if (interpolation != AnimationInterpolation.cubicSpline) {
    return (interpolation: interpolation, inTangents: null, outTangents: null);
  }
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
