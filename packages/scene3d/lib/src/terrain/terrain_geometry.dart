/// The CDLOD terrain renderer's geometry, one instance per region.
///
/// Every region draws the same shared grid patch, instanced once per
/// selected quadtree node; the vertex shader places each instance over its
/// node and fetches heights from the region's height texture, morphing odd
/// vertices toward the parent grid near each level's range so neighboring
/// nodes (and neighboring regions) meet without cracks or popping.
///
/// Selection runs on the CPU per frame, a walk of at most a few hundred
/// nodes; rendering is one instanced draw per region per pass.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' as vm;
import 'package:vector_math/vector_math.dart' show Vector3;

import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/geometry/vertex_layout.dart';
import 'package:scene3d/src/render/depth_raster.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_pass_compat.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/terrain/terrain_data.dart';
import 'package:scene3d/src/terrain/terrain_gpu.dart';

/// Tuning for the CDLOD walk, shared by every region of a terrain.
class TerrainLodSettings {
  /// Creates LOD settings.
  TerrainLodSettings({required this.baseRange, this.morphStartFraction = 0.7});

  /// The terrain-local range of level 0. Each level covers twice the one
  /// below.
  double baseRange;

  /// Where within a level's range morphing toward the parent grid begins,
  /// as a fraction of the range.
  double morphStartFraction;

  /// The most recent terrain-local camera position any region drew with,
  /// which the foliage manager centers its cells on.
  final Vector3 lastCamera = Vector3.zero();

  /// Whether [lastCamera] has been written yet.
  bool hasCamera = false;
}

/// Geometry drawing one terrain region through the shared CDLOD patch.
class TerrainRegionGeometry extends Geometry {
  /// Creates the geometry for [region] of [data], fetching heights from
  /// [gpuData].
  TerrainRegionGeometry(this.data, this.region, this.gpuData, this.lod) {
    setVertexShaderName('TerrainVertex');
    final patch = _sharedPatch();
    setVertices(patch.vertices, _kPatchVertexCount);
    setIndices(patch.indices, gpu.IndexType.int16);
    _maxLevel = terrainLevelCount(data.resolution) - 1;
    refreshBounds();
  }

  /// The store this region belongs to.
  final TerrainData data;

  /// The region this geometry draws.
  final TerrainRegion region;

  /// The region's GPU textures.
  final TerrainRegionGpu gpuData;

  /// The terrain's shared LOD tuning.
  final TerrainLodSettings lod;

  late final int _maxLevel;

  // Selected node instances, 4 floats each (origin x, origin z in samples,
  // node size in samples, level). Rebuilt when the camera moves or the data
  // changes. The worst case is every finest node.
  Float32List _instances = Float32List(64 * 4);
  int _instanceCount = 0;

  // The selected nodes the bound view can see.
  Float32List _visible = Float32List(64 * 4);
  int _visibleCount = 0;
  int _selectionRevision = -1;
  final vm.Vector3 _selectionCamera = vm.Vector3.zero();
  bool _hasSelection = false;

  final vm.Matrix4 _inverseModel = vm.Matrix4.zero();
  final vm.Vector3 _localCamera = vm.Vector3.zero();
  final vm.Matrix4 _localToClip = vm.Matrix4.zero();
  static final Float32List _frameInfo = Float32List(52);

  /// Recomputes this geometry's local bounds from the region rect and its
  /// current height range. Call after edits (the terrain component does).
  void refreshBounds() {
    final origin = vm.Vector3(
      region.coord.x * data.regionSize,
      region.minHeight,
      region.coord.z * data.regionSize,
    );
    final max = vm.Vector3(
      origin.x + data.regionSize,
      region.maxHeight,
      origin.z + data.regionSize,
    );
    // A flat region still needs a sliver of thickness to cull correctly.
    if (max.y - origin.y < 0.01) max.y = origin.y + 0.01;
    final aabb = vm.Aabb3.minMax(origin, max);
    final center = (origin + max) * 0.5;
    setLocalBounds(
      aabb,
      vm.Sphere.centerRadius(center, (max - origin).length * 0.5),
    );
  }

  void _select(vm.Vector3 localCamera) {
    if (_hasSelection &&
        _selectionRevision == data.revision &&
        (localCamera - _selectionCamera).length2 < 0.0001) {
      return;
    }
    _hasSelection = true;
    _selectionRevision = data.revision;
    _selectionCamera.setFrom(localCamera);

    final side = 1 << _maxLevel;
    if (_instances.length < side * side * 4) {
      _instances = Float32List(side * side * 4);
      _visible = Float32List(side * side * 4);
    }
    _instanceCount = 0;
    _selectNode(0, 0, _maxLevel, localCamera);
  }

  double _rangeOf(int level) => lod.baseRange * (1 << level);

  // Selects the node of [level] in column [x] and row [z], or its children
  // where the camera is near enough to need them.
  void _selectNode(int x, int z, int level, vm.Vector3 camera) {
    if (level == 0 ||
        _nodeDistance(x, z, level, camera) > _rangeOf(level - 1)) {
      final size = (data.resolution - 1) >> (_maxLevel - level);
      final base = _instanceCount * 4;
      _instances[base] = (x * size).toDouble();
      _instances[base + 1] = (z * size).toDouble();
      _instances[base + 2] = size.toDouble();
      _instances[base + 3] = level.toDouble();
      _instanceCount++;
      return;
    }
    for (var i = 0; i < 4; i++) {
      _selectNode(x * 2 + (i & 1), z * 2 + (i >> 1), level - 1, camera);
    }
  }

  // Distance from [camera] to the node's terrain-local box.
  double _nodeDistance(int x, int z, int level, vm.Vector3 camera) {
    final size = data.regionSize / (1 << (_maxLevel - level));
    final minX = region.coord.x * data.regionSize + x * size;
    final minZ = region.coord.z * data.regionSize + z * size;
    final (low, high) = region.nodeHeights(level, x, z);
    final dx = math.max(math.max(minX - camera.x, camera.x - minX - size), 0.0);
    final dz = math.max(math.max(minZ - camera.z, camera.z - minZ - size), 0.0);
    final dy = math.max(math.max(low - camera.y, camera.y - high), 0.0);
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }

  // Keeps the selected nodes inside the sides of the view [localToClip]
  // projects to. Not its near and far planes, since a shadow map clamps
  // casters in front of it.
  void _cull(vm.Matrix4 localToClip) {
    final m = localToClip.storage;
    _visibleCount = 0;
    for (var i = 0; i < _instanceCount; i++) {
      final base = i * 4;
      final size = _instances[base + 2];
      final level = _instances[base + 3].toInt();
      final (low, high) = region.nodeHeights(
        level,
        _instances[base] ~/ size,
        _instances[base + 1] ~/ size,
      );
      final minX =
          region.coord.x * data.regionSize +
          _instances[base] * data.sampleSpacing;
      final minZ =
          region.coord.z * data.regionSize +
          _instances[base + 1] * data.sampleSpacing;
      final extent = size * data.sampleSpacing;
      // A side plane is the clip w row plus or minus the x or y row. The box
      // is outside when its farthest corner along the plane is.
      var outside = false;
      for (var plane = 0; plane < 4 && !outside; plane++) {
        final row = plane >> 1;
        final sign = plane.isEven ? 1.0 : -1.0;
        final a = m[3] + sign * m[row];
        final b = m[7] + sign * m[4 + row];
        final c = m[11] + sign * m[8 + row];
        final d = m[15] + sign * m[12 + row];
        final reach =
            a * (a > 0 ? minX + extent : minX) +
            b * (b > 0 ? high : low) +
            c * (c > 0 ? minZ + extent : minZ) +
            d;
        outside = reach < 0;
      }
      if (outside) continue;
      _visible.setRange(
        _visibleCount * 4,
        _visibleCount * 4 + 4,
        _instances,
        base,
      );
      _visibleCount++;
    }
  }

  @override
  VertexLayoutDescriptor? get defaultVertexLayout => _kTerrainLayout;

  // The terrain reads its model transform from FrameInfo and supplies its
  // own slot-1 instance buffer, so the encoder must leave slot 1 alone.
  @override
  bool get bindsModelTransformInstance => false;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    // Terrain runs its own vertex shader; material vertex variants do not
    // apply, so an override is accepted and ignored.
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    // Selection distances are measured in terrain-local space. The shadow
    // and depth passes hand this the same world camera position as the
    // color pass, so every pass draws one consistent selection.
    _inverseModel.copyInverse(modelTransform);
    _localCamera.setFrom(cameraPosition);
    _inverseModel.transform3(_localCamera);
    lod.lastCamera.setFrom(_localCamera);
    lod.hasCamera = true;
    _select(_localCamera);

    // Slot 0, the shared patch grid.
    bindGeometryBuffers(pass);

    _localToClip
      ..setFrom(cameraTransform)
      ..multiply(modelTransform);
    _cull(_localToClip);

    // Slot 1, the visible node instances.
    if (_visibleCount > 0) {
      final liveBytes = ByteData.sublistView(_visible, 0, _visibleCount * 4);
      pass.bindVertexBuffer(instanceTransients.emplace(liveBytes), slot: 1);
    }

    final info = _frameInfo;
    info.setRange(0, 16, cameraTransform.storage);
    info.setRange(16, 32, modelTransform.storage);
    info[32] = cameraPosition.x;
    info[33] = cameraPosition.y;
    info[34] = cameraPosition.z;
    info[36] = _localCamera.x;
    info[37] = _localCamera.y;
    info[38] = _localCamera.z;
    info[40] = region.coord.x * data.regionSize;
    info[41] = region.coord.z * data.regionSize;
    info[42] = data.sampleSpacing;
    info[43] = data.resolution.toDouble();
    info[44] = lod.baseRange;
    info[45] = lod.morphStartFraction;
    info[46] = kTerrainPatchQuads.toDouble();
    info[48] = currentDrawDepthOffset[0];
    info[49] = currentDrawDepthOffset[1];
    pass.bindUniform(
      vertexShader.cachedUniformSlot('FrameInfo'),
      transientsBuffer.emplace(ByteData.sublistView(info)),
    );
    pass.bindTexture(
      vertexShader.cachedUniformSlot('height_texture'),
      gpuData.heightTexture,
      sampler: _nearestClamp,
    );
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    if (_visibleCount == 0) return;
    drawIndexedCompat(pass, _kPatchIndexCount, instanceCount: _visibleCount);
  }

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  // The shared patch grid, built once per process. Slot 0 carries only the
  // patch UV; position comes entirely from the instance and the height
  // fetch.
  static const int _kPatchVertexCount =
      (kTerrainPatchQuads + 1) * (kTerrainPatchQuads + 1);
  static const int _kPatchIndexCount =
      kTerrainPatchQuads * kTerrainPatchQuads * 6;
  static ({gpu.BufferView vertices, gpu.BufferView indices})? _patch;

  static ({gpu.BufferView vertices, gpu.BufferView indices}) _sharedPatch() {
    final cached = _patch;
    if (cached != null) return cached;
    const verts = kTerrainPatchQuads + 1;
    final uvs = Float32List(_kPatchVertexCount * 2);
    for (var r = 0; r < verts; r++) {
      for (var c = 0; c < verts; c++) {
        uvs[(r * verts + c) * 2] = c / kTerrainPatchQuads;
        uvs[(r * verts + c) * 2 + 1] = r / kTerrainPatchQuads;
      }
    }
    final indices = Uint16List(_kPatchIndexCount);
    var write = 0;
    for (var r = 0; r < kTerrainPatchQuads; r++) {
      for (var c = 0; c < kTerrainPatchQuads; c++) {
        final i0 = r * verts + c;
        final i1 = i0 + 1;
        final i2 = i0 + verts;
        final i3 = i2 + 1;
        // Counter-clockwise seen from +Y, the engine's model-space front.
        indices[write++] = i0;
        indices[write++] = i2;
        indices[write++] = i1;
        indices[write++] = i1;
        indices[write++] = i2;
        indices[write++] = i3;
      }
    }
    final vertexBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(uvs),
    );
    final indexBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(indices),
    );
    final patch = (
      vertices: gpu.BufferView(
        vertexBuffer,
        offsetInBytes: 0,
        lengthInBytes: uvs.lengthInBytes,
      ),
      indices: gpu.BufferView(
        indexBuffer,
        offsetInBytes: 0,
        lengthInBytes: indices.lengthInBytes,
      ),
    );
    _patch = patch;
    return patch;
  }
}

/// The terrain pipeline layout, slot 0 the shared patch UVs, slot 1 the
/// per-node instance data.
final VertexLayoutDescriptor _kTerrainLayout = VertexLayoutDescriptor(
  buffers: const [
    VertexBufferDescriptor(
      strideInBytes: 8,
      attributes: [
        VertexAttributeDescriptor(
          name: 'patch_uv',
          format: gpu.VertexFormat.float32x2,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: 16,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'i_patch',
          format: gpu.VertexFormat.float32x4,
        ),
      ],
    ),
  ],
);
