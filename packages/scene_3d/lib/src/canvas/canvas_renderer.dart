import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/base/host.dart';
import 'package:scene_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/canvas_shaders.dart'
    show canvasShadersReady;
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_graph.dart'
    show TransientTextureDescriptor;
import 'package:scene_3d/src/scene.dart'
    show Scene, defaultMaxGpuFramesInFlight;
import 'package:scene_3d/src/surface.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:scene_core/src/base/geometry.dart';

/// Renders quad records on the GPU into an image for the host to composite,
/// for 2D drawn outside a [Scene]. A Flutter host draws it into a `dart:ui`
/// canvas with `render`.
///
/// The records are in the host canvas's coordinate space (logical pixels, y
/// down), and only what falls inside the rendered area shows. Each render
/// draws into an offscreen target sized to the area at the device pixel
/// ratio and hands that target back as one image, so a list of any length
/// costs the host one image draw.
///
/// Records blend against the renderer's own target, which starts as
/// `clearColor`, not against what the host already holds beneath it. So
/// `srcOver` content composites as expected, while a mode that reads the
/// destination (`plus`, `modulate`, `dstOut`) only sees what this list drew.
///
/// {@category 2D}
final class CanvasRenderer {
  /// Creates a renderer. With [msaa] (the default), targets render with 4x
  /// multisampling where the backend supports it offscreen, which is how
  /// Impeller antialiases geometry edges, so rotated and unaligned quads match
  /// what Flutter's canvas draws.
  CanvasRenderer({bool msaa = true})
    : multisampled = msaa && gpu.gpuContext.doesSupportOffscreenMSAA;

  /// Whether targets render multisampled.
  final bool multisampled;

  final Surface _surface = Surface()..shedsSwapchainColors = true;
  final Set<int> _ringsThisFrame = {};
  final CanvasEncoder _encoder = CanvasEncoder();

  /// The time this canvas's materials read, in seconds. Null (the default)
  /// follows the wall clock. Set it to step a canvas frame by frame.
  double? materialTime;
  final vm.Matrix4 _view = vm.Matrix4.zero();
  final List<gpu.HostImage> _presented = [];
  // Every segment of a frame presents an image, so keep a few frames' worth.
  static const int _keptPresentedImages = 24;
  bool _inFrame = false;
  int _frame = 0;

  // Where images are live views of their textures (see
  // GpuCapabilities.liveTextureImages), a frame's segments share one command
  // buffer submitted at the frame's end, and each target keeps one image.
  // Elsewhere an image is a copy of what the target held, so each segment
  // submits before its image is taken.
  static final bool _liveImages = gpu.gpuHost.capabilities.liveTextureImages;
  gpu.CommandBuffer? _frameCommands;
  final Map<gpu.Texture, ({gpu.HostImage image, int frame})> _targetImages = {};

  // Frames a target's image is kept after its last use. The ring reuses a
  // target every few frames; one left longer was released or resized away.
  static const int _targetImageIdleFrames = 8;

  static double _defaultPixelRatio() =>
      isSceneHostInstalled ? sceneHost.devicePixelRatio : 1.0;

  /// How many earlier frames' GPU work may still be running when
  /// [renderList] starts one. At the limit it returns its previous image
  /// again instead of
  /// queuing more work, as `Scene.maxGpuFramesInFlight` paces a scene. 0
  /// never holds.
  int maxFramesInFlight = defaultMaxGpuFramesInFlight;

  /// Frames [renderList] returned its previous image for, the GPU being
  /// [maxFramesInFlight] frames behind. A diagnostic counter.
  int get pacedFrames => _pacedFrames;
  int _pacedFrames = 0;

  // What [renderList] last returned, to return again while the GPU catches
  // up.
  ({
    gpu.HostImage image,
    Rect2D source,
    Rect2D destination,
    Rect2D area,
    double dpr,
  })?
  _lastRender;

  /// Renders [list] over [area] and returns the host image holding it with
  /// the rectangles to draw it with, or null when there is nothing to draw.
  ///
  /// [pixelRatio] defaults to the host's device pixel ratio. Nothing renders
  /// until [Scene.initializeStaticResources] has completed and the 2D
  /// shaders have loaded, which the first call starts (`Scene.preload` with
  /// `canvas: true` loads them up front).
  ///
  /// [transform], when given, maps layer space before the area's own
  /// mapping, so records can be drawn in perspective. Only its x, y and w
  /// outputs matter; records keep their own depth.
  ///
  /// The renderer owns the image, which stays valid for a few frames.
  ({gpu.HostImage image, Rect2D source, Rect2D destination})? renderList(
    DrawList2D list,
    Rect2D area, {
    double? pixelRatio,
    Rgba clearColor = const Rgba.fromArgb32(0x00000000),
    vm.Matrix4? transform,
  }) {
    if (!Scene.isReadyToRender || !canvasShadersReady() || area.isEmpty) {
      return null;
    }
    beginFrame();
    final dpr = pixelRatio ?? _defaultPixelRatio();
    final last = _lastRender;
    if (maxFramesInFlight > 0 &&
        last != null &&
        last.area == area &&
        last.dpr == dpr &&
        rendererSubmissions.priorFramesInFlight >= maxFramesInFlight) {
      endFrame();
      _pacedFrames++;
      return (
        image: last.image,
        source: last.source,
        destination: last.destination,
      );
    }
    final segment = renderSegment(
      list.records,
      area,
      pixelRatio: dpr,
      clearColor: clearColor,
      transform: transform,
    );
    endFrame();
    if (segment == null) {
      _lastRender = null;
      return null;
    }
    _lastRender = (
      image: segment.image,
      source: segment.source,
      destination: segment.destination,
      area: area,
      dpr: dpr,
    );
    return segment;
  }

  /// Starts a frame of one or more [renderSegment] calls.
  @internal
  void beginFrame() {
    assert(!_inFrame);
    _inFrame = true;
    _frame++;
    _ringsThisFrame.clear();
    uniformTransients.beginFrame();
    instanceTransients.beginFrame();
    rendererSubmissions.beginFrame(
      isSceneHostInstalled ? sceneHost.paintingFrameTimeStamp : null,
    );
  }

  /// Ends the frame started by [beginFrame].
  @internal
  void endFrame() {
    assert(_inFrame);
    _inFrame = false;
    final commands = _frameCommands;
    if (commands != null) {
      _frameCommands = null;
      rendererSubmissions.submit(commands);
    }
    rendererSubmissions.endFrame();
    if (_targetImages.isNotEmpty) {
      final held = _lastRender?.image;
      _targetImages.removeWhere((_, entry) {
        // The image held while pacing stays however long the hold lasts.
        if (identical(entry.image, held)) return false;
        if (_frame - entry.frame <= _targetImageIdleFrames) return false;
        gpu.gpuHost.disposeImage(entry.image);
        return true;
      });
    }
  }

  /// Renders [records] into a target covering [area] and returns it as an
  /// image with the rectangles to draw it with, or null when the area has no
  /// pixels. Segment [slot] has its own target ring, so the segments of one
  /// frame never share a target.
  ///
  /// [bounds], in [area]'s space after [transform], is where the records
  /// can draw. The target then covers only that part of [area], so a
  /// segment holding a few small draws costs a small target.
  @internal
  ({gpu.HostImage image, Rect2D source, Rect2D destination})? renderSegment(
    QuadRecordList records,
    Rect2D area, {
    double? pixelRatio,
    int slot = 0,
    Rgba clearColor = const Rgba.fromArgb32(0x00000000),
    vm.Matrix4? transform,
    Rect2D? bounds,
  }) {
    assert(_inFrame);
    final dpr = pixelRatio ?? _defaultPixelRatio();
    final areaWidth = (area.width * dpr).ceil();
    final areaHeight = (area.height * dpr).ceil();
    // The used part of the target, in whole device pixels from area's
    // origin, so the target stays on area's pixel grid.
    var x0 = 0, y0 = 0, x1 = areaWidth, y1 = areaHeight;
    if (bounds != null) {
      x0 = math.max(x0, ((bounds.left - area.left) * dpr).floor() - _pad);
      y0 = math.max(y0, ((bounds.top - area.top) * dpr).floor() - _pad);
      x1 = math.min(x1, ((bounds.right - area.left) * dpr).ceil() + _pad);
      y1 = math.min(y1, ((bounds.bottom - area.top) * dpr).ceil() + _pad);
    }
    final usedWidth = x1 - x0;
    final usedHeight = y1 - y0;
    if (usedWidth < 1 || usedHeight < 1) return null;
    // Whole buckets, so content moving or growing a little keeps its target
    // instead of allocating one a frame.
    final width = _bucket(usedWidth, areaWidth);
    final height = _bucket(usedHeight, areaHeight);

    // A target renders with the same attachments for as long as it lives,
    // since a backend may cache a framebuffer per color texture
    // (flutter/flutter#192538). So segments that need a depth-stencil buffer
    // have a ring of their own, each ring draws its attachments from its own
    // pool, and a shed releases a ring with them.
    // TODO(canvas-target-rings): share one ring per slot again once every
    // supported Flutter has flutter/flutter#197571 (3.53).
    final needsDepth = records.needsDepth || records.needsStencil;
    final ring = slot * 2 + (needsDepth ? 1 : 0);
    final target = _surface.getNextSwapchainColorTexture(
      Size2D(width.toDouble(), height.toDouble()),
      ring,
    );
    final attachment = gpu.ColorAttachment(
      texture: target,
      clearValue: vm.Vector4(
        clearColor.r * clearColor.a,
        clearColor.g * clearColor.a,
        clearColor.b * clearColor.a,
        clearColor.a,
      ),
    );
    if (multisampled) {
      final pool = _surface.transientTexturePool(ring);
      if (_ringsThisFrame.add(ring)) pool.beginFrame();
      attachment
        ..texture = pool.acquire(
          TransientTextureDescriptor(
            width: width,
            height: height,
            format: target.format,
            sampleCount: 4,
            storageMode: gpu.StorageMode.deviceTransient,
            enableShaderReadUsage: false,
            debugName: 'canvas_msaa',
          ),
        )
        ..resolveTexture = target
        ..storeAction = gpu.StoreAction.multisampleResolve;
    }
    gpu.DepthStencilAttachment? depth;
    if (needsDepth) {
      final pool = _surface.transientTexturePool(ring);
      if (_ringsThisFrame.add(ring)) pool.beginFrame();
      depth = gpu.DepthStencilAttachment(
        texture: pool.acquire(
          TransientTextureDescriptor(
            width: width,
            height: height,
            format: gpu.gpuContext.defaultDepthStencilFormat,
            sampleCount: multisampled ? 4 : 1,
            storageMode: gpu.StorageMode.deviceTransient,
            enableShaderReadUsage: false,
            debugName: 'canvas_depth',
          ),
        ),
        depthClearValue: 0,
        depthStoreAction: gpu.StoreAction.dontCare,
      );
    }
    records.refreshGradients();
    // A canvas on its own has no scene clock, so its materials run on the
    // wall clock unless a host supplies [materialTime].
    CanvasEncoder.materialTime =
        materialTime ??
        DateTime.now().millisecondsSinceEpoch.remainder(100000) / 1000.0;
    CanvasEncoder.prepare();
    final commandBuffer = _liveImages
        ? _frameCommands ??= gpu.gpuContext.createCommandBuffer()
        : gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(attachment, depthStencilAttachment: depth),
    );
    // The target rounds up to whole pixels, so map exactly its extent, which
    // keeps one logical pixel at dpr target pixels.
    final extent = Rect2D.fromLTWH(
      area.left + x0 / dpr,
      area.top + y0 / dpr,
      width / dpr,
      height / dpr,
    );
    final areaToClip = _areaToClip(extent);
    _encoder.encode(
      pass,
      records,
      viewTransform: transform == null ? areaToClip : areaToClip * transform,
      targetWidth: width,
      targetHeight: height,
      uniforms: uniformTransients,
    );
    final gpu.HostImage image;
    if (_liveImages) {
      final kept = _targetImages[target];
      image = kept?.image ?? gpu.gpuHost.textureToImage(target);
      _targetImages[target] = (image: image, frame: _frame);
    } else {
      rendererSubmissions.submit(commandBuffer);
      image = gpu.gpuHost.textureToImage(target);
      _presented.add(image);
      while (_presented.length > _keptPresentedImages) {
        gpu.gpuHost.disposeImage(_presented.removeAt(0));
      }
    }
    return (
      image: image,
      source: Rect2D.fromLTWH(
        0,
        0,
        usedWidth.toDouble(),
        usedHeight.toDouble(),
      ),
      destination: Rect2D.fromLTWH(
        extent.left,
        extent.top,
        usedWidth / dpr,
        usedHeight / dpr,
      ),
    );
  }

  // Device pixels kept around a segment's bounds for antialiased edges.
  static const int _pad = 2;

  // Target sizes round up to multiples of this many pixels.
  static const int _bucketPixels = 64;

  // [used] pixels rounded up to a whole bucket, or [whole] when that is no
  // larger, as a target covering the whole area is.
  static int _bucket(int used, int whole) {
    final bucketed =
        (used + _bucketPixels - 1) ~/ _bucketPixels * _bucketPixels;
    return bucketed >= whole ? whole : bucketed;
  }

  // Maps area's logical pixels (y down) to clip space (y up).
  vm.Matrix4 _areaToClip(Rect2D area) {
    final m = _view.storage;
    final w = area.width;
    final h = area.height;
    m[0] = 2 / w;
    m[5] = -2 / h;
    m[10] = 1;
    m[12] = -2 * area.left / w - 1;
    m[13] = 2 * area.top / h + 1;
    m[15] = 1;
    return _view;
  }

  /// Releases the presented images. The renderer stays usable.
  void dispose() {
    for (final image in _presented) {
      gpu.gpuHost.disposeImage(image);
    }
    _presented.clear();
    for (final entry in _targetImages.values) {
      gpu.gpuHost.disposeImage(entry.image);
    }
    _targetImages.clear();
  }
}
