part of 'webgpu_backend.dart';

/// Destroys a texture's GPU allocation once its Dart wrapper is collected.
final Finalizer<(_WebGpuContext, GPUTexture)> _textureFinalizer = Finalizer(
  (pair) => pair.$1.destroyTexture(pair.$2),
);

/// A [Texture] over a `GPUTexture`.
final class _WebGpuTexture extends Texture {
  _WebGpuTexture._(
    this._context,
    this.storageMode,
    this.width,
    this.height, {
    required this.format,
    required this.sampleCount,
    required this.textureType,
    required this.enableRenderTargetUsage,
    required this.enableShaderReadUsage,
    required this.enableShaderWriteUsage,
    required this.mipLevelCount,
    this.layerCount = 1,
  }) : _format = _checkedFormat(
         _context,
         format,
         storageMode,
         sampleCount: sampleCount,
         enableRenderTargetUsage: enableRenderTargetUsage,
         enableShaderReadUsage: enableShaderReadUsage,
         enableShaderWriteUsage: enableShaderWriteUsage,
       ) {
    if (layerCount < 1 ||
        (layerCount > 1 &&
            textureType != TextureType.texture2DArray &&
            textureType != TextureType.texture3D)) {
      throw ArgumentError(
        'layerCount ($layerCount) must be 1 for textures of type $textureType',
      );
    }
    _context.validateTextureSize(width, height, textureType, layerCount);
    if (textureType == TextureType.textureExternalOES) {
      throw UnsupportedError('External OES textures do not exist on WebGPU.');
    }
    if (sampleCount != 1 && sampleCount != 4) {
      throw UnsupportedError(
        'WebGPU supports sample counts 1 and 4, not $sampleCount.',
      );
    }
    final block = _format.blockSize;
    if (width % block != 0 || height % block != 0) {
      // TODO(webgpu-compressed-sizes): pad the base level up to the block
      // size (and crop at sample time) instead of refusing.
      throw UnsupportedError(
        'WebGPU needs a ${_format.name} texture to be a multiple of its '
        '$block-texel block; $width x $height is not.',
      );
    }
    var usage = 0;
    final copyable = sampleCount == 1 && !_format.depth;
    if (copyable) usage |= GPUTextureUsage.copyDst | GPUTextureUsage.copySrc;
    if (enableShaderReadUsage) usage |= GPUTextureUsage.textureBinding;
    if (enableShaderWriteUsage) usage |= GPUTextureUsage.storageBinding;
    if (enableRenderTargetUsage && !_format.compressed) {
      usage |= GPUTextureUsage.renderAttachment;
    }
    texture = _context.device.device.createTexture(
      _obj({
        'size': [width, height, sliceCount],
        'mipLevelCount': mipLevelCount,
        'sampleCount': sampleCount,
        'dimension': textureType == TextureType.texture3D ? '3d' : '2d',
        'format': _format.name,
        'usage': usage,
      }),
    );
    _textureFinalizer.attach(this, (_context, texture), detach: this);
  }

  static int _nextId = 1;

  /// Monotonic integer identity for unboxed bind-group cache keys.
  final int _id = _nextId++;

  final _WebGpuContext _context;
  final _GpuFormat _format;

  // Usage is checked before the format is looked up, so a misused 16-bit
  // format reads as a misuse on a device that lacks the format too.
  static _GpuFormat _checkedFormat(
    _WebGpuContext context,
    PixelFormat format,
    StorageMode storageMode, {
    required int sampleCount,
    required bool enableRenderTargetUsage,
    required bool enableShaderReadUsage,
    required bool enableShaderWriteUsage,
  }) {
    context.validate16BitTexture(
      format,
      storageMode,
      sampleCount: sampleCount,
      enableRenderTargetUsage: enableRenderTargetUsage,
      enableShaderReadUsage: enableShaderReadUsage,
      enableShaderWriteUsage: enableShaderWriteUsage,
    );
    return _gpuFormatFor(format, context.device);
  }

  late final GPUTexture texture;

  @override
  final StorageMode storageMode;
  @override
  final PixelFormat format;
  @override
  final int width;
  @override
  final int height;
  @override
  final int sampleCount;
  @override
  final TextureType textureType;
  @override
  final bool enableRenderTargetUsage;
  @override
  final bool enableShaderReadUsage;
  @override
  final bool enableShaderWriteUsage;
  @override
  final int mipLevelCount;
  @override
  final int layerCount;

  @override
  bool get isValid => !_released;

  bool _released = false;

  void _release() {
    if (_released) return;
    _released = true;
    _textureFinalizer.detach(this);
    _storageViews.clear();
    _attachmentViews.clear();
    _context.destroyTexture(texture);
  }

  @override
  int get sliceCount => switch (textureType) {
    TextureType.textureCube => 6,
    TextureType.texture2DArray || TextureType.texture3D => layerCount,
    _ => 1,
  };

  @override
  int get bytesPerTexel => _format.compressed ? 0 : _format.bytesPerBlock;

  /// The view a shader samples: the whole chain, cube shaped for a cube map,
  /// 3D for a volume texture, and depth only for a depth-stencil target
  /// sampled as a float.
  late final GPUTextureView sampledView = texture.createView(
    _obj({
      'dimension': switch (textureType) {
        TextureType.textureCube => 'cube',
        TextureType.texture2DArray => '2d-array',
        TextureType.texture3D => '3d',
        _ => '2d',
      },
      if (_format.depth) 'aspect': 'depth-only',
    }),
  );

  final Map<int, GPUTextureView> _storageViews = {};

  /// A single-mip storage view for compute shader `texture_storage_2d` or
  /// `texture_storage_3d` writes.
  GPUTextureView storageView(int mipLevel) =>
      _storageViews[mipLevel] ??= texture.createView(
        _obj({
          'dimension': switch (textureType) {
            TextureType.texture3D => '3d',
            TextureType.texture2DArray => '2d-array',
            _ => '2d',
          },
          'baseMipLevel': mipLevel,
          'mipLevelCount': 1,
        }),
      );

  final Map<int, GPUTextureView> _attachmentViews = {};

  /// [levelView], cached, for a pass attachment.
  GPUTextureView attachmentView(int mipLevel, int slice) =>
      _attachmentViews[mipLevel | slice << 8] ??= levelView(
        mipLevel,
        slice: slice,
      );

  /// A single-level, single-slice view, for a render attachment or a mip
  /// generation source.
  GPUTextureView levelView(int mipLevel, {int slice = 0}) => texture.createView(
    _obj({
      'dimension': '2d',
      'baseMipLevel': mipLevel,
      'mipLevelCount': 1,
      'baseArrayLayer': slice,
      'arrayLayerCount': 1,
    }),
  );

  int _mipExtent(int base, int mipLevel) {
    final size = base >> mipLevel;
    return size < 1 ? 1 : size;
  }

  @override
  int getMipLevelSizeInBytes(int mipLevel) {
    final mipWidth = _mipExtent(width, mipLevel);
    final mipHeight = _mipExtent(height, mipLevel);
    final block = _format.blockSize;
    final blocksX = (mipWidth + block - 1) ~/ block;
    final blocksY = (mipHeight + block - 1) ~/ block;
    return blocksX * blocksY * _format.bytesPerBlock;
  }

  @override
  int getBaseMipLevelSizeInBytes() => getMipLevelSizeInBytes(0);

  @override
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0}) {
    if (sampleCount != 1) {
      throw Exception('Cannot overwrite a multisample texture');
    }
    if (_format.depthOrStencil) {
      throw UnsupportedError('Depth and stencil textures cannot be written.');
    }
    if (mipLevel < 0 || mipLevel >= mipLevelCount) {
      throw Exception(
        'mipLevel ($mipLevel) must be in the range [0, $mipLevelCount)',
      );
    }
    if (slice < 0 || slice >= sliceCount) {
      throw Exception('slice ($slice) must be in [0, $sliceCount)');
    }
    final expectedSize = getMipLevelSizeInBytes(mipLevel);
    if (sourceBytes.lengthInBytes != expectedSize) {
      throw Exception(
        'sourceBytes length (${sourceBytes.lengthInBytes}) must equal expected '
        'size for mip $mipLevel ($expectedSize)',
      );
    }
    final block = _format.blockSize;
    final blocksX = (_mipExtent(width, mipLevel) + block - 1) ~/ block;
    final blocksY = (_mipExtent(height, mipLevel) + block - 1) ~/ block;
    _context.flushPendingSubmits();
    _context.device.device.queue.writeTexture(
      _obj({
        'texture': texture,
        'mipLevel': mipLevel,
        'origin': [0, 0, slice],
      }),
      _WebGpuDeviceBuffer._jsViewOf(_context, sourceBytes),
      _obj({
        'offset': 0,
        'bytesPerRow': blocksX * _format.bytesPerBlock,
        'rowsPerImage': blocksY,
      }),
      // Compressed copies cover whole blocks, past a small mip's edge.
      _arr([blocksX * block, blocksY * block, 1]),
    );
  }

  @override
  HostImage asHostImage() => _textureToImageSync(this);
}
