import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_world_3d/src/geometry/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/render_pass_compat.dart';
import 'package:scene_world_3d/src/render/debug_view.dart';
import 'package:scene_world_3d/src/render/depth_raster.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:scene_world_3d/src/render/instance_packing.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:scene_world_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_world_3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_world_3d/src/material/vertex_attributes.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';

/// Draws every visible mesh's triangle edges as lines into [pass], on top of
/// the scene it just finished, depth-tested against the scene's own depth.
///
/// Each item draws with its own vertex path (the engine vertex shader or the
/// material's vertex block, skinning, morphing, instancing) and the flat
/// `MaskFragment`, with the geometry's cached edge index buffer swapped in
/// for its triangle indices. A geometry that keeps no CPU indices has no
/// edges and is skipped, reported once.
void encodeWireframeOverlay({
  required gpu.RenderPass pass,
  required TransientWriter transients,
  required RenderScene renderScene,
  required Frustum frustum,
  required Matrix4 cameraTransform,
  required DepthRaster raster,
  required Vector3 cameraPosition,
  required int layerMask,
  required List<Plane> cullingPlanes,
  required bool includeOffscreen,
  required DebugViewFrame frame,
  required Set<DebugOverlay> overlays,
}) {
  if (!overlays.contains(DebugOverlay.wireframe)) return;
  final encoder = _WireframeEncoder(
    pass,
    transients,
    cameraTransform,
    raster,
    cameraPosition,
    layerMask,
    frame,
  );
  if (includeOffscreen) {
    for (final item in renderScene.items) {
      encoder.submit(item);
    }
  } else {
    renderScene.cull(frustum, encoder.submit, additionalPlanes: cullingPlanes);
  }
}

// Whether the missing-edges message was printed this process. One line is
// enough; the overlay is a debugging aid, not a rendering path.
bool _reportedMissingEdges = false;

/// Depth layers the lines are pulled toward the camera, so they sit on top of
/// the fill they trace instead of z-fighting with it at any distance.
const int _wireframeDepthLayers = 2;

/// World-space distance the lines are also pulled toward the camera. A line
/// rasterizes its depth along the edge rather than across the face, so it
/// differs from the fill by up to half a pixel of the surface's depth slope,
/// which the step-only offset of the position-only vertex path cannot cover
/// on precise depth.
const double _wireframeDepthBias = 0.004;

class _WireframeEncoder {
  _WireframeEncoder(
    this._pass,
    this._transients,
    this._cameraTransform,
    this._raster,
    this._cameraPosition,
    this._layerMask,
    this._frame,
  ) {
    _pass.setDepthWriteEnable(false);
    _pass.setDepthCompareOperation(_raster.nearerOrEqual);
    _pass.setCullMode(gpu.CullMode.none);
    _pass.setWindingOrder(gpu.WindingOrder.counterClockwise);
    _pass.setColorBlendEnable(true);
    _pass.setColorBlendEquation(
      gpu.ColorBlendEquation(
        colorBlendOperation: gpu.BlendOperation.add,
        sourceColorBlendFactor: gpu.BlendFactor.one,
        destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
        alphaBlendOperation: gpu.BlendOperation.add,
        sourceAlphaBlendFactor: gpu.BlendFactor.one,
        destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
      ),
    );
    final color = _frame.wireframeColor;
    _color = Float32List(4)
      ..[0] = color.x * color.w
      ..[1] = color.y * color.w
      ..[2] = color.z * color.w
      ..[3] = color.w;
  }

  final gpu.RenderPass _pass;
  final TransientWriter _transients;
  final Matrix4 _cameraTransform;
  final DepthRaster _raster;
  final Vector3 _cameraPosition;
  final int _layerMask;
  final DebugViewFrame _frame;
  late final Float32List _color;

  static final gpu.Shader _fragment = baseShaderLibrary['MaskFragment']!;

  gpu.RenderPipeline? _boundPipeline;

  void submit(RenderItem item) {
    if (!item.drawsColor) return;
    if ((item.layers & _layerMask) == 0) return;
    // A node excluded from the scene view is excluded from its overlays too.
    if (identical(item.debugView, DebugView.none)) return;
    final geometry = item.geometry;
    final edges = geometry.debugEdges;
    if (edges == null) {
      if (!_reportedMissingEdges &&
          geometry.primitiveType == gpu.PrimitiveType.triangle) {
        _reportedMissingEdges = true;
        debugPrint(
          'flutter_scene: the wireframe overlay skipped a ${geometry.runtimeType} '
          'that keeps no CPU index data. Geometry built through the importers, '
          'MeshGeometry, or uploadVertexData retains it; caller-managed buffers '
          'do not.',
        );
      }
      return;
    }
    final material = item.material;
    _pass.clearBindings();
    item.applyJointsTexture(geometry);
    item.applyMorphWeights(geometry);
    // Position-only where the geometry offers it and the material does not
    // require custom or per-instance vertex attributes; otherwise full vertex.
    final depthVertex = material.needsFullVertexForDepth(geometry)
        ? null
        : geometry.depthOnlyVertex;
    final materialVertex = material.vertexShaderForGeometry(
      geometry,
      depth: depthVertex != null,
    );
    final activeVertex =
        materialVertex ?? depthVertex?.shader ?? geometry.vertexShader;
    final attributes = depthVertex == null
        ? material.vertexAttributesFor(materialVertex)
        : VertexAttributeSchema.none;
    geometry.useVertexAttributes(attributes);
    final pipeline = resolvePipeline(
      activeVertex,
      _fragment,
      vertexLayout:
          depthVertex?.layout ??
          geometry.instancedVertexLayoutFor(null, attributes),
    );
    if (!identical(_boundPipeline, pipeline)) {
      _pass.bindPipeline(pipeline);
      _boundPipeline = pipeline;
    }
    _pass.setPrimitiveType(gpu.PrimitiveType.line);
    _pass.bindUniform(
      _fragment.cachedUniformSlot('MaskInfo'),
      _transients.emplace(ByteData.sublistView(_color)),
    );

    setCurrentDrawDepthOffset(
      _raster,
      material.depthLayer + _wireframeDepthLayers,
      0,
    );
    void bindDraw(Matrix4 worldTransform) {
      if (depthVertex != null) {
        geometry.bindPositionStream(_pass);
        bindUnskinnedFrameInfo(
          _pass,
          _transients,
          activeVertex,
          _cameraTransform,
          _cameraPosition,
          depthBias: material.depthBias + _wireframeDepthBias,
        );
      } else {
        geometry.bind(
          _pass,
          _transients,
          worldTransform,
          _cameraTransform,
          _cameraPosition,
          shaderOverride: materialVertex,
          depthBias: material.depthBias + _wireframeDepthBias,
        );
      }
      if (materialVertex != null) {
        material.bindVertexStage(_pass, materialVertex, _transients);
      }
      // The edge list replaces the triangle indices the bind above set.
      // TODO(vulkan-vertex-barrier): a skin split into joint partitions
      // (SkinnedGeometry.draw) poses its edges with the first partition's
      // palette only; draw the edges per partition to fix it.
      bindIndexBufferCompat(_pass, edges.view, edges.type, edges.count);
    }

    final instances = item.instanceTransforms;
    if (instances != null) {
      if (geometry.instancedVertexLayout == null) {
        for (final instanceTransform in instances) {
          bindDraw(item.worldTransform * instanceTransform);
          drawIndexedCompat(_pass, edges.count);
        }
        return;
      }
      bindDraw(item.worldTransform);
      final packed = packInstanceTransforms(
        item.worldTransform,
        instances,
        nodeWindingFlipped: item.windingFlipped,
        scratch: transientInstancePackingScratch,
      );
      if (packed.ccwCount > 0) {
        bindInstanceTransforms(_pass, packed.ccw);
        drawIndexedCompat(_pass, edges.count, instanceCount: packed.ccwCount);
      }
      if (packed.cwCount > 0) {
        bindInstanceTransforms(_pass, packed.cw);
        drawIndexedCompat(_pass, edges.count, instanceCount: packed.cwCount);
      }
      return;
    }

    bindDraw(item.worldTransform);
    // The position-only layout always carries the transform at slot 1.
    if (depthVertex != null ||
        (geometry.instancedVertexLayout != null &&
            geometry.bindsModelTransformInstance)) {
      bindSingleInstanceTransform(_pass, item.worldTransform);
    }
    drawIndexedCompat(_pass, edges.count);
  }
}
