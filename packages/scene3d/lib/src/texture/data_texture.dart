import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'texture2d.dart';

/// The texel formats a data texture ([Texture2D.fromData], [Texture2DArray])
/// can hold.
///
/// Check [isSupported] before choosing an optional 16-bit format. Supply
/// tightly packed native-endian values, including the raw binary16 bits
/// for half floats. Use [r32Float] or packed [rg8] for unsupported devices.
///
/// {@category Assets and loading}
enum DataTextureFormat {
  /// One 8-bit unsigned normalized channel.
  r8(gpu.PixelFormat.r8UNormInt, 1),

  /// Two 8-bit unsigned normalized channels.
  rg8(gpu.PixelFormat.r8g8UNormInt, 2),

  /// Four 8-bit unsigned normalized channels.
  rgba8(gpu.PixelFormat.r8g8b8a8UNormInt, 4),

  /// One 32-bit float channel. Samples with nearest filtering by default,
  /// since not every device filters 32-bit floats.
  r32Float(gpu.PixelFormat.r32Float, 4),

  /// Four 16-bit float channels.
  rgba16Float(gpu.PixelFormat.r16g16b16a16Float, 8),

  /// Four 32-bit float channels. Samples with nearest filtering by default,
  /// since not every device filters 32-bit floats.
  rgba32Float(gpu.PixelFormat.r32g32b32a32Float, 16),

  /// Four 8-bit channels. Sampling decodes sRGB to linear RGB and preserves
  /// linear alpha.
  /// {@category Assets and loading}
  rgba8Srgb(gpu.PixelFormat.r8g8b8a8UNormIntSRGB, 4),

  /// One or two half-float channels, supplied as binary16 bit patterns.
  r16Float(gpu.PixelFormat.r16Float, 2),
  rg16Float(gpu.PixelFormat.r16g16Float, 4),

  /// Unsigned normalized 16-bit channels sampled in [0, 1].
  r16UNorm(gpu.PixelFormat.r16UNormInt, 2),
  rg16UNorm(gpu.PixelFormat.r16g16UNormInt, 4),
  rgba16UNorm(gpu.PixelFormat.r16g16b16a16UNormInt, 8),

  /// Signed normalized 16-bit channels sampled in [-1, 1].
  r16SNorm(gpu.PixelFormat.r16SNormInt, 2),
  rg16SNorm(gpu.PixelFormat.r16g16SNormInt, 4);

  const DataTextureFormat(this._pixelFormat, this.bytesPerTexel);

  final gpu.PixelFormat _pixelFormat;

  /// The bytes one texel occupies.
  final int bytesPerTexel;

  /// Whether this format can be sampled on the active backend.
  bool get isSupported => gpu.supportsTextureFormat(_pixelFormat);

  bool get _useNearest =>
      _is32BitFloat ||
      (_pixelFormat.is16BitDataFormat &&
          !gpu.supports16BitTextureLinearFiltering(_pixelFormat));

  /// Choose filtering before allocation so unsupported requests fail early.
  TextureSampling resolveSampling(
    TextureSampling? requested, {
    int mipLevelCount = 1,
  }) {
    if (requested == null) {
      if (mipLevelCount > 1 && !_useNearest) {
        return const TextureSampling(
          addressMode: gpu.SamplerAddressMode.clampToEdge,
        );
      }
      return defaultSampling;
    }
    if (_pixelFormat.is16BitDataFormat &&
        _useNearest &&
        (requested.minFilter == gpu.MinMagFilter.linear ||
            requested.magFilter == gpu.MinMagFilter.linear ||
            (requested.mipmaps &&
                requested.mipFilter == gpu.MipFilter.linear))) {
      throw UnsupportedError('This device cannot linearly filter $name.');
    }
    return requested;
  }

  bool get _is32BitFloat => this == r32Float || this == rgba32Float;

  /// The sampling a data texture of this format gets when none is given:
  /// [TextureSampling.data], with nearest filtering for the 32-bit float
  /// formats and nearest-only 16-bit formats. Linear filtering of 32-bit floats
  /// is opt in because some devices lack it.
  TextureSampling get defaultSampling => _useNearest
      ? const TextureSampling(
          mipmaps: false,
          minFilter: gpu.MinMagFilter.nearest,
          magFilter: gpu.MinMagFilter.nearest,
          addressMode: gpu.SamplerAddressMode.clampToEdge,
        )
      : TextureSampling.data;
}

/// The engine's pixel format for [format].
gpu.PixelFormat dataTexturePixelFormat(DataTextureFormat format) =>
    format._pixelFormat;

/// [data]'s bytes, checked to be exactly [expected] long.
ByteData dataTextureBytes(TypedData data, int expected, String what) {
  if (data.lengthInBytes != expected) {
    throw ArgumentError(
      '$what holds ${data.lengthInBytes} bytes; expected $expected.',
    );
  }
  return ByteData.sublistView(data);
}

/// A stack of same-size 2D layers in one GPU texture, sampled in a material as
/// a `sampler2DArray` with `texture(name, vec3(uv, layer))`.
///
/// Filtering is within a layer. A linear sampler blends neighbouring texels of
/// the layer it reads, never neighbouring layers, so volume data that needs
/// filtering across slices blends two layer reads in the shader.
///
/// ```dart
/// final layers = Texture2DArray.fromLayers(
///   slices, // one Uint8List of width * height bytes per layer
///   width: 256,
///   height: 256,
///   format: DataTextureFormat.r8,
/// );
/// material.parameters.setTexture(
///   'layers',
///   layers.gpuTexture,
///   sampler: layers.sampledSampler,
/// );
/// ```
///
/// {@category Assets and loading}
class Texture2DArray implements TextureSource {
  Texture2DArray._(this._texture, this.format, this._sampler);

  /// Whether the active backend can create 2D-array textures. True on the web
  /// backends, and on Metal and Vulkan with Flutter 3.50 or newer.
  static bool get isSupported => gpu.supportsTextureArrays;

  /// Uploads [layers], each [width] x [height] texels of [format], into a
  /// new 2D-array texture.
  ///
  /// Throws [UnsupportedError] where the backend has no array textures (see
  /// [isSupported]), and [ArgumentError] when a layer is not exactly one
  /// layer's bytes.
  factory Texture2DArray.fromLayers(
    List<TypedData> layers, {
    required int width,
    required int height,
    DataTextureFormat format = DataTextureFormat.rgba8,
    TextureSampling? sampling,
  }) {
    if (layers.isEmpty) {
      throw ArgumentError.value(layers, 'layers', 'needs at least one layer');
    }
    final result = Texture2DArray.empty(
      width: width,
      height: height,
      layerCount: layers.length,
      format: format,
      sampling: sampling,
    );
    for (var i = 0; i < layers.length; i++) {
      result.writeLayer(i, layers[i]);
    }
    return result;
  }

  /// Allocates [mipLevelCount] levels per layer, including the base level.
  /// Use `Texture.fullMipCount(width, height)` for the longest chain.
  /// Upload each level with [writeLayer] before sampling it.
  ///
  /// [sampling] defaults to clamped trilinear filtering with more than one
  /// level when filterable, and to [DataTextureFormat.defaultSampling] otherwise.
  /// {@category Assets and loading}
  factory Texture2DArray.empty({
    required int width,
    required int height,
    required int layerCount,
    int mipLevelCount = 1,
    DataTextureFormat format = DataTextureFormat.rgba8,
    TextureSampling? sampling,
  }) {
    if (width <= 0 || height <= 0 || layerCount <= 0) {
      throw ArgumentError('Texture2DArray dimensions must be positive.');
    }
    RangeError.checkValueInInterval(
      mipLevelCount,
      1,
      gpu.Texture.fullMipCount(width, height),
      'mipLevelCount',
    );
    if (!isSupported) {
      throw UnsupportedError(
        'This backend has no 2D-array textures; check '
        'Texture2DArray.isSupported.',
      );
    }
    final resolved = format.resolveSampling(
      sampling,
      mipLevelCount: mipLevelCount,
    );
    final texture = gpu.createTexture2DArray(
      gpu.StorageMode.hostVisible,
      width,
      height,
      layerCount,
      format: format._pixelFormat,
      mipLevelCount: mipLevelCount,
    );
    return Texture2DArray._(texture, format, resolved.toSamplerOptions());
  }

  final gpu.Texture _texture;
  final gpu.SamplerOptions _sampler;

  /// The format of every layer.
  final DataTextureFormat format;

  /// The underlying GPU texture, for [MaterialParameters.setTexture].
  gpu.Texture get gpuTexture => _texture;

  @override
  gpu.Texture? get sampledTexture => _texture;

  @override
  gpu.SamplerOptions get sampledSampler => _sampler;

  /// The width of each layer in texels.
  int get width => _texture.width;

  /// The height of each layer in texels.
  int get height => _texture.height;

  /// The number of layers.
  int get layerCount => gpu.textureLayerCount(_texture);

  /// The number of mip levels per layer, including the base level.
  /// {@category Assets and loading}
  int get mipLevelCount => _texture.mipLevelCount;

  /// The bytes one layer holds across all its mip levels.
  int get layerByteSize {
    var bytes = 0;
    for (var level = 0; level < mipLevelCount; level++) {
      bytes += _texture.getMipLevelSizeInBytes(level);
    }
    return bytes;
  }

  /// The GPU memory the texels occupy, excluding any driver padding.
  int get byteSize => layerByteSize * layerCount;

  // TODO(data-texture-regions): Add sub-rectangle writes once the backend supports them.
  /// Replaces [mipLevel] of [layer] with exactly one level of texels.
  /// Level zero is the full [width] by [height] layer.
  /// {@category Assets and loading}
  void writeLayer(int layer, TypedData data, {int mipLevel = 0}) {
    RangeError.checkValidIndex(layer, this, 'layer', layerCount);
    RangeError.checkValueInInterval(mipLevel, 0, mipLevelCount - 1, 'mipLevel');
    final bytes = _texture.getMipLevelSizeInBytes(mipLevel);
    _texture.overwrite(
      dataTextureBytes(data, bytes, 'Layer $layer mip $mipLevel'),
      mipLevel: mipLevel,
      slice: layer,
    );
  }
}
