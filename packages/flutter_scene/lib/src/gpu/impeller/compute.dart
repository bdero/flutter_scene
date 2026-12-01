part of '_gpu.dart';

// Compute arrived in Flutter GPU with Flutter 3.53, after this package's
// floor, so these reach that API by name and report no compute on an older
// engine. The extension types wrap Flutter GPU's own objects, costing only a
// dynamic call each.
// TODO(min-flutter-3.53): call the Flutter GPU members directly once the
// minimum Flutter version is 3.53 or newer, and make these types aliases of
// ComputePipeline, ComputePass and StorageBufferSlot.
// ignore_for_file: avoid_dynamic_calls

bool? _supportsCompute;

/// Whether the active context runs compute shaders. False on engines older
/// than Flutter 3.53 and on OpenGL ES.
bool get supportsCompute {
  final known = _supportsCompute;
  if (known != null) return known;
  final GpuContext context;
  try {
    context = gpuContext;
  } on Exception {
    // No context where Impeller is off; ask again once there is one.
    return false;
  }
  try {
    return _supportsCompute = (context as dynamic).supportsCompute as bool;
  } on NoSuchMethodError {
    return _supportsCompute = false;
  }
}

/// The active context's compute limits, or [GpuComputeLimits.none] without
/// compute.
GpuComputeLimits get computeLimits {
  if (!supportsCompute) return GpuComputeLimits.none;
  final dynamic context = gpuContext;
  (int, int, int) extent(dynamic e) => (e.x as int, e.y as int, e.z as int);
  return GpuComputeLimits(
    maxWorkgroupInvocations: context.maxComputeWorkgroupInvocations as int,
    maxWorkgroupSize: extent(context.maxComputeWorkgroupSize),
    maxWorkgroupCount: extent(context.maxComputeWorkgroupCount),
    maxSharedMemoryBytes: context.maxComputeSharedMemorySizeInBytes as int,
    minStorageBufferOffsetAlignment:
        context.minimumStorageBufferByteAlignment as int,
  );
}

Never _noCompute() => throw UnsupportedError(
  'Compute needs Flutter 3.53 or newer on Metal or Vulkan. Check '
  'supportsCompute first.',
);

/// A pipeline that runs [computeShader]. Check [supportsCompute] first.
GpuComputePipeline createComputePipeline(Shader computeShader) {
  if (!supportsCompute) _noCompute();
  return GpuComputePipeline._(
    (gpuContext as dynamic).createComputePipeline(computeShader) as Object,
  );
}

/// Begins a compute pass on [commandBuffer], ending its open pass.
GpuComputePass createComputePass(CommandBuffer commandBuffer) {
  if (!supportsCompute) _noCompute();
  return GpuComputePass._(
    (commandBuffer as dynamic).createComputePass() as Object,
  );
}

/// The storage buffer whose block is named [name] in [shader].
GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) {
  if (!supportsCompute) _noCompute();
  return GpuStorageBufferSlot._(
    (shader as dynamic).getStorageBufferSlot(name) as Object,
  );
}

/// Whether compute shaders can write directly to storage textures
/// (`image2D`/`image3D`).
// TODO(flutter-gpu-storage-texture): query ComputePass.bindStorageTexture
// directly once package:flutter_gpu exposes writable storage-texture bindings.
bool get supportsStorageTextures => false;

/// Whether render passes can bind read-only storage buffers to vertex/fragment
/// shaders.
// TODO(flutter-gpu-render-storage-buffer): query RenderPass.bindStorageBuffer
// directly once package:flutter_gpu exposes storage-buffer bindings on
// RenderPass.
bool get supportsRenderStorageBuffers => false;

/// Binds a read-only storage buffer to [pass] for a vertex/fragment shader.
void bindRenderPassStorageBuffer(
  RenderPass pass,
  GpuStorageBufferSlot slot,
  BufferView bufferView,
) {
  try {
    (pass as dynamic).bindStorageBuffer(slot._slot, bufferView);
  } on NoSuchMethodError {
    throw UnsupportedError(
      'RenderPass storage buffer bindings require a backend that supports '
      'supportsRenderStorageBuffers (or bind the StorageBuffer as a vertex '
      'stream instead).',
    );
  }
}

/// Whether render passes support GPU-driven indirect draws.
// TODO(flutter-gpu-indirect-draw): query directly once package:flutter_gpu
// exposes RenderPass.drawIndirect and RenderPass.drawIndexedIndirect.
bool get supportsIndirectDraw => false;

/// Whether compute passes support GPU-driven indirect dispatch.
// TODO(flutter-gpu-indirect-dispatch): query directly once package:flutter_gpu
// exposes ComputePass.dispatchIndirect.
bool get supportsIndirectDispatch => false;

/// Whether GPU buffers support direct async host readback.
// TODO(flutter-gpu-buffer-readback): query directly once package:flutter_gpu
// exposes DeviceBuffer host readback (or add a vertex-stream RGBA8 blit pass).
bool get supportsBufferReadback => false;

/// Whether GPU textures can be read back asynchronously into CPU memory.
///
/// On native Impeller, readback runs through `Texture.asImage()` +
/// `toByteData(rawRgba)`, which supports only 8-bit UNorm 2D formats at
/// `mipLevel == 0` and `slice == 0` (float/HDR formats and nonzero mip/slice
/// levels throw `UnsupportedError` until Flutter GPU exposes host buffer
/// readback).
// TODO(flutter-gpu-buffer-readback): wire CommandBuffer.copyTextureToBuffer +
// DeviceBuffer readback once package:flutter_gpu exposes host buffer reads so
// float formats and arbitrary mip/slice levels read back directly too.
// TODO(gles-readback): on GLES before Flutter 3.53, ui.Image.toByteData reads
// on the IO thread and can observe stale bytes (flutter/flutter#195927); route
// GLES through a PictureRecorder blit workaround when targeting older engines.
bool get supportsTextureReadback => true;

/// Encodes a non-indexed indirect draw reading a 16-byte `DrawIndirectArgs`
/// struct from [indirectBuffer] at [offsetInBytes].
void drawIndirectPass(
  RenderPass pass,
  DeviceBuffer indirectBuffer, {
  int offsetInBytes = 0,
}) {
  try {
    (pass as dynamic).drawIndirect(
      indirectBuffer,
      offsetInBytes: offsetInBytes,
    );
  } on NoSuchMethodError {
    throw UnsupportedError(
      'Indirect draws require a backend where supportsIndirectDraw is true.',
    );
  }
}

/// Encodes an indexed indirect draw reading a 20-byte
/// `DrawIndexedIndirectArgs` struct from [indirectBuffer] at [offsetInBytes].
void drawIndexedIndirectPass(
  RenderPass pass,
  DeviceBuffer indirectBuffer, {
  int offsetInBytes = 0,
}) {
  try {
    (pass as dynamic).drawIndexedIndirect(
      indirectBuffer,
      offsetInBytes: offsetInBytes,
    );
  } on NoSuchMethodError {
    throw UnsupportedError(
      'Indexed indirect draws require a backend where supportsIndirectDraw is '
      'true.',
    );
  }
}

/// Asynchronously reads [lengthInBytes] bytes from [buffer] starting at
/// [offsetInBytes].
// TODO(flutter-gpu-buffer-readback): implement vertex-stream RGBA8 blit
// fallback or use DeviceBuffer host readback once flutter_gpu exposes it.
Future<Uint8List> readBufferAsync(
  DeviceBuffer buffer, {
  int offsetInBytes = 0,
  required int lengthInBytes,
}) async {
  throw UnsupportedError(
    'Async GPU buffer readback is not yet available on native Impeller '
    '(supportsBufferReadback is false).',
  );
}

/// Asynchronously reads [texture] via `Texture.asImage()` and packs tightly
/// into the texture's native [PixelFormat] byte layout matching WebGPU.
///
/// Only `mipLevel == 0` and `slice == 0` on 8-bit UNorm formats are supported
/// through `asImage()`.
Future<Uint8List> readTextureAsync(
  Texture texture, {
  int mipLevel = 0,
  int slice = 0,
}) async {
  if (mipLevel != 0 || slice != 0) {
    throw UnsupportedError(
      'Native readTextureAsync currently supports only mipLevel 0 and slice 0.',
    );
  }
  final format = texture.format;
  if (format != PixelFormat.r8g8b8a8UNormInt &&
      format != PixelFormat.r8g8b8a8UNormIntSRGB &&
      format != PixelFormat.b8g8r8a8UNormInt &&
      format != PixelFormat.b8g8r8a8UNormIntSRGB &&
      format != PixelFormat.r8UNormInt &&
      format != PixelFormat.r8g8UNormInt &&
      format != PixelFormat.a8UNormInt) {
    throw UnsupportedError(
      'Native readTextureAsync via Texture.asImage() supports only 8-bit UNorm '
      'formats (got $format).',
    );
  }
  final image = texture.asImage();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) {
      throw StateError('Texture.asImage().toByteData() returned null.');
    }
    final rgba = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final pixelCount = texture.width * texture.height;
    if (format == PixelFormat.r8UNormInt) {
      final out = Uint8List(pixelCount);
      for (var i = 0; i < pixelCount; i++) {
        out[i] = rgba[i * 4];
      }
      return out;
    }
    if (format == PixelFormat.a8UNormInt) {
      final out = Uint8List(pixelCount);
      for (var i = 0; i < pixelCount; i++) {
        out[i] = rgba[i * 4 + 3];
      }
      return out;
    }
    if (format == PixelFormat.r8g8UNormInt) {
      final out = Uint8List(pixelCount * 2);
      for (var i = 0; i < pixelCount; i++) {
        out[i * 2] = rgba[i * 4];
        out[i * 2 + 1] = rgba[i * 4 + 1];
      }
      return out;
    }
    if (format == PixelFormat.b8g8r8a8UNormInt ||
        format == PixelFormat.b8g8r8a8UNormIntSRGB) {
      final out = Uint8List(pixelCount * 4);
      for (var i = 0; i < pixelCount; i++) {
        final p = i * 4;
        out[p] = rgba[p + 2];
        out[p + 1] = rgba[p + 1];
        out[p + 2] = rgba[p];
        out[p + 3] = rgba[p + 3];
      }
      return out;
    }
    return rgba;
  } finally {
    image.dispose();
  }
}

/// A Flutter GPU `ComputePipeline`.
/// {@category Rendering}
extension type GpuComputePipeline._(Object _pipeline) {
  Shader get shader => (_pipeline as dynamic).shader as Shader;
}

/// A Flutter GPU `StorageBufferSlot`.
/// {@category Rendering}
extension type GpuStorageBufferSlot._(Object _slot) {
  Shader get shader => (_slot as dynamic).shader as Shader;
  String get storageBufferName =>
      (_slot as dynamic).storageBufferName as String;
  int get sizeInBytes => (_slot as dynamic).sizeInBytes as int;
  int get runtimeArrayStrideInBytes =>
      (_slot as dynamic).runtimeArrayStrideInBytes as int;
}

/// A Flutter GPU `ComputePass`.
/// {@category Rendering}
extension type GpuComputePass._(Object _pass) {
  void bindPipeline(GpuComputePipeline pipeline) =>
      (_pass as dynamic).bindPipeline(pipeline._pipeline);

  void bindStorageBuffer(GpuStorageBufferSlot slot, BufferView bufferView) =>
      (_pass as dynamic).bindStorageBuffer(slot._slot, bufferView);

  void bindUniform(UniformSlot slot, BufferView bufferView) =>
      (_pass as dynamic).bindUniform(slot, bufferView);

  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) => (_pass as dynamic).bindTexture(slot, texture, sampler: sampler);

  // TODO(flutter-gpu-storage-texture): bind directly once package:flutter_gpu
  // exposes ComputePass.bindStorageTexture.
  void bindStorageTexture(
    UniformSlot slot,
    Texture texture, {
    int mipLevel = 0,
  }) {
    try {
      (_pass as dynamic).bindStorageTexture(slot, texture, mipLevel: mipLevel);
    } on NoSuchMethodError {
      throw UnsupportedError(
        'Writable storage textures require a backend where '
        'supportsStorageTextures is true.',
      );
    }
  }

  void clearBindings() => (_pass as dynamic).clearBindings();

  void dispatch(
    int workgroupCountX, [
    int workgroupCountY = 1,
    int workgroupCountZ = 1,
  ]) => (_pass as dynamic).dispatch(
    workgroupCountX,
    workgroupCountY,
    workgroupCountZ,
  );

  // TODO(flutter-gpu-indirect-dispatch): call directly once package:flutter_gpu
  // exposes ComputePass.dispatchIndirect.
  void dispatchIndirect(DeviceBuffer indirectBuffer, {int offsetInBytes = 0}) {
    try {
      (_pass as dynamic).dispatchIndirect(
        indirectBuffer,
        offsetInBytes: offsetInBytes,
      );
    } on NoSuchMethodError {
      throw UnsupportedError(
        'Indirect compute dispatch requires a backend where '
        'supportsIndirectDispatch is true.',
      );
    }
  }

  void end() => (_pass as dynamic).end();
}
