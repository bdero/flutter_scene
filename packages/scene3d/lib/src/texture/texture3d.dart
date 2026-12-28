import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'data_texture.dart';
import 'texture2d.dart';

/// A 3D volumetric GPU texture sampled in a shader as `sampler3D` (or written
/// from compute as `image3D` / `texture_storage_3d` when created with
/// [Texture3D.storage]).
///
/// Check [isSupported] before allocating; on platforms without native 3D
/// texture support, use [Texture2DArray] together with `#include <volume3d.glsl>`.
/// {@category Assets and loading}
class Texture3D implements TextureSource {
  Texture3D._(this._texture, this.format, this._sampler);

  /// Whether the active backend creates native 3D volumetric textures.
  static bool get isSupported => gpu.supportsTexture3D;

  /// Uploads a tightly packed `[depth][height][width]` volume of [format] into
  /// a new 3D texture.
  factory Texture3D.fromData(
    TypedData data, {
    required int width,
    required int height,
    required int depth,
    DataTextureFormat format = DataTextureFormat.rgba8,
    TextureSampling? sampling,
    bool enableStorageWrite = false,
  }) {
    final result = Texture3D._allocate(
      width: width,
      height: height,
      depth: depth,
      format: format,
      sampling: sampling,
      enableStorageWrite: enableStorageWrite,
      storageMode: gpu.StorageMode.hostVisible,
    );
    result.writeData(data);
    return result;
  }

  /// Allocates an uninitialized 3D texture, populated via [writeData],
  /// [writeSlice], or a compute pass when [enableStorageWrite] is true.
  factory Texture3D.empty({
    required int width,
    required int height,
    required int depth,
    DataTextureFormat format = DataTextureFormat.rgba8,
    TextureSampling? sampling,
    bool enableStorageWrite = false,
  }) => Texture3D._allocate(
    width: width,
    height: height,
    depth: depth,
    format: format,
    sampling: sampling,
    enableStorageWrite: enableStorageWrite,
    storageMode: enableStorageWrite
        ? gpu.StorageMode.devicePrivate
        : gpu.StorageMode.hostVisible,
  );

  static Texture3D _allocate({
    required int width,
    required int height,
    required int depth,
    required DataTextureFormat format,
    required TextureSampling? sampling,
    required bool enableStorageWrite,
    required gpu.StorageMode storageMode,
  }) {
    if (!isSupported) {
      throw UnsupportedError(
        'This backend has no native 3D textures; check Texture3D.isSupported '
        'or use Texture2DArray with <volume3d.glsl>.',
      );
    }
    if (enableStorageWrite && !gpu.supportsStorageTextures) {
      throw UnsupportedError(
        'This backend cannot write 3D textures from compute.',
      );
    }
    if (width <= 0 || height <= 0 || depth <= 0) {
      throw ArgumentError(
        'Texture3D dimensions must be positive (got ${width}x${height}x$depth).',
      );
    }
    final resolved = resolveDataTextureSampling(format, sampling);
    final texture = gpu.createTexture3D(
      storageMode,
      width,
      height,
      depth,
      format: dataTexturePixelFormat(format),
      enableShaderWriteUsage: enableStorageWrite,
    );
    return Texture3D._(texture, format, resolved.toSamplerOptions());
  }

  /// Allocates a compute-writable 3D storage texture (`image3D` /
  /// `texture_storage_3d`) that can also be sampled in shaders.
  factory Texture3D.storage({
    required int width,
    required int height,
    required int depth,
    DataTextureFormat format = DataTextureFormat.rgba16Float,
    TextureSampling? sampling,
  }) => Texture3D.empty(
    width: width,
    height: height,
    depth: depth,
    format: format,
    sampling: sampling,
    enableStorageWrite: true,
  );

  final gpu.Texture _texture;
  final gpu.SamplerOptions _sampler;

  /// Texel format of the volume.
  final DataTextureFormat format;

  /// Underlying GPU texture handle.
  gpu.Texture get gpuTexture => _texture;

  @override
  gpu.Texture? get sampledTexture => _texture;

  @override
  gpu.SamplerOptions get sampledSampler => _sampler;

  /// Volume width in texels.
  int get width => _texture.width;

  /// Volume height in texels.
  int get height => _texture.height;

  /// Volume depth in slices.
  int get depth => gpu.textureDepth(_texture);

  /// Bytes in one XY slice.
  int get sliceByteSize => width * height * format.bytesPerTexel;

  /// Total bytes in the volume.
  int get byteSize => sliceByteSize * depth;

  /// Replaces a single Z slice `[0, depth)` with [data].
  void writeSlice(int z, TypedData data) {
    RangeError.checkValidIndex(z, this, 'z', depth);
    _texture.overwrite(
      dataTextureBytes(data, sliceByteSize, 'Slice $z'),
      slice: z,
    );
  }

  /// Replaces the entire volume from tightly packed Z-major [data].
  void writeData(TypedData data) {
    final all = dataTextureBytes(data, byteSize, 'Volume');
    final sliceBytes = sliceByteSize;
    for (var z = 0; z < depth; z++) {
      _texture.overwrite(
        ByteData.sublistView(all, z * sliceBytes, (z + 1) * sliceBytes),
        slice: z,
      );
    }
  }
}

/// A compute-writable 2D storage texture (`image2D` / `texture_storage_2d`)
/// that can also be sampled in render or compute passes.
/// {@category Assets and loading}
class StorageTexture2D implements TextureSource {
  StorageTexture2D._(this._texture, this.format, this._sampler);

  /// Whether the active backend supports compute-writable storage textures.
  static bool get isSupported => gpu.supportsStorageTextures;

  /// Allocates a 2D storage texture of [width] x [height] texels.
  factory StorageTexture2D.allocate({
    required int width,
    required int height,
    DataTextureFormat format = DataTextureFormat.rgba16Float,
    int mipLevelCount = 1,
    TextureSampling? sampling,
  }) {
    if (!isSupported) {
      throw UnsupportedError(
        'This backend does not support writable storage textures; check '
        'StorageTexture2D.isSupported.',
      );
    }
    if (width <= 0 || height <= 0 || mipLevelCount <= 0) {
      throw ArgumentError(
        'StorageTexture2D dimensions and mipLevelCount must be positive.',
      );
    }
    final texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      width,
      height,
      format: dataTexturePixelFormat(format),
      enableRenderTargetUsage: false,
      enableShaderReadUsage: true,
      enableShaderWriteUsage: true,
      mipLevelCount: mipLevelCount,
    );
    return StorageTexture2D._(
      texture,
      format,
      (sampling ?? format.defaultSampling).toSamplerOptions(),
    );
  }

  final gpu.Texture _texture;
  final gpu.SamplerOptions _sampler;

  /// Texel format of the storage texture.
  final DataTextureFormat format;

  /// Underlying GPU texture handle.
  gpu.Texture get gpuTexture => _texture;

  @override
  gpu.Texture? get sampledTexture => _texture;

  @override
  gpu.SamplerOptions get sampledSampler => _sampler;

  /// Texture width in texels.
  int get width => _texture.width;

  /// Texture height in texels.
  int get height => _texture.height;

  /// Number of mip levels allocated.
  int get mipLevelCount => _texture.mipLevelCount;
}
