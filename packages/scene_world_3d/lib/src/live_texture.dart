import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/listenable.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene_world_3d/src/material/environment.dart';
import 'package:scene_world_3d/src/material/material.dart'
    show notifyMaterialMutated;
import 'package:scene_world_3d/src/texture/texture2d.dart';

/// A push-updated live [TextureSource] fed by caller-supplied [gpu.HostImage]s
/// (`dart:ui` `Image` under Flutter, `ImageBitmap` on a plain web page).
///
/// Bind a [LiveTexture] once to a material texture slot (for example
/// `PhysicallyBasedMaterial.baseColorTexture` or
/// `UnlitMaterial.baseColorTexture`), then call [update] whenever a new frame
/// arrives. [sampledTexture] reflects the latest published frame and listeners
/// fire after each update, so materials pick up new frames without rebinding.
///
/// ## Alpha and mipmaps
///
/// Every path produces straight-alpha RGBA8 texels, matching [Texture2D]. On
/// native platforms, passing `opaque: true` to [update] when [sampling] does
/// not request mipmaps wraps the image's backing GPU texture with no copy
/// (premultiplied and straight alpha agree when every pixel is opaque). When
/// `opaque` is false or mipmaps are enabled, pixels are read back as straight
/// alpha so translucent content renders identically on every backend.
///
/// On the web, browser image sources (`ImageBitmap`, canvases, images, video)
/// can be passed directly as a [gpu.HostImage] and upload straight to the GPU
/// without a 2D canvas readback on both plain web pages and Flutter Web
/// (CanvasKit and Skwasm). Only a bitmap created with
/// `premultiplyAlpha: 'none'` keeps full color precision below alpha 64.
///
/// When [sampling] requests mipmaps (`sampling.mipmaps == true`), a mip chain
/// is allocated on upload and populated on the GPU at frame time before the
/// scene renders (via `generateTextureMipmaps`, matching `RenderTexture`).
///
/// ## Ownership
///
/// The caller keeps ownership of every [gpu.HostImage] passed to [update];
/// [LiveTexture] never disposes it. Previously owned GPU textures are released
/// eagerly via `gpu.gpuHost.releaseTexture` when replaced by a newer frame or
/// when [dispose] is called.
///
/// {@category Rendering}
class LiveTexture extends SceneNotifier implements TextureSource {
  /// Creates a push-updated live texture with [sampling].
  ///
  /// Defaults to [defaultSampling] (bilinear, unmipped, clamped to edge),
  /// matching `RenderTextureSampling` for screen-like dynamic content. Pass a
  /// [TextureSampling] with `mipmaps: true` to generate GPU mipmaps at frame
  /// time.
  LiveTexture({TextureSampling sampling = defaultSampling})
    : _sampling = sampling,
      _samplerOptions = sampling.toSamplerOptions();

  /// Default sampling for live textures: bilinear, unmipped, clamped edges.
  static const TextureSampling defaultSampling = TextureSampling(
    mipmaps: false,
    addressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  // TODO(live-texture): Pending mips are only generated when a Scene renders,
  // so a texture sampled outside one (a CanvasRenderer, a raw ShaderMaterial
  // pass) samples an empty chain. Generate them on the first bind instead.
  static final List<WeakReference<LiveTexture>> _pendingMipmaps = [];

  /// Whether any live [LiveTexture] has ungenerated mipmaps waiting for the
  /// next rendered frame.
  @internal
  static bool get hasPendingMipmaps => _pendingMipmaps.isNotEmpty;

  /// Drains the pending mipmap queue and invokes [generate] for every live
  /// [LiveTexture] whose current GPU texture needs its mip chain populated
  /// before the scene draws.
  @internal
  static void flushPendingMipmaps(void Function(gpu.Texture texture) generate) {
    if (_pendingMipmaps.isEmpty) return;
    final pending = List<WeakReference<LiveTexture>>.of(_pendingMipmaps);
    _pendingMipmaps.clear();
    var processed = 0;
    try {
      for (; processed < pending.length; processed++) {
        final live = pending[processed].target;
        if (live == null || live._disposed || !live._mipmapsDirty) continue;
        final texture = live._texture;
        if (texture == null || !texture.isValid || texture.mipLevelCount <= 1) {
          live._mipmapsDirty = false;
          continue;
        }
        generate(texture);
        live._mipmapsDirty = false;
      }
    } finally {
      for (var i = processed; i < pending.length; i++) {
        final live = pending[i].target;
        if (live != null && !live._disposed && live._mipmapsDirty) {
          _pendingMipmaps.add(pending[i]);
        }
      }
    }
  }

  /// Sampling options used when a material samples this texture.
  ///
  /// Changes to `sampling.mipmaps` or `sampling.maxMipmapLevels` take effect
  /// on the next [update].
  TextureSampling get sampling => _sampling;
  set sampling(TextureSampling value) {
    if (_sampling == value) return;
    _sampling = value;
    _samplerOptions = value.toSamplerOptions();
    notifyMaterialMutated();
    notifyListeners();
  }

  TextureSampling _sampling;
  gpu.SamplerOptions _samplerOptions;

  gpu.Texture? _texture;
  int _width = 0;
  int _height = 0;
  int _updateCount = 0;
  int _updateGeneration = 0;
  bool _mipmapsDirty = false;
  bool _disposed = false;

  /// The width in pixels of the most recently published frame, or 0 before the
  /// first [update].
  int get width => _width;

  /// The height in pixels of the most recently published frame, or 0 before the
  /// first [update].
  int get height => _height;

  /// Total frames published through [update].
  int get updateCount => _updateCount;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  /// Whether the current GPU texture is waiting for frame-time mipmap
  /// generation.
  @visibleForTesting
  bool get debugMipmapsDirty => _mipmapsDirty;

  /// The most recently published GPU texture, or null before the first [update]
  /// or after [dispose].
  gpu.Texture? get texture => _texture;

  @override
  gpu.Texture? get sampledTexture => _texture;

  @override
  gpu.SamplerOptions get sampledSampler => _samplerOptions;

  /// Publishes [image] as the new frame for this texture.
  ///
  /// The caller keeps ownership of [image] and may dispose or close it after
  /// this future completes.
  ///
  /// Set [opaque] when every pixel of [image] is fully opaque (alpha == 1).
  /// When [opaque] is true and [sampling] has `mipmaps: false`, backends that
  /// can adopt the image's GPU texture (native Impeller) wrap it with no copy.
  /// Otherwise the pixels are uploaded as straight-alpha RGBA8.
  ///
  /// Throws a [StateError] if called after [dispose].
  Future<void> update(gpu.HostImage image, {bool opaque = false}) async {
    if (_disposed) {
      throw StateError('Cannot update a disposed LiveTexture.');
    }
    final (width, height) = gpu.gpuHost.imageSize(image);
    if (width <= 0 || height <= 0) {
      throw ArgumentError(
        'LiveTexture image dimensions must be positive (got ${width}x$height).',
      );
    }
    final generation = ++_updateGeneration;

    final mipLevels = _desiredMipLevelCount(width, height);
    final wantMips = mipLevels > 1;

    // 1. Zero-copy native wrap when opaque and no mip chain is needed.
    //    Wrapped native ui.Images are premultiplied and single-mip, so this
    //    path is only valid when opaque and unmipped.
    if (opaque && !wantMips) {
      final wrapped = gpu.gpuHost.imageToTexture(image);
      if (wrapped != null) {
        _publish(wrapped, width, height, needsMipmaps: false);
        return;
      }
    }

    // 2. Direct GPU upload for browser image sources (WebGL2 texSubImage2D /
    //    WebGPU copyExternalImageToTexture), producing straight-alpha RGBA8.
    //    Mipmaps are populated at frame time by Scene via
    //    generateTextureMipmaps rather than eagerly here.
    // TODO(live-texture): Frame-time mips are a bilinear box filter, wrong for
    // a normal map. Take a TextureContent and build normal and data chains with
    // the shim's content-aware mip generator.
    final direct = await gpu.uploadHostImage(
      image,
      mipLevelCount: mipLevels,
      generateMipmaps: false,
      enableRenderTargetUsage: wantMips,
      opaque: opaque,
    );
    if (direct != null) {
      if (_disposed || generation != _updateGeneration) {
        gpu.gpuHost.releaseTexture(direct);
        return;
      }
      _publish(direct, width, height, needsMipmaps: wantMips);
      return;
    }

    // TODO(live-texture): Native translucent and mipmapped updates read every
    // frame back to the CPU. Draw the image into an owned texture on the GPU
    // (unpremultiplying in the shader) instead.
    // 3. Fallback: read back straight-alpha RGBA8 pixels and upload level 0.
    //    Handles translucent native ui.Images (unpremultiplying to straight
    //    alpha), native mipmapped updates, GLES/software images, and Flutter
    //    Web ui.Images without a remembered browser source.
    final bytes = await gpu.gpuHost.readImage(
      image,
      format: gpu.HostImageFormat.rawStraightRgba,
    );
    if (_disposed || generation != _updateGeneration) {
      return;
    }
    if (bytes == null) {
      throw StateError('Failed to read RGBA data from image.');
    }
    // Re-evaluate mip level count after the async readback in case [sampling]
    // changed while awaiting pixel bytes.
    final finalMipLevels = _desiredMipLevelCount(width, height);
    final finalWantMips = finalMipLevels > 1;
    final uploaded = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      height,
      mipLevelCount: finalMipLevels,
      enableRenderTargetUsage: finalWantMips,
    );
    try {
      uploaded.overwrite(bytes);
    } catch (_) {
      gpu.gpuHost.releaseTexture(uploaded);
      rethrow;
    }
    _publish(uploaded, width, height, needsMipmaps: finalWantMips);
  }

  int _desiredMipLevelCount(int width, int height) {
    if (!sampling.mipmaps || !EnvironmentMap.mipRadianceLayoutSupported) {
      return 1;
    }
    final maxLevels = gpu.Texture.fullMipCount(width, height);
    final cap = sampling.maxMipmapLevels;
    if (cap != null && cap >= 1 && cap < maxLevels) return cap;
    return maxLevels;
  }

  void _publish(
    gpu.Texture next,
    int width,
    int height, {
    required bool needsMipmaps,
  }) {
    final previous = _texture;
    _texture = next;
    _width = width;
    _height = height;
    _updateCount++;
    if (needsMipmaps) {
      if (!_mipmapsDirty) {
        _mipmapsDirty = true;
        _pendingMipmaps.add(WeakReference<LiveTexture>(this));
      }
    } else if (_mipmapsDirty) {
      _mipmapsDirty = false;
      _pendingMipmaps.removeWhere(
        (ref) => ref.target == null || identical(ref.target, this),
      );
    }
    if (previous != null && !identical(previous, next)) {
      gpu.gpuHost.releaseTexture(previous);
    }
    notifyMaterialMutated();
    notifyListeners();
  }

  /// Releases the current GPU texture and clears [texture].
  ///
  /// Idempotent: calling [dispose] more than once is a no-op.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _mipmapsDirty = false;
    _pendingMipmaps.removeWhere(
      (ref) => ref.target == null || identical(ref.target, this),
    );
    final previous = _texture;
    _texture = null;
    if (previous != null) {
      gpu.gpuHost.releaseTexture(previous);
      notifyMaterialMutated();
    }
    super.dispose();
  }
}
