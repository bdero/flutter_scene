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
  static final List<CanvasLayer> _layers = [];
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
    // The implicit layer sorts first among layer 0s, then mount order.
    if (canvas.hasImplicitContent) {
      final root = _sceneRoot();
      if (root != null) {
        _drawLayer(
          pass,
          context,
          canvas.implicitRecords,
          canvas.implicitOrder,
          root,
          layerRoot: null,
          followFactor: 1,
          camera: canvas.currentCamera,
        );
      }
    }
    _layers
      ..clear()
      ..addAll(canvas.layers);
    _sortLayers(_layers);
    for (final layer in _layers) {
      if (!layer.isMounted || !layer.node.visible) continue;
      _drawLayer(
        pass,
        context,
        layer.records,
        layer.order,
        layer.node,
        layerRoot: layer.node,
        followFactor: layer.followFactor,
        camera: layer.camera ?? canvas.currentCamera,
      );
    }
    _layers.clear();
    rendererSubmissions.submit(commandBuffer);
    context.blackboard.set(kDisplayColorBlackboardKey, _output);
  }

  Node? _sceneRoot() {
    for (final drawable in _renderScene.canvas.drawables) {
      Node node = drawable.node;
      while (node.parent != null) {
        node = node.parent!;
      }
      return node;
    }
    return null;
  }

  // Stable by layer index, keeping mount order among equals.
  static void _sortLayers(List<CanvasLayer> layers) {
    for (var i = 1; i < layers.length; i++) {
      final layer = layers[i];
      var j = i - 1;
      while (j >= 0 && layers[j].layer > layer.layer) {
        layers[j + 1] = layers[j];
        j--;
      }
      layers[j + 1] = layer;
    }
  }

  void _drawLayer(
    gpu.RenderPass pass,
    RenderGraphContext context,
    QuadRecordList records,
    CanvasOrder order,
    Node root, {
    required Node? layerRoot,
    required double followFactor,
    required Camera2D? camera,
  }) {
    order.collect(root);
    if (order.sorted.isEmpty) return;
    // Records are relative to the layer's node, so its transform applies once
    // in the view.
    if (layerRoot == null) {
      _layerInverse.setIdentity();
    } else {
      _layerInverse.copyInverse(layerRoot.globalTransform);
    }
    records.reset();
    for (final entry in order.sorted) {
      _toLayer
        ..setFrom(_layerInverse)
        ..multiply(entry.drawable.node.globalTransform);
      entry.drawable.writeRecords(records, _toLayer, entry.modulate);
    }
    _viewTransform(camera, followFactor, layerRoot);
    _encoder.encode(
      pass,
      records,
      viewTransform: _view,
      targetWidth: _output.width,
      targetHeight: _output.height,
      uniforms: context.transientsBuffer,
    );
  }

  // Layer space to clip space: the layer's own transform, the camera's
  // offset scaled by the follow factor, then pixels per unit and zoom over
  // the view's logical size, y up.
  void _viewTransform(Camera2D? camera, double followFactor, Node? layerRoot) {
    final ppu =
        (camera?.effectivePixelsPerUnit ?? Camera2D.defaultPixelsPerUnit) *
        (camera?.zoom ?? 1);
    final center = camera?.center;
    final cx = (center?.x ?? 0) * followFactor;
    final cy = (center?.y ?? 0) * followFactor;
    final sx = 2 * ppu / _viewportSize.width;
    final sy = 2 * ppu / _viewportSize.height;
    _view
      ..setIdentity()
      ..setEntry(0, 0, sx)
      ..setEntry(1, 1, sy)
      ..setEntry(0, 3, -cx * sx)
      ..setEntry(1, 3, -cy * sy);
    if (layerRoot != null) _view.multiply(layerRoot.globalTransform);
  }
}
