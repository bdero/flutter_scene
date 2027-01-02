// The triangle tree behind scene raycasts must report exactly what testing
// every triangle does. Compares the two on synthetic meshes (shared edges and
// vertices, degenerate triangles, rays along axes) and on every primitive of
// the committed glTF corpus, and prints the time each took.

@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' hide Material;
import 'package:flutter_scene/scene.dart' as scene show Material;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/geometry/triangle_bvh.dart';
import 'package:scene_3d/src/importer/constants.dart';
import 'package:scene_3d/src/importer/gltf.dart';
import 'package:scene_3d/src/raycast.dart'
    show
        PackedTriangleHit,
        debugRaycastUsesTriangleBvh,
        intersectPackedTriangles,
        intersectSoATriangles;
import 'package:scene_core/src/gpu/gpu.dart'
    as gpu
    show IndexType, RenderPass, Shader;
import 'package:vector_math/vector_math.dart';

const _corpus = [
  'fcar.glb',
  'dash.glb',
  'two_triangles.glb',
  'flutter_logo_baked.glb',
];

String _resolve(String relative) {
  for (final prefix in ['', '../../']) {
    final candidate = '$prefix$relative';
    if (File(candidate).existsSync()) return candidate;
  }
  return relative;
}

/// One triangle list to cast against, in either vertex layout.
class _Soup {
  _Soup.soa(this.positions, this.indices32)
    : vertices = null,
      stride = null,
      vertexCount = positions!.length ~/ 3;

  _Soup.packed(
    this.vertices,
    this.stride,
    this.vertexCount,
    Uint8List indexBytes,
    this.wideIndices,
  ) : positions = null,
      indices32 = null,
      _indexBytes = ByteData.sublistView(indexBytes);

  final Float32List? positions;
  final Uint32List? indices32;
  final ByteData? vertices;
  final int? stride;
  final int vertexCount;
  bool wideIndices = true;
  ByteData? _indexBytes;

  // One view, since the raycaster keys its cached tree on the identity.
  ByteData? get indices => _indexBytes ??= indices32 == null
      ? null
      : ByteData.sublistView(indices32!);
  gpu.IndexType get indexType =>
      wideIndices ? gpu.IndexType.int32 : gpu.IndexType.int16;
  int get indexCount {
    final bytes = indices;
    if (bytes == null) return 0;
    return bytes.lengthInBytes ~/ (wideIndices ? 4 : 2);
  }

  int get triangleCount => (indices == null ? vertexCount : indexCount) ~/ 3;

  TriangleBvh? build() => TriangleBvh.build(
    positions: positions,
    vertices: vertices,
    stride: stride,
    indices: indices,
    indexType: indexType,
    indexCount: indexCount,
    vertexCount: vertexCount,
  );

  List<PackedTriangleHit> cast(
    Ray ray,
    double maxDistance, {
    TriangleBvh? bvh,
    bool nearestOnly = false,
  }) {
    final hits = <PackedTriangleHit>[];
    if (positions != null) {
      intersectSoATriangles(
        positions: positions!,
        indices: indices,
        indexType: indexType,
        indexCount: indexCount,
        vertexCount: vertexCount,
        localRay: ray,
        maxDistance: maxDistance,
        emit: hits.add,
        bvh: bvh,
        nearestOnly: nearestOnly,
      );
    } else {
      intersectPackedTriangles(
        vertices: vertices!,
        stride: stride!,
        indices: indices,
        indexType: indexType,
        indexCount: indexCount,
        vertexCount: vertexCount,
        localRay: ray,
        maxDistance: maxDistance,
        emit: hits.add,
        bvh: bvh,
        nearestOnly: nearestOnly,
      );
    }
    return hits;
  }

  (Vector3, Vector3) bounds() {
    final min = Vector3.all(double.infinity);
    final max = Vector3.all(-double.infinity);
    for (var v = 0; v < vertexCount; v++) {
      final p = position(v);
      Vector3.min(min, p, min);
      Vector3.max(max, p, max);
    }
    return (min, max);
  }

  Vector3 position(int v) {
    final soa = positions;
    if (soa != null) return Vector3(soa[v * 3], soa[v * 3 + 1], soa[v * 3 + 2]);
    final o = v * stride!;
    return Vector3(
      vertices!.getFloat32(o, Endian.little),
      vertices!.getFloat32(o + 4, Endian.little),
      vertices!.getFloat32(o + 8, Endian.little),
    );
  }

  int vertexOf(int corner) {
    final bytes = indices;
    if (bytes == null) return corner;
    return wideIndices
        ? bytes.getUint32(corner * 4, Endian.little)
        : bytes.getUint16(corner * 2, Endian.little);
  }
}

void _expectSameHit(PackedTriangleHit a, PackedTriangleHit b, String reason) {
  expect(a.triangleIndex, b.triangleIndex, reason: reason);
  expect(a.t, b.t, reason: reason);
  expect(a.barycentrics, b.barycentrics, reason: reason);
  expect(a.uv, b.uv, reason: reason);
  expect(a.localNormal, b.localNormal, reason: reason);
}

/// The hit a nearest-only scene cast keeps from a full pass, which is the
/// first emitted among the nearest.
PackedTriangleHit? _firstNearest(List<PackedTriangleHit> hits) {
  PackedTriangleHit? nearest;
  for (final hit in hits) {
    if (nearest == null || hit.t < nearest.t) nearest = hit;
  }
  return nearest;
}

/// Rays aimed at [soup]: random ones through its box, ones through exact
/// vertices and edge midpoints (where several triangles tie), and ones along
/// the axes (zero direction components).
List<Ray> _rays(_Soup soup, math.Random random, int count) {
  final (min, max) = soup.bounds();
  final center = (min + max) * 0.5;
  final radius = math.max((max - min).length * 0.5, 1e-3);
  Vector3 onSphere() {
    final z = random.nextDouble() * 2 - 1;
    final a = random.nextDouble() * math.pi * 2;
    final r = math.sqrt(1 - z * z);
    return Vector3(r * math.cos(a), r * math.sin(a), z);
  }

  Vector3 inBox() => Vector3(
    min.x + (max.x - min.x) * random.nextDouble(),
    min.y + (max.y - min.y) * random.nextDouble(),
    min.z + (max.z - min.z) * random.nextDouble(),
  );

  final rays = <Ray>[];
  final triangles = soup.triangleCount;
  for (var i = 0; i < count; i++) {
    final origin = center + onSphere() * (radius * (1.5 + random.nextDouble()));
    final Vector3 target;
    switch (i % 4) {
      case 0:
        target = inBox();
      case 1:
        // Through a vertex.
        target = soup.position(soup.vertexOf(random.nextInt(triangles * 3)));
      case 2:
        // Through an edge midpoint.
        final t = random.nextInt(triangles);
        target =
            (soup.position(soup.vertexOf(t * 3)) +
                soup.position(soup.vertexOf(t * 3 + 1))) *
            0.5;
      default:
        // Axis aligned, from outside the box through a point in it.
        final p = inBox();
        final axis = random.nextInt(3);
        final o = p.clone();
        o[axis] = min[axis] - radius;
        rays.add(Ray.originDirection(o, Vector3.zero()..[axis] = 2.5));
        continue;
    }
    // Left unnormalized on purpose, as a node's local ray is.
    rays.add(
      Ray.originDirection(
        origin,
        (target - origin) * (0.25 + random.nextDouble()),
      ),
    );
  }
  // One from inside the mesh.
  rays.add(Ray.originDirection(center, onSphere()));
  return rays;
}

({int rays, int hits, double bruteMs, double allMs, double nearestMs}) _compare(
  _Soup soup,
  String label, {
  int rayCount = 200,
  int seed = 7,
}) {
  final bvh = soup.build();
  expect(bvh, isNotNull, reason: label);
  final rays = _rays(soup, math.Random(seed), rayCount);
  var hitCount = 0;
  for (var r = 0; r < rays.length; r++) {
    final ray = rays[r];
    for (final maxDistance in [double.infinity, 1.25]) {
      final reason = '$label ray $r max $maxDistance';
      final brute = soup.cast(ray, maxDistance);
      final tree = soup.cast(ray, maxDistance, bvh: bvh);
      expect(tree.length, brute.length, reason: reason);
      for (var i = 0; i < brute.length; i++) {
        _expectSameHit(tree[i], brute[i], reason);
      }
      final nearest = soup.cast(ray, maxDistance, bvh: bvh, nearestOnly: true);
      final expected = _firstNearest(brute);
      expect(nearest.length, expected == null ? 0 : 1, reason: reason);
      if (expected != null) _expectSameHit(nearest.single, expected, reason);
      hitCount += brute.length;
    }
  }
  double time(void Function(Ray) body) {
    final watch = Stopwatch()..start();
    for (final ray in rays) {
      body(ray);
    }
    return watch.elapsedMicroseconds / 1000.0;
  }

  final bruteMs = time((ray) => soup.cast(ray, double.infinity));
  final allMs = time((ray) => soup.cast(ray, double.infinity, bvh: bvh));
  final nearestMs = time(
    (ray) => soup.cast(ray, double.infinity, bvh: bvh, nearestOnly: true),
  );
  return (
    rays: rays.length,
    hits: hitCount,
    bruteMs: bruteMs,
    allMs: allMs,
    nearestMs: nearestMs,
  );
}

/// A bumpy grid of [n] by [n] quads sharing every edge and vertex.
_Soup _grid(int n, {bool indexed = true}) {
  final positions = Float32List((n + 1) * (n + 1) * 3);
  for (var y = 0; y <= n; y++) {
    for (var x = 0; x <= n; x++) {
      final o = (y * (n + 1) + x) * 3;
      positions[o] = x / n - 0.5;
      positions[o + 1] = 0.1 * math.sin(x * 0.7) * math.cos(y * 0.5);
      positions[o + 2] = y / n - 0.5;
    }
  }
  final indices = Uint32List(n * n * 6);
  var i = 0;
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      final a = y * (n + 1) + x, b = a + 1, c = a + n + 1, d = c + 1;
      indices
        ..[i++] = a
        ..[i++] = c
        ..[i++] = b
        ..[i++] = b
        ..[i++] = c
        ..[i++] = d;
    }
  }
  if (indexed) return _Soup.soa(positions, indices);
  final flat = Float32List(indices.length * 3);
  for (var k = 0; k < indices.length; k++) {
    flat.setRange(k * 3, k * 3 + 3, positions, indices[k] * 3);
  }
  return _Soup.soa(flat, null);
}

/// Geometry that holds a soup's arrays for raycasts and never draws.
class _SoupGeometry extends Geometry {
  _SoupGeometry(this.soup) {
    final (min, max) = soup.bounds();
    setLocalBounds(Aabb3.minMax(min, max), null);
  }

  final _Soup soup;

  @override
  ({
    ByteData? vertices,
    Float32List? positions,
    Float32List? texCoords,
    ByteData? indices,
    gpu.IndexType indexType,
    int vertexCount,
    int indexCount,
  })
  get cpuMeshData => (
    vertices: soup.vertices,
    positions: soup.positions,
    texCoords: null,
    indices: soup.indices,
    indexType: soup.indexType,
    vertexCount: soup.vertexCount,
    indexCount: soup.indexCount,
  );

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {}
}

class _NoMaterial extends scene.Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {}
}

void _expectSameSceneHit(
  SceneRaycastHit? a,
  SceneRaycastHit? b,
  String reason,
) {
  expect(a == null, b == null, reason: reason);
  if (a == null || b == null) return;
  expect(identical(a.node, b.node), isTrue, reason: reason);
  expect(a.distance, b.distance, reason: reason);
  expect(a.triangleIndex, b.triangleIndex, reason: reason);
  expect(a.primitiveIndex, b.primitiveIndex, reason: reason);
  expect(a.instanceIndex, b.instanceIndex, reason: reason);
  expect(a.worldPoint, b.worldPoint, reason: reason);
  expect(a.worldNormal, b.worldNormal, reason: reason);
  expect(a.barycentrics, b.barycentrics, reason: reason);
  expect(a.uv, b.uv, reason: reason);
}

void main() {
  test('scene casts agree with testing every triangle', () {
    final random = math.Random(11);
    final material = _NoMaterial();
    final shared = _SoupGeometry(_grid(24));
    final root = Node(name: 'root');
    for (var i = 0; i < 40; i++) {
      // Every third node reuses one geometry, and some overlap exactly so
      // hits tie across nodes.
      final geometry = i % 3 == 0 ? shared : _SoupGeometry(_grid(8 + i % 9));
      final transform = Matrix4.compose(
        Vector3(
          (i % 5) * 0.8 - 1.6,
          (i ~/ 5 % 4) * 0.3,
          i % 7 == 0 ? 0.0 : random.nextDouble() * 4 - 2,
        ),
        Quaternion.axisAngle(
          Vector3(0.3, 1, 0.2).normalized(),
          i % 7 == 0 ? 0.0 : random.nextDouble() * 3,
        ),
        Vector3(1 + (i % 4) * 0.5, 1, 1 + (i % 3) * 0.75),
      );
      root.add(
        Node(
          name: 'n$i',
          localTransform: transform,
          mesh: Mesh(geometry, material),
        ),
      );
    }
    final instanced = InstancedMesh(geometry: shared, material: material);
    for (var i = 0; i < 30; i++) {
      instanced.addInstance(
        Matrix4.compose(
          Vector3(random.nextDouble() * 6 - 3, 2 + i * 0.1, i * 0.2 - 3),
          Quaternion.axisAngle(Vector3(1, 0, 0), random.nextDouble()),
          Vector3.all(0.5 + random.nextDouble()),
        ),
      );
    }
    root.add(
      Node(name: 'instances')..addComponent(InstancedMeshComponent(instanced)),
    );

    final rays = <Ray>[
      for (var i = 0; i < 300; i++)
        Ray.originDirection(
          Vector3(
            random.nextDouble() * 10 - 5,
            6 + random.nextDouble() * 3,
            random.nextDouble() * 10 - 5,
          ),
          Vector3(
            random.nextDouble() - 0.5,
            -1 - random.nextDouble(),
            random.nextDouble() - 0.5,
          ),
        ),
      // Straight down through shared grid vertices.
      for (var i = 0; i < 20; i++)
        Ray.originDirection(
          Vector3(i / 24 - 0.5, 9, (i * 7 % 24) / 24 - 0.5),
          Vector3(0, -1, 0),
        ),
    ];
    var hitCount = 0;
    final watch = Stopwatch();
    var bruteMicros = 0, treeMicros = 0;
    for (var r = 0; r < rays.length; r++) {
      for (final maxDistance in [double.infinity, 8.0]) {
        final reason = 'ray $r max $maxDistance';
        debugRaycastUsesTriangleBvh = false;
        watch
          ..reset()
          ..start();
        final bruteNearest = raycastNode(
          root,
          rays[r],
          maxDistance: maxDistance,
        );
        final bruteAll = raycastNodeAll(
          root,
          rays[r],
          maxDistance: maxDistance,
        );
        bruteMicros += watch.elapsedMicroseconds;
        debugRaycastUsesTriangleBvh = true;
        watch
          ..reset()
          ..start();
        final treeNearest = raycastNode(
          root,
          rays[r],
          maxDistance: maxDistance,
        );
        final treeAll = raycastNodeAll(root, rays[r], maxDistance: maxDistance);
        treeMicros += watch.elapsedMicroseconds;
        _expectSameSceneHit(treeNearest, bruteNearest, reason);
        expect(treeAll.length, bruteAll.length, reason: reason);
        for (var i = 0; i < bruteAll.length; i++) {
          _expectSameSceneHit(treeAll[i], bruteAll[i], '$reason hit $i');
        }
        hitCount += bruteAll.length;
      }
    }
    expect(hitCount, greaterThan(500));
    // ignore: avoid_print
    print(
      'RAYCAST scene: ${rays.length * 2} casts of each kind, $hitCount hits '
      'compared. Every triangle ${(bruteMicros / 1000).toStringAsFixed(1)} '
      'ms, tree ${(treeMicros / 1000).toStringAsFixed(1)} ms.',
    );
  });

  test(
    'a geometry whose data changes is cast linearly until it holds still',
    () {
      final geometry = _SoupGeometry(_grid(16));
      final node = Node(mesh: Mesh(geometry, _NoMaterial()));
      final ray = Ray.originDirection(Vector3(0.1, 5, 0.1), Vector3(0, -1, 0));
      expect(raycastNode(node, ray), isNotNull);
      final first = geometry.raycastAccelerator;
      expect(first, isNotNull);
      // A rewrite drops the tree, and the next cast only notes the new data.
      geometry.setRaycastAttributes(positions: geometry.soup.positions!);
      expect(raycastNode(node, ray), isNotNull);
      final noted = geometry.raycastAccelerator;
      expect(identical(noted, first), isFalse);
      expect(raycastNode(node, ray), isNotNull);
      expect(identical(geometry.raycastAccelerator, noted), isTrue);
    },
  );

  test('matches a full pass on a grid with shared edges', () {
    _compare(_grid(40), 'grid');
    _compare(_grid(12, indexed: false), 'unindexed grid');
  });

  test('matches a full pass on random and degenerate triangles', () {
    final random = math.Random(3);
    final positions = Float32List(900 * 9);
    for (var i = 0; i < positions.length; i++) {
      positions[i] = random.nextDouble() * 20 - 10;
    }
    // Zero-area triangles, and a run stacked on one plane so hits tie.
    for (var t = 0; t < 40; t++) {
      positions.setRange(t * 9 + 3, t * 9 + 6, positions, t * 9);
    }
    for (var t = 40; t < 80; t++) {
      positions.setAll(t * 9, [-3, 2, -3, 3, 2, -3, 0, 2, 3]);
    }
    _compare(_Soup.soa(positions, null), 'soup', rayCount: 400);
  });

  test('a flat mesh and a single triangle build and match', () {
    final flat = Float32List.fromList([
      for (var i = 0; i < 64; i++) ...[
        i.toDouble(), 0, 0, //
        i + 1.0, 0, 0,
        i.toDouble(), 0, 1,
      ],
    ]);
    _compare(_Soup.soa(flat, null), 'flat');
    _compare(
      _Soup.soa(Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 1, 0]), null),
      'single',
    );
  });

  test('refuses positions that are not finite', () {
    final positions = Float32List.fromList([
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      double.nan,
      0,
    ]);
    expect(_Soup.soa(positions, null).build(), isNull);
  });

  for (final name in _corpus) {
    test('matches a full pass on every primitive of $name', () {
      final file = File(_resolve('examples/assets_src/$name'));
      if (!file.existsSync()) {
        // ignore: avoid_print
        print('Test data missing (${file.path}) - skipping.');
        return;
      }
      final container = parseGlb(file.readAsBytesSync());
      final doc = parseGltfJson(container.json);
      var triangles = 0, rays = 0, hits = 0, primitives = 0;
      var bruteMs = 0.0, allMs = 0.0, nearestMs = 0.0, buildMs = 0.0;
      for (final mesh in doc.meshes) {
        for (final primitive in mesh.primitives) {
          if (primitive.mode != 4) continue;
          final packed = packGltfPrimitive(
            primitive: primitive,
            accessors: doc.accessors,
            bufferViews: doc.bufferViews,
            bufferData: container.binaryChunk,
            includeSkinning: false,
          );
          final soup = _Soup.packed(
            ByteData.sublistView(packed.vertexBytes),
            kUnskinnedPerVertexSize,
            packed.vertexCount,
            packed.indexBytes,
            packed.indices32Bit,
          );
          if (soup.triangleCount == 0) continue;
          final watch = Stopwatch()..start();
          soup.build();
          buildMs += watch.elapsedMicroseconds / 1000.0;
          final result = _compare(
            soup,
            '$name primitive $primitives',
            rayCount: 60,
            seed: primitives,
          );
          primitives++;
          triangles += soup.triangleCount;
          rays += result.rays;
          hits += result.hits;
          bruteMs += result.bruteMs;
          allMs += result.allMs;
          nearestMs += result.nearestMs;
        }
      }
      expect(primitives, greaterThan(0));
      // ignore: avoid_print
      print(
        'RAYCAST $name: $primitives primitives, $triangles triangles, '
        '$rays rays, $hits hits compared. Every triangle '
        '${bruteMs.toStringAsFixed(1)} ms, tree (all hits) '
        '${allMs.toStringAsFixed(1)} ms, tree (nearest) '
        '${nearestMs.toStringAsFixed(1)} ms, build '
        '${buildMs.toStringAsFixed(1)} ms.',
      );
    });
  }
}
