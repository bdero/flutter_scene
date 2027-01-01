// MeshEdges, the description of crease and boundary lines over a mesh.

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

void main() {
  test('compares by its settings and its material', () {
    expect(const MeshEdges(), const MeshEdges());
    expect(const MeshEdges(width: 0.02), isNot(const MeshEdges()));
    expect(const MeshEdges(creaseAngleDegrees: null), isNot(const MeshEdges()));
    expect(const MeshEdges().hashCode, const MeshEdges().hashCode);
  });

  final hasGpu = gpuAvailable();

  test(
    'traces a cuboid with its twelve edges',
    skip: hasGpu ? false : 'No Impeller GPU context',
    () {
      final box = CuboidGeometry(Vector3(1, 2, 3));
      final lines = const MeshEdges(width: 0.05).primitiveFor(box)!;
      final geometry = lines.geometry as LineSegmentsGeometry;
      // Each face brings its own four, since a cuboid shares no vertices
      // between faces.
      expect(geometry.segmentCount, 24);
      expect(lines.material, isA<UnlitMaterial>());
      expect(lines.material.depthLayer, 1);
      // A smooth sphere has no crease past thirty degrees.
      expect(const MeshEdges().primitiveFor(SphereGeometry()), isNull);
      expect(
        const MeshEdges(
          creaseAngleDegrees: null,
        ).primitiveFor(SphereGeometry()),
        isNotNull,
      );
    },
  );
}
