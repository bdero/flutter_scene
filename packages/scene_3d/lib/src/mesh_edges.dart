import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/geometry/line_segments_geometry.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/unlit_material.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:vector_math/vector_math.dart';

/// Lines along a mesh's crease and boundary edges, for a drafted or
/// technical look over its shaded surface.
///
/// Pass one to `SceneMesh.edges`, or call [primitiveFor] and add the result
/// to a `Mesh` beside the surface it traces.
/// {@category Geometry}
@immutable
class MeshEdges {
  /// Describes edge lines [width] world units wide.
  ///
  /// An edge is drawn where its two faces meet at more than
  /// [creaseAngleDegrees], and along every open boundary. Null draws every
  /// edge, a full wireframe. [material] shades the lines, flat black when
  /// null. [normalOffset] lifts them off the surface along its normals.
  const MeshEdges({
    this.creaseAngleDegrees = 30.0,
    this.width = 0.01,
    this.material,
    this.normalOffset = 0.0,
  });

  /// The least angle between two faces, in degrees, that makes their shared
  /// edge a crease. Null for every edge.
  final double? creaseAngleDegrees;

  /// The width of each line, in world units.
  final double width;

  /// The material the lines are shaded with, or null for flat black drawn a
  /// depth layer in front of the surface.
  final Material? material;

  /// How far the lines sit off the surface along its normals, in the
  /// geometry's own units.
  final double normalOffset;

  /// The lines of [geometry] as a primitive to draw beside it, or null when
  /// it keeps no readable triangles (`Geometry.isReadable`) or has no edge
  /// to draw.
  MeshPrimitive? primitiveFor(Geometry geometry) {
    if (!geometry.isReadable ||
        geometry.primitiveType != gpu.PrimitiveType.triangle) {
      return null;
    }
    final segments = geometry.extractMeshData().extractEdges(
      creaseAngleDegrees: creaseAngleDegrees,
    );
    if (segments.segmentCount == 0) return null;
    return MeshPrimitive(
      LineSegmentsGeometry(segments, width: width, normalOffset: normalOffset),
      material ?? _defaultMaterial(),
    );
  }

  static Material _defaultMaterial() => UnlitMaterial()
    ..baseColorFactor = Vector4(0.0, 0.0, 0.0, 1.0)
    ..depthLayer = 1;

  @override
  bool operator ==(Object other) =>
      other is MeshEdges &&
      other.creaseAngleDegrees == creaseAngleDegrees &&
      other.width == width &&
      identical(other.material, material) &&
      other.normalOffset == normalOffset;

  @override
  int get hashCode => Object.hash(
    creaseAngleDegrees,
    width,
    identityHashCode(material),
    normalOffset,
  );
}
