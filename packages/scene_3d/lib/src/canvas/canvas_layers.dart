import 'package:scene_core/src/base/foundation.dart'
    show internal, visibleForTesting;
import 'package:scene_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// A texture holding one rendered [DrawList2D] layer, and the attachments
/// it was rendered with.
@internal
final class LayerTarget {
  LayerTarget._(this.width, this.height, this.texture) {
    texture.restoreContents = () => lost = true;
  }

  /// Whether a lost graphics context took the rendered pixels.
  bool lost = false;

  final int width;
  final int height;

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

  final CanvasEncoder _encoder = CanvasEncoder();
  final vm.Matrix4 _view = vm.Matrix4.zero();
  final List<(LayerTarget, int)> _free = [];

  /// Targets created so far, a diagnostic counter.
  @visibleForTesting
  int created = 0;

  /// Renders [records] (in layer space) over the rect at ([left], [top])
  /// [width] by [height] pixels large at [scale] pixels per layer unit, and
  /// returns the target holding it.
  LayerTarget render(
    QuadRecordList records,
    double left,
    double top,
    int width,
    int height,
    double scale,
  ) {
    final target = _acquire(width, height)..lost = false;
    records.refreshGradients();
    CanvasEncoder.prepare(newFrame: false);
    final format = _layerFormat;
    final color = gpu.ColorAttachment(
      texture: target.texture,
      clearValue: vm.Vector4.zero(),
    );
    if (multisampled) {
      color
        ..texture = target._msaa ??= gpu.gpuContext.createTexture(
          gpu.StorageMode.deviceTransient,
          width,
          height,
          format: format,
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
          width,
          height,
          format: gpu.gpuContext.defaultDepthStencilFormat,
          sampleCount: multisampled ? 4 : 1,
          enableRenderTargetUsage: true,
          enableShaderReadUsage: false,
        ),
        depthClearValue: 0,
        depthStoreAction: gpu.StoreAction.dontCare,
      );
    }
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(color, depthStencilAttachment: depth),
    );
    // Layer space (y down) to clip space (y up) over the target.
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
    return target;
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

  LayerTarget _acquire(int width, int height) {
    final done = rendererSubmissions.completedThrough;
    for (var i = _free.length - 1; i >= 0; i--) {
      final (target, after) = _free[i];
      if (target.width == width && target.height == height && after <= done) {
        _free.removeAt(i);
        return target;
      }
    }
    created++;
    return LayerTarget._(
      width,
      height,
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
