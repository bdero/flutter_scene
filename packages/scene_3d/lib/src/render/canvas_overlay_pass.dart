import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_3d/src/canvas/canvas_layer.dart' show CanvasSpace;
import 'package:scene_3d/src/canvas/canvas_order.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/render/resolve_pass.dart'
    show kDisplayColorBlackboardKey;
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

// TODO(overlay-cost): the pass copies the display image into a multisampled
// target and resolves it, about 3 ms a frame at 720p on a slow GPU however
// little a layer holds. Draw the last display step straight into that target.
/// Draws the overlay canvas layers over the display image, after
/// anti-aliasing, in layer order with each layer's content in its own order.
///
/// Colors blend as authored (display-referred), with no depth test. World
/// layers draw in the scene pass instead. The pass draws with 4x
/// multisampling where the backend offers it offscreen, which is how
/// Flutter's canvas smooths rotated and scaled image edges; pixel-aligned
/// edges come out exact either way.
@internal
class CanvasOverlayPass extends RenderGraphPass {
  CanvasOverlayPass({
    required gpu.Texture output,
    required RenderScene renderScene,
    required Size2D viewportSize,
    bool multisampled = true,
  }) : _output = output,
       _renderScene = renderScene,
       _viewportSize = viewportSize,
       _multisampled = multisampled;

  final gpu.Texture _output;
  final RenderScene _renderScene;
  final Size2D _viewportSize;
  final bool _multisampled;

  static final CanvasEncoder _encoder = CanvasEncoder();
  static final Matrix4 _view = Matrix4.zero();

  static gpu.Shader get _copyVertex => baseShaderLibrary['FullscreenVertex']!;
  static gpu.Shader get _copyFragment =>
      baseShaderLibrary['DisplayReferredCompositeFragment']!;

  static final gpu.BufferView _quadView = gpu.BufferView(
    gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    ),
    offsetInBytes: 0,
    lengthInBytes: 6 * 2 * 4,
  );

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  String get name => 'CanvasOverlayPass';

  @override
  void execute(RenderGraphContext context) {
    final display = context.blackboard.require<gpu.Texture>(
      kDisplayColorBlackboardKey,
    );
    final canvas = _renderScene.canvas;

    final views = canvas.layersInDrawOrder();
    var needsDepth = false;
    for (final view in views) {
      if (view.space != CanvasSpace.overlay) continue;
      view.collectRecords();
      needsDepth =
          needsDepth || view.records.needsDepth || view.records.needsStencil;
    }
    CanvasEncoder.prepare();

    final multisampled =
        _multisampled && gpu.gpuContext.doesSupportOffscreenMSAA;
    final sampleCount = multisampled ? 4 : 1;
    final attachment = gpu.ColorAttachment(texture: _output);
    if (multisampled) {
      attachment
        ..texture = context.texturePool.acquire(
          TransientTextureDescriptor(
            width: _output.width,
            height: _output.height,
            format: _output.format,
            sampleCount: sampleCount,
            storageMode: gpu.StorageMode.deviceTransient,
            enableShaderReadUsage: false,
            debugName: 'canvas_overlay_msaa',
          ),
        )
        ..resolveTexture = _output
        ..storeAction = gpu.StoreAction.multisampleResolve;
    }
    // Overdraw-prevented runs (translucent strokes) test their own depths.
    final depth = needsDepth
        ? gpu.DepthStencilAttachment(
            texture: context.texturePool.acquire(
              TransientTextureDescriptor(
                width: _output.width,
                height: _output.height,
                format: gpu.gpuContext.defaultDepthStencilFormat,
                sampleCount: sampleCount,
                storageMode: gpu.StorageMode.deviceTransient,
                enableShaderReadUsage: false,
                debugName: 'canvas_overlay_depth',
              ),
            ),
            depthClearValue: 0,
            depthStoreAction: gpu.StoreAction.dontCare,
          )
        : null;
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(attachment, depthStencilAttachment: depth),
    );
    // The display image first, through the display-referred composite with
    // an empty layer, which copies it.
    pass.bindPipeline(resolvePipeline(_copyVertex, _copyFragment));
    pass.setColorBlendEnable(false);
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(
      _copyFragment.cachedUniformSlot('display_color'),
      display,
      sampler: _nearestClamp,
    );
    pass.bindTexture(
      _copyFragment.cachedUniformSlot('display_referred_color'),
      Material.getTransparentPlaceholderTexture(),
      sampler: _nearestClamp,
    );
    drawCompat(pass, 6);

    for (final view in views) {
      if (view.space != CanvasSpace.overlay) continue;
      _drawLayer(pass, context, view);
    }
    rendererSubmissions.submit(commandBuffer);
    context.blackboard.set(kDisplayColorBlackboardKey, _output);
  }

  void _drawLayer(
    gpu.RenderPass pass,
    RenderGraphContext context,
    CanvasLayerView view,
  ) {
    view.collectRecords();
    if (view.records.isEmpty) return;
    canvasViewTransform(
      _view,
      view,
      _viewportSize,
      targetSize: Size2D(_output.width.toDouble(), _output.height.toDouble()),
    );
    _encoder.encode(
      pass,
      view.records,
      viewTransform: _view,
      targetWidth: _output.width,
      targetHeight: _output.height,
      uniforms: context.transientsBuffer,
      pixelSnap: view.camera?.pixelSnap ?? false,
    );
  }
}
