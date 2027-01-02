import 'package:scene_core/src/base/foundation.dart'
    show debugPrint, internal, visibleForTesting;
import 'package:scene_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// Layer textures are allocated with each side rounded up to a multiple of
/// this many pixels, so a layer whose size wanders by a few pixels keeps
/// its texture.
@internal
const int kLayerSizeBucket = 64;

/// How many layers in a row a pooled texture holds that a smaller one would
/// hold too, before a smaller one replaces it.
@internal
const int kLayerShrinkRequests = 30;

/// How many times a layer's own side a pooled texture's may be, so a small
/// layer never pays to clear and resolve a far larger texture.
@internal
const int kLayerMaxSlack = 2;

/// The side a layer [pixels] long is allocated at, the next multiple of
/// [kLayerSizeBucket], or [maxSide] where that would pass it.
@internal
int layerBucketSide(int pixels, int maxSide) {
  final side =
      (pixels + kLayerSizeBucket - 1) ~/ kLayerSizeBucket * kLayerSizeBucket;
  return side > maxSide ? maxSide : side;
}

/// A pooled layer texture's allocated size, and how long it has gone
/// holding layers a smaller texture would.
///
/// A layer that grows past its texture gets a larger one at once. One that
/// shrinks keeps its texture for [kLayerShrinkRequests] layers, so a layer
/// pulsing in size does not allocate on every beat.
@internal
final class LayerTextureSize {
  LayerTextureSize(this.width, this.height);

  final int width;
  final int height;

  int get area => width * height;

  /// The layers in a row, so far, that a smaller texture would have held.
  int get looseRequests => _looseRequests;
  int _looseRequests = 0;

  /// Whether this is the size a layer allocated at [wantedWidth] by
  /// [wantedHeight] would get.
  bool isExact(int wantedWidth, int wantedHeight) =>
      width == wantedWidth && height == wantedHeight;

  /// Whether a layer allocated at [wantedWidth] by [wantedHeight] fits,
  /// with neither side of this texture over [kLayerMaxSlack] times its own.
  bool holds(int wantedWidth, int wantedHeight) =>
      wantedWidth <= width &&
      wantedHeight <= height &&
      width <= wantedWidth * kLayerMaxSlack &&
      height <= wantedHeight * kLayerMaxSlack;

  /// Counts a layer this texture [holds], and returns whether to render
  /// it here. False means the texture has held [kLayerShrinkRequests]
  /// smaller layers in a row and a smaller one should replace it.
  bool claim(int wantedWidth, int wantedHeight) {
    if (isExact(wantedWidth, wantedHeight)) {
      _looseRequests = 0;
      return true;
    }
    if (_looseRequests >= kLayerShrinkRequests) return false;
    _looseRequests++;
    return true;
  }
}

/// A texture holding one rendered [DrawList2D] layer, and the attachments
/// it was rendered with.
///
/// The layer fills the [width] by [height] pixels at the texture's top
/// left. The texture may be larger, and is clear outside them.
@internal
final class LayerTarget {
  LayerTarget._(this.size, this.texture) {
    texture.restoreContents = () => lost = true;
  }

  /// Whether a lost graphics context took the rendered pixels.
  bool lost = false;

  /// The pixels the layer covers.
  int width = 0;
  int height = 0;

  /// The texture's allocated size.
  final LayerTextureSize size;
  int get textureWidth => size.width;
  int get textureHeight => size.height;

  /// The rendered layer, premultiplied, row 0 at the top.
  final gpu.Texture texture;

  gpu.Texture? _msaa;
  gpu.Texture? _depth;
}

/// Renders the layers [DrawList2D.saveLayer] opens into textures of their
/// own, as Flutter's canvas renders a save layer, and keeps the textures
/// for reuse.
///
/// A layer renders when its list is recorded, in a submission of its own,
/// multisampled where the backend can. A released target is reused only
/// once the GPU has finished every submission made before its release.
@internal
final class LayerTextures {
  LayerTextures._();

  /// The layer renderer every list uses.
  static final LayerTextures instance = LayerTextures._();

  /// Whether layers render with 4x multisampling.
  final bool multisampled = gpu.gpuContext.doesSupportOffscreenMSAA;

  /// The most released targets kept for reuse.
  static int maxFreeTargets = 32;

  /// The longest side a layer texture can have on this device.
  static int get maxSide => gpu.gpuContext.maxTextureSize;

  final CanvasEncoder _encoder = CanvasEncoder();
  final vm.Matrix4 _view = vm.Matrix4.zero();
  final List<(LayerTarget, int)> _free = [];

  /// Targets created so far, a diagnostic counter.
  @visibleForTesting
  int created = 0;

  /// Layers rendered into a pooled target so far, a diagnostic counter.
  @visibleForTesting
  int reused = 0;

  /// Pooled targets given up for a smaller one so far, a diagnostic
  /// counter.
  @visibleForTesting
  int shrunk = 0;

  /// Layers [tryRender] found no texture for so far, a diagnostic counter.
  /// Each is drawn without its layer.
  @visibleForTesting
  int unlayered = 0;

  bool _warnedUnlayered = false;

  /// Renders [records] (in layer space) over the rect at ([left], [top])
  /// [width] by [height] pixels large at [scale] pixels per layer unit, and
  /// returns the target holding it at its top left.
  ///
  /// Returns null, and counts the layer in [unlayered], when a side is
  /// longer than [maxSide] or the device makes no texture for it. The
  /// caller then draws [records] where they are, without the layer.
  LayerTarget? tryRender(
    QuadRecordList records,
    double left,
    double top,
    int width,
    int height,
    double scale,
  ) {
    final limit = maxSide;
    if (width > limit || height > limit) {
      _noteUnlayered('is over the device limit of $limit pixels a side');
      return null;
    }
    LayerTarget? target;
    final gpu.RenderTarget attachments;
    try {
      target = _acquire(
        layerBucketSide(width, limit),
        layerBucketSide(height, limit),
        exact: false,
      );
      attachments = _attach(target, records);
    } catch (error) {
      // TODO(canvas-layer-allocation): a device that refuses is asked again
      // for every such layer. Hold off for some frames after a refusal.
      if (target != null) release(target);
      _noteUnlayered('could not be allocated ($error)');
      return null;
    }
    _draw(target, attachments, records, left, top, width, height, scale);
    return target;
  }

  void _noteUnlayered(String why) {
    unlayered++;
    if (_warnedUnlayered) return;
    _warnedUnlayered = true;
    debugPrint(
      'flutter_scene: a saveLayer texture $why, so its content is drawn '
      'without the layer. Further cases are not reported.',
    );
  }

  // The attachments [records] render into [target] with, created on a
  // target's first use.
  gpu.RenderTarget _attach(LayerTarget target, QuadRecordList records) {
    final textureWidth = target.textureWidth;
    final textureHeight = target.textureHeight;
    final color = gpu.ColorAttachment(
      texture: target.texture,
      clearValue: vm.Vector4.zero(),
    );
    if (multisampled) {
      color
        ..texture = target._msaa ??= gpu.gpuContext.createTexture(
          gpu.StorageMode.deviceTransient,
          textureWidth,
          textureHeight,
          format: _layerFormat,
          sampleCount: 4,
          enableRenderTargetUsage: true,
          enableShaderReadUsage: false,
        )
        ..resolveTexture = target.texture
        ..storeAction = gpu.StoreAction.multisampleResolve;
    }
    gpu.DepthStencilAttachment? depth;
    if (records.needsDepth || records.needsStencil) {
      depth = gpu.DepthStencilAttachment(
        texture: target._depth ??= gpu.gpuContext.createTexture(
          gpu.StorageMode.deviceTransient,
          textureWidth,
          textureHeight,
          format: gpu.gpuContext.defaultDepthStencilFormat,
          sampleCount: multisampled ? 4 : 1,
          enableRenderTargetUsage: true,
          enableShaderReadUsage: false,
        ),
        depthClearValue: 0,
        depthStoreAction: gpu.StoreAction.dontCare,
      );
    }
    return gpu.RenderTarget.singleColor(color, depthStencilAttachment: depth);
  }

  void _draw(
    LayerTarget target,
    gpu.RenderTarget attachments,
    QuadRecordList records,
    double left,
    double top,
    int width,
    int height,
    double scale,
  ) {
    target
      ..lost = false
      ..width = width
      ..height = height;
    records.refreshGradients();
    CanvasEncoder.prepare(newFrame: false);
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(attachments);
    // The pass clears the whole texture, and the layer draws into its own
    // pixels at the top left exactly as it would into a texture that size.
    if (target.textureWidth != width || target.textureHeight != height) {
      pass
        ..setViewport(gpu.Viewport(width: width, height: height))
        ..setScissor(gpu.Scissor(width: width, height: height));
    }
    // Layer space (y down) to clip space (y up) over the layer's pixels.
    final w = width / scale, h = height / scale;
    final m = _view.storage;
    m[0] = 2 / w;
    m[5] = -2 / h;
    m[10] = 1;
    m[12] = -2 * left / w - 1;
    m[13] = 2 * top / h + 1;
    m[15] = 1;
    _encoder.encode(
      pass,
      records,
      viewTransform: _view,
      targetWidth: width,
      targetHeight: height,
      uniforms: uniformTransients,
    );
    rendererSubmissions.submit(commandBuffer);
  }

  /// Returns [target] for reuse once the GPU is past what was submitted
  /// so far.
  void release(LayerTarget target) {
    _free.add((target, rendererSubmissions.latestSubmission));
    if (_free.length > maxFreeTargets) _free.removeAt(0);
  }

  // The context's default color format, or RGBA8 where the default is one
  // the GPU API cannot name (an extended-range display), which no texture
  // can be created in.
  // TODO(canvas-wide-gamut): render layers in the extended-range format once
  // it can be named, so wide-gamut colors survive a layer.
  static gpu.PixelFormat get _layerFormat {
    final format = gpu.gpuContext.defaultColorFormat;
    return format == gpu.PixelFormat.unknown
        ? gpu.PixelFormat.r8g8b8a8UNormInt
        : format;
  }

  // The smallest free target the GPU is done with that holds a [width] by
  // [height] texture's layer, or a new one of that size. [exact] takes no
  // larger target.
  LayerTarget _acquire(int width, int height, {required bool exact}) {
    final done = rendererSubmissions.completedThrough;
    var best = -1;
    for (var i = _free.length - 1; i >= 0; i--) {
      final (target, after) = _free[i];
      final size = target.size;
      if (after > done ||
          !(exact ? size.isExact(width, height) : size.holds(width, height))) {
        continue;
      }
      if (best < 0 || size.area < _free[best].$1.size.area) best = i;
    }
    if (best >= 0) {
      final target = _free.removeAt(best).$1;
      if (target.size.claim(width, height)) {
        reused++;
        return target;
      }
      shrunk++;
    }
    created++;
    return LayerTarget._(
      LayerTextureSize(width, height),
      gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        width,
        height,
        format: _layerFormat,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      ),
    );
  }
}
