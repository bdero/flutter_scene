import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';

import '../asset_helpers.dart';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import '../render/mip_sampling_probe.dart';
import 'basisu/basis_ktx2_loader.dart' show gpuTextureFromAnyKtx2Async;
import 'data_texture.dart';
import 'encoded_image.dart';
import 'mip_upload_web.dart' if (dart.library.io) 'mip_upload_native.dart';
import 'mipmap.dart';
import 'mipmap_async.dart';

/// Something a material can sample: it yields the GPU texture to sample for the
/// current frame and the sampler to bind it with. Implemented by [Texture2D]
/// (a static image) and `RenderTexture` (a live, rendered-into texture).
///
/// {@category Assets and loading}
abstract interface class TextureSource {
  /// The GPU texture to sample this frame, or null when none is available yet
  /// (a live source before its first frame; callers substitute a placeholder).
  gpu.Texture? get sampledTexture;

  /// The sampler this source is bound with.
  gpu.SamplerOptions get sampledSampler;
}

/// Wraps a raw [gpu.Texture] as a [TextureSource], for advanced or interop
/// cases that already own a GPU texture (widget/particle textures, custom
/// pipelines) and do not need [Texture2D]'s image decode and mip generation.
///
/// {@category Assets and loading}
class GpuTextureSource implements TextureSource {
  GpuTextureSource(this.texture, {gpu.SamplerOptions? sampler})
    : sampler = sampler ?? _defaultSampler(texture);

  // Trilinear and anisotropic when the texture carries a mip chain, matching
  // what [TextureSampling] gives a [Texture2D]. Anisotropy needs linear
  // min/mag/mip filtering, so a mipless texture leaves it off.
  static gpu.SamplerOptions _defaultSampler(gpu.Texture texture) {
    final mipped = texture.mipLevelCount > 1;
    return gpu.SamplerOptions(
      minFilter: gpu.MinMagFilter.linear,
      magFilter: gpu.MinMagFilter.linear,
      mipFilter: mipped ? gpu.MipFilter.linear : gpu.MipFilter.nearest,
      widthAddressMode: gpu.SamplerAddressMode.repeat,
      heightAddressMode: gpu.SamplerAddressMode.repeat,
      maxAnisotropy: mipped ? TextureSampling.defaultMaxAnisotropy : 1,
    );
  }

  final gpu.Texture texture;
  final gpu.SamplerOptions sampler;

  @override
  gpu.Texture? get sampledTexture => texture;

  @override
  gpu.SamplerOptions get sampledSampler => sampler;
}

/// How a texture is sampled. The defaults are trilinear, anisotropic, and
/// mipmapped, the tasteful default for material textures viewed in 3D.
///
/// {@category Assets and loading}
class TextureSampling {
  const TextureSampling({
    this.mipmaps = true,
    this.maxMipmapLevels,
    this.minFilter = gpu.MinMagFilter.linear,
    this.magFilter = gpu.MinMagFilter.linear,
    this.mipFilter = gpu.MipFilter.linear,
    this.maxAnisotropy = defaultMaxAnisotropy,
    this.addressMode = gpu.SamplerAddressMode.repeat,
  });

  /// Bilinear, unmipped, clamped: the default for data textures
  /// ([Texture2D.fromData], [Texture2DArray]), whose texels are values rather
  /// than colors and which carry no mip chain. 32-bit float formats default
  /// to nearest instead ([DataTextureFormat.defaultSampling]).
  static const TextureSampling data = TextureSampling(
    mipmaps: false,
    addressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  /// The anisotropy a mipmapped texture samples with by default, shared with
  /// [GpuTextureSource] so a texture filters the same however it was built.
  static const int defaultMaxAnisotropy = 8;

  /// Whether the texture carries a mip chain (built at creation) and is sampled
  /// with mip filtering. Turn off for UI/full-screen sources never minified.
  final bool mipmaps;

  /// Caps the number of mip levels generated (null builds the full chain).
  /// A texture atlas uses this so tiles stop shrinking before they merge into
  /// their neighbors across the padding gutter.
  final int? maxMipmapLevels;

  final gpu.MinMagFilter minFilter;
  final gpu.MinMagFilter magFilter;
  final gpu.MipFilter mipFilter;

  /// Maximum anisotropy (clamped to the device max). 1 disables it.
  final int maxAnisotropy;

  final gpu.SamplerAddressMode addressMode;

  gpu.SamplerOptions toSamplerOptions() {
    final effectiveMipFilter = mipmaps ? mipFilter : gpu.MipFilter.nearest;
    // Anisotropic filtering requires linear min/mag/mip filtering; pairing it
    // with any nearest filter is rejected, so drop it when a filter is nearest
    // (e.g. a mipmaps-off UI texture).
    final allLinear =
        minFilter == gpu.MinMagFilter.linear &&
        magFilter == gpu.MinMagFilter.linear &&
        effectiveMipFilter == gpu.MipFilter.linear;
    return gpu.SamplerOptions(
      minFilter: minFilter,
      magFilter: magFilter,
      mipFilter: effectiveMipFilter,
      widthAddressMode: addressMode,
      heightAddressMode: addressMode,
      maxAnisotropy: allLinear ? maxAnisotropy : 1,
    );
  }
}

/// A 2D image texture ready to bind to a material's texture slot.
///
/// Create one from an asset ([fromAsset]), a KTX2 file ([fromKtx2Asset]), a
/// decoded `dart:ui` image ([fromImage]), or raw RGBA pixels ([fromPixels]). A
/// mip chain is generated at creation (a KTX2 file brings its own),
/// downsampled correctly for the texture's [TextureContent] (sRGB color
/// averaged in linear light, normals renormalized), and the texture carries
/// its own [TextureSampling] (trilinear + anisotropic by default).
///
/// ```dart
/// final albedo = await Texture2D.fromAsset('assets/brick_color.png');
/// final normal = await Texture2D.fromAsset('assets/brick_normal.png',
///     content: TextureContent.normal);
/// material.baseColorTexture = albedo;
/// material.normalTexture = normal;
/// ```
/// {@category Assets and loading}
class Texture2D implements TextureSource {
  Texture2D._(this._texture, this._sampler);

  final gpu.Texture _texture;
  final gpu.SamplerOptions _sampler;

  /// The underlying GPU texture, for advanced/interop use.
  gpu.Texture get gpuTexture => _texture;

  @override
  gpu.Texture? get sampledTexture => _texture;

  @override
  gpu.SamplerOptions get sampledSampler => _sampler;

  /// Builds a texture from RGBA8888 [pixels] (straight alpha, row-major) of
  /// [width] x [height].
  static Texture2D fromPixels(
    Uint8List pixels,
    int width,
    int height, {
    TextureContent content = TextureContent.color,
    TextureSampling sampling = const TextureSampling(),
  }) => Texture2D._(
    uploadMipLevels(
      sampling.mipmaps && mipChainsAreSampled
          ? generateMipChain(pixels, width, height, content)
          : <MipLevel>[MipLevel(width, height, pixels)],
      width,
      height,
      maxMipmapLevels: sampling.maxMipmapLevels,
    ),
    sampling.toSamplerOptions(),
  );

  /// Builds a single-level texture from raw texels of [format]: [data] holds
  /// [width] x [height] texels, row by row, exactly.
  ///
  /// Unlike [fromPixels] no mip chain is built and the texels are not treated
  /// as color, so this suits scalar fields, lookup tables and other data.
  /// [sampling] defaults to [DataTextureFormat.defaultSampling].
  static Texture2D fromData(
    TypedData data,
    int width,
    int height, {
    DataTextureFormat format = DataTextureFormat.rgba8,
    TextureSampling? sampling,
  }) {
    final bytes = dataTextureBytes(
      data,
      width * height * format.bytesPerTexel,
      'A ${width}x$height ${format.name} texture',
    );
    final texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      height,
      format: dataTexturePixelFormat(format),
      enableRenderTargetUsage: false,
    );
    texture.overwrite(bytes);
    return Texture2D._(
      texture,
      (sampling ?? format.defaultSampling).toSamplerOptions(),
    );
  }

  /// This texture's GPU image sampled with [sampler] instead (for example a
  /// glTF sampler's wrap and filter modes). The GPU texture is shared.
  @internal
  Texture2D withSampler(gpu.SamplerOptions sampler) =>
      Texture2D._(_texture, sampler);

  /// Wraps an already-uploaded GPU [texture] with [sampling] (the KTX2 load
  /// paths, whose mip chains come from the file rather than the generator).
  @internal
  static Texture2D fromGpuTexture(
    gpu.Texture texture, {
    TextureSampling sampling = const TextureSampling(),
  }) => Texture2D._(texture, sampling.toSamplerOptions());

  /// Builds a texture from a decoded [image].
  ///
  /// On native platforms the mip chain is built on a background isolate, so a
  /// large image does not hold up the caller's frames while it downsamples.
  /// The web has no isolates and builds it on the calling thread.
  ///
  /// Set [opaque] when every pixel of [image] is fully opaque. A texture that
  /// then needs no mip chain wraps the image's own GPU texture instead of
  /// reading it back and uploading it again. The wrapper keeps the image's
  /// storage alive, so [image] may still be disposed. It is opt-in because the
  /// image's texture is premultiplied and the readback is straight alpha, which
  /// only agree where alpha is 1. On the web, browser image sources
  /// (`ImageBitmap`, canvases, images, video) upload directly to the GPU, and
  /// other images fall back to a readback. Only a bitmap created with
  /// `premultiplyAlpha: 'none'` keeps full color precision below alpha 64.
  static Future<Texture2D> fromImage(
    gpu.HostImage image, {
    TextureContent content = TextureContent.color,
    TextureSampling sampling = const TextureSampling(),
    bool opaque = false,
  }) async {
    final wantMips = sampling.mipmaps && mipChainsAreSampled;
    if (opaque && !wantMips) {
      gpu.Texture? wrapped;
      try {
        wrapped = gpu.Texture.fromImage(gpu.gpuContext, image);
      } on Object {
        wrapped = null;
      }
      if (wrapped != null) {
        return Texture2D._(wrapped, sampling.toSamplerOptions());
      }
    }
    final (width, height) = gpu.gpuHost.imageSize(image);
    final mipLevels = wantMips
        ? _cappedMipLevelCount(width, height, sampling.maxMipmapLevels)
        : 1;
    final direct = await gpu.uploadHostImage(
      image,
      mipLevelCount: mipLevels,
      generateMipmaps: wantMips,
      content: switch (content) {
        TextureContent.color => gpu.MipContent.color,
        TextureContent.data => gpu.MipContent.data,
        TextureContent.normal => gpu.MipContent.normal,
      },
      opaque: opaque,
    );
    if (direct != null) {
      return Texture2D._(direct, sampling.toSamplerOptions());
    }
    final bytes = await gpu.gpuHost.readImage(
      image,
      format: gpu.HostImageFormat.rawStraightRgba,
    );
    if (bytes == null) {
      throw Exception('Failed to read RGBA data from image.');
    }
    final pixels = bytes.buffer.asUint8List();
    final levels = wantMips
        ? await generateMipChainAsync(pixels, width, height, content)
        : <MipLevel>[MipLevel(width, height, pixels)];
    return Texture2D._(
      uploadMipLevels(
        levels,
        width,
        height,
        maxMipmapLevels: sampling.maxMipmapLevels,
      ),
      sampling.toSamplerOptions(),
    );
  }

  static int _cappedMipLevelCount(int width, int height, int? maxMipmapLevels) {
    final maxLevels = gpu.Texture.fullMipCount(width, height);
    if (maxMipmapLevels != null &&
        maxMipmapLevels >= 1 &&
        maxMipmapLevels < maxLevels) {
      return maxMipmapLevels;
    }
    return maxLevels;
  }

  /// Decodes and uploads an encoded image (PNG, JPEG, and whatever else the
  /// platform reads) from [bytes].
  ///
  /// Where the backend decodes for itself (the web, whose browser decodes off
  /// the main thread and whose mip chain is built on the GPU) the pixels never
  /// pass through Dart; elsewhere the platform codec decodes them. [maxSize]
  /// caps the longest side, scaling a larger image down as it decodes, so an
  /// app can bound texture memory without holding the full-size pixels.
  static Future<Texture2D> fromEncodedBytes(
    Uint8List bytes, {
    TextureContent content = TextureContent.color,
    TextureSampling sampling = const TextureSampling(),
    int? maxSize,
  }) async {
    final direct = await gpuTextureFromEncodedBytes(
      bytes,
      content: content,
      mipmaps: sampling.mipmaps,
      maxMipmapLevels: sampling.maxMipmapLevels,
      maxSize: maxSize,
    );
    if (direct != null) return Texture2D._(direct, sampling.toSamplerOptions());
    final image = await decodeEncodedImage(bytes, maxSize: maxSize);
    try {
      return await fromImage(image, content: content, sampling: sampling);
    } finally {
      gpu.gpuHost.disposeImage(image);
    }
  }

  /// Loads, decodes, and uploads the image asset at [assetPath], as
  /// [fromEncodedBytes] does.
  static Future<Texture2D> fromAsset(
    String assetPath, {
    TextureContent content = TextureContent.color,
    TextureSampling sampling = const TextureSampling(),
    AssetSource? bundle,
    int? maxSize,
  }) async => fromEncodedBytes(
    await bytesFromAsset(assetPath, bundle: bundle),
    content: content,
    sampling: sampling,
    maxSize: maxSize,
  );

  /// Uploads a KTX2 file from [bytes]: a standard one (Basis Universal UASTC
  /// or ETC1S, as glTF's `KHR_texture_basisu` carries, or plain RGBA8) or the
  /// engine's own cooked format.
  ///
  /// A standard file is transcoded on a background isolate to a block format
  /// the device samples (UASTC to ASTC, ETC1S to BC or ETC2) and decoded to
  /// rgba8 where there is none. Its own mip chain is uploaded rather than
  /// generated, or only its base level when [TextureSampling.mipmaps] is
  /// off. [maxSize] caps the longest side by starting at the first stored
  /// level that fits, so a file without a mip chain keeps its size.
  ///
  /// Throws a [Ktx2FormatException] when [bytes] cannot be decoded.
  static Future<Texture2D> fromKtx2Bytes(
    Uint8List bytes, {
    TextureContent content = TextureContent.color,
    TextureSampling sampling = const TextureSampling(),
    int? maxSize,
  }) async => Texture2D._(
    await gpuTextureFromAnyKtx2Async(
      bytes,
      content: content,
      mipmaps: sampling.mipmaps,
      maxSize: maxSize,
    ),
    sampling.toSamplerOptions(),
  );

  /// Loads the KTX2 asset at [assetPath] and uploads it as [fromKtx2Bytes]
  /// does.
  static Future<Texture2D> fromKtx2Asset(
    String assetPath, {
    TextureContent content = TextureContent.color,
    TextureSampling sampling = const TextureSampling(),
    AssetSource? bundle,
    int? maxSize,
  }) async => fromKtx2Bytes(
    await bytesFromAsset(assetPath, bundle: bundle),
    content: content,
    sampling: sampling,
    maxSize: maxSize,
  );
}

/// Uploads a prebuilt mip chain ([levels], base first) as a texture of
/// [width] x [height], capping the chain the allocator will accept.
///
/// Shared by the synchronous [Texture2D.fromPixels] and the async paths that
/// build their chain on a background isolate, so both agree on the cap and the
/// per-level upload.
gpu.Texture uploadMipLevels(
  List<MipLevel> levels,
  int width,
  int height, {
  int? maxMipmapLevels,
}) {
  // The GPU allocator caps mip levels at fullMipCount (floor(log2(min(w, h)))),
  // which is below the canonical chain length for non-square textures, so
  // clamp before requesting the texture or creation throws a range error.
  final maxLevels = gpu.Texture.fullMipCount(width, height);
  final cap = maxMipmapLevels;
  final limit = cap != null && cap >= 1 && cap < maxLevels ? cap : maxLevels;
  final capped = limit < levels.length ? levels.sublist(0, limit) : levels;
  final texture = gpu.gpuContext.createTexture(
    gpu.StorageMode.hostVisible,
    width,
    height,
    mipLevelCount: capped.length,
  );
  uploadLevelsInto(texture, capped);
  return texture;
}
