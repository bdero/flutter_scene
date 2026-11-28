import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/canvas/canvas_encoder.dart';
import 'package:flutter_scene/src/canvas/canvas_layer.dart';
import 'package:flutter_scene/src/canvas/canvas_order.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/render_pass_compat.dart';
import 'package:flutter_scene/src/material/material.dart';
import 'package:flutter_scene/src/node.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/render_graph.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';
import 'package:flutter_scene/src/render/resolve_pass.dart'
    show kDisplayColorBlackboardKey;
import 'package:flutter_scene/src/scene_encoder.dart' show resolvePipeline;
import 'package:flutter_scene/src/shaders.dart';
import 'package:vector_math/vector_math.dart';

/// Draws the canvas layers over the display image, after anti-aliasing, in
/// layer order with each layer's content in its own order.
///
/// Colors blend as authored (display-referred), with no depth test.
// TODO(canvas-overlay-aa): antialias the edges of rotated quads, which this
// single-sampled target leaves aliased.
// TODO(canvas-overlay-shared): build each layer's records once per frame
// rather than once per view.
@internal
class CanvasOverlayPass extends RenderGraphPass {
  CanvasOverlayPass({
    required gpu.Texture output,
    required RenderScene renderScene,
    required ui.Size viewportSize,
  }) : _output = output,
       _renderScene = renderScene,
       _viewportSize = viewportSize;

  final gpu.Texture _output;
  final RenderScene _renderScene;
  final ui.Size _viewportSize;

  static final CanvasEncoder _encoder = CanvasEncoder();
  static final Matrix4 _view = Matrix4.zero();
  static final Matrix4 _toLayer = Matrix4.zero();
  static final Matrix4 _layerInverse = Matrix4.zero();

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

    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: _output)),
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

    CanvasEncoder.prepare();
    for (final view in canvas.layersInDrawOrder()) {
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
    final order = view.order..collect(view.root);
    if (order.sorted.isEmpty) return;
    // Records are relative to the layer's node, so its transform applies once
    // in the view.
    final layerRoot = view.layerRoot;
    if (layerRoot == null) {
      _layerInverse.setIdentity();
    } else {
      _layerInverse.copyInverse(layerRoot.globalTransform);
    }
    final records = view.records..reset();
    for (final entry in order.sorted) {
      _toLayer
        ..setFrom(_layerInverse)
        ..multiply(entry.drawable.node.globalTransform);
      entry.drawable.writeRecords(records, _toLayer, entry.modulate);
    }
    canvasViewTransform(_view, view, _viewportSize);
    _encoder.encode(
      pass,
      records,
      viewTransform: _view,
      targetWidth: _output.width,
      targetHeight: _output.height,
      uniforms: context.transientsBuffer,
    );
  }
}
