import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// How a point cloud's colors relate to the renderer's linear HDR pipeline.
/// {@category Point clouds}
enum PointColorSpace {
  /// Colors are sRGB encoded, as scans and photogrammetry store them. The
  /// renderer decodes them to linear.
  displayReferred,

  /// Colors are already linear; no decode is applied.
  linear,
}

/// A run of points drawn together, with the bounds that cull it.
/// {@category Point clouds}
class PointChunk {
  /// Creates a chunk of [count] points starting at [start].
  PointChunk({required this.start, required this.count, required this.bounds})
    : center = (bounds.min + bounds.max) * 0.5,
      radius = (bounds.max - bounds.min).length * 0.5;

  /// The index of the chunk's first point.
  final int start;

  /// How many points the chunk holds.
  final int count;

  /// The local bounds of the chunk's points.
  final vm.Aabb3 bounds;

  /// The center of [bounds].
  final vm.Vector3 center;

  /// The radius of the sphere around [bounds].
  final double radius;
}

/// Floats per point in [PointCloud]'s packed store, `x, y, z` then the color
/// as `r * 65536 + g * 256 + b`.
const int kPointFloats = 4;

/// The default number of points in a chunk.
const int kDefaultPointChunkSize = 65536;

/// A set of points, each a position and an optional color, organized for
/// drawing through a `PointsComponent`.
///
/// Build one with [PointCloud.organized] (or [organize], which works off the
/// calling thread) to sort the points into spatially compact chunks, each in
/// random order. The renderer then culls chunks outside the view and draws
/// any prefix of a chunk as an even sample of it, which is how a cloud far
/// larger than its point budget still draws whole. [PointCloud.fromArrays]
/// keeps the caller's order and suits small sets.
///
/// Positions are 32-bit floats, so a cloud far from its origin loses
/// precision. Subtract a common offset first; the loaders in `scene_formats`
/// do, and report it.
/// {@category Point clouds}
class PointCloud {
  PointCloud._(
    this._packed,
    this.count,
    this.hasColors,
    this.colorSpace,
    this.chunks,
    this.sourceIndices,
    this.isOrganized,
  ) : bounds = _unionOf(chunks);

  /// Wraps [positions] (`x, y, z` per point) and optional 8-bit [colors]
  /// (`r, g, b` per point) in the order given, split into chunks of
  /// [chunkSize] points.
  ///
  /// The points are not reordered, so the renderer can cull a chunk but
  /// cannot thin one evenly. Use [PointCloud.organized] for a cloud larger
  /// than its point budget.
  factory PointCloud.fromArrays({
    required Float32List positions,
    Uint8List? colors,
    PointColorSpace colorSpace = PointColorSpace.displayReferred,
    int chunkSize = kDefaultPointChunkSize,
  }) {
    final count = _checkArrays(positions, colors);
    final packed = _pack(positions, colors, count);
    return PointCloud._(
      packed,
      count,
      colors != null,
      colorSpace,
      _chunksOf(packed, count, chunkSize),
      null,
      false,
    );
  }

  /// Like [PointCloud.fromArrays], sorting the points into spatially compact
  /// chunks and shuffling each, on the calling thread.
  ///
  /// [keepSourceIndices] records each point's index in the arrays given, as
  /// [sourceIndices], at four bytes a point.
  factory PointCloud.organized({
    required Float32List positions,
    Uint8List? colors,
    PointColorSpace colorSpace = PointColorSpace.displayReferred,
    int chunkSize = kDefaultPointChunkSize,
    bool keepSourceIndices = false,
  }) => PointCloud.fromOrganized(
    organizePoints(
      positions,
      colors,
      chunkSize: chunkSize,
      keepSourceIndices: keepSourceIndices,
    ),
    colorSpace: colorSpace,
  );

  /// Wraps the output of [organizePoints]. Takes the organizer's record, so
  /// it is not application API.
  @internal
  factory PointCloud.fromOrganized(
    OrganizedPoints organized, {
    PointColorSpace colorSpace = PointColorSpace.displayReferred,
  }) => PointCloud._(
    organized.packed,
    organized.count,
    organized.hasColors,
    colorSpace,
    _chunksOf(organized.packed, organized.count, organized.chunkSize),
    organized.sourceIndices,
    true,
  );

  /// Like [PointCloud.organized], doing the work on a background isolate
  /// where the platform has one.
  static Future<PointCloud> organize({
    required Float32List positions,
    Uint8List? colors,
    PointColorSpace colorSpace = PointColorSpace.displayReferred,
    int chunkSize = kDefaultPointChunkSize,
    bool keepSourceIndices = false,
  }) async {
    _checkArrays(positions, colors);
    final organized = await compute(_organizeForIsolate, (
      positions: positions,
      colors: colors,
      chunkSize: chunkSize,
      keepSourceIndices: keepSourceIndices,
    ), debugLabel: 'organizePoints');
    return PointCloud.fromOrganized(organized, colorSpace: colorSpace);
  }

  final Float32List _packed;

  /// The number of points.
  final int count;

  /// Whether the points carry colors. A cloud without them draws in the
  /// material's color.
  final bool hasColors;

  /// How the colors map into the linear HDR pipeline.
  final PointColorSpace colorSpace;

  /// The chunks the points are split into, in draw order.
  final List<PointChunk> chunks;

  /// Each point's index in the arrays the cloud was organized from, when it
  /// was asked to keep them.
  final Uint32List? sourceIndices;

  /// Whether each chunk is in random order, so a prefix of it is an even
  /// sample.
  final bool isOrganized;

  /// The local bounds of every point, or null for an empty cloud.
  final vm.Aabb3? bounds;

  /// The interleaved store the renderer uploads, [kPointFloats] per point.
  @internal
  Float32List get packed => _packed;

  /// The local position of point [index].
  vm.Vector3 positionAt(int index) {
    RangeError.checkValidIndex(index, this, 'index', count);
    final o = index * kPointFloats;
    return vm.Vector3(_packed[o], _packed[o + 1], _packed[o + 2]);
  }

  /// The color of point [index] as `0xRRGGBB`, white when the cloud has no
  /// colors.
  int colorAt(int index) {
    RangeError.checkValidIndex(index, this, 'index', count);
    if (!hasColors) return 0xFFFFFF;
    return _packed[index * kPointFloats + 3].toInt();
  }

  static int _checkArrays(Float32List positions, Uint8List? colors) {
    if (positions.length % 3 != 0) {
      throw ArgumentError.value(
        positions.length,
        'positions',
        'must hold three floats per point',
      );
    }
    final count = positions.length ~/ 3;
    if (colors != null && colors.length != count * 3) {
      throw ArgumentError.value(
        colors.length,
        'colors',
        'must hold three bytes per point (${count * 3})',
      );
    }
    return count;
  }

  static vm.Aabb3? _unionOf(List<PointChunk> chunks) {
    if (chunks.isEmpty) return null;
    final bounds = vm.Aabb3.copy(chunks.first.bounds);
    for (final chunk in chunks.skip(1)) {
      bounds.hull(chunk.bounds);
    }
    return bounds;
  }
}

/// Points sorted into chunks, as [organizePoints] returns them.
@internal
typedef OrganizedPoints = ({
  Float32List packed,
  int count,
  bool hasColors,
  int chunkSize,
  Uint32List? sourceIndices,
});

OrganizedPoints _organizeForIsolate(
  ({
    Float32List positions,
    Uint8List? colors,
    int chunkSize,
    bool keepSourceIndices,
  })
  args,
) => organizePoints(
  args.positions,
  args.colors,
  chunkSize: args.chunkSize,
  keepSourceIndices: args.keepSourceIndices,
);

Float32List _pack(Float32List positions, Uint8List? colors, int count) {
  final packed = Float32List(count * kPointFloats);
  for (var i = 0; i < count; i++) {
    final s = i * 3, d = i * kPointFloats;
    packed[d] = positions[s];
    packed[d + 1] = positions[s + 1];
    packed[d + 2] = positions[s + 2];
    packed[d + 3] = colors == null
        ? 16777215.0
        : (colors[s] * 65536 + colors[s + 1] * 256 + colors[s + 2]).toDouble();
  }
  return packed;
}

List<PointChunk> _chunksOf(Float32List packed, int count, int chunkSize) {
  if (chunkSize <= 0) {
    throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
  }
  final chunks = <PointChunk>[];
  for (var start = 0; start < count; start += chunkSize) {
    final end = math.min(start + chunkSize, count);
    var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
    var maxX = double.negativeInfinity,
        maxY = double.negativeInfinity,
        maxZ = double.negativeInfinity;
    for (var i = start; i < end; i++) {
      final o = i * kPointFloats;
      final x = packed[o], y = packed[o + 1], z = packed[o + 2];
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (z < minZ) minZ = z;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
      if (z > maxZ) maxZ = z;
    }
    chunks.add(
      PointChunk(
        start: start,
        count: end - start,
        bounds: vm.Aabb3.minMax(
          vm.Vector3(minX, minY, minZ),
          vm.Vector3(maxX, maxY, maxZ),
        ),
      ),
    );
  }
  return chunks;
}

/// Sorts points along a Morton curve, so each run of [chunkSize] is spatially
/// compact, then shuffles each run, so any prefix of it samples it evenly.
///
/// Pure and deterministic, so it can run on a background isolate and gives
/// the same order on every platform.
@internal
OrganizedPoints organizePoints(
  Float32List positions,
  Uint8List? colors, {
  int chunkSize = kDefaultPointChunkSize,
  bool keepSourceIndices = false,
}) {
  if (chunkSize <= 0) {
    throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
  }
  final count = positions.length ~/ 3;
  var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
  var maxX = double.negativeInfinity,
      maxY = double.negativeInfinity,
      maxZ = double.negativeInfinity;
  for (var i = 0; i < count; i++) {
    final o = i * 3;
    final x = positions[o], y = positions[o + 1], z = positions[o + 2];
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (z < minZ) minZ = z;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
    if (z > maxZ) maxZ = z;
  }
  // One scale for all three axes, so cells are cubes and a chunk is as wide
  // as it is tall.
  final extent = math.max(maxX - minX, math.max(maxY - minY, maxZ - minZ));
  final scale = extent > 0 ? 1023.0 / extent : 0.0;

  // A 30-bit Morton code per point, ten bits an axis.
  final codes = Uint32List(count);
  for (var i = 0; i < count; i++) {
    final o = i * 3;
    codes[i] =
        _spread10(((positions[o] - minX) * scale).toInt()) |
        (_spread10(((positions[o + 1] - minY) * scale).toInt()) << 1) |
        (_spread10(((positions[o + 2] - minZ) * scale).toInt()) << 2);
  }

  // Radix sort the indices by code, three passes of ten bits.
  var order = Uint32List(count);
  for (var i = 0; i < count; i++) {
    order[i] = i;
  }
  var scratch = Uint32List(count);
  final histogram = Uint32List(1024);
  for (var shift = 0; shift < 30; shift += 10) {
    histogram.fillRange(0, 1024, 0);
    for (var i = 0; i < count; i++) {
      histogram[(codes[i] >> shift) & 1023]++;
    }
    var sum = 0;
    for (var b = 0; b < 1024; b++) {
      final n = histogram[b];
      histogram[b] = sum;
      sum += n;
    }
    for (var i = 0; i < count; i++) {
      final index = order[i];
      scratch[histogram[(codes[index] >> shift) & 1023]++] = index;
    }
    final swap = order;
    order = scratch;
    scratch = swap;
  }

  // Shuffle each chunk's run of the order.
  var seed = 0x9E3779B9;
  for (var start = 0; start < count; start += chunkSize) {
    final end = math.min(start + chunkSize, count);
    for (var i = end - 1; i > start; i--) {
      // A linear congruential step whose product stays under 2^53, so it is
      // the same on the web as on the VM.
      seed = (seed * 1664525 + 1013904223) % 4294967296;
      // The low bits of such a step repeat quickly, so drop them.
      final j = start + (seed ~/ 256) % (i - start + 1);
      final swap = order[i];
      order[i] = order[j];
      order[j] = swap;
    }
  }

  final packed = Float32List(count * kPointFloats);
  for (var i = 0; i < count; i++) {
    final s = order[i] * 3, d = i * kPointFloats;
    packed[d] = positions[s];
    packed[d + 1] = positions[s + 1];
    packed[d + 2] = positions[s + 2];
    packed[d + 3] = colors == null
        ? 16777215.0
        : (colors[s] * 65536 + colors[s + 1] * 256 + colors[s + 2]).toDouble();
  }
  return (
    packed: packed,
    count: count,
    hasColors: colors != null,
    chunkSize: chunkSize,
    sourceIndices: keepSourceIndices ? order : null,
  );
}

// Spreads the low ten bits of [v] so two zero bits follow each.
int _spread10(int v) {
  var x = v.clamp(0, 1023);
  x = (x | (x << 16)) & 0x030000FF;
  x = (x | (x << 8)) & 0x0300F00F;
  x = (x | (x << 4)) & 0x030C30C3;
  x = (x | (x << 2)) & 0x09249249;
  return x;
}
