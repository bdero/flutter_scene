part of 'backend.dart';

/// A GPU buffer whose memory is mapped into Dart, so a write is a copy with
/// no native call. Where the GPU cannot share memory it is a copy the shim
/// uploads before the next command buffer runs.
final class NativeBuffer extends DeviceBuffer {
  NativeBuffer._(
    this._device,
    this._id,
    this._bytes,
    this.storageMode,
    this.sizeInBytes,
  ) {
    _finalizer.attach(this, (_device, _id), detach: this);
  }

  factory NativeBuffer._create(
    NativeDevice device,
    StorageMode storageMode,
    int sizeInBytes,
  ) {
    final contents = malloc<Pointer<Void>>();
    try {
      final id = snBufferCreate(device.handle, sizeInBytes, contents);
      if (id == 0) {
        throw StateError('Could not allocate a $sizeInBytes byte GPU buffer.');
      }
      // The shim never allocates fewer than four bytes.
      final mapped = sizeInBytes < 4 ? 4 : sizeInBytes;
      return NativeBuffer._(
        device,
        id,
        contents.value.cast<Uint8>().asTypedList(mapped),
        storageMode,
        sizeInBytes,
      );
    } finally {
      malloc.free(contents);
    }
  }

  static final Finalizer<(NativeDevice, int)> _finalizer = Finalizer(
    (record) => snBufferRelease(record.$1.handle, record.$2),
  );

  final NativeDevice _device;
  final int _id;
  final Uint8List _bytes;
  bool _released = false;
  // The range written since the last upload, or -1 when there is none.
  int _writtenStart = -1;
  int _writtenEnd = -1;

  @override
  final StorageMode storageMode;

  @override
  final int sizeInBytes;

  @override
  bool get isValid => !_released;

  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) =>
      _write(sourceBytes, destinationOffsetInBytes);

  bool _write(TypedData source, int offset) {
    final length = source.lengthInBytes;
    if (_released || offset < 0 || offset + length > sizeInBytes) return false;
    _bytes.setRange(
      offset,
      offset + length,
      source.buffer.asUint8List(source.offsetInBytes, length),
    );
    if (_device._copiesBuffers && length > 0) {
      if (_writtenStart < 0) {
        _device._written.add(this);
        _writtenStart = offset;
        _writtenEnd = offset + length;
      } else {
        if (offset < _writtenStart) _writtenStart = offset;
        if (offset + length > _writtenEnd) _writtenEnd = offset + length;
      }
    }
    return true;
  }

  // A write is seen at the next submit with no flush.
  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) {}

  void _release() {
    if (_released) return;
    _released = true;
    _finalizer.detach(this);
    snBufferRelease(_device.handle, _id);
  }
}

/// Bytes per texel of [format], or 0 for a block compressed format.
int _bytesPerTexel(PixelFormat format) => switch (format) {
  PixelFormat.a8UNormInt || PixelFormat.r8UNormInt || PixelFormat.s8UInt => 1,
  PixelFormat.r8g8UNormInt ||
  PixelFormat.r16Float ||
  PixelFormat.r16UNormInt ||
  PixelFormat.r16SNormInt => 2,
  PixelFormat.r8g8b8a8UNormInt ||
  PixelFormat.r8g8b8a8UNormIntSRGB ||
  PixelFormat.b8g8r8a8UNormInt ||
  PixelFormat.b8g8r8a8UNormIntSRGB ||
  PixelFormat.r32Float ||
  PixelFormat.b10g10r10XR ||
  PixelFormat.b10g10r10XRSRGB ||
  PixelFormat.r16g16Float ||
  PixelFormat.r16g16UNormInt ||
  PixelFormat.r16g16SNormInt => 4,
  PixelFormat.b10g10r10a10XR ||
  PixelFormat.r16g16b16a16Float ||
  PixelFormat.r16g16b16a16UNormInt ||
  PixelFormat.d24UnormS8Uint ||
  PixelFormat.d32FloatS8UInt => 8,
  PixelFormat.r32g32b32a32Float => 16,
  _ => 0,
};

/// A GPU texture.
final class NativeTexture extends Texture {
  NativeTexture._(
    this._device,
    this._id, {
    required this.storageMode,
    required this.format,
    required this.width,
    required this.height,
    required this.sampleCount,
    required this.textureType,
    required this.enableRenderTargetUsage,
    required this.enableShaderReadUsage,
    required this.enableShaderWriteUsage,
    required this.mipLevelCount,
    required int layers,
  }) : _layers = layers {
    _finalizer.attach(this, (_device, _id), detach: this);
  }

  factory NativeTexture._create(
    NativeDevice device,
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
  }) {
    final type =
        textureType ??
        (sampleCount > 1
            ? TextureType.texture2DMultisample
            : TextureType.texture2D);
    if (type == TextureType.textureExternalOES) {
      throw UnsupportedError('External textures do not exist on this backend.');
    }
    final words = malloc<Uint32>(9);
    try {
      words[0] = type.index;
      words[1] = format.index;
      words[2] = width;
      words[3] = height;
      words[4] = layerCount;
      words[5] = mipLevelCount;
      words[6] = sampleCount;
      words[7] =
          (enableRenderTargetUsage ? Usage.renderTarget : 0) |
          (enableShaderReadUsage ? Usage.shaderRead : 0) |
          (enableShaderWriteUsage ? Usage.shaderWrite : 0);
      words[8] = storageMode.index;
      final id = snTextureCreate(device.handle, words);
      if (id == 0) {
        throw UnsupportedError(
          'This device cannot create a $width x $height $format $type.',
        );
      }
      return NativeTexture._(
        device,
        id,
        storageMode: storageMode,
        format: format,
        width: width,
        height: height,
        sampleCount: sampleCount,
        textureType: type,
        enableRenderTargetUsage: enableRenderTargetUsage,
        enableShaderReadUsage: enableShaderReadUsage,
        enableShaderWriteUsage: enableShaderWriteUsage,
        mipLevelCount: mipLevelCount,
        layers: layerCount,
      );
    } finally {
      malloc.free(words);
    }
  }

  static final Finalizer<(NativeDevice, int)> _finalizer = Finalizer(
    (record) => snTextureRelease(record.$1.handle, record.$2),
  );

  final NativeDevice _device;
  final int _id;
  final int _layers;
  bool _released = false;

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
  int get layerCount => switch (textureType) {
    TextureType.texture2DArray || TextureType.texture3D => _layers,
    _ => 1,
  };

  @override
  bool get isValid => !_released;

  @override
  int get sliceCount => switch (textureType) {
    TextureType.textureCube => 6,
    TextureType.texture2DArray || TextureType.texture3D => _layers,
    _ => 1,
  };

  @override
  int get bytesPerTexel => _bytesPerTexel(format);

  @override
  int getMipLevelSizeInBytes(int mipLevel) {
    final mipWidth = (width >> mipLevel).clamp(1, width);
    final mipHeight = (height >> mipLevel).clamp(1, height);
    return mipWidth * mipHeight * bytesPerTexel;
  }

  @override
  int getBaseMipLevelSizeInBytes() => getMipLevelSizeInBytes(0);

  @override
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0}) {
    if (_released) throw StateError('The texture was released.');
    final expected = getMipLevelSizeInBytes(mipLevel);
    if (expected == 0 || sourceBytes.lengthInBytes != expected) {
      throw ArgumentError(
        'Mip $mipLevel of this $format texture takes $expected bytes, and '
        '${sourceBytes.lengthInBytes} were given.',
      );
    }
    // TODO(native-texture-upload): batch uploads through a staging buffer so
    // this does not copy twice, and so private textures can be written.
    final staging = malloc<Uint8>(expected);
    try {
      staging
          .asTypedList(expected)
          .setRange(
            0,
            expected,
            sourceBytes.buffer.asUint8List(sourceBytes.offsetInBytes, expected),
          );
      final status = snTextureWrite(
        _device.handle,
        _id,
        mipLevel,
        slice,
        staging,
        expected,
      );
      if (status != 0) {
        throw UnsupportedError(
          'A $format $textureType in $storageMode storage cannot be '
          'written from the CPU (status $status).',
        );
      }
    } finally {
      malloc.free(staging);
    }
  }

  @override
  HostImage asHostImage() => NativeImage.ofTexture(this);

  void _release() {
    if (_released) return;
    _released = true;
    _finalizer.detach(this);
    snTextureRelease(_device.handle, _id);
  }
}
