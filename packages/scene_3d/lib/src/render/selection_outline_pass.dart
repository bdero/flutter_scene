import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/object_filter.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/render_layers.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/resolve_pass.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key for the selection mask: highlighted objects
/// drawn flat in their highlight color (coverage in alpha), everything else 0.
const String kSelectionMaskBlackboardKey = 'selection_mask';

/// Render-graph blackboard key for the selection mask's row scan: per texel,
/// the nearest covered texel in its row (see [SelectionSpreadPass]).
const String kSelectionSpreadBlackboardKey = 'selection_spread';

/// The widest outline drawn, in texels. Matches `kMaxReach` in the outline
/// shaders.
const double kSelectionOutlineMaxReach = 64.0;

/// How the selection outline (around nodes with a `Node.highlightColor`) is
/// drawn. Reachable through `Scene.highlightStyle`.
/// {@category Rendering}
class HighlightStyle {
  /// Outline width in logical pixels, so it looks the same at any device
  /// pixel ratio. Drawn at most 64 device pixels wide.
  ///
  /// A view with no logical size, such as a `RenderTexture`, takes it in
  /// its own pixels.
  double thickness = 3.0;
}

/// The outline's reach in texels of a view [pixelSize] large showing
/// [viewportSize] logical pixels, for [thickness] logical pixels.
double selectionOutlineReach(
  double thickness,
  Size2D pixelSize,
  Size2D? viewportSize,
) {
  final ratio = viewportSize == null || viewportSize.width <= 0
      ? 1.0
      : pixelSize.width / viewportSize.width;
  return (thickness * ratio).clamp(1.0, kSelectionOutlineMaxReach);
}

/// Whether [renderScene] has any visible highlighted item, i.e. whether the
/// selection-outline passes have anything to draw this frame.
bool sceneHasHighlights(RenderScene renderScene) {
  for (final item in renderScene.items) {
    if (item.visible && item.highlightColor != null) return true;
  }
  return false;
}

/// Draws the highlighted objects' silhouettes flat into an offscreen mask,
/// published on the blackboard for [SelectionOutlinePass]. The mask has its own
/// cleared depth buffer (so a highlighted object self-occludes correctly) but
/// is not occluded by the rest of the scene, so the outline reads as a
/// selection highlight that shows through other geometry.
class SelectionMaskPass extends RenderGraphPass {
  SelectionMaskPass({
    required Camera camera,
    required RenderScene renderScene,
    required Size2D dimensions,
    required gpu.PixelFormat colorFormat,
    int layerMask = kRenderLayerAll,
    bool primaryView = false,
  }) : _camera = camera,
       _renderScene = renderScene,
       _dimensions = dimensions,
       _colorFormat = colorFormat,
       _layerMask = layerMask,
       _primaryView = primaryView;

  final Camera _camera;
  final RenderScene _renderScene;
  final Size2D _dimensions;
  final gpu.PixelFormat _colorFormat;
  final int _layerMask;
  final bool _primaryView;

  @override
  String get name => 'SelectionMaskPass';

  @override
  void execute(RenderGraphContext context) {
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();

    final mask = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: _colorFormat,
        debugName: 'selection_mask',
      ),
    );
    final depth = context.texturePool.acquire(
      TransientTextureDescriptor.depth(
        width: width,
        height: height,
        format: gpu.gpuContext.defaultDepthStencilFormat,
        debugName: 'selection_mask_depth',
      ),
    );

    renderObjectMask(
      target: mask,
      depth: depth,
      clearColor: Vector4.zero(),
      cameraTransform: _camera.getViewTransform(_dimensions),
      cameraPosition: _camera.position,
      renderScene: _renderScene,
      transientsBuffer: context.transientsBuffer,
      layerMask: _layerMask,
      filter: NodeFilter.where((node) => (node as Node).highlightColor != null),
      // The node can carry a color its item has not synced yet (set after
      // the tick, before the draw), so fall back rather than throw.
      colorOf: (item) => item.highlightColor ?? Vector4(1, 1, 1, 1),
      primaryView: _primaryView,
    );

    context.blackboard.set(kSelectionMaskBlackboardKey, mask);
  }
}

final gpu.Shader _fullscreenVertexShader =
    baseShaderLibrary['FullscreenVertex']!;

final gpu.DeviceBuffer _quadBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
  ByteData.sublistView(
    Float32List.fromList(<double>[
      -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
      -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
    ]),
  ),
);
final gpu.BufferView _quadView = gpu.BufferView(
  _quadBuffer,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

// The mask and its row scan are read a texel at a time. Filtered, a sample a
// rasterizer lands slightly off a texel center blends covered and empty
// texels, and the faint result still counts as covered but carries a
// darkened color.
final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

// OutlineInfo std140: { vec2 texel_size; float thickness; float _pad; }, for
// a mask of [dimensions]' whole texels, as SelectionMaskPass sizes it.
ByteData _outlineInfo(Size2D dimensions, double reach) {
  final w = dimensions.width.toInt();
  final h = dimensions.height.toInt();
  final info = Float32List(4)
    ..[0] = w == 0 ? 0.0 : 1.0 / w
    ..[1] = h == 0 ? 0.0 : 1.0 / h
    ..[2] = reach;
  return ByteData.sublistView(info);
}

/// Scans each row of the selection mask for the nearest covered texel within
/// [reach] texels, published on the blackboard for [SelectionOutlinePass],
/// which scans its columns. The two together find the nearest covered texel
/// in any direction at a cost that grows with the reach, not its square.
class SelectionSpreadPass extends RenderGraphPass {
  SelectionSpreadPass({required Size2D dimensions, required double reach})
    : _dimensions = dimensions,
      _reach = reach;

  final Size2D _dimensions;
  final double _reach;

  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['OutlineSpreadFragment']!;

  @override
  String get name => 'SelectionSpreadPass';

  @override
  void execute(RenderGraphContext context) {
    final mask = context.blackboard.require<gpu.Texture>(
      kSelectionMaskBlackboardKey,
    );
    // Whole texel offsets in eight bits a channel, whatever the mask holds.
    final spread = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: _dimensions.width.toInt(),
        height: _dimensions.height.toInt(),
        format: gpu.PixelFormat.r8g8b8a8UNormInt,
        debugName: 'selection_spread',
      ),
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: spread)),
    );
    renderPass.bindPipeline(
      resolvePipeline(_fullscreenVertexShader, _fragmentShader),
    );
    bindVertexBufferCompat(renderPass, _quadView, 6);
    renderPass.bindTexture(
      _fragmentShader.cachedUniformSlot('selection_mask'),
      mask,
      sampler: _nearestClamp,
    );
    renderPass.bindUniform(
      _fragmentShader.cachedUniformSlot('OutlineInfo'),
      context.transientsBuffer.emplace(_outlineInfo(_dimensions, _reach)),
    );
    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);

    context.blackboard.set(kSelectionSpreadBlackboardKey, spread);
  }
}

/// Composites a uniform-width outline around the selection mask onto the
/// display-referred image. Reads the display color, the mask and its row
/// scan from the blackboard, writes [_output], and republishes the display
/// color.
class SelectionOutlinePass extends RenderGraphPass {
  SelectionOutlinePass({
    required gpu.Texture output,
    required Size2D dimensions,
    required double reach,
  }) : _output = output,
       _dimensions = dimensions,
       _reach = reach;

  final gpu.Texture _output;
  final Size2D _dimensions;
  final double _reach;

  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['OutlineFragment']!;

  @override
  String get name => 'SelectionOutlinePass';

  @override
  void execute(RenderGraphContext context) {
    final sceneColor = context.blackboard.require<gpu.Texture>(
      kDisplayColorBlackboardKey,
    );
    final mask = context.blackboard.require<gpu.Texture>(
      kSelectionMaskBlackboardKey,
    );

    final spread = context.blackboard.require<gpu.Texture>(
      kSelectionSpreadBlackboardKey,
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: _output)),
    );
    renderPass.bindPipeline(
      resolvePipeline(_fullscreenVertexShader, _fragmentShader),
    );
    bindVertexBufferCompat(renderPass, _quadView, 6);

    renderPass.bindTexture(
      _fragmentShader.cachedUniformSlot('scene_color'),
      sceneColor,
      sampler: _linearClamp,
    );
    renderPass.bindTexture(
      _fragmentShader.cachedUniformSlot('selection_mask'),
      mask,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      _fragmentShader.cachedUniformSlot('selection_spread'),
      spread,
      sampler: _nearestClamp,
    );
    renderPass.bindUniform(
      _fragmentShader.cachedUniformSlot('OutlineInfo'),
      context.transientsBuffer.emplace(_outlineInfo(_dimensions, _reach)),
    );

    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);

    context.blackboard.set(kDisplayColorBlackboardKey, _output);
  }
}
