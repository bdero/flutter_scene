import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/listenable.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene_3d/src/external_bytes.dart';
import 'package:scene_3d/src/material/environment.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/surface.dart';
import 'package:scene_3d/src/texture/texture2d.dart';
import 'package:scene_3d/src/texture/texture_registry.dart'
    show gpuTextureBytes;

/// When a [RenderTexture] re-renders.
///
/// The same shape as `WidgetUpdatePolicy` (the widget-to-texture
/// direction), so both capture pipelines share one mental model.
/// {@category Rendering}
sealed class RenderTextureUpdate {
  const RenderTextureUpdate._();

  /// Re-render every frame the owning scene renders (the default). Use for
  /// mirrors and live monitors; each enabled target adds a full render
  /// pass per frame, so prefer [interval] or [manual] for content that
  /// changes rarely.
  static const RenderTextureUpdate everyFrame = _EveryFrameUpdate();

  /// Re-render at most once per [duration] (a minimap or telemetry view
  /// that doesn't need every frame).
  const factory RenderTextureUpdate.interval(Duration duration) =
      _IntervalUpdate;

  /// Render once when first wired, then only when
  /// [RenderTexture.requestUpdate] is called.
  static const RenderTextureUpdate manual = _ManualUpdate();

  /// The policy's serialized name (`everyFrame`, `interval`, `manual`).
  @internal
  String get kindName => switch (this) {
    _EveryFrameUpdate() => 'everyFrame',
    _IntervalUpdate() => 'interval',
    _ManualUpdate() => 'manual',
  };

  /// The interval for [RenderTextureUpdate.interval] policies, else null.
  @internal
  Duration? get intervalDuration => switch (this) {
    _IntervalUpdate(:final duration) => duration,
    _ => null,
  };
}

class _EveryFrameUpdate extends RenderTextureUpdate {
  const _EveryFrameUpdate() : super._();
}

class _IntervalUpdate extends RenderTextureUpdate {
  const _IntervalUpdate(this.duration) : super._();
  final Duration duration;
}

class _ManualUpdate extends RenderTextureUpdate {
  const _ManualUpdate() : super._();
}

/// Sampling options used when a material samples a [RenderTexture].
///
/// Captures default to bilinear filtering with clamped edges (the right
/// choice for screen-like content, where wrapping would bleed opposite
/// edges together). Use [gpu.MinMagFilter.nearest] for a pixelated look.
/// {@category Rendering}
class RenderTextureSampling {
  /// Creates sampling options.
  const RenderTextureSampling({
    this.filter = gpu.MinMagFilter.linear,
    this.wrap = gpu.SamplerAddressMode.clampToEdge,
    this.mipFilter,
  });

  /// The minification/magnification filter.
  final gpu.MinMagFilter filter;

  /// The addressing mode for texture coordinates outside `0..1`, applied
  /// to both axes.
  final gpu.SamplerAddressMode wrap;

  /// Optional mipmap filter used when sampling a mipmapped [RenderTexture].
  /// When null, defaults to [gpu.MipFilter.linear] if
  /// [RenderTexture.generateMipmaps] is enabled and [gpu.MipFilter.nearest]
  /// otherwise.
  final gpu.MipFilter? mipFilter;

  /// The equivalent sampler description.
  @internal
  gpu.SamplerOptions toSamplerOptions({bool hasMipmaps = false}) =>
      gpu.SamplerOptions(
        minFilter: filter,
        magFilter: filter,
        mipFilter:
            mipFilter ??
            (hasMipmaps ? gpu.MipFilter.linear : gpu.MipFilter.nearest),
        widthAddressMode: wrap,
        heightAddressMode: wrap,
      );
}

// As many depth textures as the color ring holds, so the two advance together.
const int _renderTextureDepthRingSize = 2;

// A live source for a RenderTexture's captured depth.
final class _RenderTextureDepthSource implements TextureSource {
  _RenderTextureDepthSource(this._owner);

  final RenderTexture _owner;

  static final gpu.SamplerOptions _sampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  gpu.Texture? get sampledTexture => _owner.depthTexture;

  @override
  gpu.SamplerOptions get sampledSampler => _sampler;
}

/// An offscreen render target a `RenderView` can render into.
///
/// Create one, set it as a view's `RenderView.target`, and add the view to
/// `Scene.views`; the scene renders it (subject to [update]) whenever the
/// scene itself renders. Display it in the widget tree with a
/// `RenderTextureView`, or assign it to a material texture slot (for
/// example `PhysicallyBasedMaterial.baseColorTexture` or
/// `UnlitMaterial.baseColorTexture`) to show the live capture on scene
/// geometry, the security-camera/monitor/mirror pattern. Material
/// sampling uses [sampling].
///
/// Set [captureDepth] to also publish the view's linear depth, for a material
/// or custom pass that compares against it (see [depthTexture]).
///
/// The texture holds the same display-referred premultiplied image a
/// screen view shows (tone mapping and anti-aliasing applied), sized at
/// exactly [width] x [height] physical pixels.
///
/// The engine owns the GPU textures behind this handle (a small ring, so
/// writing a new frame never races a still-displayed previous frame).
/// Consumers hold the [RenderTexture] itself and resolve [texture] when
/// they draw; notifications fire after each re-render.
///
/// Texture-target views render in `RenderView.order` before the screen
/// views, and [texture] always returns the most recently *completed*
/// frame. So a consumer drawn after this target's producing view samples
/// this frame's capture, while a consumer visible *inside* the capture
/// (including the target sampling itself, a mirror facing a mirror)
/// samples the previous frame instead of forming a feedback loop.
/// {@category Rendering}
class RenderTexture extends SceneNotifier implements TextureSource {
  /// Creates a render target of [width] x [height] physical pixels.
  RenderTexture({
    required int width,
    required int height,
    this.update = RenderTextureUpdate.everyFrame,
    this.sampling = const RenderTextureSampling(),
    this.linearColor = false,
    this.generateMipmaps = false,
    this.captureDepth = false,
  }) : assert(width > 0 && height > 0, 'RenderTexture size must be positive'),
       _size = Size2D(width.toDouble(), height.toDouble());

  @override
  gpu.Texture? get sampledTexture => texture;

  // Follows the texture a material would sample, so a target that could not
  // build its mip chain is not filtered across levels it does not have.
  @override
  gpu.SamplerOptions get sampledSampler {
    final latest = _latest;
    return sampling.toSamplerOptions(
      hasMipmaps:
          generateMipmaps && (latest == null || latest.mipLevelCount > 1),
    );
  }

  // The ring + transient pool live in a single-view Surface, the same
  // machinery (and frames-in-flight depth) backing the screen swapchain.
  final Surface _surface = Surface();

  Size2D _size;

  /// When this target re-renders. See [RenderTextureUpdate].
  RenderTextureUpdate update;

  /// Whether this target holds the view's linear HDR scene color (RGBA16F,
  /// premultiplied) instead of the display-referred image. A linear target
  /// stops after the scene pass: no post-processing, custom render passes,
  /// tone mapping, or anti-aliasing, so it suits captures that feed further
  /// lighting (mirrors composited in HDR, probes).
  final bool linearColor;

  /// Whether to allocate a full mipmap chain and downsample into every mip
  /// level after each render. Defaults to false (single mip level, zero extra
  /// passes or memory).
  ///
  /// A backend that cannot render into mip levels (native OpenGL ES today)
  /// keeps a single level whatever this says. Check [mipLevelCount] before
  /// sampling a level above 0.
  final bool generateMipmaps;

  // TODO(rendertarget-depth-only): A capture that only wants depth still
  // renders and resolves the lit color image. Add a mode that stops after the
  // depth prepass.
  /// Whether the target also publishes its view's linear depth, as
  /// [depthTexture] and [depthSource].
  ///
  /// Defaults to false, which costs nothing. When set, the view runs a
  /// full-size depth prepass and the target holds two more `r32Float`
  /// textures.
  final bool captureDepth;

  /// How many mip levels this target's texture has. 1 unless
  /// [generateMipmaps] is set and the backend can render into mip levels.
  int get mipLevelCount => _latest?.mipLevelCount ?? _mipLevelsToAllocate;

  int get _mipLevelsToAllocate =>
      generateMipmaps && EnvironmentMap.mipRadianceLayoutSupported
      ? gpu.Texture.fullMipCount(width, height)
      : 1;

  /// Sampling options used when a material samples this target.
  RenderTextureSampling sampling;

  DateTime? _lastUpdateTime;
  bool _updateRequested = false;
  bool _hasRendered = false;
  gpu.Texture? _latest;
  gpu.Texture? _pending;
  gpu.Texture? _latestDepth;
  gpu.Texture? _pendingDepth;
  final List<gpu.Texture> _depthRing = [];
  int _depthCursor = 0;
  Size2D _depthSize = Size2D.zero;
  late final TextureSource _depthSource = _RenderTextureDepthSource(this);

  /// The target width in physical pixels.
  int get width => _size.width.toInt();

  /// The target height in physical pixels.
  int get height => _size.height.toInt();

  /// The most recently completed frame, or null before the first render.
  ///
  /// The returned object changes identity across frames (the ring
  /// advances), so hold the [RenderTexture] and re-read this when drawing
  /// rather than caching the result. While this target's own producing
  /// view is being encoded, this still returns the previous frame, which
  /// is what makes self-sampling read one frame stale instead of forming
  /// a feedback loop (see the class doc).
  gpu.Texture? get texture => _latest;

  /// The linear depth of the most recently completed frame, or null before
  /// the first render and when [captureDepth] is false.
  ///
  /// An `r32Float` color texture. Red holds the distance from the camera
  /// along its forward axis, in world units, and pixels nothing drew hold the
  /// camera's far distance. The value does not depend on `Scene.reversedDepth`
  /// or `Scene.fitNearPlane`. A view that resolves with temporal
  /// anti-aliasing publishes depth carrying that frame's subpixel jitter.
  ///
  /// It is a color texture so that it samples the same on every backend, and
  /// the shader does the comparison. Sample it with nearest filtering, through
  /// a `highp` sampler.
  gpu.Texture? get depthTexture => captureDepth ? _latestDepth : null;

  /// A live source for [depthTexture] with nearest, clamped sampling, for a
  /// `sampler2d` material parameter or a custom pass.
  TextureSource get depthSource => _depthSource;

  /// Reallocates the target at a new size. Consumers pick up the new
  /// textures on the next render; the next [update] check re-renders
  /// regardless of policy so the target is never displayed stale-sized.
  void resize(int width, int height) {
    assert(width > 0 && height > 0, 'RenderTexture size must be positive');
    final newSize = Size2D(width.toDouble(), height.toDouble());
    if (newSize == _size) {
      return;
    }
    _size = newSize;
    // The Surface ring detects the size change on next acquire; force a
    // re-render so manual/interval targets don't keep a stale-sized image.
    _updateRequested = true;
  }

  /// With [RenderTextureUpdate.manual], renders once on the scene's next
  /// frame. Has no effect with the other policies (they re-render on
  /// their own schedule).
  void requestUpdate() {
    _updateRequested = true;
  }

  /// Whether the owning scene should re-render this target now. Consumes
  /// a pending [requestUpdate] when it returns true.
  @internal
  bool shouldUpdate(DateTime now) {
    if (_updateRequested) {
      _updateRequested = false;
      return true;
    }
    switch (update) {
      case _EveryFrameUpdate():
        return true;
      case _IntervalUpdate(:final duration):
        final last = _lastUpdateTime;
        return last == null || now.difference(last) >= duration;
      case _ManualUpdate():
        return !_hasRendered;
    }
  }

  /// The next ring texture to render into. Advances the ring and the
  /// transient pool's frame. [texture] keeps returning the previous frame
  /// until [markUpdated] publishes the new one.
  @internal
  gpu.Texture acquireNextTexture() =>
      _pending = _surface.getNextSwapchainColorTexture(
        _size,
        0,
        linearColor ? gpu.PixelFormat.r16g16b16a16Float : null,
        _mipLevelsToAllocate,
      );

  // TODO(rendertarget-warmup-ring): A render that a sliced warm-up leaves
  // unpublished has already taken a slot, so the retry can draw into the
  // published one and a reader sees it half drawn for those frames. The color
  // ring does the same. Hand back the unpublished slot instead.
  /// The depth texture the next render writes, allocating the ring for the
  /// target's current size.
  @internal
  gpu.Texture acquireNextDepthTexture() {
    if (!captureDepth) {
      throw StateError(
        'RenderTexture.acquireNextDepthTexture called without captureDepth.',
      );
    }
    if (_depthSize != _size) {
      for (final texture in _depthRing) {
        gpu.gpuHost.releaseTexture(texture);
      }
      _depthRing.clear();
      _depthCursor = 0;
      _depthSize = _size;
      _latestDepth = null;
      _pendingDepth = null;
    }
    if (_depthRing.isEmpty) {
      for (var i = 0; i < _renderTextureDepthRingSize; i++) {
        _depthRing.add(
          gpu.gpuContext.createTexture(
            gpu.StorageMode.devicePrivate,
            width,
            height,
            format: gpu.PixelFormat.r32Float,
            enableRenderTargetUsage: true,
            enableShaderReadUsage: true,
          ),
        );
        statesExternalBytes(_depthRing.last, gpuTextureBytes(_depthRing.last));
      }
    }
    final result = _depthRing[_depthCursor];
    _depthCursor = (_depthCursor + 1) % _depthRing.length;
    _pendingDepth = result;
    return result;
  }

  /// The transient texture pool for this target's render passes.
  @internal
  TransientTexturePool get transientTexturePool =>
      _surface.transientTexturePool();

  /// Releases the render targets this target holds and clears [texture].
  /// Remove its view from the scene first; a disposed target must not be
  /// rendered into again.
  @override
  void dispose() {
    _surface.dispose();
    for (final texture in _depthRing) {
      gpu.gpuHost.releaseTexture(texture);
    }
    _depthRing.clear();
    _latest = null;
    _pending = null;
    _latestDepth = null;
    _pendingDepth = null;
    super.dispose();
  }

  /// Publishes the frame written since [acquireNextTexture] and notifies
  /// consumers.
  @internal
  void markUpdated(DateTime now) {
    _lastUpdateTime = now;
    _hasRendered = true;
    _latest = (_pending ?? _latest)?..restoreContents = requestUpdate;
    _pending = null;
    _latestDepth = (_pendingDepth ?? _latestDepth)
      ?..restoreContents = requestUpdate;
    _pendingDepth = null;
    notifyListeners();
  }
}
