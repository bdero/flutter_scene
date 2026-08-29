/// The terrain data model, a sparse grid of square regions on the XZ plane.
///
/// CPU data is the source of truth; GPU textures, normal maps, and colliders
/// are derived from it through the dirty rects each edit records. All
/// coordinates here are terrain-local (the owning node's transform places the
/// terrain in the world).
///
/// Regions share their border samples. A sample on the seam between regions
/// exists in each of them, and the sample-level writers keep every copy in
/// step, so consumers never see a cracked border.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/terrain/terrain_control.dart';

/// Integer floor division, correct for negative [a]. No bitwise complement,
/// which is unsigned on the web.
int _floorDiv(int a, int b) => a >= 0 ? a ~/ b : -((b - 1 - a) ~/ b);

/// A region's coordinate on the terrain's region grid.
/// {@category Terrain}
class TerrainRegionCoord {
  /// Creates a coordinate.
  const TerrainRegionCoord(this.x, this.z);

  /// Grid position along X.
  final int x;

  /// Grid position along Z.
  final int z;

  @override
  bool operator ==(Object other) =>
      other is TerrainRegionCoord && other.x == x && other.z == z;

  @override
  int get hashCode => Object.hash(x, z);

  @override
  String toString() => 'TerrainRegionCoord($x, $z)';
}

/// An inclusive rectangle of sample indices.
/// {@category Terrain}
class TerrainRect {
  /// Creates a rectangle spanning [minX]..[maxX] and [minZ]..[maxZ].
  const TerrainRect(this.minX, this.minZ, this.maxX, this.maxZ);

  /// The smallest X index.
  final int minX;

  /// The smallest Z index.
  final int minZ;

  /// The largest X index.
  final int maxX;

  /// The largest Z index.
  final int maxZ;

  /// Whether the rectangle covers no samples.
  bool get isEmpty => maxX < minX || maxZ < minZ;

  /// Samples along X.
  int get width => maxX - minX + 1;

  /// Samples along Z.
  int get height => maxZ - minZ + 1;

  /// The smallest rectangle covering this one and [other].
  TerrainRect union(TerrainRect other) {
    if (isEmpty) return other;
    if (other.isEmpty) return this;
    return TerrainRect(
      math.min(minX, other.minX),
      math.min(minZ, other.minZ),
      math.max(maxX, other.maxX),
      math.max(maxZ, other.maxZ),
    );
  }

  /// This rectangle clamped to [other].
  TerrainRect intersect(TerrainRect other) => TerrainRect(
    math.max(minX, other.minX),
    math.max(minZ, other.minZ),
    math.min(maxX, other.maxX),
    math.min(maxZ, other.maxZ),
  );

  /// This rectangle grown by [amount] samples on every side.
  TerrainRect inflate(int amount) =>
      TerrainRect(minX - amount, minZ - amount, maxX + amount, maxZ + amount);

  @override
  bool operator ==(Object other) =>
      other is TerrainRect &&
      other.minX == minX &&
      other.minZ == minZ &&
      other.maxX == maxX &&
      other.maxZ == maxZ;

  @override
  int get hashCode => Object.hash(minX, minZ, maxX, maxZ);

  @override
  String toString() => 'TerrainRect($minX, $minZ)..($maxX, $maxZ)';
}

/// One square region of terrain samples.
///
/// Owned by a [TerrainData]; edits go through the store's writers so seams
/// and dirty tracking stay correct. Reading the arrays directly is fine.
/// {@category Terrain}
class TerrainRegion {
  TerrainRegion._(this.coord, this.resolution)
    : heights = Float32List(resolution * resolution),
      control = Uint32List(resolution * resolution) {
    control.fillRange(0, control.length, kDefaultControl);
  }

  TerrainRegion._fromData(
    this.coord,
    this.resolution,
    this.heights,
    this.control,
  );

  /// Where this region sits on the region grid.
  final TerrainRegionCoord coord;

  /// Samples per side.
  final int resolution;

  /// Height samples, row-major with X advancing fastest.
  final Float32List heights;

  /// Control samples, packed as `terrain_control.dart` describes.
  final Uint32List control;

  double _minHeight = 0;
  double _maxHeight = 0;
  bool _boundsValid = true;

  /// The smallest height in the region.
  double get minHeight {
    _updateBounds();
    return _minHeight;
  }

  /// The largest height in the region.
  double get maxHeight {
    _updateBounds();
    return _maxHeight;
  }

  void _updateBounds() {
    if (_boundsValid) return;
    var lo = double.infinity;
    var hi = double.negativeInfinity;
    for (final h in heights) {
      if (h < lo) lo = h;
      if (h > hi) hi = h;
    }
    _minHeight = lo;
    _maxHeight = hi;
    _boundsValid = true;
  }

  /// The height samples as packed little-endian 32-bit floats.
  Uint8List heightsToBytes() =>
      Uint8List.fromList(heights.buffer.asUint8List(0, heights.lengthInBytes));

  /// The control samples as packed little-endian 32-bit values.
  Uint8List controlToBytes() =>
      Uint8List.fromList(control.buffer.asUint8List(0, control.lengthInBytes));
}

/// A ray hit on terrain.
/// {@category Terrain}
class TerrainRaycastHit {
  /// Creates a hit.
  const TerrainRaycastHit(this.position, this.distance);

  /// Where the ray met the ground, in terrain-local space.
  final Vector3 position;

  /// How far along the ray the hit lies.
  final double distance;
}

/// The sparse region store behind a terrain.
/// {@category Terrain}
class TerrainData {
  /// Creates an empty store.
  ///
  /// [regionSize] is each region's world extent along X and Z. [resolution]
  /// is samples per region side and must be a power of two plus one, so
  /// region seams share a sample row and quadtree levels divide evenly.
  TerrainData({this.regionSize = 256.0, this.resolution = 513})
    : assert(
        resolution >= 3 && ((resolution - 1) & (resolution - 2)) == 0,
        'resolution must be a power of two plus one',
      ) {
    _span = resolution - 1;
  }

  /// Each region's world extent along X and Z.
  final double regionSize;

  /// Samples per region side.
  final int resolution;

  late final int _span;

  /// World distance between neighboring samples.
  double get sampleSpacing => regionSize / _span;

  final Map<TerrainRegionCoord, TerrainRegion> _regions = {};
  final Map<TerrainRegionCoord, TerrainRect> _dirty = {};

  /// Bumped on every edit, so derived systems can cheaply notice change.
  int revision = 0;

  TerrainRegion? _cachedRegion;

  /// Every region in the store, in no particular order.
  Iterable<TerrainRegion> get regions => _regions.values;

  /// The coordinates of every region in the store.
  Iterable<TerrainRegionCoord> get regionCoords => _regions.keys;

  /// The region at [coord], or null when none exists.
  TerrainRegion? region(TerrainRegionCoord coord) {
    final cached = _cachedRegion;
    if (cached != null && cached.coord == coord) return cached;
    final found = _regions[coord];
    if (found != null) _cachedRegion = found;
    return found;
  }

  /// Adds an empty region at [coord] and returns it, or returns the one
  /// already there.
  TerrainRegion addRegion(TerrainRegionCoord coord) {
    final existing = _regions[coord];
    if (existing != null) return existing;
    final created = TerrainRegion._(coord, resolution);
    _regions[coord] = created;
    _markDirty(coord, TerrainRect(0, 0, _span, _span));
    return created;
  }

  /// Adds a region at [coord] from stored sample bytes, or null when the
  /// byte counts do not match this store's resolution. A truncated payload
  /// would otherwise be read as a cliff.
  TerrainRegion? addRegionFromBytes(
    TerrainRegionCoord coord, {
    required Uint8List heights,
    required Uint8List control,
  }) {
    final count = resolution * resolution;
    if (heights.lengthInBytes != count * 4) return null;
    if (control.lengthInBytes != count * 4) return null;
    // Copies, not views. The payload's buffer may be shared and edits mutate
    // these arrays in place.
    final heightData = Float32List(count)
      ..setAll(0, heights.buffer.asFloat32List(heights.offsetInBytes, count));
    final controlData = Uint32List(count)
      ..setAll(0, control.buffer.asUint32List(control.offsetInBytes, count));
    final created = TerrainRegion._fromData(
      coord,
      resolution,
      heightData,
      controlData,
    ).._boundsValid = false;
    _regions[coord] = created;
    _markDirty(coord, TerrainRect(0, 0, _span, _span));
    return created;
  }

  /// Overwrites the existing region at [coord] with stored sample bytes, in
  /// place, so objects holding the region (render geometry, colliders) see
  /// the new ground. Returns false when no region exists there or the byte
  /// counts do not match.
  bool writeRegionBytes(
    TerrainRegionCoord coord, {
    required Uint8List heights,
    required Uint8List control,
  }) {
    final existing = region(coord);
    if (existing == null) return false;
    final count = resolution * resolution;
    if (heights.lengthInBytes != count * 4) return false;
    if (control.lengthInBytes != count * 4) return false;
    existing.heights.setAll(
      0,
      heights.buffer.asFloat32List(heights.offsetInBytes, count),
    );
    existing.control.setAll(
      0,
      control.buffer.asUint32List(control.offsetInBytes, count),
    );
    existing._boundsValid = false;
    _markDirty(coord, TerrainRect(0, 0, _span, _span));
    return true;
  }

  /// Removes the region at [coord].
  void removeRegion(TerrainRegionCoord coord) {
    if (_regions.remove(coord) == null) return;
    if (_cachedRegion?.coord == coord) _cachedRegion = null;
    _dirty.remove(coord);
    revision++;
  }

  /// The accumulated dirty rects per region since the last call, in local
  /// sample indices. Calling this hands ownership of the rects to the caller
  /// and clears the accumulation.
  Map<TerrainRegionCoord, TerrainRect> consumeDirtyRects() {
    if (_dirty.isEmpty) return const {};
    final taken = Map<TerrainRegionCoord, TerrainRect>.of(_dirty);
    _dirty.clear();
    return taken;
  }

  /// Whether any dirty rects are waiting to be consumed.
  bool get hasDirtyRects => _dirty.isNotEmpty;

  /// The regions with pending dirty rects, without consuming them. A stroke
  /// reads this to learn which regions it touched while the per-frame drain
  /// still owns the rects.
  Iterable<TerrainRegionCoord> get dirtyRegionCoords => _dirty.keys;

  void _markDirty(TerrainRegionCoord coord, TerrainRect rect) {
    final existing = _dirty[coord];
    _dirty[coord] = existing == null ? rect : existing.union(rect);
    revision++;
  }

  // --- Global sample grid ---
  //
  // Samples live on one grid shared by every region; global sample (gx, gz)
  // sits at local position (gx, gz) * sampleSpacing. A region covers spans of
  // `resolution - 1` samples, sharing its border row with its neighbor.

  /// Runs [visit] for every existing region containing global sample
  /// ([gx], [gz]), with the sample's local indices in that region.
  void _forEachRegionAt(
    int gx,
    int gz,
    void Function(TerrainRegion region, int c, int r) visit,
  ) {
    final rx = _floorDiv(gx, _span);
    final rz = _floorDiv(gz, _span);
    final onSeamX = gx == rx * _span;
    final onSeamZ = gz == rz * _span;
    for (var dz = onSeamZ ? -1 : 0; dz <= 0; dz++) {
      for (var dx = onSeamX ? -1 : 0; dx <= 0; dx++) {
        final found = region(TerrainRegionCoord(rx + dx, rz + dz));
        if (found == null) continue;
        visit(found, gx - (rx + dx) * _span, gz - (rz + dz) * _span);
      }
    }
  }

  /// The height at global sample ([gx], [gz]), or null when no region holds
  /// it.
  double? heightAtSample(int gx, int gz) {
    double? result;
    _forEachRegionAt(gx, gz, (region, c, r) {
      result = region.heights[r * resolution + c];
    });
    return result;
  }

  /// The control value at global sample ([gx], [gz]), or null when no region
  /// holds it.
  int? controlAtSample(int gx, int gz) {
    int? result;
    _forEachRegionAt(gx, gz, (region, c, r) {
      result = region.control[r * resolution + c];
    });
    return result;
  }

  /// Writes [height] at global sample ([gx], [gz]) into every region holding
  /// it, and returns whether any did.
  bool setHeightSample(int gx, int gz, double height) {
    var wrote = false;
    _forEachRegionAt(gx, gz, (region, c, r) {
      region.heights[r * resolution + c] = height;
      region._boundsValid = false;
      _markDirty(region.coord, TerrainRect(c, r, c, r));
      wrote = true;
    });
    return wrote;
  }

  /// Writes [control] at global sample ([gx], [gz]) into every region
  /// holding it, and returns whether any did.
  bool setControlSample(int gx, int gz, int control) {
    var wrote = false;
    _forEachRegionAt(gx, gz, (region, c, r) {
      region.control[r * resolution + c] = control;
      _markDirty(region.coord, TerrainRect(c, r, c, r));
      wrote = true;
    });
    return wrote;
  }

  // --- Continuous queries, in terrain-local space ---

  /// The ground height at ([x], [z]), bilinearly filtered, or null outside
  /// every region or inside a hole.
  double? heightAt(double x, double z) {
    final spacing = sampleSpacing;
    final u = x / spacing;
    final v = z / spacing;
    final gx = u.floorToDouble().toInt();
    final gz = v.floorToDouble().toInt();
    if (holeAt(x, z)) return null;
    final h00 = heightAtSample(gx, gz);
    final h10 = heightAtSample(gx + 1, gz);
    final h01 = heightAtSample(gx, gz + 1);
    final h11 = heightAtSample(gx + 1, gz + 1);
    if (h00 == null || h10 == null || h01 == null || h11 == null) return null;
    final fu = u - gx;
    final fv = v - gz;
    final a = h00 + (h10 - h00) * fu;
    final b = h01 + (h11 - h01) * fu;
    return a + (b - a) * fv;
  }

  /// Whether ([x], [z]) falls in a painted hole. Outside every region is not
  /// a hole, it is simply not terrain; [heightAt] reports both as null.
  bool holeAt(double x, double z) {
    final spacing = sampleSpacing;
    final gx = (x / spacing).round();
    final gz = (z / spacing).round();
    final control = controlAtSample(gx, gz);
    return control != null && controlHole(control);
  }

  /// The surface normal at ([x], [z]) by central difference, or null where
  /// [heightAt] is null.
  Vector3? normalAt(double x, double z) {
    final spacing = sampleSpacing;
    if (heightAt(x, z) == null) return null;
    final left = heightAt(x - spacing, z) ?? heightAt(x, z)!;
    final right = heightAt(x + spacing, z) ?? heightAt(x, z)!;
    final near = heightAt(x, z - spacing) ?? heightAt(x, z)!;
    final far = heightAt(x, z + spacing) ?? heightAt(x, z)!;
    final normal = Vector3(
      (left - right) / (2.0 * spacing),
      1.0,
      (near - far) / (2.0 * spacing),
    );
    normal.normalize();
    return normal;
  }

  /// The dominant layer id at ([x], [z]), or null outside every region.
  int? layerAt(double x, double z) {
    final spacing = sampleSpacing;
    final control = controlAtSample(
      (x / spacing).round(),
      (z / spacing).round(),
    );
    if (control == null) return null;
    return controlBlend(control) > 127
        ? controlOverlay(control)
        : controlBase(control);
  }

  /// Where a ray from [origin] along [direction] first meets the ground, or
  /// null when it never does within [maxDistance].
  ///
  /// Marches at half a sample step comparing the ray's height against the
  /// field's, then bisects the crossing step; the surface is piecewise
  /// bilinear, so a fixed number of halvings lands well inside a sample. A
  /// ray needs no mesh to exist and stays exact as the ground is sculpted
  /// under it. Stretches with no regions (and holes) never report a hit.
  TerrainRaycastHit? raycast(
    Vector3 origin,
    Vector3 direction, {
    double maxDistance = 4096.0,
  }) {
    final ray = direction.normalized();
    final step = sampleSpacing * 0.5;

    double? above(double t) {
      final x = origin.x + ray.x * t;
      final z = origin.z + ray.z * t;
      final height = heightAt(x, z);
      if (height == null) return null;
      return origin.y + ray.y * t - height;
    }

    var previousT = 0.0;
    var previousAbove = above(0);
    // A ray starting underground has already hit; report where it entered
    // rather than hunting forward for a crossing behind it.
    if (previousAbove != null && previousAbove <= 0) {
      return TerrainRaycastHit(origin.clone(), 0);
    }

    for (var t = step; t <= maxDistance; t += step) {
      final current = above(t);
      if (current == null || previousAbove == null || current > 0) {
        previousT = t;
        previousAbove = current;
        continue;
      }
      var low = previousT;
      var high = t;
      for (var i = 0; i < 24; i++) {
        final mid = (low + high) * 0.5;
        final midAbove = above(mid);
        if (midAbove != null && midAbove > 0) {
          low = mid;
        } else {
          high = mid;
        }
      }
      final hitT = (low + high) * 0.5;
      return TerrainRaycastHit(origin + ray * hitT, hitT);
    }
    return null;
  }

  // --- Bulk edits ---

  /// Copies [values] into the heights of the rectangle of global samples
  /// with corner ([gx], [gz]) and size [width] x [height], row-major.
  void setHeightsRect(
    int gx,
    int gz,
    int width,
    int height,
    Float32List values,
  ) {
    assert(values.length == width * height);
    for (var r = 0; r < height; r++) {
      for (var c = 0; c < width; c++) {
        setHeightSample(gx + c, gz + r, values[r * width + c]);
      }
    }
  }

  /// Reads the heights of the rectangle of global samples with corner
  /// ([gx], [gz]) and size [width] x [height], row-major. Samples outside
  /// every region read zero.
  Float32List getHeightsRect(int gx, int gz, int width, int height) {
    final values = Float32List(width * height);
    for (var r = 0; r < height; r++) {
      for (var c = 0; c < width; c++) {
        values[r * width + c] = heightAtSample(gx + c, gz + r) ?? 0;
      }
    }
    return values;
  }
}
