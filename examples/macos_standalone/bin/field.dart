import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/column_field.dart';

/// Compute culling, compaction and an indexed indirect draw on one queue.
final class GpuField extends ColumnField {
  static const bundle = 'assets/field.shaderbundle';

  static Future<GpuField> create(
    MetalBackend backend,
    int width,
    int height, {
    int side = 256,
    bool city = false,
  }) async {
    final library = await backend.loadShaderLibraryAsync(bundle);
    return GpuField._(backend, width, height, library, side, city);
  }

  GpuField._(
    MetalBackend backend,
    int width,
    int height,
    gpu.ShaderLibrary library,
    int side,
    bool city,
  ) : reset = backend.createComputePipeline(library['Reset']!),
      cull = backend.createComputePipeline(library['Cull']!),
      super(backend, width, height, library, side, city: city) {
    candidates = upload(gridData());
    visible = whole(
      backend.createStorageDeviceBuffer(.devicePrivate, count * 16),
    );
    arguments = whole(backend.createStorageDeviceBuffer(.devicePrivate, 5 * 4));
  }
  final gpu.GpuComputePipeline reset, cull;
  late final gpu.BufferView candidates, visible, arguments;

  @override
  void prepare(
    gpu.CommandBuffer commands,
    gpu.BufferView camera,
    Float32List data,
  ) {
    final slot = backend.getStorageBufferSlot;
    // Ordering is entirely on one Metal command queue. Reset in a separate
    // dispatch because a workgroup barrier cannot synchronize all groups.
    backend.createComputePass(commands)
      ..bindPipeline(reset)
      ..bindStorageBuffer(slot(reset.shader, 'Arguments'), arguments)
      ..bindUniform(reset.shader.getUniformSlot('Camera'), camera)
      ..dispatch(1)
      ..bindPipeline(cull)
      ..bindStorageBuffer(slot(cull.shader, 'Candidates'), candidates)
      ..bindStorageBuffer(slot(cull.shader, 'Visible'), visible)
      ..bindStorageBuffer(slot(cull.shader, 'Arguments'), arguments)
      ..bindUniform(cull.shader.getUniformSlot('Camera'), camera)
      ..dispatch((count + 63) ~/ 64)
      ..end();
  }

  @override
  void drawInstances(gpu.RenderPass pass) {
    backend.bindRenderPassStorageBuffer(
      pass,
      backend.getStorageBufferSlot(columns.vertexShader, 'Visible'),
      visible,
    );
    backend.drawIndexedIndirectPass(pass, arguments.buffer);
  }

  /// Diagnostic readback only, after the last submission has completed.
  Future<int> readCount() async {
    final bytes = await backend.readBufferAsync(
      arguments.buffer,
      offsetInBytes: 4,
      lengthInBytes: 4,
    );
    return ByteData.sublistView(bytes).getUint32(0, Endian.host);
  }

  @override
  void dispose() {
    for (final view in [candidates, visible, arguments]) {
      backend.host.releaseBuffer(view.buffer);
    }
    super.dispose();
  }
}
