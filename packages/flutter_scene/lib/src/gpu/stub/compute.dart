part of '_gpu.dart';

// Compute through the shim's own names. Flutter GPU's compute types are
// deliberately absent here, so shared code that names them fails analysis
// instead of failing to compile on an engine that predates them.

/// Whether the active context runs compute shaders.
bool get supportsCompute => _stub();

/// The active context's compute limits.
GpuComputeLimits get computeLimits => _stub();

/// A pipeline that runs [computeShader]. Check [supportsCompute] first.
GpuComputePipeline createComputePipeline(Shader computeShader) => _stub();

/// Begins a compute pass on [commandBuffer], ending its open pass.
GpuComputePass createComputePass(CommandBuffer commandBuffer) => _stub();

/// The storage buffer whose block is named [name] in [shader].
GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) =>
    _stub();

/// Whether compute shaders can write directly to storage textures.
bool get supportsStorageTextures => _stub();

/// Whether render passes can bind read-only storage buffers to vertex/fragment
/// shaders.
bool get supportsRenderStorageBuffers => _stub();

/// Binds a read-only storage buffer to [pass] for a vertex/fragment shader.
void bindRenderPassStorageBuffer(
  RenderPass pass,
  GpuStorageBufferSlot slot,
  BufferView bufferView,
) => _stub();

/// Whether render passes support GPU-driven indirect draws.
bool get supportsIndirectDraw => _stub();

/// Whether compute passes support GPU-driven indirect dispatch.
bool get supportsIndirectDispatch => _stub();

/// Whether GPU buffers can be read back asynchronously into CPU memory.
bool get supportsBufferReadback => _stub();

/// Whether GPU textures can be read back asynchronously into CPU memory.
bool get supportsTextureReadback => _stub();

/// Encodes a non-indexed indirect draw.
void drawIndirectPass(
  RenderPass pass,
  DeviceBuffer indirectBuffer, {
  int offsetInBytes = 0,
}) => _stub();

/// Encodes an indexed indirect draw.
void drawIndexedIndirectPass(
  RenderPass pass,
  DeviceBuffer indirectBuffer, {
  int offsetInBytes = 0,
}) => _stub();

/// Asynchronously reads [lengthInBytes] bytes from [buffer].
Future<Uint8List> readBufferAsync(
  DeviceBuffer buffer, {
  int offsetInBytes = 0,
  required int lengthInBytes,
}) => _stub();

/// Asynchronously reads one [mipLevel] and [slice] of [texture].
Future<Uint8List> readTextureAsync(
  Texture texture, {
  int mipLevel = 0,
  int slice = 0,
}) => _stub();

/// A compute pipeline built from one compute shader.
/// {@category Rendering}
abstract base class GpuComputePipeline {
  Shader get shader;
}

/// A storage buffer a compute shader declares.
/// {@category Rendering}
abstract base class GpuStorageBufferSlot {
  Shader get shader;
  String get storageBufferName;

  /// The block size, counting a trailing runtime-sized array as empty.
  int get sizeInBytes;

  /// The stride of the block's trailing runtime-sized array, or 0.
  int get runtimeArrayStrideInBytes;
}

/// A pass that dispatches compute shaders. Bindings persist across
/// dispatches, and each dispatch sees every earlier write.
/// {@category Rendering}
abstract base class GpuComputePass {
  void bindPipeline(GpuComputePipeline pipeline);
  void bindStorageBuffer(GpuStorageBufferSlot slot, BufferView bufferView);
  void bindUniform(UniformSlot slot, BufferView bufferView);
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  });
  void bindStorageTexture(
    UniformSlot slot,
    Texture texture, {
    int mipLevel = 0,
  });
  void clearBindings();

  /// Dispatches workgroups, not invocations.
  void dispatch(
    int workgroupCountX, [
    int workgroupCountY = 1,
    int workgroupCountZ = 1,
  ]);

  /// Dispatches workgroups using a 12-byte `DispatchIndirectArgs` struct.
  void dispatchIndirect(DeviceBuffer indirectBuffer, {int offsetInBytes = 0});
  void end();
}
