import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_3d/src/external_bytes.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/texture/texture_registry.dart'
    show gpuTextureBytes;

/// Manages the swapchain color textures a [Scene] composites onto the
/// Flutter canvas, plus the pools of transient render-graph attachments.
///
/// Each [Scene] owns one `Surface`. A scene may render several views per
/// frame (split-screen, picture-in-picture); each view gets its own
/// swapchain ring and its own transient texture pool, so simultaneous views
/// never share a render target within a frame. View 0 is the single-view
/// default.
///
/// Every view, every frame, the renderer asks the surface for that view's
/// next swapchain color texture via [getNextSwapchainColorTexture]; the
/// surface rotates through a small ring per view so the GPU isn't asked to
/// overwrite one the compositor is still reading. The tone-mapping pass
/// renders the final image into this texture, which is then drawn to the
/// canvas via `Texture.asImage`. A view keeps the ring and transient pool of
/// its two most recent sizes, so a resolution that toggles (an adaptive
/// render scale) reuses them instead of reallocating every target; a size
/// left unused for a while is released.
///
/// Applications typically don't interact with `Surface` directly; it is
/// driven internally by [Scene.render] / [Scene.renderViews].
/// {@category Rendering}
class Surface {
  Surface() {
    // Swept here as well as in the shed so a program that churns through
    // surfaces does not grow the list between sheds.
    if (_live.length >= _liveSweepThreshold) {
      _live.removeWhere((ref) => ref.target == null);
    }
    _live.add(WeakReference<Surface>(this));
  }

  // TODO(bdero): There should be a method on the Flutter GPU context to pull
  //              this information.
  static const int _maxFramesInFlight = 2;

  static const int _liveSweepThreshold = 16;

  /// Every constructed surface, weakly. A [Scene] owns its surface for as long
  /// as it lives and may be dropped without [Scene.dispose], so strong
  /// references here would pin a discarded scene's render targets for the
  /// life of the process.
  static final List<WeakReference<Surface>> _live = [];

  final List<_ViewSurface> _views = [];

  /// Whether a shed releases the swapchain color rings along with the
  /// transient attachments.
  ///
  /// For a surface whose color textures render with attachments from its
  /// transient pool, and whose images outlive their texture. A backend may
  /// cache a framebuffer per color texture (flutter/flutter#192538), so a
  /// color texture kept past its attachments would draw into released ones.
  @internal
  bool shedsSwapchainColors = false;

  _ViewSurface _view(int index) {
    while (_views.length <= index) {
      _views.add(_ViewSurface());
    }
    return _views[index];
  }

  /// The transient texture pool for view [viewIndex] (the intermediate
  /// render-graph attachments: HDR scene color, depth, shadow maps,
  /// post-process buffers). Each view has its own pool so simultaneous
  /// views in a frame never share an attachment.
  @internal
  TransientTexturePool transientTexturePool([int viewIndex = 0]) =>
      _view(viewIndex).pool;

  /// Returns the next 8-bit swapchain color texture for view [viewIndex] at
  /// [size], advancing that view's frame. A new [size] gets its own ring and
  /// transient pool; the previous size's are kept for a return.
  gpu.Texture getNextSwapchainColorTexture(
    Size2D size, [
    int viewIndex = 0,
    gpu.PixelFormat? format,
    int mipLevelCount = 1,
  ]) => _view(viewIndex).nextSwapchainColor(size, format, mipLevelCount);

  /// The color texture most recently issued for [viewIndex] (the previous
  /// frame's output once the next frame begins), or null before the first
  /// frame or after a resize.
  ///
  /// Sampling it from a material creates a one-frame feedback loop, the
  /// scene's own output appearing inside the scene. The ring guarantees the
  /// returned texture is not the one being rendered this frame, so reading
  /// it while the current frame draws is safe. Fetch it every frame, since a
  /// texture kept past a resize may be released.
  gpu.Texture? lastSwapchainColorTexture([int viewIndex = 0]) =>
      _view(viewIndex)._lastIssued;

  /// Takes back the texture [getNextSwapchainColorTexture] just issued for
  /// [viewIndex], whose frame is not shown, so [lastSwapchainColorTexture]
  /// is the frame before it again.
  @internal
  void discardLastSwapchainColorTexture([int viewIndex = 0]) =>
      _view(viewIndex).discardLastSwapchainColor();

  /// Resident bytes of the transient attachments this surface's views hold.
  @internal
  int get transientBytes {
    var bytes = 0;
    for (final view in _views) {
      bytes += view.residentBytes;
    }
    return bytes;
  }

  /// Resident bytes of the transient attachments held by every live surface.
  @internal
  static int get liveTransientBytes {
    var bytes = 0;
    _forEachLive((surface) => bytes += surface.transientBytes);
    return bytes;
  }

  /// Releases every transient attachment this surface's views hold, and the
  /// targets of sizes other than the current one, returning the bytes
  /// released.
  ///
  /// The swapchain color ring is left alone. The compositor may still be
  /// reading the texture most recently issued, and it is two textures against
  /// a pool holding the shadow atlas, scene color, depth and the post-process
  /// chain.
  @internal
  int shedViewRenderTargets() {
    var bytes = 0;
    for (final view in _views) {
      bytes += view.shed(colors: shedsSwapchainColors);
    }
    return bytes;
  }

  /// Drops the transient attachments of every live surface and returns the
  /// bytes released. See [releaseTransientRenderTargets].
  @internal
  static int shedTransientRenderTargets() {
    var bytes = 0;
    _forEachLive((surface) => bytes += surface.shedViewRenderTargets());
    return bytes;
  }

  /// Visits every surface still alive, dropping references to collected ones
  /// on the way through.
  ///
  /// [visit] must not construct a [Surface]: the list is being mutated as it
  /// walks, and registering one mid-walk would throw. Nothing that calls this
  /// allocates.
  static void _forEachLive(void Function(Surface surface) visit) {
    _live.removeWhere((ref) {
      final surface = ref.target;
      if (surface == null) return true;
      visit(surface);
      return false;
    });
  }

  /// The number of live surfaces a shed would reach.
  @internal
  static int get liveCount {
    var count = 0;
    _forEachLive((_) => count++);
    return count;
  }

  /// The number of textures every view's rings and transient pools hold.
  @visibleForTesting
  int get debugHeldTextureCount =>
      _views.fold(0, (count, view) => count + view.heldTextureCount);

  /// Releases every view's rings and transient pools. A later frame
  /// allocates them again.
  @internal
  void dispose() {
    for (final view in _views) {
      view.dispose();
    }
    _views.clear();
  }
}

/// One output size's render targets: the swapchain color ring and the
/// transient texture pool.
class _SizedTargets {
  _SizedTargets(this.size, this.format, this.mipLevelCount);

  final Size2D size;
  final gpu.PixelFormat? format;
  final int mipLevelCount;
  final TransientTexturePool pool = TransientTexturePool();
  final List<gpu.Texture> swapchainColors = [];
  int cursor = 0;

  /// The view's frame count when this size last rendered.
  int lastUsed = 0;

  /// Releases every texture, which must not be used afterwards.
  void release() {
    pool.clear();
    swapchainColors.forEach(gpu.gpuHost.releaseTexture);
    swapchainColors.clear();
    cursor = 0;
  }
}

/// One view's render targets, per recent output size. View 0 reproduces the
/// historical single-view behavior exactly.
class _ViewSurface {
  /// Output sizes whose targets are kept, the current one included.
  static const int _keptSizes = 2;

  /// Frames a kept size may go unused before its targets are released.
  static const int _idleFrames = 240;

  // Most recently used last.
  final List<_SizedTargets> _sizes = [];
  int _frame = 0;
  gpu.Texture? _lastIssued;

  _SizedTargets get _current {
    if (_sizes.isEmpty) _sizes.add(_SizedTargets(Size2D.zero, null, 1));
    return _sizes.last;
  }

  TransientTexturePool get pool => _current.pool;

  int get residentBytes {
    var bytes = 0;
    for (final sized in _sizes) {
      bytes += sized.pool.residentBytes;
    }
    return bytes;
  }

  /// Drops every transient attachment and the other sizes' targets,
  /// returning the attachment bytes released. The current swapchain ring
  /// stays, since the compositor may still be reading its latest texture,
  /// unless [colors] is set.
  int shed({bool colors = false}) {
    final bytes = residentBytes;
    if (colors) {
      dispose();
      return bytes;
    }
    while (_sizes.length > 1) {
      _sizes.removeAt(0).release();
    }
    _sizes.lastOrNull?.pool.clear();
    return bytes;
  }

  gpu.Texture nextSwapchainColor(
    Size2D size, [
    gpu.PixelFormat? format,
    int mipLevelCount = 1,
  ]) {
    _frame++;
    var sized = _sizes.isEmpty ? null : _sizes.last;
    if (sized == null ||
        sized.size != size ||
        sized.format != format ||
        sized.mipLevelCount != mipLevelCount) {
      // Another size's previous output is the wrong size to sample.
      _lastIssued = null;
      final index = _sizes.indexWhere(
        (s) =>
            s.size == size &&
            s.format == format &&
            s.mipLevelCount == mipLevelCount,
      );
      sized = index < 0
          ? _SizedTargets(size, format, mipLevelCount)
          : _sizes.removeAt(index);
      _sizes.add(sized);
      while (_sizes.length > _keptSizes) {
        _sizes.removeAt(0).release();
      }
    }
    sized.lastUsed = _frame;
    _sizes.removeWhere((s) {
      if (_frame - s.lastUsed <= _idleFrames) return false;
      s.release();
      return true;
    });
    sized.pool.beginFrame();
    final colors = sized.swapchainColors;
    if (sized.cursor == colors.length) {
      colors.add(
        gpu.gpuContext.createTexture(
          gpu.StorageMode.devicePrivate,
          size.width.toInt(),
          size.height.toInt(),
          format: format ?? gpu.PixelFormat.r8g8b8a8UNormInt,
          mipLevelCount: mipLevelCount,
          enableRenderTargetUsage: true,
          enableShaderReadUsage: true,
        ),
      );
      statesExternalBytes(colors.last, gpuTextureBytes(colors.last));
    }
    final result = colors[sized.cursor];
    _issuedBefore = _lastIssued;
    sized.cursor = (sized.cursor + 1) % Surface._maxFramesInFlight;
    _lastIssued = result;
    return result;
  }

  // What [_lastIssued] was before the last texture went out.
  gpu.Texture? _issuedBefore;

  /// Takes back the texture [nextSwapchainColor] just issued, whose frame is
  /// not shown, so the one before it is the last again and the next frame
  /// draws over the one taken back.
  void discardLastSwapchainColor() {
    if (_sizes.isEmpty || _lastIssued == null) return;
    final sized = _sizes.last;
    sized.cursor =
        (sized.cursor + Surface._maxFramesInFlight - 1) %
        Surface._maxFramesInFlight;
    _lastIssued = _issuedBefore;
    _issuedBefore = null;
  }

  int get heldTextureCount {
    var count = 0;
    for (final sized in _sizes) {
      count += sized.swapchainColors.length + sized.pool.heldTextureCount;
    }
    return count;
  }

  void dispose() {
    for (final sized in _sizes) {
      sized.release();
    }
    _sizes.clear();
    _lastIssued = null;
  }
}
