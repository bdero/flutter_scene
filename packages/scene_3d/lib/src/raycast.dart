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
import 'package:scene_3d/src/clipping.dart';
import 'package:scene_3d/src/components/instanced_mesh_component.dart';
import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/geometry/geometry.dart'
    show Geometry, SkinnedGeometry, VertexSpace;
import 'package:scene_3d/src/geometry/triangle_bvh.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/importer/constants.dart';
import 'package:scene_3d/src/instanced_mesh.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/clip_state.dart';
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
///
/// A dense mesh is searched through a triangle tree, built on its first cast
/// and kept until its vertex data changes.
///
/// A surface is missed where [clipPlanes] or [sectionBox] cut it away, as
/// the planes of the same names on a scene do (`Scene.raycast` passes its
/// own), and where its material's own planes do.
/// {@category Picking and input}
SceneRaycastHit? raycastNode(
  Node root,
  Ray ray, {
  double maxDistance = double.infinity,
  int layerMask = 0xFFFFFFFF,
  bool Function(Node node)? where,
  bool includeInvisible = false,
  List<Plane> clipPlanes = const [],
  SectionBox? sectionBox,
}) {
  final query = _Query(
    ray,
    maxDistance,
    layerMask,
    where,
    includeInvisible,
    FrameClip.resolve(clipPlanes, sectionBox),
  )..nearestOnly = true;
  _walk(root, query, true);
  return query.nearest;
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
  List<Plane> clipPlanes = const [],
  SectionBox? sectionBox,
}) {
  final query = _Query(
    ray,
    maxDistance,
    layerMask,
    where,
    includeInvisible,
    FrameClip.resolve(clipPlanes, sectionBox),
  );
  _walk(root, query, true);
  final hits = query.hits;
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

/// Set false to test every triangle of every candidate mesh, the reference
/// the triangle tree path must match.
@visibleForTesting
bool debugRaycastUsesTriangleBvh = true;

// Below this a linear pass is cheaper than a tree.
const int _minBvhTriangles = 48;

/// One cast's inputs and results.
final class _Query {
  _Query(
    this.ray,
    this.maxDistance,
    this.layerMask,
    this.where,
    this.includeInvisible,
    this.clip,
  );

  /// The planes that cut surfaces out of the cast.
  final FrameClip clip;

  final Ray ray;
  final double maxDistance;
  final int layerMask;
  final bool Function(Node)? where;
  final bool includeInvisible;

  /// Keep only the nearest hit, the first found among equals.
  bool nearestOnly = false;
  SceneRaycastHit? nearest;
  final List<SceneRaycastHit> hits = [];

  /// The farthest a hit may still be and matter. Shrinks to just past the
  /// nearest hit when only that one is wanted, with slack so a bounds test
  /// against it never drops a hit that rounds nearer.
  double get limit {
    final found = nearest;
    if (found == null) return maxDistance;
    final padded = found.distance * (1.0 + 1e-9) + 1e-30;
    return padded < maxDistance ? padded : maxDistance;
  }

  void emit(SceneRaycastHit hit) {
    if (!nearestOnly) {
      hits.add(hit);
      return;
    }
    final found = nearest;
    if (found == null || hit.distance < found.distance) nearest = hit;
  }
}

void _walk(Node node, _Query query, bool parentVisible) {
  final visible = parentVisible && node.visible;
  final includeInvisible = query.includeInvisible;
  if (!visible && !includeInvisible) return;

  final where = query.where;
  if (node.raycastable &&
      (node.layers & query.layerMask) != 0 &&
      (where == null || where(node))) {
    for (final component in node.getComponents<MeshComponent>()) {
      _testNodeMesh(node, component.mesh.primitives, query);
    }
    for (final component in node.getComponents<InstancedMeshComponent>()) {
      _testInstancedMesh(node, component.instancedMesh, query);
    }
  }
  for (final child in node.children) {
    _walk(child, query, visible);
  }
}

final Matrix4 _identity = Matrix4.identity();

void _testNodeMesh(Node node, List<MeshPrimitive> primitives, _Query query) {
  final ray = query.ray;
  final includeInvisible = query.includeInvisible;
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
    final limit = query.limit;
    if (bounds != null && !_rayIntersectsAabb(primitiveRay, bounds, limit)) {
      continue;
    }

    _testTriangles(
      query: query,
      material: primitive.material,
      bvh: _bvhFor(geometry, stride),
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
      maxDistance: limit,
    );
  }
}

void _testInstancedMesh(Node node, InstancedMesh instancedMesh, _Query query) {
  final ray = query.ray;
  final maxDistance = query.limit;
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
  final bvh = _bvhFor(geometry, stride);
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
        query: query,
        material: instancedMesh.material,
        bvh: bvh,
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
        maxDistance: query.limit,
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
  TriangleBvh? bvh,
  bool nearestOnly = false,
  bool Function(double t)? accept,
}) {
  _intersectTriangles(
    bvh: bvh,
    nearestOnly: nearestOnly,
    accept: accept,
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
  TriangleBvh? bvh,
  bool nearestOnly = false,
  bool Function(double t)? accept,
}) {
  _intersectTriangles(
    bvh: bvh,
    nearestOnly: nearestOnly,
    accept: accept,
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
///
/// With no [bvh] it tests every triangle in order. With one it tests only
/// the triangles the tree offers, still in ascending order, so the emitted
/// hits are the same. With [nearestOnly] as well it emits just the nearest
/// hit, the lowest triangle among equals, which is the first of the nearest
/// that the full pass would emit.
///
/// [accept] turns down a hit by its ray parameter, as if the triangle were
/// not there.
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
  TriangleBvh? bvh,
  bool nearestOnly = false,
  bool Function(double t)? accept,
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

  PackedTriangleHit? test(int t, double limit) {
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
    if (det.abs() < 1e-12) return null;
    final invDet = 1.0 / det;
    final tvec = origin - a;
    final u = tvec.dot(pvec) * invDet;
    if (u < 0.0 || u > 1.0) return null;
    final qvec = tvec.cross(edge1);
    final v = direction.dot(qvec) * invDet;
    if (v < 0.0 || u + v > 1.0) return null;
    final rayT = edge2.dot(qvec) * invDet;
    if (rayT <= 0.0 || rayT > limit) return null;
    if (accept != null && !accept(rayT)) return null;

    final w = 1.0 - u - v;
    // The engine's fixed vertex layouts always carry tex_coords; uv is zero
    // only for a custom layout that omits them.
    final uv = getTexCoord == null
        ? Vector2.zero()
        : getTexCoord(i0) * w + getTexCoord(i1) * u + getTexCoord(i2) * v;

    return (
      t: rayT,
      barycentrics: Vector3(w, u, v),
      triangleIndex: t,
      uv: uv,
      localNormal: edge1.cross(edge2)..normalize(),
    );
  }

  if (bvh == null) {
    for (var t = 0; t * 3 + 2 < count; t++) {
      final hit = test(t, maxDistance);
      if (hit != null) emit(hit);
    }
    return;
  }
  assert(bvh.triangleCount == count ~/ 3);
  if (!nearestOnly) {
    bvh.visitCandidates(
      origin.x,
      origin.y,
      origin.z,
      direction.x,
      direction.y,
      direction.z,
      maxDistance,
      (t) {
        final hit = test(t, maxDistance);
        if (hit != null) emit(hit);
      },
    );
    return;
  }
  PackedTriangleHit? best;
  bvh.visitNearestFirst(
    origin.x,
    origin.y,
    origin.z,
    direction.x,
    direction.y,
    direction.z,
    maxDistance,
    (t, limit) {
      final hit = test(t, limit);
      if (hit == null) return limit;
      final held = best;
      if (held == null ||
          hit.t < held.t ||
          (hit.t == held.t && hit.triangleIndex < held.triangleIndex)) {
        best = hit;
      }
      // Equal hits still pass, so the lowest triangle among them wins.
      return best!.t;
    },
  );
  if (best != null) emit(best!);
}

/// The cached tree for [geometry]'s retained triangles, built on first use,
/// or null when a linear pass should test them.
///
/// Geometry whose data changed since the last cast gets one linear cast
/// first, so a mesh rewritten every frame never pays for a tree it cannot
/// keep.
TriangleBvh? _bvhFor(Geometry geometry, int? stride) {
  if (!debugRaycastUsesTriangleBvh) return null;
  final data = geometry.cpuMeshData;
  final triangles =
      (data.indices != null ? data.indexCount : data.vertexCount) ~/ 3;
  if (triangles < _minBvhTriangles) return null;
  final source = data.positions ?? data.vertices;
  final version = geometry.cpuDataVersion;
  final held = geometry.raycastAccelerator;
  final accelerator = held is _Accelerator ? held : null;
  final current =
      accelerator != null &&
      accelerator.version == version &&
      identical(accelerator.source, source) &&
      identical(accelerator.indices, data.indices) &&
      accelerator.triangles == triangles;
  if (current) {
    if (accelerator.built) return accelerator.bvh;
  } else if (accelerator != null) {
    geometry.raycastAccelerator = _Accelerator(
      version,
      source,
      data.indices,
      triangles,
    );
    return null;
  }
  final fresh =
      accelerator ?? _Accelerator(version, source, data.indices, triangles);
  fresh
    ..built = true
    ..bvh = TriangleBvh.build(
      positions: data.positions,
      vertices: data.positions == null ? data.vertices : null,
      stride: stride,
      indices: data.indices,
      indexType: data.indexType,
      indexCount: data.indexCount,
      vertexCount: data.vertexCount,
    );
  geometry.raycastAccelerator = fresh;
  return fresh.bvh;
}

final class _Accelerator {
  _Accelerator(this.version, this.source, this.indices, this.triangles);

  final int version;
  final Object? source;
  final ByteData? indices;
  final int triangles;

  /// Whether a build was tried. [bvh] stays null when the data has no
  /// finite bounds.
  bool built = false;
  TriangleBvh? bvh;
}

void _testTriangles({
  required _Query query,
  required Material material,
  required TriangleBvh? bvh,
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
}) {
  final nearestOnly = query.nearestOnly;
  // A hit on a part the clip planes cut away is no hit, and must not stand
  // in for the nearest.
  final clip = query.clip;
  final accept = clip.clips(material)
      ? (double t) => !clip.cuts(material, worldOrigin + worldDirection * t)
      : null;
  void onHit(PackedTriangleHit hit) {
    // hit.t is in world units because the local direction is the
    // transformed (unnormalized) world unit direction.
    final worldPoint = worldOrigin + worldDirection * hit.t;
    final worldNormal = _transformNormal(worldTransform, hit.localNormal);
    if (worldNormal.dot(worldDirection) > 0) worldNormal.negate();
    query.emit(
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
      bvh: bvh,
      nearestOnly: nearestOnly,
      accept: accept,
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
      bvh: bvh,
      nearestOnly: nearestOnly,
      accept: accept,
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
