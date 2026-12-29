import 'dart:collection';
import 'dart:math' as math;

import 'dart:typed_data';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/fmat/fmat_ast.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/material/instance_attributes.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/mesh_draw.dart';
import 'package:vector_math/vector_math.dart';

/// Which depth data to use for GPU instance occlusion.
///
/// {@category Scene graph}
enum InstanceOcclusion {
  /// Draw large full-detail occluders in a separate linear depth pass.
  depthPrepass,

  /// Shade the full-detail level first, then test the cheaper levels against
  /// its depth. Requires at least one alternative level.
  lodFirst,

  /// Use the previous view's hierarchy to defer likely hidden instances.
  /// Retest them against the current opaque depth before rejecting any.
  temporal,
}

/// A cheaper geometry for instances whose projected world bounding box is
/// smaller than [belowPixels] along both axes. Uses the mesh's material.
///
/// {@category Scene graph}
final class InstanceLod {
  const InstanceLod({required this.geometry, required this.belowPixels});

  /// Must fit inside the base geometry's local bounds and use its winding.
  final UnskinnedGeometry geometry;
  final double belowPixels;
}

List<InstanceLod> _checkedLevels(List<InstanceLod> levels) {
  if (levels.length > 3) {
    throw ArgumentError.value(levels.length, 'gpuLods.length', 'Maximum 3');
  }
  var previous = double.infinity;
  for (final level in levels) {
    final pixels = level.belowPixels;
    if (!(pixels > 0 && pixels < previous)) {
      throw ArgumentError.value(
        pixels,
        'belowPixels',
        'Expected finite, positive, strictly decreasing thresholds',
      );
    }
    previous = pixels;
  }
  return levels.isEmpty ? const [] : List<InstanceLod>.unmodifiable(levels);
}

/// Many copies of one [Geometry] / [Material] pair, each placed by its
/// own model transform.
///
/// Use an `InstancedMesh` for foliage, crowds, debris, or any scene that
/// holds many copies of the same mesh. Attach it to a node with an
/// [InstancedMeshComponent]; the whole set is then one render item, one
/// pipeline, and one cull test rather than one node per copy.
///
/// Instances with different colors whose faces overlap in one plane flicker
/// against each other (z-fighting); place repeated pieces so they abut.
///
/// {@category Scene graph}
class InstancedMesh implements MeshDrawSource {
  /// Creates an instanced mesh that draws [geometry] shaded by
  /// [material]. It starts with no instances; add them with
  /// [addInstance].
  InstancedMesh({
    required this.geometry,
    required this.material,
    bool cullInstances = false,
    bool gpuCullInstances = false,
    bool compactInstanceIds = false,
    List<InstanceLod> gpuLods = const [],
    bool gpuOcclusionCulling = false,
    InstanceOcclusion? gpuOcclusionMode,
    this.sortTransparentInstances = true,
  }) : gpuLods = _checkedLevels(gpuLods),
       gpuOcclusionMode =
           gpuOcclusionMode ??
           (gpuOcclusionCulling ? InstanceOcclusion.depthPrepass : null),
       compactInstanceIds =
           compactInstanceIds ||
           gpuLods.isNotEmpty ||
           gpuOcclusionCulling ||
           gpuOcclusionMode != null,
       _gpuCullInstances = gpuCullInstances,
       _cullInstances = cullInstances;

  final bool _cullInstances;
  final bool _gpuCullInstances;

  /// The geometry drawn for every instance.
  final Geometry geometry;

  /// The material every instance is shaded with.
  final Material material;

  /// Whether the renderer culls each instance after the aggregate bounds pass.
  ///
  /// Enable this for large spatial groups whose individual instances can enter
  /// the view at different times. Small compact groups are usually cheaper to
  /// draw after the single aggregate cull.
  bool get cullInstances => _cullInstances || gpuCullInstances;

  /// Requests GPU frustum culling for the opaque color draw. Implies
  /// [cullInstances]. The device must support compute and indirect draws.
  ///
  /// The renderer retains the world bounds and instance records on the GPU
  /// and compacts visible records in unspecified order. Best for large,
  /// mostly static meshes. Changing instance data uploads the whole group.
  /// Avoid relying on instance IDs or draw order for these meshes.
  ///
  /// While shaders load, on unsupported devices, and for draws that need
  /// sorting, mixed winding, extra clip planes or a [drawSelector], the
  /// renderer uses the usual CPU culling path. Shadow and depth passes
  /// keep their own visibility decisions.
  bool get gpuCullInstances => _gpuCullInstances || compactInstanceIds;

  /// Compact a 32-bit index per visible instance. The vertex shader fetches
  /// its transform and tint from the original records. Implies [gpuCullInstances].
  /// Requires render storage buffers and standard unskinned vertices without
  /// custom attributes. Unsupported draws use the base geometry.
  final bool compactInstanceIds;

  /// Up to three alternative geometries in decreasing pixel threshold order.
  /// Selection is a hard switch in the opaque color pass only. Each level
  /// reserves a four-byte ID per candidate and one indirect draw per view.
  /// A nonempty list implies [compactInstanceIds].
  final List<InstanceLod> gpuLods;

  /// Requests occlusion culling. Passing true without [gpuOcclusionMode]
  /// selects [InstanceOcclusion.depthPrepass].
  bool get gpuOcclusionCulling => gpuOcclusionMode != null;

  /// Enables occlusion culling and [compactInstanceIds]. Only for fully
  /// opaque, depth-tested, single-sample color views. The two split modes
  /// require compute reads of scene depth and internally owned depth. Where
  /// unavailable, instance ID compaction and LOD still run without occlusion.
  final InstanceOcclusion? gpuOcclusionMode;

  /// Whether translucent instances are sorted back to front before drawing.
  ///
  /// Disable this for dense particles or other order-independent batches when
  /// the sort costs more than the small blending difference it produces.
  final bool sortTransparentInstances;

  /// Picks how many leading instances and which index range each draw uses,
  /// or null to draw everything. Order instances so the ones worth keeping
  /// come first. See [MeshDrawSelector].
  @override
  MeshDrawSelector? drawSelector;

  final List<Matrix4> _instances = [];
  final List<Vector4> _colors = [];
  final List<bool> _windingFlipped = [];
  List<Matrix4>? _instanceUpdateView;

  Aabb3? _boundsCache;
  bool _boundsDirty = true;
  int _boundsGeometryVersion = -1;
  int _revision = 0;

  // Revisioned log of dirty instance spans `(revision, start, end)`. Each
  // consumer (`InstancedMeshComponent`) queries ranges newer than its own last
  // synced revision so sharing one `InstancedMesh` across multiple components
  // never drops updates for other consumers.
  static const int _kMaxDirtyRanges = 8;
  static const int _kMaxDirtyLogEntries = 64;
  static const int _kCoalesceGap = 64;
  int _fullDirtyRevision = 0;
  final List<({int revision, int start, int end})> _dirtyLog = [];

  void _markDirtyRange(int start, int end) {
    if (start >= end) return;
    final rev = _revision + 1;
    if (_dirtyLog.isNotEmpty) {
      final last = _dirtyLog.last;
      if (start <= last.end + _kCoalesceGap &&
          last.start <= end + _kCoalesceGap) {
        _dirtyLog[_dirtyLog.length - 1] = (
          revision: rev,
          start: start < last.start ? start : last.start,
          end: end > last.end ? end : last.end,
        );
        return;
      }
    }
    if (_dirtyLog.length >= _kMaxDirtyLogEntries) {
      // Drop the oldest entry and advance _fullDirtyRevision past it so
      // consumers synced recently keep partial uploads instead of forcing a
      // full repack every 64 frames.
      final dropped = _dirtyLog.removeAt(0);
      if (dropped.revision > _fullDirtyRevision) {
        _fullDirtyRevision = dropped.revision;
      }
    }
    _dirtyLog.add((revision: rev, start: start, end: end));
  }

  void _markFullDirty() {
    _fullDirtyRevision = _revision + 1;
    _dirtyLog.clear();
  }

  static List<({int start, int end})>? _coalesceRanges(
    Iterable<({int start, int end})> spans,
  ) {
    final merged = <({int start, int end})>[];
    for (final span in spans) {
      var newStart = span.start;
      var newEnd = span.end;
      if (newStart >= newEnd) continue;
      if (merged.isEmpty) {
        merged.add((start: newStart, end: newEnd));
        continue;
      }
      var write = 0;
      var inserted = false;
      for (var i = 0; i < merged.length; i++) {
        final r = merged[i];
        if (r.end + _kCoalesceGap < newStart) {
          merged[write++] = r;
        } else if (newEnd + _kCoalesceGap < r.start) {
          if (i > write) {
            merged.removeRange(write, i);
          }
          merged.insert(write, (start: newStart, end: newEnd));
          inserted = true;
          break;
        } else {
          if (r.start < newStart) newStart = r.start;
          if (r.end > newEnd) newEnd = r.end;
        }
      }
      if (!inserted) {
        merged.length = write;
        merged.add((start: newStart, end: newEnd));
      }
      if (merged.length > _kMaxDirtyRanges) {
        return null;
      }
    }
    return merged;
  }

  /// Returns coalesced dirty instance ranges written after [lastRevision], or
  /// null when the whole instance list must be repacked.
  @internal
  List<({int start, int end})>? dirtyRangesSince(int lastRevision) {
    if (lastRevision < 0 || lastRevision < _fullDirtyRevision) {
      return null;
    }
    if (lastRevision >= _revision) {
      return const [];
    }
    final pending = <({int start, int end})>[];
    for (final entry in _dirtyLog) {
      if (entry.revision > lastRevision) {
        pending.add((start: entry.start, end: entry.end));
      }
    }
    if (pending.isEmpty) return const [];
    return _coalesceRanges(pending);
  }

  /// The number of instances.
  int get instanceCount => _instances.length;

  /// Copies the transform of the instance at [index] into [out] (allocated
  /// when null) and returns it.
  Matrix4 instanceTransformAt(int index, [Matrix4? out]) =>
      (out ?? Matrix4.zero())..setFrom(_instances[index]);

  /// Copies the linear RGBA color multiplier of the instance at [index] into
  /// [out] (allocated when null) and returns it.
  Vector4 instanceColorAt(int index, [Vector4? out]) =>
      (out ?? Vector4.zero())..setFrom(_colors[index]);

  /// Adds an instance placed by [transform] and returns its index.
  ///
  /// The matrix is copied, so later mutating [transform] does not affect
  /// the instance; use [setInstanceTransform] to move it.
  int addInstance(Matrix4 transform, {Vector4? color}) {
    _instances.add(transform.clone());
    _colors.add((color ?? _white).clone());
    _windingFlipped.add(transform.determinant() < 0);
    _growAttributeStorage();
    _boundsDirty = true;
    _markFullDirty();
    _revision++;
    return _instances.length - 1;
  }

  static final Vector4 _white = Vector4(1, 1, 1, 1);

  /// Replaces the transform of the instance at [index].
  void setInstanceTransform(int index, Matrix4 transform) {
    _instances[index].setFrom(transform);
    _windingFlipped[index] = transform.determinant() < 0;
    _boundsDirty = true;
    _markDirtyRange(index, index + 1);
    _revision++;
  }

  /// Updates every instance transform in place and invalidates the batch once.
  ///
  /// [update] receives a fixed-length view. Mutate its matrices without adding,
  /// removing, or replacing entries. Set [recomputeWinding] to false only when
  /// the edits cannot change any transform's winding parity.
  void updateInstanceTransforms(
    void Function(List<Matrix4> transforms) update, {
    bool recomputeWinding = true,
  }) {
    try {
      update(_instanceUpdateView ??= UnmodifiableListView<Matrix4>(_instances));
    } finally {
      if (recomputeWinding) {
        for (var i = 0; i < _instances.length; i++) {
          _windingFlipped[i] = _instances[i].determinant() < 0;
        }
      }
      _boundsDirty = true;
      _markFullDirty();
      _revision++;
    }
  }

  /// Updates a contiguous slice `[start, start + count)` of instance
  /// transforms in place and records only that range as dirty, avoiding a
  /// full-buffer repack on large semi-static batches such as ring-buffered
  /// tracks or decals.
  ///
  /// Set [recomputeWinding] to false only when the edits cannot change any
  /// transform's winding parity.
  void updateInstanceRange(
    int start,
    int count,
    void Function(int index, Matrix4 transform) update, {
    bool recomputeWinding = true,
  }) {
    if (count < 0) {
      throw ArgumentError.value(count, 'count', 'must be non-negative');
    }
    if (count == 0) return;
    RangeError.checkValidRange(start, start + count, _instances.length);
    final end = start + count;
    try {
      for (var i = start; i < end; i++) {
        update(i, _instances[i]);
      }
    } finally {
      if (recomputeWinding) {
        for (var i = start; i < end; i++) {
          _windingFlipped[i] = _instances[i].determinant() < 0;
        }
      }
      _boundsDirty = true;
      _markDirtyRange(start, end);
      _revision++;
    }
  }

  /// Replaces the color multiplier of the instance at [index].
  void setInstanceColor(int index, Vector4 color) {
    _colors[index].setFrom(color);
    _markDirtyRange(index, index + 1);
    _revision++;
  }

  /// Sets one declared per-instance attribute on the instance at [index].
  ///
  /// [name] must name an attribute in the bound material's
  /// `instance_attributes` list, and [value] must match its declared type: a
  /// `num` for `float`, or the matching [Vector2] / [Vector3] / [Vector4].
  /// An instance whose attributes are never set draws with zeros.
  /// {@category Scene graph}
  void setInstanceAttribute(int index, String name, Object value) {
    RangeError.checkValidIndex(index, _instances, 'index');
    final schema = _requireSchema(name);
    final slot = schema.slot(name);
    if (slot == null) {
      throw ArgumentError('Unknown instance attribute "$name".');
    }
    final offset = index * schema.floatCount + slot.floatOffset;
    switch ((slot.type, value)) {
      case (FmatType.float_, final num v):
        _attributeData[offset] = v.toDouble();
      case (FmatType.vec2, final Vector2 v):
        _attributeData.setAll(offset, v.storage);
      case (FmatType.vec3, final Vector3 v):
        _attributeData.setAll(offset, v.storage);
      case (FmatType.vec4, final Vector4 v):
        _attributeData.setAll(offset, v.storage);
      default:
        throw ArgumentError(
          'Instance attribute "$name" is ${slot.type.glslType}; cannot assign '
          'a ${value.runtimeType}.',
        );
    }
    _markDirtyRange(index, index + 1);
    _revision++;
  }

  /// Writes every declared per-instance attribute of the instance at [index]
  /// from [packed], in declaration order.
  ///
  /// This is the raw path for hot loops. [packed] is the instance's slice of
  /// the instance-rate record, so its length is the material's packed
  /// attribute width including the pad float a `vec3` carries; the throw names
  /// the expected length.
  /// {@category Scene graph}
  void setInstanceAttributes(int index, Float32List packed) {
    RangeError.checkValidIndex(index, _instances, 'index');
    final schema = _requireSchema(null);
    if (packed.length != schema.floatCount) {
      throw ArgumentError(
        'This material packs ${schema.floatCount} instance attribute float(s) '
        'per instance, but ${packed.length} were supplied.',
      );
    }
    _attributeData.setAll(index * schema.floatCount, packed);
    _markDirtyRange(index, index + 1);
    _revision++;
  }

  /// Removes the instance at [index]. Instances after it shift down by
  /// one, so their indices change.
  void removeInstanceAt(int index) {
    final schema = _syncAttributeStorage();
    if (schema != null) {
      final floats = schema.floatCount;
      final tail = (_instances.length - index - 1) * floats;
      if (tail > 0) {
        _attributeStore.setRange(
          index * floats,
          index * floats + tail,
          _attributeStore,
          (index + 1) * floats,
        );
      }
      _attributeUsed -= floats;
      _attributeView = null;
    }
    _instances.removeAt(index);
    _colors.removeAt(index);
    _windingFlipped.removeAt(index);
    _boundsDirty = true;
    _markFullDirty();
    _revision++;
  }

  /// Removes every instance.
  void clearInstances() {
    _instances.clear();
    _colors.clear();
    _windingFlipped.clear();
    _attributeUsed = 0;
    _attributeView = null;
    _boundsDirty = true;
    _markFullDirty();
    _revision++;
  }

  static final Float32List _noAttributes = Float32List(0);

  // The declaration comes from the bound material, so a hot reload that
  // changes it is picked up here and the stale packing is dropped. The store
  // grows geometrically and [_attributeUsed] is the live prefix, so filling a
  // large group one instance at a time stays linear.
  InstanceAttributeSchema? _attributeSchema;
  Float32List _attributeStore = _noAttributes;
  Float32List? _attributeView;
  int _attributeUsed = 0;

  Float32List get _attributeData => _attributeView ??= Float32List.sublistView(
    _attributeStore,
    0,
    _attributeUsed,
  );

  InstanceAttributeSchema? _syncAttributeStorage() {
    final schema = material.instanceAttributes;
    if (!identical(schema, _attributeSchema)) {
      _attributeSchema = schema;
      _attributeStore = _noAttributes;
      _attributeView = null;
      _attributeUsed = 0;
    }
    if (schema == null) return null;
    final needed = _instances.length * schema.floatCount;
    if (needed > _attributeStore.length) {
      var capacity = _attributeStore.isEmpty
          ? schema.floatCount
          : _attributeStore.length;
      while (capacity < needed) {
        capacity *= 2;
      }
      final grown = Float32List(capacity);
      grown.setRange(0, _attributeUsed, _attributeStore);
      _attributeStore = grown;
      _attributeView = null;
    } else if (needed > _attributeUsed) {
      // Capacity a removed instance left behind; a new instance starts zeroed.
      _attributeStore.fillRange(_attributeUsed, needed, 0);
    }
    if (needed != _attributeUsed) {
      _attributeUsed = needed;
      _attributeView = null;
    }
    return schema;
  }

  void _growAttributeStorage() {
    if (material.instanceAttributes != null) _syncAttributeStorage();
  }

  InstanceAttributeSchema _requireSchema(String? name) {
    final schema = _syncAttributeStorage();
    if (schema == null && material.awaitsDeferredResources) {
      throw StateError(
        'This mesh\'s material is still loading, so its instance attributes '
        'are not known yet. Await FmatMaterial.whenLoaded first.',
      );
    }
    if (schema == null) {
      throw ArgumentError(
        name == null
            ? 'This mesh\'s material declares no instance attributes.'
            : 'Unknown instance attribute "$name".',
      );
    }
    return schema;
  }

  /// Packed per-instance attribute floats matching [instances], or null when
  /// the material declares none.
  @internal
  Float32List? get instanceAttributeData {
    final schema = _syncAttributeStorage();
    return schema == null ? null : _attributeData;
  }

  /// Attribute floats each instance record carries, zero when the material
  /// declares none.
  @internal
  int get instanceAttributeFloats =>
      material.instanceAttributes?.floatCount ?? 0;

  /// The live per-instance transform list the render item iterates.
  @internal
  List<Matrix4> get instances => _instances;

  /// Live per-instance linear RGBA multipliers.
  @internal
  List<Vector4> get colors => _colors;

  /// Per-instance local winding parity matching [instances].
  @internal
  List<bool> get windingFlipped => _windingFlipped;

  /// Changes whenever instance data changes.
  @internal
  int get revision => _revision;

  /// Aggregate AABB over every instance, in the instanced mesh's local
  /// space, or `null` when [geometry] has no computable bounds or there
  /// are no instances. Cached; recomputed after any instance change.
  @internal
  Aabb3? get aggregateBounds {
    final geometryVersion = geometry.localBoundsVersion;
    if (_boundsDirty || _boundsGeometryVersion != geometryVersion) {
      _boundsCache = _computeAggregateBounds();
      _boundsDirty = false;
      _boundsGeometryVersion = geometryVersion;
    }
    return _boundsCache;
  }

  Aabb3? _computeAggregateBounds() {
    final base = geometry.localBounds;
    if (base == null || _instances.isEmpty) return null;
    Aabb3? result;
    for (final transform in _instances) {
      final transformed = Aabb3.copy(base)..transform(transform);
      if (result == null) {
        result = transformed;
      } else {
        result.hull(transformed);
      }
    }
    return result;
  }

  // Lazily built instance-space AABB BVH for raycasting dense instanced
  // meshes. Never allocated unless the mesh is actually raycast with at
  // least [_kRaycastBvhThreshold] instances.
  static const int _kRaycastBvhThreshold = 64;
  _InstanceRaycastBvh? _raycastBvh;
  int _raycastBvhRevision = -1;
  int _raycastBvhGeometryVersion = -1;

  /// Invokes [visit] for each instance index in `0..activeCount - 1` whose
  /// local-space AABB intersects [nodeLocalRay] within [maxDistance].
  @internal
  void visitRaycastCandidates(
    Ray nodeLocalRay,
    double maxDistance,
    int activeCount,
    void Function(int instanceIndex) visit,
  ) {
    final base = geometry.localBounds;
    final count = math.min(activeCount, _instances.length);
    if (count <= 0) return;
    if (base == null) {
      for (var i = 0; i < count; i++) {
        visit(i);
      }
      return;
    }
    if (count < _kRaycastBvhThreshold) {
      final aabb = Aabb3();
      for (var i = 0; i < count; i++) {
        aabb
          ..copyFrom(base)
          ..transform(_instances[i]);
        if (_rayHitsAabb(nodeLocalRay, aabb, maxDistance)) {
          visit(i);
        }
      }
      return;
    }
    final geoVersion = geometry.localBoundsVersion;
    var bvh = _raycastBvh;
    if (bvh == null ||
        _raycastBvhRevision != _revision ||
        _raycastBvhGeometryVersion != geoVersion) {
      bvh = _InstanceRaycastBvh.build(_instances, base);
      _raycastBvh = bvh;
      _raycastBvhRevision = _revision;
      _raycastBvhGeometryVersion = geoVersion;
    }
    bvh.query(nodeLocalRay, maxDistance, count, visit);
  }
}

bool _rayHitsAabb(Ray ray, Aabb3 box, double maxDistance) {
  final o = ray.origin;
  final d = ray.direction;
  var tMin = 0.0;
  var tMax = maxDistance;
  for (var axis = 0; axis < 3; axis++) {
    final origin = o[axis];
    final dir = d[axis];
    final minVal = box.min[axis];
    final maxVal = box.max[axis];
    if (dir.abs() < 1e-12) {
      if (origin < minVal || origin > maxVal) return false;
    } else {
      final inv = 1.0 / dir;
      var t0 = (minVal - origin) * inv;
      var t1 = (maxVal - origin) * inv;
      if (t0 > t1) {
        final tmp = t0;
        t0 = t1;
        t1 = tmp;
      }
      if (t0 > tMin) tMin = t0;
      if (t1 < tMax) tMax = t1;
      if (tMin > tMax) return false;
    }
  }
  return true;
}

class _InstanceRaycastBvh {
  // Flat binary tree: each node stores (minX, minY, minZ, maxX, maxY, maxZ,
  // leftOrStart, rightOrNegCount). Negative rightOrNegCount encodes a leaf
  // of `-rightOrNegCount` entries starting at `leftOrStart` in [_order].
  final Float64List _bounds;
  final Int32List _meta;
  final Int32List _order;
  final int _nodes;

  factory _InstanceRaycastBvh.build(List<Matrix4> instances, Aabb3 base) {
    final count = instances.length;
    final instanceMinMax = Float64List(count * 6);
    final centroids = Float64List(count * 3);
    final aabb = Aabb3();
    for (var i = 0; i < count; i++) {
      aabb
        ..copyFrom(base)
        ..transform(instances[i]);
      final o = i * 6;
      instanceMinMax[o] = aabb.min.x;
      instanceMinMax[o + 1] = aabb.min.y;
      instanceMinMax[o + 2] = aabb.min.z;
      instanceMinMax[o + 3] = aabb.max.x;
      instanceMinMax[o + 4] = aabb.max.y;
      instanceMinMax[o + 5] = aabb.max.z;
      centroids[i * 3] = (aabb.min.x + aabb.max.x) * 0.5;
      centroids[i * 3 + 1] = (aabb.min.y + aabb.max.y) * 0.5;
      centroids[i * 3 + 2] = (aabb.min.z + aabb.max.z) * 0.5;
    }
    final order = Int32List.fromList(List<int>.generate(count, (i) => i));
    final maxNodes = count * 2;
    final bounds = Float64List(maxNodes * 6);
    final meta = Int32List(maxNodes * 2);
    var nodeCount = 0;

    int buildRange(int start, int end) {
      final node = nodeCount++;
      var minX = double.infinity,
          minY = double.infinity,
          minZ = double.infinity;
      var maxX = double.negativeInfinity,
          maxY = double.negativeInfinity,
          maxZ = double.negativeInfinity;
      var cMinX = double.infinity,
          cMinY = double.infinity,
          cMinZ = double.infinity;
      var cMaxX = double.negativeInfinity,
          cMaxY = double.negativeInfinity,
          cMaxZ = double.negativeInfinity;
      for (var i = start; i < end; i++) {
        final idx = order[i];
        final o = idx * 6;
        if (instanceMinMax[o] < minX) minX = instanceMinMax[o];
        if (instanceMinMax[o + 1] < minY) minY = instanceMinMax[o + 1];
        if (instanceMinMax[o + 2] < minZ) minZ = instanceMinMax[o + 2];
        if (instanceMinMax[o + 3] > maxX) maxX = instanceMinMax[o + 3];
        if (instanceMinMax[o + 4] > maxY) maxY = instanceMinMax[o + 4];
        if (instanceMinMax[o + 5] > maxZ) maxZ = instanceMinMax[o + 5];
        final cx = centroids[idx * 3];
        final cy = centroids[idx * 3 + 1];
        final cz = centroids[idx * 3 + 2];
        if (cx < cMinX) cMinX = cx;
        if (cy < cMinY) cMinY = cy;
        if (cz < cMinZ) cMinZ = cz;
        if (cx > cMaxX) cMaxX = cx;
        if (cy > cMaxY) cMaxY = cy;
        if (cz > cMaxZ) cMaxZ = cz;
      }
      final bo = node * 6;
      bounds[bo] = minX;
      bounds[bo + 1] = minY;
      bounds[bo + 2] = minZ;
      bounds[bo + 3] = maxX;
      bounds[bo + 4] = maxY;
      bounds[bo + 5] = maxZ;

      final span = end - start;
      if (span <= 4) {
        meta[node * 2] = start;
        meta[node * 2 + 1] = -span;
        return node;
      }
      final ex = cMaxX - cMinX;
      final ey = cMaxY - cMinY;
      final ez = cMaxZ - cMinZ;
      final axis = ex >= ey && ex >= ez ? 0 : (ey >= ez ? 1 : 2);
      final pivot =
          (axis == 0
              ? cMinX + cMaxX
              : (axis == 1 ? cMinY + cMaxY : cMinZ + cMaxZ)) *
          0.5;
      var mid = start;
      for (var i = start; i < end; i++) {
        if (centroids[order[i] * 3 + axis] < pivot) {
          final tmp = order[i];
          order[i] = order[mid];
          order[mid] = tmp;
          mid++;
        }
      }
      if (mid == start || mid == end) {
        mid = (start + end) >> 1;
      }
      final left = buildRange(start, mid);
      final right = buildRange(mid, end);
      meta[node * 2] = left;
      meta[node * 2 + 1] = right;
      return node;
    }

    buildRange(0, count);
    return _InstanceRaycastBvh._(nodeCount, bounds, meta, order);
  }

  _InstanceRaycastBvh._(this._nodes, this._bounds, this._meta, this._order);

  void query(
    Ray ray,
    double maxDistance,
    int activeCount,
    void Function(int) visit,
  ) {
    if (_nodes == 0) return;
    final stack = <int>[0];
    final ox = ray.origin.x, oy = ray.origin.y, oz = ray.origin.z;
    final dx = ray.direction.x, dy = ray.direction.y, dz = ray.direction.z;
    final box = Aabb3();
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      final bo = node * 6;
      box.min.setValues(_bounds[bo], _bounds[bo + 1], _bounds[bo + 2]);
      box.max.setValues(_bounds[bo + 3], _bounds[bo + 4], _bounds[bo + 5]);
      if (!_rayHitsAabbComponents(ox, oy, oz, dx, dy, dz, box, maxDistance)) {
        continue;
      }
      final a = _meta[node * 2];
      final b = _meta[node * 2 + 1];
      if (b < 0) {
        final end = a - b;
        for (var i = a; i < end; i++) {
          final idx = _order[i];
          if (idx < activeCount) visit(idx);
        }
      } else {
        stack
          ..add(b)
          ..add(a);
      }
    }
  }
}

bool _rayHitsAabbComponents(
  double ox,
  double oy,
  double oz,
  double dx,
  double dy,
  double dz,
  Aabb3 box,
  double maxDistance,
) {
  var tMin = 0.0;
  var tMax = maxDistance;
  bool slab(double o, double d, double minVal, double maxVal) {
    if (d.abs() < 1e-12) return o >= minVal && o <= maxVal;
    final inv = 1.0 / d;
    var t0 = (minVal - o) * inv;
    var t1 = (maxVal - o) * inv;
    if (t0 > t1) {
      final tmp = t0;
      t0 = t1;
      t1 = tmp;
    }
    if (t0 > tMin) tMin = t0;
    if (t1 < tMax) tMax = t1;
    return tMin <= tMax;
  }

  return slab(ox, dx, box.min.x, box.max.x) &&
      slab(oy, dy, box.min.y, box.max.y) &&
      slab(oz, dz, box.min.z, box.max.z);
}
