import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_world_3d/scene.dart'
    show
        MeshAttributeData,
        MeshGeometry,
        StrandGeometry,
        StrandLod,
        StrandRadiusSpace;
import 'package:vector_math/vector_math.dart';

/// Immutable metadata used to bind, identify, and group groom curves.
final class GroomMetadata {
  GroomMetadata({
    required List<int> strandIds,
    List<int>? groupIds,
    List<int>? guideIds,
    List<double>? rootUvs,
  }) : strandIds = List.unmodifiable(strandIds),
       groupIds = groupIds == null ? null : List.unmodifiable(groupIds),
       guideIds = guideIds == null ? null : List.unmodifiable(guideIds),
       rootUvs = rootUvs == null ? null : List.unmodifiable(rootUvs) {
    final count = strandIds.length;
    if (count == 0 ||
        strandIds.any((id) => id < 0 || id > 0xffffffff) ||
        strandIds.toSet().length != count ||
        (groupIds != null &&
            (groupIds.length != count || groupIds.any((id) => id < 0))) ||
        (guideIds != null &&
            (guideIds.length != count || guideIds.any((id) => id < -1))) ||
        (rootUvs != null &&
            (rootUvs.length != count * 2 || rootUvs.any((v) => !v.isFinite)))) {
      throw ArgumentError('Invalid groom IDs or root UVs.');
    }
  }

  /// Guide IDs may refer to a separate guide asset. A value of -1 is unbound.
  final List<int> strandIds;
  final List<int>? groupIds, guideIds;
  final List<double>? rootUvs;

  /// Reads the optional metadata sidecar produced by the Alembic converter.
  factory GroomMetadata.fromJson(Map<String, Object?> json) {
    if (json['version'] != 1) {
      throw const FormatException('Unknown groom metadata version.');
    }
    List<int>? ints(String key) => (json[key] as List?)?.cast<int>();
    final ids = ints('strandIds');
    if (ids == null) throw const FormatException('Missing groom strand IDs.');
    return GroomMetadata(
      strandIds: ids,
      groupIds: ints('groupIds'),
      guideIds: ints('guideIds'),
      rootUvs: (json['rootUvs'] as List?)
          ?.cast<num>()
          .map((v) => v.toDouble())
          .toList(),
    );
  }
}

/// Authoring representation that keeps centerlines, IDs, radii, and the
/// optional binding data independently of renderer buffer layout.
final class GroomAsset {
  GroomAsset({
    required Uint32List offsets,
    required Float32List positions,
    required Float32List radii,
    this.metadata,
    Float32List? normals,
    Float32List? colors,
    Map<String, MeshAttributeData> attributes = const {},
  }) : _offsets = Uint32List.fromList(offsets),
       _positions = Float32List.fromList(positions),
       _radii = Float32List.fromList(radii),
       _normals = normals == null ? null : Float32List.fromList(normals),
       _colors = colors == null ? null : Float32List.fromList(colors),
       _attributes = {
         for (final entry in attributes.entries)
           entry.key: MeshAttributeData(
             Float32List.fromList(entry.value.data),
             components: entry.value.components,
           ),
       } {
    if (offsets.length < 2 ||
        offsets.first != 0 ||
        offsets.last != radii.length ||
        positions.length != radii.length * 3 ||
        (metadata != null &&
            metadata!.strandIds.length != offsets.length - 1)) {
      throw ArgumentError('Groom streams must match the strand topology.');
    }
    for (var i = 1; i < offsets.length; i++) {
      if (offsets[i] - offsets[i - 1] < 2 || offsets[i] > radii.length) {
        throw ArgumentError('Each groom strand must have at least two points.');
      }
    }
  }

  final GroomMetadata? metadata;
  final Uint32List _offsets;
  final Float32List _positions, _radii;
  final Float32List? _normals, _colors;
  final Map<String, MeshAttributeData> _attributes;
  int get strandCount => _offsets.length - 1;
  int get pointCount => _radii.length;

  /// Packs this asset, or a cached/deformed pose, into renderer geometry.
  StrandGeometry buildGeometry({
    Float32List? posedPoints,
    GroomSkinWeights? skin,
    GroomBinding? binding,
    StrandRadiusSpace radiusSpace = StrandRadiusSpace.object,
    bool adjustableDensity = false,
    int opacitySampleLimit = 0,
    List<StrandLod> lod = const [],
    Aabb3? posedBounds,
  }) {
    if (binding != null && (skin != null || !identical(binding.asset, this))) {
      throw ArgumentError(
        'Use a binding prepared for this asset or raw skin weights.',
      );
    }
    final weights = binding?.skinWeights ?? skin;
    return StrandGeometry.fromArrays(
      offsets: _offsets,
      positions: posedPoints ?? _positions,
      radii: _radii,
      normals: posedPoints == null ? _normals : null,
      colors: _colors,
      attributes: _attributes,
      jointIndices: weights?.indices,
      jointWeights: weights?.weights,
      radiusSpace: radiusSpace,
      adjustableDensity: adjustableDensity,
      opacitySampleLimit: opacitySampleLimit,
      lod: lod,
      posedBounds: posedBounds,
    );
  }

  /// Applies the change in each guide's points to its followers. Guide
  /// points are sampled along the root-to-tip coordinate regardless of the
  /// number of points in the rendered strand. Unbound strands stay at rest.
  Float32List deformFromGuides(
    GroomAsset guides,
    Float32List posedGuidePoints,
  ) {
    final guideIds = metadata?.guideIds;
    final ids = guides.metadata?.strandIds;
    if (guideIds == null ||
        ids == null ||
        posedGuidePoints.length != guides._positions.length ||
        posedGuidePoints.any((v) => !v.isFinite)) {
      throw ArgumentError(
        'Guide deformation requires matching IDs and points.',
      );
    }
    final byId = {for (final (index, id) in ids.indexed) id: index};
    final out = Float32List.fromList(_positions);
    for (var strand = 0; strand < strandCount; strand++) {
      final guide = byId[guideIds[strand]];
      if (guide == null) continue;
      final first = _offsets[strand], last = _offsets[strand + 1] - 1;
      final base = guides._offsets[guide], tip = guides._offsets[guide + 1] - 1;
      for (var p = first; p <= last; p++) {
        final sample = base + (tip - base) * (p - first) / (last - first);
        final a = sample.floor(), b = math.min(a + 1, tip);
        final fraction = sample - a;
        for (var axis = 0; axis < 3; axis++) {
          final ai = a * 3 + axis, bi = b * 3 + axis;
          final from = posedGuidePoints[ai] - guides._positions[ai];
          final to = posedGuidePoints[bi] - guides._positions[bi];
          out[p * 3 + axis] += from + fraction * (to - from);
        }
      }
    }
    return out;
  }

  /// Make a coarser asset with independently configurable strand and point
  /// counts. Preserves endpoints, radius/pigment, and root metadata. This is
  /// intended for offline LOD preparation when a point stride is appropriate.
  GroomAsset decimate({
    int strandStride = 1,
    int pointStride = 1,
    double radiusScale = 1,
  }) {
    RangeError.checkValueInInterval(
      strandStride,
      1,
      strandCount,
      'strandStride',
    );
    if (pointStride < 1 || !radiusScale.isFinite || radiusScale <= 0) {
      throw ArgumentError('Point stride and radius scale must be positive.');
    }
    final curves = <int>[];
    final points = <int>[];
    final starts = <int>[0];
    for (var strand = 0; strand < strandCount; strand += strandStride) {
      curves.add(strand);
      final end = _offsets[strand + 1] - 1;
      for (var p = _offsets[strand]; p < end; p += pointStride) {
        points.add(p);
      }
      points.add(end);
      starts.add(points.length);
    }
    Float32List select(Float32List stream, int width) {
      final result = Float32List(points.length * width);
      for (final (index, point) in points.indexed) {
        result.setRange(
          index * width,
          (index + 1) * width,
          stream,
          point * width,
        );
      }
      return result;
    }

    final meta = metadata;
    final radii = select(_radii, 1);
    for (var i = 0; i < radii.length; i++) {
      radii[i] *= radiusScale;
    }
    return GroomAsset(
      offsets: Uint32List.fromList(starts),
      positions: select(_positions, 3),
      radii: radii,
      normals: _normals == null ? null : select(_normals, 3),
      colors: _colors == null ? null : select(_colors, 4),
      attributes: {
        for (final entry in _attributes.entries)
          entry.key: MeshAttributeData(
            select(entry.value.data, entry.value.components),
            components: entry.value.components,
          ),
      },
      metadata: meta == null
          ? null
          : GroomMetadata(
              strandIds: [for (final curve in curves) meta.strandIds[curve]],
              groupIds: meta.groupIds == null
                  ? null
                  : [for (final curve in curves) meta.groupIds![curve]],
              guideIds: meta.guideIds == null
                  ? null
                  : [for (final curve in curves) meta.guideIds![curve]],
              rootUvs: meta.rootUvs == null
                  ? null
                  : [
                      for (final curve in curves) ...[
                        meta.rootUvs![curve * 2],
                        meta.rootUvs![curve * 2 + 1],
                      ],
                    ],
            ),
    );
  }

  /// Builds textured ribbon cards along selected guides. UV x runs across
  /// the card and UV y from root to tip. Pair with a two-sided cutout card
  /// material and a `LodLevel` for large grooms viewed at a distance.
  MeshGeometry buildCards({required List<int> guides, required double width}) {
    if (guides.isEmpty || !width.isFinite || width <= 0) {
      throw ArgumentError('Cards require guide curves and a positive width.');
    }
    final points = <double>[];
    final uvs = <double>[];
    final indices = <int>[];
    final center = Vector3.zero();
    final previous = Vector3.zero();
    final next = Vector3.zero();
    final guideNormal = Vector3.zero();
    final previousSide = Vector3.zero();
    void readPoint(Vector3 out, int p) => out.setValues(
      _positions[p * 3],
      _positions[p * 3 + 1],
      _positions[p * 3 + 2],
    );
    for (final guide in guides) {
      RangeError.checkValidIndex(guide, _offsets, 'guide', strandCount);
      final start = _offsets[guide], end = _offsets[guide + 1] - 1;
      if (_normals != null) {
        guideNormal.setValues(
          _normals[start * 3],
          _normals[start * 3 + 1],
          _normals[start * 3 + 2],
        );
      } else {
        guideNormal.setValues(0, 0, 1);
      }
      previousSide.setZero();
      for (var p = start; p <= end; p++) {
        readPoint(center, p);
        readPoint(previous, math.max(start, p - 1));
        readPoint(next, math.min(end, p + 1));
        final tangent = next - previous;
        if (tangent.length2 < 1e-12) tangent.setValues(0, 1, 0);
        final side = tangent.cross(guideNormal);
        if (side.length2 < 1e-12) {
          if (previousSide.length2 > 0) {
            side.setFrom(previousSide);
          } else {
            side.setFrom(
              tangent.cross(
                tangent.x.abs() < tangent.y.abs()
                    ? Vector3(1, 0, 0)
                    : Vector3(0, 1, 0),
              ),
            );
          }
        }
        side.normalize();
        if (side.dot(previousSide) < 0) side.negate();
        previousSide.setFrom(side);
        final t = (p - start) / (end - start);
        final halfWidth = width * .5 * (1 - .90 * t * t);
        final vertex = points.length ~/ 3;
        points
          ..addAll((center - side * halfWidth).storage)
          ..addAll((center + side * halfWidth).storage);
        uvs.addAll([0, t, 1, t]);
        if (p > start) {
          indices.addAll([
            vertex - 2,
            vertex - 1,
            vertex,
            vertex - 1,
            vertex + 1,
            vertex,
          ]);
        }
      }
    }
    return MeshGeometry.fromArrays(
      positions: Float32List.fromList(points),
      texCoords: Float32List.fromList(uvs),
      indices: indices,
    );
  }

  /// Binds every strand root to an authored surface triangle. Barycentric
  /// interpolation blends the four substrate joint influences at each corner.
  /// The resulting root weights are applied along the entire strand so the
  /// hair follows its attachment without stretching under joint motion.
  GroomSkinWeights bindRoots({
    required List<int> triangles,
    required List<Vector3> barycentrics,
    required Uint32List surfaceTriangles,
    required Uint16List surfaceJointIndices,
    required Float32List surfaceJointWeights,
  }) {
    if (triangles.length != strandCount ||
        barycentrics.length != strandCount ||
        surfaceTriangles.length % 3 != 0 ||
        surfaceJointWeights.length != surfaceJointIndices.length ||
        surfaceJointWeights.length % 4 != 0 ||
        surfaceJointWeights.any((v) => !v.isFinite || v < 0)) {
      throw ArgumentError('Groom binding streams have incompatible lengths.');
    }
    final vertexCount = surfaceJointWeights.length ~/ 4;
    final indices = Uint16List(pointCount * 4);
    final weights = Float32List(pointCount * 4);
    for (var curve = 0; curve < strandCount; curve++) {
      final face = RangeError.checkValueInInterval(
        triangles[curve],
        0,
        surfaceTriangles.length ~/ 3 - 1,
        'triangle',
      );
      final barycentric = barycentrics[curve];
      if (barycentric.storage.any((v) => !v.isFinite || v < 0) ||
          (barycentric.x + barycentric.y + barycentric.z - 1).abs() > 0.0001) {
        throw ArgumentError('Root weights must be normalized barycentrics.');
      }
      final influences = <int, double>{};
      for (var corner = 0; corner < 3; corner++) {
        final vertex = RangeError.checkValueInInterval(
          surfaceTriangles[face * 3 + corner],
          0,
          vertexCount - 1,
          'vertex',
        );
        for (var j = 0; j < 4; j++) {
          final slot = vertex * 4 + j;
          final value = surfaceJointWeights[slot] * barycentric[corner];
          if (value <= 0) continue;
          final joint = surfaceJointIndices[slot];
          influences.update(joint, (old) => old + value, ifAbsent: () => value);
        }
      }
      final sorted = influences.entries.toList()
        ..sort((a, b) {
          final weight = b.value.compareTo(a.value);
          return weight != 0 ? weight : a.key.compareTo(b.key);
        });
      final kept = sorted.take(4).toList(growable: false);
      if (kept.isEmpty) {
        throw ArgumentError('A groom root has no skin weights.');
      }
      final sum = kept.fold(0.0, (total, entry) => total + entry.value);
      for (var p = _offsets[curve]; p < _offsets[curve + 1]; p++) {
        for (var j = 0; j < kept.length; j++) {
          indices[p * 4 + j] = kept[j].key;
          weights[p * 4 + j] = kept[j].value / sum;
        }
      }
    }
    return GroomSkinWeights(indices, weights);
  }
}

/// Packed four-influence skin weights for each centerline point.
final class GroomSkinWeights {
  const GroomSkinWeights(this.indices, this.weights);

  final Uint16List indices;
  final Float32List weights;
}

/// Fixed-topology groom cache. Samples interpolate before ribbon expansion.
final class GroomPoseCache {
  GroomPoseCache({
    required this.framesPerSecond,
    required List<Float32List> frames,
    this.loop = false,
  }) : _frames = frames.map(Float32List.fromList).toList(growable: false) {
    if (!framesPerSecond.isFinite || framesPerSecond <= 0 || _frames.isEmpty) {
      throw ArgumentError('A groom cache requires frames and a positive rate.');
    }
    final length = _frames.first.length;
    if (length == 0 ||
        length % 3 != 0 ||
        _frames.any(
          (frame) => frame.length != length || frame.any((v) => !v.isFinite),
        )) {
      throw ArgumentError('Groom cache frames require identical xyz topology.');
    }
  }

  final double framesPerSecond;
  final bool loop;
  final List<Float32List> _frames;

  Float32List sample(double seconds, {Float32List? result}) {
    if (!seconds.isFinite) throw ArgumentError.value(seconds, 'seconds');
    final last = _frames.length - 1;
    final position = seconds * framesPerSecond;
    final frame = loop ? position % _frames.length : position.clamp(0, last);
    final start = frame.floor();
    final end = loop
        ? (start + 1) % _frames.length
        : (start < last ? start + 1 : last);
    final weight = frame - start;
    final a = _frames[start], b = _frames[end];
    final out = result ?? Float32List(a.length);
    if (out.length != a.length) {
      throw ArgumentError('The destination size must match the cache frame.');
    }
    for (var i = 0; i < a.length; i++) {
      out[i] = a[i] + (b[i] - a[i]) * weight;
    }
    return out;
  }
}

/// Baked attachment for a groom asset and a particular skinned mesh layout.
///
/// Share one binding across instances of the same mesh and joint layout.
/// If the mesh is reimported, use [matchesSurface] to check its topology
/// before reusing the binding. Changes to joint indices or weights also
/// require a new binding, even when the topology matches.
final class GroomBinding {
  factory GroomBinding.prepare({
    required GroomAsset asset,
    required List<int> triangles,
    required List<Vector3> barycentrics,
    required Uint32List surfaceTriangles,
    required Uint16List surfaceJointIndices,
    required Float32List surfaceJointWeights,
  }) {
    final skin = asset.bindRoots(
      triangles: triangles,
      barycentrics: barycentrics,
      surfaceTriangles: surfaceTriangles,
      surfaceJointIndices: surfaceJointIndices,
      surfaceJointWeights: surfaceJointWeights,
    );
    return GroomBinding._(
      asset,
      Uint32List.fromList(surfaceTriangles),
      surfaceJointIndices.length ~/ 4,
      GroomSkinWeights(
        skin.indices.asUnmodifiableView(),
        skin.weights.asUnmodifiableView(),
      ),
    );
  }

  GroomBinding._(
    this.asset,
    this._surfaceTriangles,
    this._surfaceVertexCount,
    this.skinWeights,
  );

  final GroomAsset asset;
  final GroomSkinWeights skinWeights;
  final Uint32List _surfaceTriangles;
  final int _surfaceVertexCount;

  /// Checks the exact index stream and vertex count used during preparation.
  bool matchesSurface(Uint32List triangles, {required int vertexCount}) {
    if (vertexCount != _surfaceVertexCount ||
        triangles.length != _surfaceTriangles.length) {
      return false;
    }
    for (var i = 0; i < triangles.length; i++) {
      if (triangles[i] != _surfaceTriangles[i]) return false;
    }
    return true;
  }
}
