part of '../scene_metal.dart';

const _alignment = 16;
const _maxGroups = 65535;

base mixin _MetalCompute on GpuBackend {
  _Context get _context;

  @override
  bool get supportsCompute => true;
  @override
  bool get supportsComputeDepthSampling => true;
  @override
  bool get supportsIndirectDispatch => true;
  @override
  bool get supportsIndirectDraw => true;
  @override
  bool get supportsIndexedMultiDraw => _context.device.supportsFamily(.apple7);
  late final _drawKernel = _DrawKernel(_context.device);

  @override
  GpuIndexedMultiDraw createIndexedMultiDraw(IndexedDrawList list) {
    if (!supportsIndexedMultiDraw) {
      throw UnsupportedError('Metal ICB requires Apple silicon');
    }
    return _MultiDraw(_context, list, _drawKernel);
  }

  @override
  bool get supportsRenderStorageBuffers => true;
  @override
  bool get supportsStorageTextures => true;
  @override
  bool get supportsBufferReadback => true;

  @override
  late final GpuComputeLimits computeLimits = _limits(_context.device);

  static GpuComputeLimits _limits(MTLDevice device) {
    final size = device.maxThreadsPerThreadgroup;
    return GpuComputeLimits(
      maxWorkgroupInvocations: size.width,
      maxWorkgroupSize: (size.width, size.height, size.depth),
      maxWorkgroupCount: (_maxGroups, _maxGroups, _maxGroups),
      maxSharedMemoryBytes: device.maxThreadgroupMemoryLength,
      minStorageBufferOffsetAlignment: _alignment,
    );
  }

  @override
  GpuComputePipeline createComputePipeline(Shader computeShader) =>
      _ComputePipeline(computeShader as _Shader);

  @override
  GpuComputePass createComputePass(CommandBuffer commandBuffer) {
    final commands = commandBuffer as _Commands;
    commands.checkOpen();
    commands.endPass();
    return commands.compute = _ComputePass(commands);
  }

  @override
  GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) {
    final metal = shader as _Shader;
    if (!metal.storage.blocks.containsKey(name)) {
      throw ArgumentError('Unknown storage buffer $name in ${metal.name}');
    }
    return metal._storageSlots[name] ??= _StorageSlot(metal, name);
  }

  @override
  void bindRenderPassStorageBuffer(
    RenderPass pass,
    GpuStorageBufferSlot slot,
    BufferView bufferView,
  ) {
    final render = pass as _Pass;
    final storage = slot as _StorageSlot;
    final vertex = storage.shader.stage == .vertex;
    final pipeline = render.pipeline;
    if (pipeline == null ||
        !identical(
          vertex ? pipeline.vertexShader : pipeline.fragmentShader,
          slot.shader,
        )) {
      throw StateError(
        'Storage slot does not belong to the bound render pipeline',
      );
    }
    final block = storage.block;
    final buffer = block.validate(bufferView);
    final index = block.index;
    if (vertex) {
      render.encoder.setVertexBuffer(
        buffer,
        offset: bufferView.offsetInBytes,
        index: index,
      );
    } else {
      render.encoder.setFragmentBuffer(
        buffer,
        offset: bufferView.offsetInBytes,
        index: index,
      );
    }
  }

  @override
  void drawIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) {
    final args = _arguments(indirectBuffer, offsetInBytes, 16);
    final render = pass as _Pass;
    render._prepare();
    render.encoder.drawPrimitivesWithIndirectBuffer(
      type: render.primitive,
      indirectBuffer: args,
      indirectBufferOffset: offsetInBytes,
    );
  }

  @override
  void drawIndexedIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) {
    final args = _arguments(indirectBuffer, offsetInBytes, 20);
    final render = pass as _Pass;
    final view =
        render.indices ??
        (throw StateError('Bind an index buffer before drawing'));
    final short = render.indexType == .int16;
    final stride = short ? 2 : 4;
    final index = _view(view, alignment: stride, minimum: stride);
    render._prepare();
    render.encoder.drawIndexedPrimitivesWithIndirectBuffer(
      type: render.primitive,
      indexType: short ? .uint16 : .uint32,
      indexBuffer: index,
      indexBufferOffset: view.offsetInBytes,
      indirectBuffer: args,
      indirectBufferOffset: offsetInBytes,
    );
  }

  @override
  Future<Uint8List> readBufferAsync(
    DeviceBuffer buffer, {
    int offsetInBytes = 0,
    required int lengthInBytes,
  }) async {
    final source = buffer as _Buffer;
    if (!source.isValid) throw StateError('Released buffer');
    RangeError.checkValidRange(
      offsetInBytes,
      offsetInBytes + lengthInBytes,
      source.sizeInBytes,
    );
    if (lengthInBytes == 0) return Uint8List(0);
    // Snapshot on the command queue so later submissions can reuse the source.
    final copy = _Buffer(_context.device, .hostVisible, lengthInBytes);
    try {
      final commands = _Commands(_context);
      final blit = commands.cmd.makeBlitCommandEncoder()!;
      blit.copyWithSize(
        from: source.native,
        sourceOffset: offsetInBytes,
        to: copy.native,
        destinationOffset: 0,
        size: lengthInBytes,
      );
      blit.endEncoding();
      final done = Completer<CompletionStatus>();
      commands.submit(completionCallback: done.complete);
      if (await done.future != .successful) {
        throw StateError('Metal readback failed');
      }
      return Uint8List.fromList(
        copy.native.contents().cast<Uint8>().asTypedList(lengthInBytes),
      );
    } finally {
      host.releaseBuffer(copy);
    }
  }
}

MTLBuffer _view(
  BufferView view, {
  int alignment = _alignment,
  int minimum = 1,
}) {
  final buffer = view.buffer as _Buffer;
  if (!buffer.isValid) throw StateError('Released buffer');
  if (view.offsetInBytes < 0 ||
      view.offsetInBytes % alignment != 0 ||
      view.lengthInBytes <= 0 ||
      view.lengthInBytes < minimum ||
      view.offsetInBytes + view.lengthInBytes > buffer.sizeInBytes) {
    throw ArgumentError('Invalid Metal buffer range or alignment');
  }
  return buffer.native;
}

MTLBuffer _arguments(DeviceBuffer buffer, int offset, int size) => _view(
  BufferView(buffer, offsetInBytes: offset, lengthInBytes: size),
  alignment: 4,
);

final class _Block {
  const _Block(this.index, this.size, this.stride);
  final int index, size, stride;

  MTLBuffer validate(BufferView view) {
    final buffer = _view(view, minimum: size);
    if (stride > 0 && (view.lengthInBytes - size) % stride != 0) {
      throw ArgumentError('Storage buffer ends in a partial element');
    }
    return buffer;
  }
}

final class _StorageLayout {
  final blocks = <String, _Block>{};
  (int, int, int)? group;

  // Older impellerc snapshots (including the bundled Scene kernels) omit
  // both fields. Recover only the declarations emitted by SPIRV-Cross.
  static final _device = RegExp(
    r'\bdevice\s+(\w+)\s*&\s*\w+\s*\[\[buffer\((\d+)\)\]\]',
  );
  static final _local = RegExp(
    r'\bgl_WorkGroupSize[^;]*=\s*uint3\((\d+)u?(?:,\s*(\d+)u?,\s*(\d+)u?)?\)',
  );

  _StorageLayout(bundle.BackendShader info) {
    final reflected = info.storageBuffers;
    final size = info.workgroupSize;
    if (size != null) group = (size.x, size.y, size.z);
    if (reflected != null) {
      for (final b in reflected) {
        blocks[b.name!] = _Block(
          b.extRes0,
          b.sizeInBytes,
          b.runtimeArrayStride,
        );
      }
    }
    if (reflected == null ||
        (group == null && info.stage == bundle.ShaderStage.kCompute)) {
      final source = utf8.decode(info.shader!);
      if (reflected == null) {
        for (final m in _device.allMatches(source)) {
          blocks[m[1]!] = _Block(int.parse(m[2]!), 0, 0);
        }
      }
      final m = _local.firstMatch(source);
      if (group == null && m != null) {
        final x = int.parse(m[1]!);
        group = (x, int.parse(m[2] ?? m[1]!), int.parse(m[3] ?? m[1]!));
      }
    }
  }
}

final class _StorageSlot extends GpuStorageBufferSlot {
  _StorageSlot(this.shader, this.storageBufferName);
  @override
  final _Shader shader;
  @override
  final String storageBufferName;
  _Block get block =>
      shader.storage.blocks[storageBufferName] ??
      (throw ArgumentError(
        'Unknown storage buffer $storageBufferName in ${shader.name}',
      ));
  @override
  int get sizeInBytes => block.size;
  @override
  int get runtimeArrayStrideInBytes => block.stride;
}

final class _ComputePipeline extends GpuComputePipeline {
  _ComputePipeline(this.shader) {
    refresh();
  }
  @override
  final _Shader shader;
  late MTLComputePipelineState state;
  late MTLSize threads;
  int _generation = -1;

  void refresh() {
    if (_generation == shader.generation) return;
    if (shader.info.stage != bundle.ShaderStage.kCompute) {
      throw ArgumentError('${shader.name} is not a compute shader');
    }
    final (x, y, z) =
        shader.storage.group ??
        (throw FormatException('Missing workgroup size for ${shader.name}'));
    final device = shader.context.device;
    final maxSize = device.maxThreadsPerThreadgroup;
    state =
        device.makeComputePipelineState(function: shader.function) ??
        (throw StateError('Could not build ${shader.name}'));
    if (x < 1 ||
        y < 1 ||
        z < 1 ||
        x > maxSize.width ||
        y > maxSize.height ||
        z > maxSize.depth ||
        x * y * z > state.maxTotalThreadsPerThreadgroup) {
      throw ArgumentError('Unsupported workgroup size $x x $y x $z');
    }
    threads = MTLSizeMake(x, y, z);
    _generation = shader.generation;
  }
}

// One serial Metal encoder per logical compute pass. Successive dispatches
// see earlier writes. A pipeline switch or reload invalidates native slots,
// while logical bindings remain keyed by shader.
final class _ComputePass extends GpuComputePass {
  _ComputePass(this.commands);
  final _Commands commands;
  _ComputePipeline? _pipeline;
  MTLComputeCommandEncoder? _encoder;
  MTLComputePipelineState? _bound;
  bool _storageDirty = true;
  bool _uniformsDirty = true;
  bool _texturesDirty = true;
  final _storage = <(_Shader, String), BufferView>{};
  final _uniforms = <UniformSlot, BufferView>{};
  final _textures = <UniformSlot, (MTLTexture, MTLSamplerState?)>{};

  void _check() {
    if (!identical(commands.compute, this)) {
      throw StateError('Compute pass has ended');
    }
  }

  @override
  void bindPipeline(GpuComputePipeline pipeline) {
    _check();
    _pipeline = pipeline as _ComputePipeline;
  }

  @override
  void bindStorageBuffer(GpuStorageBufferSlot slot, BufferView bufferView) {
    _check();
    final storage = slot as _StorageSlot;
    storage.block.validate(bufferView);
    _storageDirty = true;
    _storage[(storage.shader, storage.storageBufferName)] = bufferView;
  }

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) {
    _check();
    if (slot.sizeInBytes == null) {
      throw ArgumentError('Unknown uniform ${slot.uniformName}');
    }
    _view(bufferView, minimum: slot.sizeInBytes!);
    _uniformsDirty = true;
    _uniforms[slot] = bufferView;
  }

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    _check();
    if (!texture.isValid ||
        !texture.enableShaderReadUsage ||
        (slot as _Slot).textureIndex == null) {
      throw ArgumentError('Invalid sampled texture ${slot.uniformName}');
    }
    _texturesDirty = true;
    _textures[slot] = (
      (texture as _Texture).native,
      commands.context.samplerFor(texture, sampler),
    );
  }

  @override
  void bindStorageTexture(
    UniformSlot slot,
    Texture texture, {
    int mipLevel = 0,
  }) {
    _check();
    if (!texture.isValid ||
        !texture.enableShaderWriteUsage ||
        (slot as _Slot).textureIndex == null) {
      throw ArgumentError('Invalid storage texture ${slot.uniformName}');
    }
    RangeError.checkValidIndex(
      mipLevel,
      null,
      'mipLevel',
      texture.mipLevelCount,
    );
    final native = (texture as _Texture).native;
    final view = texture.mipLevelCount == 1
        ? native
        : native.makeTextureViewWithLevels(
            pixelFormat: native.pixelFormat,
            textureType: native.textureType,
            levels: (start: mipLevel, end: mipLevel + 1),
            slices: (
              start: 0,
              end: texture.textureType == .texture3D ? 1 : texture.sliceCount,
            ),
          );
    if (view == null) {
      throw StateError('Could not create Metal storage texture view');
    }
    _texturesDirty = true;
    _textures[slot] = (view, null);
  }

  @override
  void clearBindings() {
    _check();
    _storageDirty = _uniformsDirty = _texturesDirty = true;
    _storage.clear();
    _uniforms.clear();
    _textures.clear();
  }

  @override
  void dispatch(
    int workgroupCountX, [
    int workgroupCountY = 1,
    int workgroupCountZ = 1,
  ]) {
    _check();
    for (final n in [workgroupCountX, workgroupCountY, workgroupCountZ]) {
      RangeError.checkValueInInterval(n, 0, _maxGroups);
    }
    if (workgroupCountX == 0 || workgroupCountY == 0 || workgroupCountZ == 0) {
      return;
    }
    _encode(
      (encoder, threads) => encoder.dispatchThreadgroups(
        MTLSizeMake(workgroupCountX, workgroupCountY, workgroupCountZ),
        threadsPerThreadgroup: threads,
      ),
    );
  }

  @override
  void dispatchIndirect(DeviceBuffer indirectBuffer, {int offsetInBytes = 0}) {
    _check();
    final args = _arguments(indirectBuffer, offsetInBytes, 12);
    _encode(
      (encoder, threads) => encoder.dispatchThreadgroupsWithIndirectBuffer(
        indirectBuffer: args,
        indirectBufferOffset: offsetInBytes,
        threadsPerThreadgroup: threads,
      ),
    );
  }

  void _encode(void Function(MTLComputeCommandEncoder, MTLSize) dispatch) {
    final pipeline =
        _pipeline ??
        (throw StateError('Bind a compute pipeline before dispatch'));
    pipeline.refresh();
    final shader = pipeline.shader;
    Never missing(String name) =>
        throw StateError('Missing $name for ${shader.name}');
    final encoder = _encoder ??= commands.cmd.makeComputeCommandEncoder()!;
    if (!identical(_bound, pipeline.state)) {
      encoder.setComputePipelineState(pipeline.state);
      _bound = pipeline.state;
      _storageDirty = _uniformsDirty = _texturesDirty = true;
    }
    if (_storageDirty) {
      for (final entry in shader.storage.blocks.entries) {
        final view = _storage[(shader, entry.key)] ?? missing(entry.key);
        encoder.setBuffer(
          entry.value.validate(view),
          offset: view.offsetInBytes,
          index: entry.value.index,
        );
      }
      _storageDirty = false;
    }
    if (_uniformsDirty) {
      for (final block
          in shader.info.uniformStructs ??
              const <bundle.ShaderUniformStruct>[]) {
        final view =
            _uniforms[shader.getUniformSlot(block.name!)] ??
            missing(block.name!);
        encoder.setBuffer(
          _view(view, minimum: block.sizeInBytes),
          offset: view.offsetInBytes,
          index: block.extRes0,
        );
      }
      _uniformsDirty = false;
    }
    if (_texturesDirty) {
      for (final t
          in shader.info.uniformTextures ??
              const <bundle.ShaderUniformTexture>[]) {
        final (texture, sampler) =
            _textures[shader.getUniformSlot(t.name!)] ?? missing(t.name!);
        encoder.setTexture(texture, index: t.extRes0);
        if (sampler != null) encoder.setSamplerState(sampler, index: t.extRes0);
      }
      _texturesDirty = false;
    }
    dispatch(encoder, pipeline.threads);
    commands._hasWork = true;
  }

  @override
  void end() {
    _check();
    _encoder?.endEncoding();
    _encoder = null;
    commands.compute = null;
  }
}
