import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' show IndexType;
import 'package:vector_math/vector_math.dart';

import 'geometry.dart';
import 'mesh_data.dart';
import 'mesh_geometry.dart';

/// Coordinate space of the supplied strand radii.
enum StrandRadiusSpace {
  /// Radii scale with the model and skin transforms.
  object,

  /// Radii are already in world units, independent of node scale.
  world,
}

/// Retain [fraction] of the strands at or beyond [distance] world units
/// from the node origin. Successive levels must retain smaller subsets.
final class StrandLod {
  const StrandLod({required this.distance, required this.fraction});

  final double distance;
  final double fraction;
}

/// Indexed strands authored as packed centerlines. Pair with a .fmat that
/// declares `strand_ribbons: true` to expand the strands on the GPU.
///
/// The renderer still rasterizes triangles. The API owns the corner and index
/// buffers so a groom supplies one sample per centerline point. Zero-radius
/// tips use a single corner. The centerline is in object space.
abstract interface class StrandGeometry implements Geometry {
  factory StrandGeometry.fromArrays({
    required Uint32List offsets,
    required Float32List positions,
    required Float32List radii,
    Float32List? coordinates,
    StrandRadiusSpace radiusSpace = StrandRadiusSpace.object,
    Float32List? normals,
    Float32List? tangents,
    Float32List? colors,
    Uint16List? jointIndices,
    Float32List? jointWeights,
    Map<String, MeshAttributeData> attributes = const {},
    Aabb3? posedBounds,
    List<StrandLod> lod = const [],
    bool adjustableDensity = false,
    int opacitySampleLimit = 0,
  }) {
    RangeError.checkNotNegative(opacitySampleLimit, 'opacitySampleLimit');
    if (positions.length % 3 != 0 || offsets.length < 2) {
      throw ArgumentError('Strands require xyz positions and curve offsets.');
    }
    final count = positions.length ~/ 3;
    if (offsets.first != 0 || offsets.last != count) {
      throw ArgumentError('Offsets must span every centerline point.');
    }
    for (var curve = 1; curve < offsets.length; curve++) {
      if (offsets[curve] < offsets[curve - 1] + 2 || offsets[curve] > count) {
        throw ArgumentError('Each strand must have at least two points.');
      }
    }
    if ((jointIndices == null) != (jointWeights == null)) {
      throw ArgumentError('Supply both joint indices and joint weights.');
    }
    void check(String name, List<num>? values, int components) {
      if (values != null &&
          (values.length != count * components ||
              values.any((value) => !value.isFinite))) {
        throw ArgumentError('Invalid per-point stream: $name.');
      }
    }

    check('positions', positions, 3);
    check('radii', radii, 1);
    check('coordinates', coordinates, 1);
    check('normals', normals, 3);
    check('tangents', tangents, 3);
    check('colors', colors, 4);
    check('jointIndices', jointIndices, 4);
    check('jointWeights', jointWeights, 4);
    if (radii.any((radius) => radius < 0)) {
      throw ArgumentError('Strand radii must be nonnegative.');
    }
    for (final entry in attributes.entries) {
      if (entry.value.components < 1 || entry.value.components > 4) {
        throw ArgumentError('Invalid attribute width: ${entry.key}.');
      }
      check(entry.key, entry.value.data, entry.value.components);
    }

    var previousDistance = 0.0;
    var previousFraction = 1.0;
    for (final level in lod) {
      if (!level.distance.isFinite ||
          level.distance <= previousDistance ||
          !level.fraction.isFinite ||
          level.fraction <= 0 ||
          level.fraction >= previousFraction) {
        throw ArgumentError(
          'Strand LOD requires increasing distances and decreasing positive fractions.',
        );
      }
      previousDistance = level.distance;
      previousFraction = level.fraction;
    }

    final expanded = _StrandCorners(
      offsets,
      positions,
      radii,
      coordinates,
      normals,
      tangents,
      colors,
      attributes,
      lod,
      adjustableDensity,
      radiusSpace,
    );
    final StrandGeometry geometry;
    final samples = opacitySampleLimit == 0
        ? null
        : StrandOpacitySamples._(
            offsets,
            positions,
            radii,
            radiusSpace,
            jointIndices,
            jointWeights,
            opacitySampleLimit,
          );
    final curves = offsets.length - 1;
    if (jointIndices != null && jointWeights != null) {
      geometry = _SkinnedStrands(
        curves,
        count,
        expanded,
        jointIndices,
        jointWeights,
        posedBounds,
        samples,
      );
    } else {
      geometry = _RigidStrands(curves, count, expanded, samples);
    }
    for (final entry in expanded.attributes.entries) {
      geometry.setCustomAttribute(
        entry.key,
        entry.value.data,
        components: entry.value.components,
      );
    }
    return geometry;
  }

  /// Sparse centerlines retained for the optional posed opacity pass.
  StrandOpacitySamples? get opacitySamples;

  /// Number of curves in the groom.
  int get strandCount;

  /// Number of authored centerline samples, before ribbon expansion.
  int get pointCount;

  /// Index count for a stable prefix with the requested number of curves.
  /// Requires `adjustableDensity: true` or at least one configured LOD.
  int indexCountForStrands(int count);

  /// Whether this geometry can give the renderer a shorter index range.
  bool get hasDistanceLod;

  /// Index count for a distance measured from this geometry's node origin.
  /// Null means the complete groom.
  int? indexCountForDistance(double distance);
}

mixin _StrandDistanceLod {
  late final List<({double distance, int indices})> _levels;
  late final Uint32List? _densityPrefix;

  int indexCountForStrands(int count) {
    final prefix = _densityPrefix;
    if (prefix == null) {
      throw StateError('Create the geometry with adjustableDensity enabled.');
    }
    RangeError.checkValidIndex(count, prefix, 'count');
    return prefix[count];
  }

  bool get hasDistanceLod => _levels.isNotEmpty;

  int? indexCountForDistance(double distance) {
    for (var i = _levels.length - 1; i >= 0; i--) {
      final level = _levels[i];
      if (distance >= level.distance) return level.indices;
    }
    return null;
  }
}

class _RigidStrands extends MeshGeometry
    with _StrandDistanceLod
    implements StrandGeometry {
  _RigidStrands(
    this.strandCount,
    this.pointCount,
    _StrandCorners mesh,
    this.opacitySamples,
  ) : super.fromArrays(
        positions: mesh.positions,
        normals: mesh.normals,
        tangents: mesh.tangents,
        texCoords: mesh.uv,
        texCoords1: mesh.radius,
        colors: mesh.colors,
        indices: mesh.indices,
        bounds: mesh.bounds,
      ) {
    _levels = mesh.levels;
    _densityPrefix = mesh.densityPrefix;
  }

  @override
  final int strandCount, pointCount;

  @override
  final StrandOpacitySamples? opacitySamples;
}

class _SkinnedStrands extends SkinnedGeometry
    with _StrandDistanceLod
    implements StrandGeometry {
  _SkinnedStrands(
    this.strandCount,
    this.pointCount,
    _StrandCorners mesh,
    Uint16List joints,
    Float32List weights,
    Aabb3? posedBounds,
    this.opacitySamples,
  ) {
    _levels = mesh.levels;
    _densityPrefix = mesh.densityPrefix;
    final packed = Float32List(mesh.points.length * 26);
    for (var i = 0; i < mesh.points.length; i++) {
      final base = i * 26;
      packed.setRange(base, base + 3, mesh.positions, i * 3);
      packed.setRange(base + 3, base + 6, mesh.normals, i * 3);
      packed.setRange(base + 6, base + 8, mesh.uv, i * 2);
      packed.setRange(base + 8, base + 10, mesh.radius, i * 2);
      packed.setRange(base + 10, base + 14, mesh.colors, i * 4);
      packed.setRange(base + 14, base + 18, mesh.tangents, i * 4);
      final point = mesh.points[i] * 4;
      for (var j = 0; j < 4; j++) {
        packed[base + 18 + j] = joints[point + j].toDouble();
        packed[base + 22 + j] = weights[point + j];
      }
    }
    uploadVertexData(
      packed,
      mesh.points.length,
      mesh.indices,
      indexType: IndexType.int32,
    );
    if (posedBounds != null) {
      final center = (posedBounds.min + posedBounds.max) * .5;
      setLocalBounds(
        posedBounds,
        Sphere.centerRadius(center, (posedBounds.max - center).length),
      );
    }
  }

  @override
  final int strandCount, pointCount;

  @override
  final StrandOpacitySamples? opacitySamples;
}

/// A distributed subset of the authored curves for coarse coat shadows.
final class StrandOpacitySamples {
  /// Samples already-validated rigid centerlines for an opacity atlas.
  static StrandOpacitySamples sampleRigid(
    Uint32List offsets,
    Float32List positions,
    Float32List radii, {
    required StrandRadiusSpace radiusSpace,
    required int limit,
  }) => StrandOpacitySamples._(
    offsets,
    positions,
    radii,
    radiusSpace,
    null,
    null,
    limit,
  );

  StrandOpacitySamples._(
    Uint32List sourceOffsets,
    Float32List sourcePositions,
    Float32List sourceRadii,
    this.radiusSpace,
    Uint16List? sourceJoints,
    Float32List? sourceWeights,
    int limit,
  ) {
    final curves = sourceOffsets.length - 1;
    final step = (curves / limit).ceil();
    final count = (curves / step).ceil();
    populationScale = curves / count;
    offsets = Uint32List(count + 1);
    var points = 0;
    for (var i = 0; i < count; i++) {
      final curve = i * step;
      points += sourceOffsets[curve + 1] - sourceOffsets[curve];
      offsets[i + 1] = points;
    }
    positions = Float32List(points * 3);
    radii = Float32List(points);
    joints = sourceJoints == null ? null : Uint16List(points * 4);
    weights = sourceWeights == null ? null : Float32List(points * 4);
    for (var i = 0; i < count; i++) {
      final dst = offsets[i], end = offsets[i + 1];
      final src = sourceOffsets[i * step];
      positions.setRange(dst * 3, end * 3, sourcePositions, src * 3);
      radii.setRange(dst, end, sourceRadii, src);
      if (sourceJoints != null && sourceWeights != null) {
        joints!.setRange(dst * 4, end * 4, sourceJoints, src * 4);
        weights!.setRange(dst * 4, end * 4, sourceWeights, src * 4);
      }
    }
  }

  /// Copies a sparse sample set so a caller can deform its positions while
  /// preserving its original population and radius units.
  StrandOpacitySamples.copy(StrandOpacitySamples source)
    : radiusSpace = source.radiusSpace,
      offsets = Uint32List.fromList(source.offsets),
      positions = Float32List.fromList(source.positions),
      radii = Float32List.fromList(source.radii),
      joints = source.joints == null
          ? null
          : Uint16List.fromList(source.joints!),
      weights = source.weights == null
          ? null
          : Float32List.fromList(source.weights!),
      populationScale = source.populationScale;

  final StrandRadiusSpace radiusSpace;
  late final Uint32List offsets;
  late final Float32List positions, radii;
  late final Uint16List? joints;
  late final Float32List? weights;
  late final double populationScale;
}

class _StrandCorners {
  _StrandCorners(
    Uint32List offsets,
    Float32List source,
    Float32List widths,
    Float32List? coordinates,
    Float32List? sourceNormals,
    Float32List? sourceTangents,
    Float32List? sourceColors,
    Map<String, MeshAttributeData> custom,
    List<StrandLod> lod,
    bool adjustableDensity,
    StrandRadiusSpace radiusSpace,
  ) {
    final count = widths.length;
    final starts = Uint32List(count);
    var corners = 0;
    var indexCount = 0;
    final indexStarts = Uint32List(offsets.length);
    for (var strand = 0; strand < offsets.length - 1; strand++) {
      indexStarts[strand] = indexCount;
      for (var p = offsets[strand]; p < offsets[strand + 1]; p++) {
        starts[p] = corners;
        final tip = p == offsets[strand + 1] - 1 && widths[p] == 0;
        corners += tip ? 1 : 2;
        if (p > offsets[strand]) indexCount += tip ? 3 : 6;
      }
    }
    indexStarts.last = indexCount;
    points = Uint32List(corners);
    positions = Float32List(corners * 3);
    normals = Float32List(corners * 3);
    tangents = Float32List(corners * 4);
    uv = Float32List(corners * 2);
    radius = Float32List(corners * 2);
    colors = Float32List(corners * 4);
    indices = Uint32List(indexCount);
    attributes = {
      for (final entry in custom.entries)
        entry.key: MeshAttributeData(
          Float32List(corners * entry.value.components),
          components: entry.value.components,
        ),
    };
    final boundsMin = Vector3.all(double.infinity);
    final boundsMax = Vector3.all(double.negativeInfinity);
    final axis = Vector3.zero();
    var index = 0;
    for (var strand = 0; strand < offsets.length - 1; strand++) {
      final start = offsets[strand], end = offsets[strand + 1];
      for (var p = start; p < end; p++) {
        final xyz = p * 3;
        final corner = starts[p];
        final tip = p == end - 1 && widths[p] == 0;
        if (sourceTangents == null) {
          final a = 3 * math.max(start, p - 1).toInt();
          final b = 3 * math.min(end - 1, p + 1).toInt();
          axis.setValues(
            source[b] - source[a],
            source[b + 1] - source[a + 1],
            source[b + 2] - source[a + 2],
          );
        } else {
          axis.setValues(
            sourceTangents[xyz],
            sourceTangents[xyz + 1],
            sourceTangents[xyz + 2],
          );
        }
        if (axis.length2 < 1e-14) axis.setValues(0, 1, 0);
        axis.normalize();
        for (var component = 0; component < 3; component++) {
          final x = source[xyz + component];
          boundsMin[component] = math.min(boundsMin[component], x - widths[p]);
          boundsMax[component] = math.max(boundsMax[component], x + widths[p]);
        }
        for (var side = 0; side < (tip ? 1 : 2); side++) {
          final v = corner + side;
          points[v] = p;
          positions.setRange(v * 3, v * 3 + 3, source, xyz);
          for (var c = 0; c < 3; c++) {
            normals[v * 3 + c] = sourceNormals?[xyz + c] ?? (c == 1 ? 1 : 0);
          }
          axis.copyIntoArray(tangents, v * 4);
          tangents[v * 4 + 3] = 1;
          uv[v * 2] = tip ? .5 : side.toDouble();
          uv[v * 2 + 1] = coordinates?[p] ?? (p - start) / (end - start - 1);
          radius[v * 2] = widths[p];
          radius[v * 2 + 1] = radiusSpace == StrandRadiusSpace.world ? 1 : 0;
          for (var c = 0; c < 4; c++) {
            colors[v * 4 + c] = sourceColors?[p * 4 + c] ?? 1;
          }
          for (final entry in custom.entries) {
            final width = entry.value.components;
            attributes[entry.key]!.data.setRange(
              v * width,
              (v + 1) * width,
              entry.value.data,
              p * width,
            );
          }
        }
        if (p > start) {
          final a = starts[p - 1];
          indices[index++] = a;
          indices[index++] = a + 1;
          indices[index++] = corner;
          if (!tip) {
            indices[index++] = a + 1;
            indices[index++] = corner + 1;
            indices[index++] = corner;
          }
        }
      }
    }
    bounds = Aabb3.minMax(boundsMin, boundsMax);
    levels = [];
    if (lod.isNotEmpty || adjustableDensity) {
      // Draw a stable, distributed prefix at every distance. Only the index
      // buffer changes order; vertex streams and skin weights stay in place.
      final strands = offsets.length - 1;
      final keys = List<int>.generate(strands, _lodKey);
      final order = List<int>.generate(strands, (strand) => strand)
        ..sort((a, b) => keys[a].compareTo(keys[b]));
      final original = Uint32List.fromList(indices);
      final prefix = Uint32List(strands + 1);
      densityPrefix = prefix;
      for (var rank = 0; rank < strands; rank++) {
        final strand = order[rank];
        final start = indexStarts[strand];
        final end = prefix[rank] + indexStarts[strand + 1] - start;
        indices.setRange(prefix[rank], end, original, start);
        prefix[rank + 1] = end;
      }
      for (final level in lod) {
        final retained = math.max(1, (level.fraction * strands).floor());
        levels.add((distance: level.distance, indices: prefix[retained]));
      }
    }
  }

  Uint32List? densityPrefix;
  late final Uint32List points, indices;
  late final Float32List positions, normals, tangents, uv, radius, colors;
  late final Map<String, MeshAttributeData> attributes;
  late final Aabb3 bounds;
  late final List<({double distance, int indices})> levels;
}

// A bit-reversed index puts evenly spaced curves near the front when the
// source uses a spatially ordered emission sequence.
int _lodKey(int value) {
  var key = 0;
  for (var bit = 0; bit < 32; bit++) {
    key = (key << 1) | ((value >>> bit) & 1);
  }
  return key;
}
