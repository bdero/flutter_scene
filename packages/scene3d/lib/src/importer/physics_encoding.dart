// The build hook uses this, so don't import anything from the GPU layer.
import 'dart:typed_data';

import 'package:scene/physics.dart' as sim;
import 'package:scene/scene.dart';

StringValue _addFloatsPayload(SceneDocument document, Float32List floats) {
  final bytes = floats.buffer.asUint8List(
    floats.offsetInBytes,
    floats.lengthInBytes,
  );
  final payload = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.floats,
      length: bytes.length,
      bytes: bytes,
    ),
  );
  return StringValue(payload.id.toToken());
}

StringValue _addIndicesPayload(SceneDocument document, Uint32List indices) {
  final bytes = indices.buffer.asUint8List(
    indices.offsetInBytes,
    indices.lengthInBytes,
  );
  final payload = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.bytes,
      format: 'uint32',
      length: bytes.length,
      bytes: bytes,
    ),
  );
  return StringValue(payload.id.toToken());
}

/// Encodes [shape] as a tagged map keyed on its variant, writing bulk data
/// (hull points, mesh buffers, heightfield samples) into [document] payloads
/// referenced by id token.
MapValue encodePhysicsShape(sim.Shape shape, SceneDocument document) {
  switch (shape) {
    case sim.SphereShape():
      return MapValue({
        'kind': const StringValue('sphere'),
        'radius': DoubleValue(shape.radius),
      });
    case sim.BoxShape():
      return MapValue({
        'kind': const StringValue('box'),
        'halfExtents': Vec3Value(shape.halfExtents.clone()),
      });
    case sim.CapsuleShape():
      return MapValue({
        'kind': const StringValue('capsule'),
        'radius': DoubleValue(shape.radius),
        'halfHeight': DoubleValue(shape.halfHeight),
      });
    case sim.CylinderShape():
      return MapValue({
        'kind': const StringValue('cylinder'),
        'radius': DoubleValue(shape.radius),
        'halfHeight': DoubleValue(shape.halfHeight),
      });
    case sim.ConvexHullShape():
      return MapValue({
        'kind': const StringValue('convexHull'),
        'points': _addFloatsPayload(document, shape.points),
      });
    case sim.TriMeshShape():
      return MapValue({
        'kind': const StringValue('triMesh'),
        'vertices': _addFloatsPayload(document, shape.vertices),
        'indices': _addIndicesPayload(document, shape.indices),
      });
    case sim.HeightFieldShape():
      return MapValue({
        'kind': const StringValue('heightField'),
        'width': IntValue(shape.width),
        'depth': IntValue(shape.depth),
        'heights': _addFloatsPayload(document, shape.heights),
        'size': Vec2Value(shape.size.clone()),
        if (shape.heightScale != 1.0)
          'heightScale': DoubleValue(shape.heightScale),
      });
    case sim.CompoundShape():
      return MapValue({
        'kind': const StringValue('compound'),
        'children': ListValue([
          for (final child in shape.children)
            MapValue({
              'shape': encodePhysicsShape(child.shape, document),
              'localPose': Matrix4Value(child.localPose.clone()),
            }),
        ]),
      });
  }
}

MapValue encodePhysicsMaterial(sim.PhysicsMaterial material) => MapValue({
  'friction': DoubleValue(material.friction),
  'restitution': DoubleValue(material.restitution),
  'density': DoubleValue(material.density),
  'frictionCombine': StringValue(material.frictionCombine.name),
  'restitutionCombine': StringValue(material.restitutionCombine.name),
});
