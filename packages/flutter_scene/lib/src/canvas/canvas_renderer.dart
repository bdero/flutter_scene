import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/src/canvas/canvas_encoder.dart';
import 'package:flutter_scene/src/canvas/canvas_shaders.dart'
    show canvasShadersReady;
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/render_graph.dart'
    show TransientTextureDescriptor;
import 'package:flutter_scene/src/scene.dart' show Scene;
import 'package:flutter_scene/src/surface.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// Renders quad records on the GPU and composites the result into a
/// `dart:ui` canvas, for 2D drawn outside a [Scene].
///
/// The records are in the canvas's coordinate space (logical pixels, y down),
/// and only what falls inside the rendered area shows. Each render draws into
/// an offscreen target sized to the area at the device pixel ratio and draws
/// that target as one image, so a list of any length costs Flutter one image
/// draw.
///
/// Records blend against the renderer's own target, which starts as
/// `clearColor`, not against what the canvas already holds beneath it. So
/// `srcOver` content composites as expected, while a mode that reads the
/// destination (`plus`, `modulate`, `dstOut`) only sees what this list drew.
// TODO(canvas-pacing): hold the previous image when the GPU is
// Scene.maxGpuFramesInFlight frames behind, as Scene.renderViews does.
final class CanvasRenderer {
  /// Creates a renderer. With [msaa] (the default), targets render with 4x
  /// multisampling where the backend supports it offscreen, which is how
  /// Impeller antialiases geometry edges, so rotated and unaligned quads match
  /// what Flutter's canvas draws.
  CanvasRenderer({bool msaa = true})
    : multisampled = msaa && gpu.gpuContext.doesSupportOffscreenMSAA;

  /// Whether targets render multisampled.
  final bool multisampled;

  final Surface _surface = Surface();
  final Set<int> _slotsThisFrame = {};
  final CanvasEncoder _encoder = CanvasEncoder();
  final vm.Matrix4 _view = vm.Matrix4.zero();
  final List<ui.Image> _presented = [];
  // Every segment of a frame presents an image, so keep a few frames' worth.
  static const int _keptPresentedImages = 24;
  bool _inFrame = false;

  static double _defaultPixelRatio() =>
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0;

  /// Draws [records] into [canvas] over [area].
  ///
  /// [pixelRatio] defaults to the implicit view's device pixel ratio. Nothing
  /// draws until [Scene.initializeStaticResources] has completed and the 2D
  /// shaders have loaded, which the first call starts (`Scene.preload` with
  /// `canvas: true` loads them up front).
  ///
  /// [transform], when given, maps layer space before the area's own
  /// mapping, so records can be drawn in perspective. Only its x, y and w
  /// outputs matter; records keep their own depth.
  void render(
    QuadRecordList records,
    ui.Canvas canvas,
    ui.Rect area, {
    double? pixelRatio,
    ui.Color clearColor = const ui.Color(0x00000000),
    ui.FilterQuality filterQuality = ui.FilterQuality.low,
    vm.Matrix4? transform,
  }) {
    if (!Scene.isReadyToRender || !canvasShadersReady() || area.isEmpty) {
      return;
    }
    beginFrame();
    final segment = renderSegment(
      records,
      area,
      pixelRatio: pixelRatio,
      clearColor: clearColor,
      transform: transform,
    );
    endFrame();
    if (segment == null) return;
    canvas.drawImageRect(
      segment.image,
      segment.source,
      segment.destination,
      ui.Paint()..filterQuality = filterQuality,
    );
  }

  /// Starts a frame of one or more [renderSegment] calls.
  @internal
  void beginFrame() {
    assert(!_inFrame);
    _inFrame = true;
    _slotsThisFrame.clear();
    uniformTransients.beginFrame();
    instanceTransients.beginFrame();
    final scheduler = SchedulerBinding.instance;
    rendererSubmissions.beginFrame(
      scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks
          ? scheduler.currentSystemFrameTimeStamp
          : null,
    );
  }

  /// Ends the frame started by [beginFrame].
  @internal
  void endFrame() {
    assert(_inFrame);
    _inFrame = false;
    rendererSubmissions.endFrame();
  }

  /// Renders [records] into a target covering [area] and returns it as an
  /// image with the rectangles to draw it with, or null when the area has no
  /// pixels. Segment [slot] has its own target ring, so the segments of one
  /// frame never share a target.
  @internal
  ({ui.Image image, ui.Rect source, ui.Rect destination})? renderSegment(
    QuadRecordList records,
    ui.Rect area, {
    double? pixelRatio,
    int slot = 0,
    ui.Color clearColor = const ui.Color(0x00000000),
    vm.Matrix4? transform,
  }) {
    assert(_inFrame);
    final dpr = pixelRatio ?? _defaultPixelRatio();
    final width = (area.width * dpr).ceil();
    final height = (area.height * dpr).ceil();
    if (width < 1 || height < 1) return null;

    final target = _surface.getNextSwapchainColorTexture(
      ui.Size(width.toDouble(), height.toDouble()),
      slot,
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
      final pool = _surface.transientTexturePool(slot);
      if (_slotsThisFrame.add(slot)) pool.beginFrame();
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
    if (records.needsDepth) {
      final pool = _surface.transientTexturePool(slot);
      if (_slotsThisFrame.add(slot)) pool.beginFrame();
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
    CanvasEncoder.prepare();
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(attachment, depthStencilAttachment: depth),
    );
    // The target rounds up to whole pixels, so map exactly its extent, which
    // keeps one logical pixel at dpr target pixels.
    final extent = ui.Rect.fromLTWH(
      area.left,
      area.top,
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
    rendererSubmissions.submit(commandBuffer);

    final image = gpu.gpuHost.textureToImage(target);
    _presented.add(image);
    while (_presented.length > _keptPresentedImages) {
      _presented.removeAt(0).dispose();
    }
    return (
      image: image,
      source: ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      destination: extent,
    );
  }

  // Maps area's logical pixels (y down) to clip space (y up).
  vm.Matrix4 _areaToClip(ui.Rect area) {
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
      image.dispose();
    }
    _presented.clear();
  }
}
