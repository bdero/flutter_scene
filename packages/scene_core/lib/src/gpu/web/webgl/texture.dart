part of '_webgl.dart';

class _GlFormat {
  const _GlFormat(
    this.internalFormat,
    this.format,
    this.type,
    this.bytesPerTexel,
  );
  final int internalFormat;
  final int format;
  final int type;
  final int bytesPerTexel;
}

const Map<PixelFormat, _GlFormat> _formatTable = <PixelFormat, _GlFormat>{
  PixelFormat.r8g8b8a8UNormInt: _GlFormat(
    web.WebGL2RenderingContext.RGBA8,
    web.WebGL2RenderingContext.RGBA,
    web.WebGL2RenderingContext.UNSIGNED_BYTE,
    4,
  ),
  PixelFormat.r8g8b8a8UNormIntSRGB: _GlFormat(
    web.WebGL2RenderingContext.SRGB8_ALPHA8,
    web.WebGL2RenderingContext.RGBA,
    web.WebGL2RenderingContext.UNSIGNED_BYTE,
    4,
  ),
  PixelFormat.r16Float: _GlFormat(
    web.WebGL2RenderingContext.R16F,
    web.WebGL2RenderingContext.RED,
    web.WebGL2RenderingContext.HALF_FLOAT,
    2,
  ),
  PixelFormat.r16g16Float: _GlFormat(
    web.WebGL2RenderingContext.RG16F,
    web.WebGL2RenderingContext.RG,
    web.WebGL2RenderingContext.HALF_FLOAT,
    4,
  ),
  // EXT_texture_norm16 internal formats.
  PixelFormat.r16UNormInt: _GlFormat(
    0x822A,
    web.WebGL2RenderingContext.RED,
    web.WebGL2RenderingContext.UNSIGNED_SHORT,
    2,
  ),
  PixelFormat.r16SNormInt: _GlFormat(
    0x8F98,
    web.WebGL2RenderingContext.RED,
    web.WebGL2RenderingContext.SHORT,
    2,
  ),
  PixelFormat.r16g16UNormInt: _GlFormat(
    0x822C,
    web.WebGL2RenderingContext.RG,
    web.WebGL2RenderingContext.UNSIGNED_SHORT,
    4,
  ),
  PixelFormat.r16g16SNormInt: _GlFormat(
    0x8F99,
    web.WebGL2RenderingContext.RG,
    web.WebGL2RenderingContext.SHORT,
    4,
  ),
  PixelFormat.r16g16b16a16UNormInt: _GlFormat(
    0x805B,
    web.WebGL2RenderingContext.RGBA,
    web.WebGL2RenderingContext.UNSIGNED_SHORT,
    8,
  ),
  PixelFormat.r16g16b16a16Float: _GlFormat(
    web.WebGL2RenderingContext.RGBA16F,
    web.WebGL2RenderingContext.RGBA,
    web.WebGL2RenderingContext.HALF_FLOAT,
    8,
  ),
  PixelFormat.r32g32b32a32Float: _GlFormat(
    web.WebGL2RenderingContext.RGBA32F,
    web.WebGL2RenderingContext.RGBA,
    web.WebGL2RenderingContext.FLOAT,
    16,
  ),
  PixelFormat.r32Float: _GlFormat(
    web.WebGL2RenderingContext.R32F,
    web.WebGL2RenderingContext.RED,
    web.WebGL2RenderingContext.FLOAT,
    4,
  ),
  PixelFormat.r8UNormInt: _GlFormat(
    web.WebGL2RenderingContext.R8,
    web.WebGL2RenderingContext.RED,
    web.WebGL2RenderingContext.UNSIGNED_BYTE,
    1,
  ),
  PixelFormat.r8g8UNormInt: _GlFormat(
    web.WebGL2RenderingContext.RG8,
    web.WebGL2RenderingContext.RG,
    web.WebGL2RenderingContext.UNSIGNED_BYTE,
    2,
  ),
  PixelFormat.d24UnormS8Uint: _GlFormat(
    web.WebGL2RenderingContext.DEPTH24_STENCIL8,
    web.WebGL2RenderingContext.DEPTH_STENCIL,
    web.WebGL2RenderingContext.UNSIGNED_INT_24_8,
    4,
  ),
  PixelFormat.d32FloatS8UInt: _GlFormat(
    web.WebGL2RenderingContext.DEPTH32F_STENCIL8,
    web.WebGL2RenderingContext.DEPTH_STENCIL,
    web.WebGL2RenderingContext.FLOAT_32_UNSIGNED_INT_24_8_REV,
    8,
  ),
  // Block-compressed formats. The internal format is an extension constant
  // (the matching extension must be enabled, see supportsTextureCompression);
  // format/type/bytesPerTexel are unused (size comes from _compressedBlockBytes).
  PixelFormat.bc1RGBAUNormInt: _GlFormat(0x83F1, 0, 0, 0), // S3TC DXT1
  PixelFormat.bc3RGBAUNormInt: _GlFormat(0x83F3, 0, 0, 0), // S3TC DXT5
  PixelFormat.etc2RGB8UNormInt: _GlFormat(0x9274, 0, 0, 0), // ETC2 RGB8
  PixelFormat.etc2RGBA8UNormInt: _GlFormat(0x9278, 0, 0, 0), // ETC2 RGBA8 EAC
  PixelFormat.astc4x4LDR: _GlFormat(0x93B0, 0, 0, 0), // ASTC 4x4
};

/// Bytes per 4x4 block for the compressed formats the upload path supports.
const Map<PixelFormat, int> _compressedBlockBytes = <PixelFormat, int>{
  PixelFormat.bc1RGBAUNormInt: 8,
  PixelFormat.bc3RGBAUNormInt: 16,
  PixelFormat.etc2RGB8UNormInt: 8,
  PixelFormat.etc2RGBA8UNormInt: 16,
  PixelFormat.astc4x4LDR: 16,
};

bool _isCompressedFormat(PixelFormat format) =>
    _compressedBlockBytes.containsKey(format);

bool _isDepthOrStencilFormat(PixelFormat format) {
  switch (format) {
    case PixelFormat.s8UInt:
    case PixelFormat.d24UnormS8Uint:
    case PixelFormat.d32FloatS8UInt:
      return true;
    default:
      return false;
  }
}

/// [bytes], copied when its offset is not a multiple of [elementBytes]. A
/// typed view cannot start between elements, and texels sliced out of a file
/// buffer often do.
ByteData _alignedBytes(ByteData bytes, int elementBytes) {
  if (bytes.offsetInBytes % elementBytes == 0) return bytes;
  return ByteData.sublistView(
    Uint8List.fromList(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    ),
  );
}

final class WebGlTexture extends Texture {
  WebGlTexture._initialize(
    this._gpuContext,
    this.storageMode,
    this.format,
    this.width,
    this.height,
    this.sampleCount,
    this.textureType,
    this.enableRenderTargetUsage,
    this.enableShaderReadUsage,
    this.enableShaderWriteUsage,
    this.mipLevelCount, {
    this.layerCount = 1,
  }) {
    if (sampleCount != 1 && sampleCount != 4) {
      throw Exception('Only a sample count of 1 or 4 is currently supported');
    }
    if (layerCount < 1 ||
        (layerCount > 1 &&
            textureType != TextureType.texture2DArray &&
            textureType != TextureType.texture3D)) {
      throw ArgumentError(
        'layerCount ($layerCount) must be 1 for textures of type $textureType',
      );
    }
    if (_is3dAllocated && sampleCount != 1) {
      throw ArgumentError('$textureType does not support multisampling');
    }
    final entry = _formatTable[format];
    if (entry == null) {
      throw Exception('Unsupported PixelFormat: $format');
    }
    _glFormat = entry;
    _allocate();
    _valid = true;
    _gpuContext._liveTextures.add(this);
  }

  void _allocate() {
    final entry = _glFormat;
    final gl = _gpuContext._gl;
    if (sampleCount == 1) {
      final target = glTarget;
      _texture = gl.createTexture();
      if (_texture == null) {
        throw StateError('Failed to create WebGL texture');
      }
      // The setup unit keeps this bind from replacing a texture a render
      // pass bound for its next draw.
      _gpuContext._bindTextureForSetup(target, _texture);
      if (_is3dAllocated) {
        // One allocation holds every layer/slice and its mips.
        gl.texStorage3D(
          target,
          mipLevelCount,
          entry.internalFormat,
          width,
          height,
          layerCount,
        );
      } else {
        // texStorage2D on the cube target allocates all six faces (and their
        // mips). A cube must be square.
        gl.texStorage2D(
          target,
          mipLevelCount,
          entry.internalFormat,
          width,
          height,
        );
      }
      // Sensible default sampler state for sampling. Pipelines override
      // these per `bindTexture` later via sampler objects.
      gl.texParameteri(
        target,
        web.WebGL2RenderingContext.TEXTURE_MIN_FILTER,
        switch ((mipLevelCount > 1, _nearestOnly)) {
          (true, false) => web.WebGL2RenderingContext.LINEAR_MIPMAP_LINEAR,
          (true, true) => web.WebGL2RenderingContext.NEAREST_MIPMAP_NEAREST,
          (false, false) => web.WebGL2RenderingContext.LINEAR,
          (false, true) => web.WebGL2RenderingContext.NEAREST,
        },
      );
      gl.texParameteri(
        target,
        web.WebGL2RenderingContext.TEXTURE_MAG_FILTER,
        _nearestOnly
            ? web.WebGL2RenderingContext.NEAREST
            : web.WebGL2RenderingContext.LINEAR,
      );
      gl.texParameteri(
        target,
        web.WebGL2RenderingContext.TEXTURE_WRAP_S,
        web.WebGL2RenderingContext.CLAMP_TO_EDGE,
      );
      gl.texParameteri(
        target,
        web.WebGL2RenderingContext.TEXTURE_WRAP_T,
        web.WebGL2RenderingContext.CLAMP_TO_EDGE,
      );
      if (textureType == TextureType.texture3D) {
        gl.texParameteri(
          target,
          web.WebGL2RenderingContext.TEXTURE_WRAP_R,
          web.WebGL2RenderingContext.CLAMP_TO_EDGE,
        );
      }
    } else {
      // MSAA. We use a renderbuffer for color storage; bindable as an FBO
      // attachment but not directly sampleable. Resolve to a sibling
      // single-sample texture for shader reads at end of pass.
      _renderbuffer = gl.createRenderbuffer();
      if (_renderbuffer == null) {
        throw StateError('Failed to create WebGL renderbuffer');
      }
      gl.bindRenderbuffer(
        web.WebGL2RenderingContext.RENDERBUFFER,
        _renderbuffer,
      );
      gl.renderbufferStorageMultisample(
        web.WebGL2RenderingContext.RENDERBUFFER,
        sampleCount,
        entry.internalFormat,
        width,
        height,
      );
    }
  }

  // Large enough for the small textures that change at run time (joints,
  // lights, gradients), which keep only their latest contents.
  late final RetainedContents _contents = RetainedContents(
    _allocatedBytes,
    mirrorLimitInBytes: 256 * 1024,
  );

  int get _allocatedBytes {
    var bytes = 0;
    for (var level = 0; level < mipLevelCount; level++) {
      bytes += getMipLevelSizeInBytes(level);
    }
    return bytes * sliceCount;
  }

  /// Uploads this texture again from its source, when that is not a series of
  /// [overwrite] calls.
  Future<void> Function()? _refillFromSource;

  /// Replaces the storage a lost context took.
  void _revive() {
    if (!_valid || _isExternal) return;
    _lastMinFilter = -1;
    _lastMagFilter = -1;
    _lastWrapS = -1;
    _lastWrapT = -1;
    _lastWrapR = -1;
    _lastAnisotropy = -1;
    _allocate();
  }

  Future<void> _refill(bool Function() isCurrent) async {
    if (!_valid || _isExternal) return;
    final refill = _refillFromSource;
    if (refill != null) return refill();
    if (_contents.isEmpty) return;
    await _contents.replay((key, bytes) {
      if (_valid) _upload(bytes, mipLevel: key.$1, slice: key.$2);
    }, isCurrent: isCurrent);
  }

  /// Wraps a GL object this backend did not create as a render target.
  ///
  /// A [ExternalTargetHandleKind.framebuffer] binds as the whole framebuffer
  /// and cannot be sampled (a WebXR layer's opaque framebuffer); a
  /// [ExternalTargetHandleKind.texture] attaches to one of the backend's own
  /// framebuffers and samples like any other texture. The caller keeps
  /// ownership; nothing here deletes the handle.
  WebGlTexture.external(
    this._gpuContext,
    Object handle, {
    required this.width,
    required this.height,
    required ExternalTargetHandleKind kind,
    this.format = PixelFormat.r8g8b8a8UNormInt,
  }) : storageMode = StorageMode.devicePrivate,
       sampleCount = 1,
       textureType = TextureType.texture2D,
       enableRenderTargetUsage = true,
       enableShaderReadUsage = kind == ExternalTargetHandleKind.texture,
       enableShaderWriteUsage = false,
       mipLevelCount = 1,
       layerCount = 1 {
    final entry = _formatTable[format];
    if (entry == null) {
      throw Exception('Unsupported PixelFormat: $format');
    }
    _glFormat = entry;
    _isExternal = true;
    switch (kind) {
      case ExternalTargetHandleKind.framebuffer:
        _externalFramebuffer = handle as web.WebGLFramebuffer;
      case ExternalTargetHandleKind.texture:
        _texture = handle as web.WebGLTexture;
    }
    _valid = true;
  }

  /// Wrapping a `HostImage`'s backing texture is not possible on this backend:
  /// the framework rasterizes with its own WebGL context, and browsers do not
  /// share textures across contexts. Always throws, mirroring flutter_gpu's
  /// contract for an image that is not backed by a compatible GPU texture;
  /// callers fall back to `Image.toByteData` plus [overwrite].
  static Never fromImage() {
    throw Exception(
      'Texture.fromImage could not wrap the image because it is not backed '
      'by a compatible GPU texture. The web backend cannot share textures '
      'with the framework; read the image back and upload it instead.',
    );
  }

  final WebGlContext _gpuContext;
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

  /// Whether this texture can only be sampled with nearest filtering.
  bool get _nearestOnly =>
      (format == PixelFormat.r32Float ||
          format == PixelFormat.r32g32b32a32Float) &&
      !_gpuContext.float32Filterable;

  /// Whether this texture is allocated with `texStorage3D` and addressed by
  /// layer or Z slice.
  bool get _is3dAllocated =>
      textureType == TextureType.texture2DArray ||
      textureType == TextureType.texture3D;

  // Sampler state last applied to this texture (GL sampler parameters are
  // per-texture-object state). Lets RenderPass.bindTexture skip redundant
  // texParameteri calls, which otherwise dominate per-draw GL traffic.
  int _lastMinFilter = -1;
  int _lastMagFilter = -1;
  int _lastWrapS = -1;
  int _lastWrapT = -1;
  int _lastWrapR = -1;
  double _lastAnisotropy = -1;

  late final _GlFormat _glFormat;
  web.WebGLTexture? _texture;
  web.WebGLRenderbuffer? _renderbuffer;
  web.WebGLFramebuffer? _externalFramebuffer;
  bool _isExternal = false;
  bool _valid = false;

  /// Internal: whether this wraps a GL object another system owns and reads
  /// with GL's bottom-left origin. A pass drawing into one skips the shim's
  /// top-down convention (see WebGlRenderPass).
  bool get isExternal => _isExternal;

  /// Internal: a complete framebuffer this texture stands for, which render
  /// passes bind directly instead of attaching [glTexture]. Null for every
  /// texture the backend created itself.
  web.WebGLFramebuffer? get externalFramebuffer => _externalFramebuffer;

  @override
  bool get isValid => _valid;
  bool get isDepthOrStencil => _isDepthOrStencilFormat(format);

  /// Deletes the GL objects, and every cached framebuffer attaching them.
  /// External handles stay owned by their caller; only cached framebuffers
  /// built around them are dropped.
  void _release() {
    if (!_valid) return;
    _valid = false;
    _gpuContext._forgetFramebuffersOf(this);
    if (!_isExternal) {
      final gl = _gpuContext._gl;
      if (_texture != null) gl.deleteTexture(_texture);
      if (_renderbuffer != null) gl.deleteRenderbuffer(_renderbuffer);
    }
    _texture = null;
    _renderbuffer = null;
    _externalFramebuffer = null;
    _refillFromSource = null;
    _contents.clear();
  }

  /// Internal: GL texture object (single-sample) or null for MSAA.
  web.WebGLTexture? get glTexture => _texture;

  /// Internal: GL renderbuffer (MSAA) or null for single-sample.
  web.WebGLRenderbuffer? get glRenderbuffer => _renderbuffer;

  /// Internal: the GL texture target for this texture.
  int get glTarget => switch (textureType) {
    TextureType.textureCube => web.WebGL2RenderingContext.TEXTURE_CUBE_MAP,
    TextureType.texture2DArray => web.WebGL2RenderingContext.TEXTURE_2D_ARRAY,
    TextureType.texture3D => web.WebGL2RenderingContext.TEXTURE_3D,
    _ => web.WebGL2RenderingContext.TEXTURE_2D,
  };

  /// Internal: the GL target a given [slice] addresses. For a cube each slice
  /// is a face (`TEXTURE_CUBE_MAP_POSITIVE_X + slice`); for 2D it is the 2D
  /// target.
  int glSliceTarget(int slice) => textureType == TextureType.textureCube
      ? web.WebGL2RenderingContext.TEXTURE_CUBE_MAP_POSITIVE_X + slice
      : web.WebGL2RenderingContext.TEXTURE_2D;

  @override
  int get sliceCount => switch (textureType) {
    TextureType.textureCube => 6,
    TextureType.texture2DArray || TextureType.texture3D => layerCount,
    _ => 1,
  };

  @override
  int get bytesPerTexel => _glFormat.bytesPerTexel;

  @override
  int getMipLevelSizeInBytes(int mipLevel) {
    final mipWidth = (width >> mipLevel).clamp(1, width).toInt();
    final mipHeight = (height >> mipLevel).clamp(1, height).toInt();
    final blockBytes = _compressedBlockBytes[format];
    if (blockBytes != null) {
      final blocksX = (mipWidth + 3) ~/ 4;
      final blocksY = (mipHeight + 3) ~/ 4;
      return blocksX * blocksY * blockBytes;
    }
    return bytesPerTexel * mipWidth * mipHeight;
  }

  @override
  int getBaseMipLevelSizeInBytes() => getMipLevelSizeInBytes(0);

  @override
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0}) {
    if (sampleCount != 1) {
      throw Exception('Cannot overwrite a multisample texture');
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
    final view = _upload(sourceBytes, mipLevel: mipLevel, slice: slice);
    _contents.record((mipLevel, slice), sourceBytes, () => view);
  }

  /// Uploads one level and returns the JS view it read.
  JSObject _upload(
    ByteData sourceBytes, {
    required int mipLevel,
    required int slice,
  }) {
    final gl = _gpuContext._gl;
    final mipWidth = (width >> mipLevel).clamp(1, width).toInt();
    final mipHeight = (height >> mipLevel).clamp(1, height).toInt();
    // The bind target is the texture; the upload target selects the cube face.
    // Uploaded on the setup unit so a mid-encode upload never replaces a
    // texture a render pass bound for its next draw.
    final sliceTarget = glSliceTarget(slice);
    _gpuContext._bindTextureForSetup(glTarget, _texture);
    if (_isCompressedFormat(format)) {
      final blocks = sourceBytes.buffer
          .asUint8List(sourceBytes.offsetInBytes, sourceBytes.lengthInBytes)
          .toJS;
      if (_is3dAllocated) {
        gl.compressedTexSubImage3D(
          glTarget,
          mipLevel,
          0,
          0,
          slice,
          mipWidth,
          mipHeight,
          1,
          _glFormat.internalFormat,
          blocks,
        );
        return blocks;
      }
      gl.compressedTexSubImage2D(
        sliceTarget,
        mipLevel,
        0,
        0,
        mipWidth,
        mipHeight,
        _glFormat.internalFormat,
        blocks,
      );
      return blocks;
    }
    // texSubImage2D requires the JS typed-array view to match the GL pixel
    // type, including signed and unsigned 16-bit normalized channels.
    final JSObject view;
    switch (_glFormat.type) {
      case web.WebGL2RenderingContext.FLOAT:
        final aligned = _alignedBytes(sourceBytes, 4);
        view = aligned.buffer
            .asFloat32List(aligned.offsetInBytes, aligned.lengthInBytes ~/ 4)
            .toJS;
      case web.WebGL2RenderingContext.SHORT:
        final aligned = _alignedBytes(sourceBytes, 2);
        view = aligned.buffer
            .asInt16List(aligned.offsetInBytes, aligned.lengthInBytes ~/ 2)
            .toJS;
      case web.WebGL2RenderingContext.UNSIGNED_SHORT:
      case web.WebGL2RenderingContext.HALF_FLOAT:
        final aligned = _alignedBytes(sourceBytes, 2);
        view = aligned.buffer
            .asUint16List(aligned.offsetInBytes, aligned.lengthInBytes ~/ 2)
            .toJS;
      default:
        view = sourceBytes.buffer
            .asUint8List(sourceBytes.offsetInBytes, sourceBytes.lengthInBytes)
            .toJS;
    }
    if (_is3dAllocated) {
      // A layer or 3D Z slice is one texel deep at its z offset.
      gl.texSubImage3D(
        glTarget,
        mipLevel,
        0,
        0,
        slice,
        mipWidth,
        mipHeight,
        1,
        _glFormat.format,
        _glFormat.type,
        view,
      );
      return view;
    }
    gl.texSubImage2D(
      sliceTarget,
      mipLevel,
      0,
      0,
      mipWidth.toJS,
      mipHeight.toJS,
      _glFormat.format.toJS,
      _glFormat.type,
      view,
    );
    return view;
  }

  /// Uploads a region from the buffer bound to `PIXEL_UNPACK_BUFFER`, its
  /// texels tightly packed from [offsetInBytes].
  void _subImageFromUnpackBuffer({
    required int x,
    required int y,
    required int width,
    required int height,
    required int mipLevel,
    required int slice,
    required int offsetInBytes,
  }) {
    // Whoever patches regions keeps the whole image, and refills it.
    _contents.clear();
    final gl = _gpuContext._gl;
    _gpuContext._bindTextureForSetup(glTarget, _texture);
    if (_is3dAllocated) {
      gl.texSubImage3D(
        glTarget,
        mipLevel,
        x,
        y,
        slice,
        width,
        height,
        1,
        _glFormat.format,
        _glFormat.type,
        offsetInBytes.toJS,
      );
      return;
    }
    gl.texSubImage2D(
      glSliceTarget(slice),
      mipLevel,
      x,
      y,
      width.toJS,
      height.toJS,
      _glFormat.format.toJS,
      _glFormat.type,
      offsetInBytes.toJS,
    );
  }

  /// Synchronously snapshot this texture into a `HostImage` for display via
  /// `Canvas.drawImageRect`. Matches flutter_gpu's synchronous `asImage`,
  /// which is what flutter_scene's `Scene.render(camera, canvas)` paint
  /// path relies on.
  @override
  HostImage asHostImage() {
    if (!enableShaderReadUsage) {
      throw Exception('Only shader-readable textures can be used as UI images');
    }
    return _gpuContext.snapshotTextureSync(this);
  }
}
