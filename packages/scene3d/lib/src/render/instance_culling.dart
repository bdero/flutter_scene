import 'dart:typed_data';

import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/geometry/vertex_layout.dart';
import 'package:scene3d/src/instanced_mesh.dart';
import 'package:scene3d/src/render/depth_raster.dart';
import 'package:scene3d/src/render/engine_compute_shaders.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/mesh_draw_selection.dart';
import 'package:scene3d/src/render/render_graph.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/render/render_stats.dart';
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/scene_encoder.dart' show tryResolvePipeline;
import 'package:scene3d/src/shaders.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/storage_buffer.dart';
import 'package:vector_math/vector_math.dart';

part 'instance_id_culling.dart';

/// The vertex stream and matching command for one opaque draw.
final class CulledInstances {
  CulledInstances._(
    this.geometry,
    this.flipped,
    this.vertices,
    this.arguments, {
    this.idShader,
    this.idLayout,
    this.records,
    this.recordSlot,
  });

  final Geometry geometry;
  final gpu.BufferView vertices;
  final gpu.BufferView arguments;
  final bool flipped;
  final gpu.Shader? idShader;
  final VertexLayoutDescriptor? idLayout;
  final gpu.BufferView? records;
  final gpu.GpuStorageBufferSlot? recordSlot;

  void bindInstances(gpu.RenderPass pass) {
    pass.bindVertexBuffer(vertices, slot: geometry.vertexStreamCount);
    if (records != null) {
      gpu.bindRenderPassStorageBuffer(pass, recordSlot!, records!);
      activeRenderCounters.instanceIdDraws++;
    }
  }

  static gpu.BufferView _output(int bytes) => StorageBuffer.allocate(
    byteLength: bytes,
    hostVisible: false,
  ).asBufferView();
}

/// Persistent inputs are immutable while the GPU might read them. Outputs are
/// GPU-only: each view resets, compacts and draws in queue order before the
/// next view writes them, even with multiple frames in flight.
final class _Inputs {
  _Inputs(this.version, Float32List bounds, Float32List data, this.flipped)
    : bounds = _upload(bounds),
      records = _upload(data);

  final int version;
  final gpu.BufferView bounds;
  final gpu.BufferView records;
  final bool flipped;
  List<CulledInstances>? packed;
  _IdBatch? ids;

  static gpu.BufferView _upload(Float32List data) {
    final buffer = StorageBuffer.fromData(data);
    buffer.deviceBuffer.restoreContents = () => buffer.writeBytes(data);
    return buffer.asBufferView();
  }
}

final class _Kernel {
  _Kernel(gpu.Shader shader)
    : pipeline = gpu.createComputePipeline(shader),
      bounds = gpu.getStorageBufferSlot(shader, 'InstanceBounds'),
      source = gpu.getStorageBufferSlot(shader, 'InstanceSource'),
      output = gpu.getStorageBufferSlot(shader, 'InstanceOutput'),
      draw = gpu.getStorageBufferSlot(shader, 'InstanceDraw'),
      info = shader.cachedUniformSlot('InstanceCullInfo');

  final gpu.GpuComputePipeline pipeline;
  final gpu.GpuStorageBufferSlot bounds, source, output, draw;
  final gpu.UniformSlot info;
}

/// Encodes the compute work before the view opens its color render pass.
/// A null result leaves the regular CPU cull and direct draw in charge.
abstract final class InstanceCulling {
  static final _inputs = Expando<_Inputs>('instance culling');
  static _Kernel? _kernel;
  static bool _failed = false;
  static final _params = Uint32List(28);
  static final _planes = Float32List.view(_params.buffer);

  static List<CulledInstances>? encode(
    gpu.CommandBuffer commands,
    RenderItem item,
    Frustum frustum, {
    required Matrix4 clip,
    required Vector3 eye,
    required Vector3 forward,
    required Size2D dimensions,
    required DepthRaster raster,
    required bool allowIds,
    required TransientTexturePool? occlusionPool,
    required InstanceVisibilityPass? visibility,
  }) {
    final geometry = item.geometry;
    final bounds = item.instanceWorldBounds;
    final data = item.instanceWorldData;
    final winding = item.instanceWorldWindingFlipped;
    if (_failed ||
        !gpu.supportsCompute ||
        !gpu.supportsIndirectDraw ||
        !item.material.drawsOpaque ||
        item.material.displayReferred ||
        item.lod != null ||
        hasMeshDrawSelector(item) ||
        geometry is! UnskinnedGeometry ||
        geometry.morphTargets != null ||
        !geometry.drawsInstancesTogether ||
        geometry.indirectDrawBuffer != null ||
        geometry.drawElementCount == 0 ||
        bounds == null ||
        data == null ||
        winding == null ||
        winding.isEmpty) {
      return null;
    }
    final count = winding.length;
    final groups = (count + 63) ~/ 64;
    final limits = gpu.computeLimits;
    // Keep each binding within WebGPU's portable 128 MiB limit.
    if (groups > limits.maxWorkgroupCount.$1 ||
        limits.maxWorkgroupInvocations < 64 ||
        limits.maxWorkgroupSize.$1 < 64 ||
        data.lengthInBytes > 128 * 1024 * 1024) {
      return null;
    }

    final library = EngineComputeShaders.request();
    if (library == null) return null;
    try {
      var inputs = _inputs[item];
      if (inputs == null || inputs.version != item.instanceDataVersion) {
        final first = winding.first;
        if (winding.any((value) => value != first)) return null;
        final previous = inputs;
        inputs = _Inputs(item.instanceDataVersion, bounds, data, first != 0);
        if (previous != null &&
            previous.flipped == inputs.flipped &&
            previous.records.lengthInBytes == data.lengthInBytes) {
          inputs.packed = previous.packed;
          // Reuse only GPU-written output ranges. Each version must bind
          // its own immutable record buffer for vertex fetch.
          inputs.ids = previous.ids;
        }
        _inputs[item] = inputs;
      }
      _plane(0, frustum.plane0);
      _plane(4, frustum.plane1);
      _plane(8, frustum.plane2);
      _plane(12, frustum.plane3);
      _plane(16, frustum.plane4);
      _plane(20, frustum.plane5);
      final mesh = item.drawSource;
      if (allowIds &&
          mesh is InstancedMesh &&
          mesh.compactInstanceIds &&
          _IdBatch.supported(item, mesh)) {
        final batch = inputs.ids;
        if (batch == null || !batch.matches(mesh, inputs)) {
          inputs.ids = _IdBatch(
            library,
            mesh,
            inputs,
            count,
            reuse: batch?.mesh == mesh ? batch : null,
          );
        }
        return inputs.ids!.encode(
          commands,
          inputs,
          _planes,
          clip,
          eye,
          forward,
          dimensions,
          raster,
          occlusionPool,
          visibility,
          item,
        );
      }
      final kernel = _kernel ??= _Kernel(library['CullInstances']!);
      if (inputs.packed?.first.geometry != geometry) {
        inputs.packed = [
          CulledInstances._(
            geometry,
            inputs.flipped,
            CulledInstances._output(data.lengthInBytes),
            CulledInstances._output(20),
          ),
        ];
      }
      final draw = inputs.packed!.single;
      _params[24] = 0;
      _params[25] = data.length ~/ count;
      _params[26] = geometry.drawElementCount;
      final pass = gpu.createComputePass(commands);
      try {
        pass
          ..bindPipeline(kernel.pipeline)
          ..bindStorageBuffer(kernel.bounds, inputs.bounds)
          ..bindStorageBuffer(kernel.source, inputs.records)
          ..bindStorageBuffer(kernel.output, draw.vertices)
          ..bindStorageBuffer(kernel.draw, draw.arguments)
          ..bindUniform(
            kernel.info,
            uniformTransients.emplace(scratchBytesOf(_params)),
          )
          ..dispatch(1);
        _params[24] = count;
        pass
          ..bindUniform(
            kernel.info,
            uniformTransients.emplace(scratchBytesOf(_params)),
          )
          ..dispatch(groups);
      } finally {
        pass.end();
      }
      return inputs.packed;
    } catch (error, stack) {
      _failed = true;
      reportEngineError(
        error,
        stack,
        context:
            'while culling instances in compute. Falling back to CPU culling',
      );
      return null;
    }
  }

  static void _plane(int offset, Plane plane) {
    _planes.setAll(offset, plane.normal.storage);
    _planes[offset + 3] = plane.constant;
  }
}
