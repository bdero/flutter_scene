/// Scene raycasting against render geometry.
///
/// Tests the actual rendered meshes (no colliders or physics setup), with
/// hit attributes interpolated from the vertex data, so a hit carries the
/// surface UV at the intersection. Used directly for picking and selection,
/// and by the widget-surface input layer to map pointer rays onto widget
/// textures.
///
/// Distinct from the physics queries (`PhysicsWorld.raycast`), which test
/// collision shapes: this answers "what visible surface did the ray touch",
/// physics answers "what does the collision world say".
library;

import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_world_3d/src/components/instanced_mesh_component.dart';
import 'package:scene_world_3d/src/components/mesh_component.dart';
import 'package:scene_world_3d/src/geometry/geometry.dart'
    show SkinnedGeometry, VertexSpace;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/importer/constants.dart';
import 'package:scene_world_3d/src/instanced_mesh.dart';
import 'package:scene_world_3d/src/mesh.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:vector_math/vector_math.dart';

/// A render-geometry intersection from [raycastNode] (or `Scene.raycast`).
/// {@category Picking and input}
class SceneRaycastHit {
  /// Creates a hit record.
  SceneRaycastHit({
    required this.node,
    required this.distance,
    required this.worldPoint,
    required this.worldNormal,
    required this.uv,
    required this.barycentrics,
    required this.triangleIndex,
    required this.primitiveIndex,
    this.instanceIndex,
  });

  /// The node whose mesh was hit.
  final Node node;

  /// Distance from the ray origin to [worldPoint], measured along the
  /// normalized ray direction.
  final double distance;

  /// The intersection point, world space.
  final Vector3 worldPoint;

  /// The geometric (triangle face) normal at the hit, world space, unit
  /// length, oriented to face the ray origin.
  final Vector3 worldNormal;

  /// The interpolated texture coordinate at the hit, or null when the mesh
  /// carries no UV data (never a silent zero).
  final Vector2? uv;

  /// Barycentric weights of the hit inside its triangle, ordered to match
  /// the triangle's vertex order.
  final Vector3 barycentrics;

  /// The index of the hit triangle within its primitive's index/vertex
  /// stream.
  final int triangleIndex;

  /// The index of the hit [MeshPrimitive] within the node's mesh.
  final int primitiveIndex;

  /// The zero-based instance index when the hit came from an
  /// [InstancedMeshComponent], or null for a regular [MeshComponent].
  final int? instanceIndex;
}

/// Casts [ray] (direction need not be normalized) through [root]'s subtree
/// and returns the nearest hit, or null.
///
/// Only visible nodes participate unless [includeInvisible] is set, and a
/// primitive with `MeshPrimitive.visible` false is likewise skipped unless
/// [includeInvisible] is set. Nodes must intersect [layerMask] (against
/// [Node.layers]), have [Node.raycastable] set, and pass [where] when
/// provided. Skinned meshes are tested at rest pose. Geometry with
/// caller-managed vertex buffers (`setVertices`) or non-triangle topology is
/// skipped.
/// {@category Picking and input}
// TODO(raycast): test InstancedMesh components (one local-space test per
// instance transform).
// TODO(raycast): a per-mesh triangle BVH for dense meshes; today each
// candidate mesh is tested per triangle after the node-bounds early-out.
SceneRaycastHit? raycastNode(
  Node root,
  Ray ray, {
  double maxDistance = double.infinity,
  int layerMask = 0xFFFFFFFF,
  bool Function(Node node)? where,
  bool includeInvisible = false,
}) {
  SceneRaycastHit? nearest;
  _walk(root, ray, maxDistance, layerMask, where, includeInvisible, true, (
    hit,
  ) {
    if (nearest == null || hit.distance < nearest!.distance) nearest = hit;
  });
  return nearest;
}

/// Casts [ray] through [root]'s subtree and returns every hit, sorted
/// nearest-first. Parameters as in [raycastNode].
///
/// A ray through an edge or vertex shared by several triangles of one
/// primitive reports that surface crossing once.
/// {@category Picking and input}
List<SceneRaycastHit> raycastNodeAll(
  Node root,
  Ray ray, {
  double maxDistance = double.infinity,
  int layerMask = 0xFFFFFFFF,
  bool Function(Node node)? where,
  bool includeInvisible = false,
}) {
  final hits = <SceneRaycastHit>[];
  _walk(root, ray, maxDistance, layerMask, where, includeInvisible, true, (
    hit,
  ) {
    hits.add(hit);
  });
  hits.sort((a, b) => a.distance.compareTo(b.distance));
  final unique = <SceneRaycastHit>[];
  for (final hit in hits) {
    if (!_repeatsCrossing(unique, hit)) unique.add(hit);
  }
  return unique;
}

/// Whether [hit] is a crossing of a surface [kept] (sorted by distance)
/// already holds, reached through another triangle on a shared edge.
bool _repeatsCrossing(List<SceneRaycastHit> kept, SceneRaycastHit hit) {
  final tolerance = 1e-5 * (1.0 + hit.distance);
  for (var i = kept.length - 1; i >= 0; i--) {
    final other = kept[i];
    if (hit.distance - other.distance > tolerance) return false;
    if (identical(other.node, hit.node) &&
        other.primitiveIndex == hit.primitiveIndex &&
        other.instanceIndex == hit.instanceIndex) {
      return true;
    }
  }
  return false;
}

void _walk(
  Node node,
  Ray ray,
  double maxDistance,
  int layerMask,
  bool Function(Node)? where,
  bool includeInvisible,
  bool parentVisible,
  void Function(SceneRaycastHit) emit,
) {
  final visible = parentVisible && node.visible;
  if (!visible && !includeInvisible) return;

  if ((visible || includeInvisible) &&
      node.raycastable &&
      (node.layers & layerMask) != 0 &&
      (where == null || where(node))) {
    for (final component in node.getComponents<MeshComponent>()) {
      _testNodeMesh(
        node,
        component.mesh.primitives,
        ray,
        maxDistance,
        includeInvisible,
        emit,
      );
    }
    for (final component in node.getComponents<InstancedMeshComponent>()) {
      _testInstancedMesh(node, component.instancedMesh, ray, maxDistance, emit);
    }
  }
  for (final child in node.children) {
    _walk(
      child,
      ray,
      maxDistance,
      layerMask,
      where,
      includeInvisible,
      visible,
      emit,
    );
  }
}

final Matrix4 _identity = Matrix4.identity();

void _testNodeMesh(
  Node node,
  List<MeshPrimitive> primitives,
  Ray ray,
  double maxDistance,
  bool includeInvisible,
  void Function(SceneRaycastHit) emit,
) {
  final worldTransform = node.globalTransform;
  final toLocal = Matrix4.zero();
  if (toLocal.copyInverse(worldTransform) == 0.0) return;

  // Transform the ray into node-local space by mapping a point pair, so the
  // direction picks up the transform's full linear part (including
  // non-uniform scale). The local direction is intentionally NOT
  // re-normalized: parameter t along the local ray then equals world-space
  // distance along the normalized world direction.
  final worldDirection = ray.direction.normalized();
  final localOrigin = toLocal.transform3(ray.origin.clone());
  final localTip = toLocal.transform3(ray.origin + worldDirection);
  final localRay = Ray.originDirection(localOrigin, localTip - localOrigin);
  final worldRay = Ray.originDirection(ray.origin, worldDirection);

  for (var p = 0; p < primitives.length; p++) {
    final primitive = primitives[p];
    if (!primitive.visible && !includeInvisible) continue;
    final geometry = primitive.geometry;
    // World-space vertices skip the node transform, as they do when drawn.
    final worldSpace = geometry.vertexSpace == VertexSpace.world;
    final primitiveRay = worldSpace ? worldRay : localRay;
    if (geometry.primitiveType != gpu.PrimitiveType.triangle) continue;
    final data = geometry.cpuMeshData;
    if (data.vertexCount == 0) continue;

    // De-interleaved geometry exposes structure-of-arrays attributes;
    // interleaved geometry exposes a single packed buffer. Either is
    // raycastable; a custom interleaved layout (unexpected stride) is not.
    final positions = data.positions;
    final vertices = data.vertices;
    int? stride;
    if (positions == null) {
      if (vertices == null) continue;
      stride = vertices.lengthInBytes ~/ data.vertexCount;
      if (stride != kUnskinnedPerVertexSize &&
          stride != kSkinnedPerVertexSize) {
        continue; // custom layout; not raycastable
      }
    }

    // Node-local bounds early-out. Imported SkinnedGeometry stores posed
    // skeleton bounds in localBounds; unskinned draws sit at bindPoseBounds.
    final bounds = geometry is SkinnedGeometry && node.skin == null
        ? geometry.bindPoseBounds
        : geometry.localBounds;
    if (bounds != null &&
        !_rayIntersectsAabb(primitiveRay, bounds, maxDistance)) {
      continue;
    }

    _testTriangles(
      node: node,
      primitiveIndex: p,
      instanceIndex: null,
      vertices: vertices,
      stride: stride,
      positions: positions,
      texCoords: data.texCoords,
      indices: data.indices,
      indexType: data.indexType,
      indexCount: data.indexCount,
      vertexCount: data.vertexCount,
      localRay: primitiveRay,
      worldTransform: worldSpace ? _identity : worldTransform,
      worldOrigin: ray.origin,
      worldDirection: worldDirection,
      maxDistance: maxDistance,
      emit: emit,
    );
  }
}

void _testInstancedMesh(
  Node node,
  InstancedMesh instancedMesh,
  Ray ray,
  double maxDistance,
  void Function(SceneRaycastHit) emit,
) {
  final instanceCount = instancedMesh.instanceCount;
  if (instanceCount == 0) return;
  final geometry = instancedMesh.geometry;
  if (geometry.primitiveType != gpu.PrimitiveType.triangle) return;
  final data = geometry.cpuMeshData;
  if (data.vertexCount == 0) return;

  final positions = data.positions;
  final vertices = data.vertices;
  int? stride;
  if (positions == null) {
    if (vertices == null) return;
    stride = vertices.lengthInBytes ~/ data.vertexCount;
    if (stride != kUnskinnedPerVertexSize && stride != kSkinnedPerVertexSize) {
      return;
    }
  }

  final nodeWorld = geometry.vertexSpace == VertexSpace.world
      ? _identity
      : node.globalTransform;
  final toNodeLocal = Matrix4.zero();
  if (toNodeLocal.copyInverse(nodeWorld) == 0.0) return;

  final worldDirection = ray.direction.normalized();
  final nodeLocalOrigin = toNodeLocal.transform3(ray.origin.clone());
  final nodeLocalTip = toNodeLocal.transform3(ray.origin + worldDirection);
  final nodeLocalRay = Ray.originDirection(
    nodeLocalOrigin,
    nodeLocalTip - nodeLocalOrigin,
  );

  final aggregate = instancedMesh.aggregateBounds;
  if (aggregate != null &&
      !_rayIntersectsAabb(nodeLocalRay, aggregate, maxDistance)) {
    return;
  }

  final instances = instancedMesh.instances;
  final instanceWorld = Matrix4.zero();
  final toInstanceLocal = Matrix4.zero();

  instancedMesh.visitRaycastCandidates(
    nodeLocalRay,
    maxDistance,
    instanceCount,
    (i) {
      instanceWorld
        ..setFrom(nodeWorld)
        ..multiply(instances[i]);
      if (toInstanceLocal.copyInverse(instanceWorld) == 0.0) return;
      final localOrigin = toInstanceLocal.transform3(ray.origin.clone());
      final localTip = toInstanceLocal.transform3(ray.origin + worldDirection);
      final localRay = Ray.originDirection(localOrigin, localTip - localOrigin);
      _testTriangles(
        node: node,
        primitiveIndex: 0,
        instanceIndex: i,
        vertices: vertices,
        stride: stride,
        positions: positions,
        texCoords: data.texCoords,
        indices: data.indices,
        indexType: data.indexType,
        indexCount: data.indexCount,
        vertexCount: data.vertexCount,
        localRay: localRay,
        worldTransform: instanceWorld,
        worldOrigin: ray.origin,
        worldDirection: worldDirection,
        maxDistance: maxDistance,
        emit: emit,
      );
    },
  );
}

// Byte offsets within the engine vertex layout (see importer/constants.dart):
// position is the first three floats and tex_coords floats 6..7 in both the
// unskinned and skinned layouts.
const int _positionOffset = 0;
const int _texCoordOffset = 6 * 4;

/// One local-space triangle intersection from [intersectPackedTriangles].
typedef PackedTriangleHit = ({
  double t,
  Vector3 barycentrics,
  int triangleIndex,
  Vector2 uv,
  Vector3 localNormal,
});

/// Intersects [localRay] with the triangles of an engine-layout interleaved
/// vertex buffer (and optional index buffer), emitting one record per hit
/// (both faces). Pure math over the packed bytes; exposed for testing.
@visibleForTesting
void intersectPackedTriangles({
  required ByteData vertices,
  required int stride,
  required ByteData? indices,
  required gpu.IndexType indexType,
  required int indexCount,
  required int vertexCount,
  required Ray localRay,
  required double maxDistance,
  required void Function(PackedTriangleHit) emit,
}) {
  _intersectTriangles(
    getPosition: (v) => Vector3(
      vertices.getFloat32(v * stride + _positionOffset, Endian.little),
      vertices.getFloat32(v * stride + _positionOffset + 4, Endian.little),
      vertices.getFloat32(v * stride + _positionOffset + 8, Endian.little),
    ),
    getTexCoord: (v) => Vector2(
      vertices.getFloat32(v * stride + _texCoordOffset, Endian.little),
      vertices.getFloat32(v * stride + _texCoordOffset + 4, Endian.little),
    ),
    indices: indices,
    indexType: indexType,
    indexCount: indexCount,
    vertexCount: vertexCount,
    localRay: localRay,
    maxDistance: maxDistance,
    emit: emit,
  );
}

/// Structure-of-arrays variant: position (3 floats/vertex) and optional
/// texture coordinates (2 floats/vertex) come from separate lists. Exposed
/// for testing.
@visibleForTesting
void intersectSoATriangles({
  required Float32List positions,
  Float32List? texCoords,
  required ByteData? indices,
  required gpu.IndexType indexType,
  required int indexCount,
  required int vertexCount,
  required Ray localRay,
  required double maxDistance,
  required void Function(PackedTriangleHit) emit,
}) {
  _intersectTriangles(
    getPosition: (v) =>
        Vector3(positions[v * 3], positions[v * 3 + 1], positions[v * 3 + 2]),
    getTexCoord: texCoords == null
        ? null
        : (v) => Vector2(texCoords[v * 2], texCoords[v * 2 + 1]),
    indices: indices,
    indexType: indexType,
    indexCount: indexCount,
    vertexCount: vertexCount,
    localRay: localRay,
    maxDistance: maxDistance,
    emit: emit,
  );
}

/// The layout-agnostic triangle intersection core. Reads position (and
/// optional texcoord) through accessors so it serves both the interleaved
/// and structure-of-arrays vertex layouts.
void _intersectTriangles({
  required Vector3 Function(int) getPosition,
  Vector2 Function(int)? getTexCoord,
  required ByteData? indices,
  required gpu.IndexType indexType,
  required int indexCount,
  required int vertexCount,
  required Ray localRay,
  required double maxDistance,
  required void Function(PackedTriangleHit) emit,
}) {
  final count = indices != null ? indexCount : vertexCount;
  int vertexIndex(int i) {
    if (indices == null) return i;
    return indexType == gpu.IndexType.int16
        ? indices.getUint16(i * 2, Endian.little)
        : indices.getUint32(i * 4, Endian.little);
  }

  final origin = localRay.origin;
  final direction = localRay.direction;

  for (var t = 0; t * 3 + 2 < count; t++) {
    final i0 = vertexIndex(t * 3);
    final i1 = vertexIndex(t * 3 + 1);
    final i2 = vertexIndex(t * 3 + 2);
    final a = getPosition(i0);
    final b = getPosition(i1);
    final c = getPosition(i2);

    // Moller-Trumbore, both faces.
    final edge1 = b - a;
    final edge2 = c - a;
    final pvec = direction.cross(edge2);
    final det = edge1.dot(pvec);
    if (det.abs() < 1e-12) continue;
    final invDet = 1.0 / det;
    final tvec = origin - a;
    final u = tvec.dot(pvec) * invDet;
    if (u < 0.0 || u > 1.0) continue;
    final qvec = tvec.cross(edge1);
    final v = direction.dot(qvec) * invDet;
    if (v < 0.0 || u + v > 1.0) continue;
    final rayT = edge2.dot(qvec) * invDet;
    if (rayT <= 0.0 || rayT > maxDistance) continue;

    final w = 1.0 - u - v;
    // The engine's fixed vertex layouts always carry tex_coords; uv is zero
    // only for a custom layout that omits them.
    final uv = getTexCoord == null
        ? Vector2.zero()
        : getTexCoord(i0) * w + getTexCoord(i1) * u + getTexCoord(i2) * v;

    emit((
      t: rayT,
      barycentrics: Vector3(w, u, v),
      triangleIndex: t,
      uv: uv,
      localNormal: edge1.cross(edge2)..normalize(),
    ));
  }
}

void _testTriangles({
  required Node node,
  required int primitiveIndex,
  required int? instanceIndex,
  ByteData? vertices,
  int? stride,
  Float32List? positions,
  Float32List? texCoords,
  required ByteData? indices,
  required gpu.IndexType indexType,
  required int indexCount,
  required int vertexCount,
  required Ray localRay,
  required Matrix4 worldTransform,
  required Vector3 worldOrigin,
  required Vector3 worldDirection,
  required double maxDistance,
  required void Function(SceneRaycastHit) emit,
}) {
  void onHit(PackedTriangleHit hit) {
    // hit.t is in world units because the local direction is the
    // transformed (unnormalized) world unit direction.
    final worldPoint = worldOrigin + worldDirection * hit.t;
    final worldNormal = _transformNormal(worldTransform, hit.localNormal);
    if (worldNormal.dot(worldDirection) > 0) worldNormal.negate();
    emit(
      SceneRaycastHit(
        node: node,
        distance: hit.t,
        worldPoint: worldPoint,
        worldNormal: worldNormal,
        uv: hit.uv,
        barycentrics: hit.barycentrics,
        triangleIndex: hit.triangleIndex,
        primitiveIndex: primitiveIndex,
        instanceIndex: instanceIndex,
      ),
    );
  }

  if (positions != null) {
    intersectSoATriangles(
      positions: positions,
      texCoords: texCoords,
      indices: indices,
      indexType: indexType,
      indexCount: indexCount,
      vertexCount: vertexCount,
      localRay: localRay,
      maxDistance: maxDistance,
      emit: onHit,
    );
  } else {
    intersectPackedTriangles(
      vertices: vertices!,
      stride: stride!,
      indices: indices,
      indexType: indexType,
      indexCount: indexCount,
      vertexCount: vertexCount,
      localRay: localRay,
      maxDistance: maxDistance,
      emit: onHit,
    );
  }
}

/// Applies the linear part of [transform]'s inverse transpose to [normal],
/// the correct normal transform under non-uniform scale.
Vector3 _transformNormal(Matrix4 transform, Vector3 normal) {
  final inverseTranspose = Matrix4.copy(transform)
    ..invert()
    ..transpose();
  return Vector3(
    inverseTranspose.entry(0, 0) * normal.x +
        inverseTranspose.entry(0, 1) * normal.y +
        inverseTranspose.entry(0, 2) * normal.z,
    inverseTranspose.entry(1, 0) * normal.x +
        inverseTranspose.entry(1, 1) * normal.y +
        inverseTranspose.entry(1, 2) * normal.z,
    inverseTranspose.entry(2, 0) * normal.x +
        inverseTranspose.entry(2, 1) * normal.y +
        inverseTranspose.entry(2, 2) * normal.z,
  )..normalize();
}

bool _rayIntersectsAabb(Ray ray, Aabb3 aabb, double maxDistance) {
  var tMin = 0.0;
  var tMax = maxDistance;
  for (var axis = 0; axis < 3; axis++) {
    final originAxis = ray.origin[axis];
    final directionAxis = ray.direction[axis];
    final minAxis = aabb.min[axis];
    final maxAxis = aabb.max[axis];
    if (directionAxis.abs() < 1e-12) {
      if (originAxis < minAxis || originAxis > maxAxis) return false;
      continue;
    }
    var t1 = (minAxis - originAxis) / directionAxis;
    var t2 = (maxAxis - originAxis) / directionAxis;
    if (t1 > t2) {
      final swap = t1;
      t1 = t2;
      t2 = swap;
    }
    if (t1 > tMin) tMin = t1;
    if (t2 < tMax) tMax = t2;
    if (tMin > tMax) return false;
  }
  return true;
}
