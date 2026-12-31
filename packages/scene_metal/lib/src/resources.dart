part of '../scene_metal.dart';

extension _Format on PixelFormat {
  (MTLPixelFormat, int) get metal => switch (this) {
    .a8UNormInt => (.a8Unorm, 1),
    .r8UNormInt => (.r8Unorm, 1),
    .r8g8UNormInt => (.rg8Unorm, 2),
    .r8g8b8a8UNormInt => (.rgba8Unorm, 4),
    .r8g8b8a8UNormIntSRGB => (.rgba8Unorm_srgb, 4),
    .b8g8r8a8UNormInt => (.bgra8Unorm, 4),
    .b8g8r8a8UNormIntSRGB => (.bgra8Unorm_srgb, 4),
    .r16Float => (.r16Float, 2),
    .r16g16Float => (.rg16Float, 4),
    .r16UNormInt => (.r16Unorm, 2),
    .r16SNormInt => (.r16Snorm, 2),
    .r16g16UNormInt => (.rg16Unorm, 4),
    .r16g16SNormInt => (.rg16Snorm, 4),
    .r16g16b16a16UNormInt => (.rgba16Unorm, 8),
    .r16g16b16a16Float => (.rgba16Float, 8),
    .r32g32b32a32Float => (.rgba32Float, 16),
    .r32Float => (.r32Float, 4),
    .s8UInt => (.stencil8, 1),
    .d32FloatS8UInt => (.depth32Float_stencil8, 8),
    _ => throw UnsupportedError('Metal pixel format $this'),
  };
}

final class _Context extends GpuContext {
  _Context(this.options);
  final Set<MetalOptimization> options;
  late final bool memoryless =
      options.contains(MetalOptimization.memoryless) &&
      device.supportsFamily(.apple2);
  late final bool cacheMappings = options.contains(MetalOptimization.mapped);
  late final bool cacheBindings = options.contains(MetalOptimization.bindings);
  late final bool foldFences = options.contains(MetalOptimization.fences);
  _Completion? tail;
  final device =
      MTLCreateSystemDefaultDevice() ?? (throw StateError('No Metal device'));
  MetalGpuTiming? timing;
  MetalCommandStream? automaticStream;
  late final queue = device.makeCommandQueue()!;
  final samplers = <Object, MTLSamplerState>{};
  static final _defaultSampler = SamplerOptions();
  MTLSamplerState samplerFor(Texture texture, SamplerOptions? sampler) {
    final s = sampler ?? _defaultSampler;
    final mips = texture.mipLevelCount > 1;
    final key = (
      s.minFilter,
      s.magFilter,
      s.mipFilter,
      s.widthAddressMode,
      s.heightAddressMode,
      s.maxAnisotropy,
      mips,
    );
    return samplers.putIfAbsent(
      key,
      () => device.makeSamplerState(
        descriptor: MTLSamplerDescriptor(
          minFilter: s.minFilter == .nearest ? .nearest : .linear,
          magFilter: s.magFilter == .nearest ? .nearest : .linear,
          mipFilter: !mips
              ? .notMipmapped
              : s.mipFilter == .nearest
              ? .nearest
              : .linear,
          sAddressMode: _addresses[s.widthAddressMode.index],
          tAddressMode: _addresses[s.heightAddressMode.index],
          rAddressMode: _addresses[s.heightAddressMode.index],
          maxAnisotropy: s.maxAnisotropy,
        ),
      )!,
    );
  }

  final depthStates = <Object, MTLDepthStencilState>{};
  @override
  PixelFormat get defaultColorFormat => .r8g8b8a8UNormInt;
  @override
  PixelFormat get defaultStencilFormat => .s8UInt;
  @override
  PixelFormat get defaultDepthStencilFormat => .d32FloatS8UInt;
  @override
  int get minimumUniformByteAlignment => 256;
  @override
  bool get doesSupportOffscreenMSAA => device.supportsTextureSampleCount(4);
  @override
  bool get doesSupportFramebufferRenderMipmap => true;
  @override
  bool get doesSupportManuallyMippedTextures => true;
  @override
  bool get doesSupportTextureArrays => true;

  // Use the same family limit for the public query and allocation checks.
  @override
  late final int maxTextureSize = device.supportsFamily(.apple10)
      ? 32768
      : 16384;
  @override
  int get enforcedMaxTextureSize => maxTextureSize;
  @override
  int get maxTextureArrayLayers => 2048;
  @override
  int get maxTexture3DSize => 2048;
  @override
  bool supports16BitTextureLinearFiltering(PixelFormat format) =>
      switch (format) {
        .r16Float ||
        .r16g16Float ||
        .r16UNormInt ||
        .r16SNormInt ||
        .r16g16UNormInt ||
        .r16g16SNormInt ||
        .r16g16b16a16UNormInt => true,
        _ => false,
      };

  @override
  bool supportsTextureCompression(TextureCompressionFamily family) => false;
  @override
  bool supportsTextureFormat(PixelFormat format) {
    try {
      format.metal;
      return true;
    } on UnsupportedError {
      return false;
    }
  }

  @override
  DeviceBuffer createDeviceBuffer(StorageMode storageMode, int sizeInBytes) =>
      _Buffer(device, storageMode, sizeInBytes, context: this);
  @override
  DeviceBuffer createDeviceBufferWithCopy(ByteData data) =>
      createDeviceBuffer(.hostVisible, data.lengthInBytes)..overwrite(data);
  @override
  HostBuffer createHostBuffer({
    int blockLengthInBytes = HostBuffer.kDefaultBlockLengthInBytes,
  }) => BumpHostBuffer(this, blockLengthInBytes: blockLengthInBytes);
  @override
  Texture createTexture(
    StorageMode storageMode,
    int width,
    int height, {
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
    int sampleCount = 1,
    TextureType? textureType,
    bool enableRenderTargetUsage = true,
    bool enableShaderReadUsage = true,
    bool enableShaderWriteUsage = false,
    int mipLevelCount = 1,
    int layerCount = 1,
  }) => _Texture(
    this,
    storageMode,
    width,
    height,
    format,
    sampleCount,
    textureType ?? (sampleCount > 1 ? .texture2DMultisample : .texture2D),
    enableRenderTargetUsage,
    enableShaderReadUsage,
    enableShaderWriteUsage,
    mipLevelCount,
    layerCount,
  );
  @override
  CommandBuffer createCommandBuffer() => _Commands(this);
  @override
  RenderPipeline createRenderPipeline(
    Shader vertexShader,
    Shader fragmentShader, {
    VertexLayout? vertexLayout,
  }) => _Pipeline(
    this,
    vertexShader as _Shader,
    fragmentShader as _Shader,
    vertexLayout,
  );
}

final class _Buffer extends DeviceBuffer {
  _Buffer(MTLDevice device, this.storageMode, this.sizeInBytes, {this.context})
    : native =
          device.makeBuffer(
            length: math.max(4, sizeInBytes),
            options: .storageModeShared,
          ) ??
          (throw StateError('Metal buffer allocation failed'));
  final MTLBuffer native;
  final _Context? context;
  Uint8List? _mapped;
  Uint8List _map() => native.contents().cast<Uint8>().asTypedList(sizeInBytes);
  @override
  final StorageMode storageMode;
  @override
  final int sizeInBytes;
  @override
  bool isValid = true;
  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) {
    if (!isValid ||
        destinationOffsetInBytes < 0 ||
        destinationOffsetInBytes + sourceBytes.lengthInBytes > sizeInBytes) {
      return false;
    }
    final timing = context?.timing;
    final start = timing?._clock.elapsedTicks;
    // The view stays private to the buffer and never outlives its native owner.
    if (_mapped != null && timing != null) timing._mappingReuses++;
    final mapped = context?.cacheMappings == true
        ? (_mapped ??= _map())
        : _map();
    mapped.setAll(destinationOffsetInBytes, Uint8List.sublistView(sourceBytes));
    if (timing != null) {
      timing._uploadTicks += timing._clock.elapsedTicks - start!;
      timing._uploadBytes += sourceBytes.lengthInBytes;
    }
    return true;
  }

  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) {} // Shared memory.
}

final class _Texture extends Texture {
  final CAMetalDrawable? drawable;
  bool memoryless = false;
  void checkActions(LoadAction load, StoreAction store) {
    if (memoryless &&
        (load == .load ||
            store == .store ||
            store == .storeAndMultisampleResolve)) {
      throw ArgumentError(
        'Memoryless attachments cannot load or preserve contents',
      );
    }
  }

  bool presented = false;

  _Texture.drawable(this.context, CAMetalDrawable target)
    : drawable = target,
      storageMode = .devicePrivate,
      format = .b8g8r8a8UNormInt,
      sampleCount = 1,
      layerCount = 1,
      mipLevelCount = 1,
      textureType = .texture2D,
      enableRenderTargetUsage = true,
      enableShaderReadUsage = false,
      enableShaderWriteUsage = false {
    native = target.texture;
    width = native.width;
    height = native.height;
  }

  _Texture(
    this.context,
    this.storageMode,
    this.width,
    this.height,
    this.format,
    this.sampleCount,
    this.textureType,
    this.enableRenderTargetUsage,
    this.enableShaderReadUsage,
    this.enableShaderWriteUsage,
    this.mipLevelCount,
    this.layerCount,
  ) : drawable = null {
    context.validateTextureSize(width, height, textureType, layerCount);
    context.validate16BitTexture(
      format,
      storageMode,
      sampleCount: sampleCount,
      enableRenderTargetUsage: enableRenderTargetUsage,
      enableShaderReadUsage: enableShaderReadUsage,
      enableShaderWriteUsage: enableShaderWriteUsage,
    );
    var usage = const MTLTextureUsage.fromRaw(0);
    if (enableRenderTargetUsage) usage = usage | MTLTextureUsage.renderTarget;
    if (enableShaderReadUsage) usage = usage | MTLTextureUsage.shaderRead;
    if (enableShaderWriteUsage) usage = usage | MTLTextureUsage.shaderWrite;
    // Only attachments whose contents cannot be sampled or persisted.
    memoryless =
        context.memoryless &&
        storageMode == .deviceTransient &&
        enableRenderTargetUsage &&
        !enableShaderReadUsage &&
        !enableShaderWriteUsage &&
        mipLevelCount == 1 &&
        layerCount == 1 &&
        (textureType == .texture2D || textureType == .texture2DMultisample);
    final desc = MTLTextureDescriptor(
      textureType: switch (textureType) {
        .texture2D => .type2D,
        .texture2DArray => .type2DArray,
        .texture3D => .type3D,
        .textureCube => .typeCube,
        .texture2DMultisample => .type2DMultisample,
        _ => throw UnsupportedError(
          'Unsupported Metal texture type $textureType',
        ),
      },
      width: width,
      height: height,
      depth: textureType == .texture3D ? layerCount : 1,
      arrayLength: textureType == .texture2DArray ? layerCount : 1,
      pixelFormat: format.metal.$1,
      mipmapLevelCount: mipLevelCount,
      sampleCount: sampleCount,
      storageMode: memoryless
          ? .memoryless
          : storageMode == .hostVisible && sampleCount == 1
          ? .shared
          : .private,
      usage: usage,
    );
    native =
        context.device.makeTexture(descriptor: desc) ??
        (throw StateError('Cannot allocate $format $width x $height'));
  }
  final _Context context;
  late final MTLTexture native;
  @override
  final StorageMode storageMode;
  @override
  final PixelFormat format;
  @override
  late final int width, height;
  @override
  final int sampleCount, layerCount, mipLevelCount;
  @override
  final TextureType textureType;
  @override
  final bool enableRenderTargetUsage,
      enableShaderReadUsage,
      enableShaderWriteUsage;
  @override
  bool isValid = true;
  @override
  int get sliceCount => textureType == .textureCube ? 6 : layerCount;
  @override
  int get bytesPerTexel => format.metal.$2;
  int w(int level) => math.max(1, width >> level);
  int h(int level) => math.max(1, height >> level);
  @override
  int getMipLevelSizeInBytes(int mipLevel) =>
      w(mipLevel) * h(mipLevel) * bytesPerTexel;
  @override
  int getBaseMipLevelSizeInBytes() => getMipLevelSizeInBytes(0);
  @override
  HostImage asHostImage() => _image(this);
  @override
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0}) {
    if (memoryless) throw UnsupportedError('No CPU access to tile memory');
    if (drawable != null) throw UnsupportedError('Framebuffer-only drawable');
    RangeError.checkValidIndex(mipLevel, null, 'mipLevel', mipLevelCount);
    final size = getMipLevelSizeInBytes(mipLevel);
    if (sourceBytes.lengthInBytes != size) {
      throw ArgumentError(
        'Expected $size bytes for $format, got ${sourceBytes.lengthInBytes}',
      );
    }
    final cmd = _Commands(context);
    cmd.copyBufferToTexture(
      BufferView(
        context.createDeviceBufferWithCopy(sourceBytes),
        offsetInBytes: 0,
        lengthInBytes: size,
      ),
      TextureRegion(this, mipLevel: mipLevel, slice: slice),
    );
    cmd.submit();
  }

  void copyTo(MTLBuffer buffer, int level, int slice, int stride) {
    final cmd = context.queue.makeCommandBuffer()!;
    final blit = cmd.makeBlitCommandEncoder()!;
    final volume = textureType == .texture3D;
    blit.copyWithDestinationBytesPerRow(
      from: native,
      sourceSlice: volume ? 0 : slice,
      sourceLevel: level,
      sourceOrigin: MTLOriginMake(0, 0, volume ? slice : 0),
      sourceSize: MTLSizeMake(w(level), h(level), 1),
      to: buffer,
      destinationOffset: 0,
      destinationBytesPerRow: stride,
      destinationBytesPerImage: volume ? stride * h(level) : 0,
    );
    blit.endEncoding();
    context.tail = null;
    _finish(cmd);
  }

  Uint8List read(int level, int slice) {
    if (memoryless) throw UnsupportedError('No CPU access to tile memory');
    if (drawable != null) throw UnsupportedError('Framebuffer-only drawable');
    RangeError.checkValidIndex(level, null, 'mipLevel', mipLevelCount);
    RangeError.checkValidIndex(
      slice,
      null,
      'slice',
      textureType == .texture3D ? math.max(1, layerCount >> level) : sliceCount,
    );
    if (sampleCount != 1 || format == .d32FloatS8UInt || format == .s8UInt) {
      throw UnsupportedError('Readback requires single-sample color');
    }
    final n = getMipLevelSizeInBytes(level);
    final buffer = context.device.makeBuffer(
      length: n,
      options: .storageModeShared,
    )!;
    try {
      copyTo(buffer, level, slice, w(level) * bytesPerTexel);
      return Uint8List.fromList(buffer.contents().cast<Uint8>().asTypedList(n));
    } finally {
      buffer.ref.release();
    }
  }
}
