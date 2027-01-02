import 'dart:typed_data';

import 'package:scene_3d/src/material/material.dart' show ElementIdBytes;
import 'package:scene_3d/src/render/viewport_camera.dart';
import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/clipping.dart' show clipInUse;
import 'package:scene_3d/src/render/clip_state.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/geometry/geometry.dart'
    show bindUnskinnedFrameInfo;
import 'package:scene_3d/src/mesh_draw.dart';
import 'package:scene_3d/src/render/instance_packing.dart';
import 'package:scene_3d/src/render/mesh_draw_selection.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/material/vertex_attributes.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';

/// Selects which scene nodes an object-filtered draw includes.
///
/// Used by the object-filtered draw (the selection mask, and the public
/// `RenderPassContext.drawObjects`) to pick a subset of the scene's
/// drawable geometry to render flat into a target.
/// {@category Rendering}
class NodeFilter {
  /// Includes every visible drawable node.
  const NodeFilter.all() : _layerMask = null, _predicate = null;

  /// Includes nodes whose render layers intersect [mask].
  const NodeFilter.layers(int mask) : _layerMask = mask, _predicate = null;

  /// Includes nodes for which [predicate] returns true.
  ///
  /// The predicate is called with each candidate node every frame, so keep
  /// it cheap (a set membership test is ideal).
  const NodeFilter.where(bool Function(Object node) predicate)
    : _predicate = predicate,
      _layerMask = null;

  final int? _layerMask;
  final bool Function(Object node)? _predicate;

  /// Whether [item] passes this filter.
  bool _matches(RenderItem item, int viewLayerMask) {
    if ((item.layers & viewLayerMask) == 0) return false;
    final mask = _layerMask;
    if (mask != null) return (item.layers & mask) != 0;
    final predicate = _predicate;
    if (predicate != null) {
      final node = item.sourceNode;
      return node != null && predicate(node);
    }
    return true;
  }
}

/// Draws a filtered set of the scene's geometry flat into [target], each
/// item filled with a solid color (coverage in alpha), with its own cleared
/// depth so the filtered objects self-occlude but are not occluded by the
/// rest of the scene (an x-ray silhouette, what a selection mask wants).
///
/// Reuses the engine's geometry binding (instancing, skinning, winding) so
/// the silhouette matches the main pass exactly on every backend. This is
/// the shared implementation behind the built-in selection mask and the
/// public object-filtered draw.
void renderObjectMask({
  required gpu.Texture target,
  required gpu.Texture depth,
  required Vector4 clearColor,
  required Matrix4 cameraTransform,
  required Vector3 cameraPosition,
  required RenderScene renderScene,
  required TransientWriter transientsBuffer,
  required int layerMask,
  required NodeFilter filter,
  required Vector4 Function(RenderItem item) colorOf,
  // How [cameraTransform] maps depth. The mask has its own depth buffer, so
  // the standard mapping is right unless a caller compares masks against the
  // color pass (the depth conflict probe).
  DepthRaster raster = DepthRaster.standard,
  // The frustum to cull against, when [cameraTransform] is not the standard
  // mapping CPU culling needs.
  Frustum? frustum,
  // Draws the visible items in the opposite order, so an exact depth tie
  // resolves the other way.
  bool reverseOrder = false,
  // Culls the faces each material's color pass culls, rather than only the
  // back faces of single-sided geometry.
  bool materialCulling = false,
  // Narrows the items past [filter] by their render state.
  bool Function(RenderItem item)? include,
  // Units of nudge added to each item's depth offset (the depth conflict
  // probe's margin test, see setCurrentDrawDepthOffset).
  double Function(RenderItem item)? nudge,
  // The view's pixelDepthSlope, so slope-scaled offsets match the color pass.
  // Takes effect with [fullVertex], since only the full vertex stage reads
  // normals.
  double pixelSlope = 0.0,
  // Draws unskinned geometry through its full vertex stage rather than the
  // position-only one, to reproduce the color pass's depth exactly, and cuts
  // alpha-masked materials to their coverage as the depth passes do.
  bool fullVertex = false,
  // Whether the mask is drawn for a screen view's camera, which the items'
  // mesh draw selectors see (MeshDrawContext.primaryView).
  bool primaryView = false,
  // Draws materials that can (Material.masksElements) as an element id
  // image, the red channel of colorOf beside these bytes of each element's
  // index.
  ElementIdBytes? elementIds,
}) {
  final renderTarget = gpu.RenderTarget.singleColor(
    gpu.ColorAttachment(texture: target, clearValue: clearColor),
    depthStencilAttachment: gpu.DepthStencilAttachment(
      texture: depth,
      depthClearValue: raster.clearDepth,
    ),
  );
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  final renderPass = commandBuffer.createRenderPass(renderTarget);
  final encoder = _ObjectMaskEncoder(
    renderPass,
    transientsBuffer,
    cameraTransform,
    cameraPosition,
    layerMask,
    filter,
    colorOf,
    raster,
    frustum ?? cullingFrustum(cameraTransform),
    materialCulling,
    include,
    nudge,
    pixelSlope,
    fullVertex,
    primaryView,
    elementIds,
  );
  // A filter that asks about nodes needs each node's own item.
  final byNode = filter._predicate != null;
  if (reverseOrder) {
    final visible = <RenderItem>[];
    renderScene.cull(encoder.frustum, visible.add, sourceItems: byNode);
    for (final item in visible.reversed) {
      encoder.submit(item);
    }
  } else {
    renderScene.cull(encoder.frustum, encoder.submit, sourceItems: byNode);
  }
  rendererSubmissions.submit(commandBuffer);
}

/// Records each filtered item's geometry flat into a color mask. Mirrors the
/// depth-prepass encoder (standard vertex shaders, instancing/skinning,
/// winding), paired with the flat `MaskFragment`.
class _ObjectMaskEncoder {
  _ObjectMaskEncoder(
    this._renderPass,
    this._transientsBuffer,
    this._cameraTransform,
    this._cameraPosition,
    this._layerMask,
    this._filter,
    this._colorOf,
    this._raster,
    this.frustum,
    this._materialCulling,
    this._include,
    this._nudge,
    this._pixelSlope,
    this._fullVertex,
    this._primaryView,
    this._elementIds,
  ) {
    _renderPass.setDepthWriteEnable(true);
    _renderPass.setColorBlendEnable(false);
    _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
    _renderPass.setCullMode(gpu.CullMode.backFace);
    _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
  }

  final gpu.RenderPass _renderPass;
  final TransientWriter _transientsBuffer;
  final Matrix4 _cameraTransform;
  final Vector3 _cameraPosition;
  final int _layerMask;
  final NodeFilter _filter;
  final Vector4 Function(RenderItem item) _colorOf;
  final DepthRaster _raster;
  final bool _materialCulling;
  final bool Function(RenderItem item)? _include;
  final double Function(RenderItem item)? _nudge;
  final double _pixelSlope;
  final bool _fullVertex;
  final bool _primaryView;
  final ElementIdBytes? _elementIds;

  static final gpu.Shader _maskShader = baseShaderLibrary['MaskFragment']!;
  static final gpu.Shader _maskedMaskShader =
      baseShaderLibrary['MaskMaskedFragment']!;
  static final Vector4 _white = Vector4(1, 1, 1, 1);

  final Frustum frustum;
  gpu.RenderPipeline? _boundPipeline;
  final ClipBinding _clipBinding = ClipBinding();

  void submit(RenderItem item) {
    if (!item.drawsColor) return;
    if (!_filter._matches(item, _layerMask)) return;
    final include = _include;
    if (include != null && !include(item)) return;
    if (!item.cullVisibleInstances(frustum, const [])) return;
    _renderPass.clearBindings();
    final geometry = item.geometry;
    // Skinned items draw through the full bind path below; apply this item's
    // skeleton to the (possibly shared) geometry first.
    item.applyJointsTexture(geometry);
    item.applyMorphWeights(geometry);
    // Unskinned geometry fills the mask through a position-only shader and
    // layout; skinned geometry falls back to its full vertex shader and bind.
    // A `vertex { }` material displaces geometry, so pick against its displaced
    // silhouette by running the material's vertex variant here too. This pass
    // binds the real camera, so a camera-relative displacement is correct.
    final depthVertex =
        (_fullVertex ||
            item.material.needsFullVertexForDepth(geometry) ||
            clipInUse && clipCutsDraw(geometry, item.material))
        ? null
        : geometry.depthOnlyVertex;
    final materialVertex = item.material.vertexShaderForGeometry(
      geometry,
      depth: depthVertex != null,
    );
    final activeVertex =
        materialVertex ?? depthVertex?.shader ?? geometry.vertexShader;
    final attributes = depthVertex == null
        ? item.material.vertexAttributesFor(materialVertex)
        : VertexAttributeSchema.none;
    geometry.useVertexAttributes(attributes);
    // The masked fragment reads the full-vertex varyings. A material with
    // its own mask shader (glyph quads) cuts the mask to its surface.
    final ownMask = item.material.objectMaskShader;
    // A vertex stage without the standard varyings masks its whole shape.
    // The user clip planes cut the mask in the masked fragment too.
    final clipped =
        ownMask == null &&
        depthVertex == null &&
        clipInUse &&
        clipCutsDraw(geometry, item.material);
    final masked =
        ownMask == null &&
        (clipped || (_fullVertex && item.material.depthAlphaMasked)) &&
        (materialVertex != null || geometry.emitsStandardVaryings);
    // A clipped item takes the masked shader's twin that tests the planes,
    // which a page may still be fetching.
    final clipTwin = masked && clipped
        ? clipTwinShader('MaskMaskedClipFragment')
        : null;
    if (masked && clipped && clipTwin == null) return;
    final fragmentShader =
        ownMask ?? clipTwin ?? (masked ? _maskedMaskShader : _maskShader);
    final pipeline = resolvePipeline(
      activeVertex,
      fragmentShader,
      vertexLayout:
          depthVertex?.layout ??
          geometry.instancedVertexLayoutFor(null, attributes),
    );
    if (!identical(_boundPipeline, pipeline)) {
      _renderPass.bindPipeline(pipeline);
      _boundPipeline = pipeline;
    }
    _renderPass.setPrimitiveType(geometry.primitiveType);
    // Per item, since a double-sided geometry (a billboard) would otherwise be
    // back-face culled out of the mask. Reset for every item so it does not
    // leak to the next.
    _renderPass.setCullMode(
      geometry.isDoubleSided
          ? gpu.CullMode.none
          : (_materialCulling
                ? item.material.renderCullMode
                : gpu.CullMode.backFace),
    );
    final highlight = _colorOf(item);
    final color = Float32List(4)
      ..[0] = highlight.x
      ..[1] = highlight.y
      ..[2] = highlight.z
      ..[3] = highlight.w == 0 ? 1.0 : highlight.w;
    _renderPass.bindUniform(
      fragmentShader.cachedUniformSlot(masked ? 'MaskColor' : 'MaskInfo'),
      _transientsBuffer.emplace(ByteData.sublistView(color)),
    );
    if (masked) {
      if (_fullVertex && item.material.depthAlphaMasked) {
        item.material.bindDepthAlphaMask(
          _renderPass,
          fragmentShader,
          _transientsBuffer,
        );
      } else if (clipInUse) {
        // Masked for its clip planes alone.
        bindNoAlphaMask(_renderPass, fragmentShader, _transientsBuffer);
      }
      if (clipped) {
        _clipBinding.bind(
          _renderPass,
          fragmentShader,
          item.material,
          _transientsBuffer,
        );
      }
    }
    if (ownMask != null) {
      item.material.bindObjectMask(
        _renderPass,
        ownMask,
        _transientsBuffer,
        elementIds: _elementIds,
      );
    }

    // Layers order coplanar surfaces the way the color pass does.
    setCurrentDrawDepthOffset(
      _raster,
      item.material.depthLayer,
      item.material.tieBreakRank,
      pixelSlope: _pixelSlope,
      nudge: _nudge?.call(item) ?? 0.0,
    );

    // Binds the vertex/index buffers and the per-frame uniform for one draw.
    void bindDraw(Matrix4 worldTransform) {
      if (depthVertex != null) {
        geometry.bindPositionStream(_renderPass);
        bindUnskinnedFrameInfo(
          _renderPass,
          _transientsBuffer,
          activeVertex,
          _cameraTransform,
          _cameraPosition,
          depthBias: item.material.depthBias,
        );
      } else {
        geometry.bind(
          _renderPass,
          _transientsBuffer,
          worldTransform,
          _cameraTransform,
          _cameraPosition,
          shaderOverride: materialVertex,
          depthBias: item.material.depthBias,
        );
      }
      if (materialVertex != null) {
        item.material.bindVertexStage(
          _renderPass,
          materialVertex,
          _transientsBuffer,
        );
      }
    }

    // The full unskinned vertex stage reads the color pass's instance record
    // (transform and color) from the slot after the geometry's streams; the
    // position-only one reads bare transforms from slot 1.
    final dataSlot =
        depthVertex == null &&
            geometry.instancedVertexLayout != null &&
            geometry.bindsModelTransformInstance
        ? geometry.vertexStreamCount
        : null;
    // The part of the mesh the color pass draws for this camera, so the mask
    // matches it.
    final selection = beginMeshDraw(
      item,
      geometry,
      MeshDrawPass.color,
      _cameraPosition,
      _primaryView,
    );
    try {
      final instances = item.instanceTransforms;
      if (instances != null) {
        final visible = limitInstanceIndices(
          item.visibleInstanceIndices,
          instances.length,
          selection.instanceCount,
        );
        if (visible != null && visible.isEmpty) return;
        if (dataSlot != null) {
          bindDraw(item.worldTransform);
          final packedWorldData = item.instanceWorldData;
          final packedWinding = item.instanceWorldWindingFlipped;
          if (item.visibleInstanceIndices == null &&
              item.instanceAttributeFloats == 0 &&
              packedWorldData != null &&
              packedWinding != null) {
            final flipped = bindRetainedInstanceData(
              _renderPass,
              packedWorldData,
              packedWinding,
              slot: dataSlot,
            );
            if (flipped != null) {
              _renderPass.setWindingOrder(
                flipped
                    ? gpu.WindingOrder.clockwise
                    : gpu.WindingOrder.counterClockwise,
              );
              geometry.draw(
                _renderPass,
                instanceCount: visible?.length ?? instances.length,
              );
              return;
            }
          }
          final packed = packInstanceData(
            item.worldTransform,
            instances,
            item.instanceColors ??
                List.filled(instances.length, _white, growable: false),
            nodeWindingFlipped: item.windingFlipped,
            indices: visible,
            scratch: transientInstancePackingScratch,
          );
          transientInstancePackingScratch.releaseSingleBatch();
          if (packed.ccwCount > 0) {
            bindInstanceData(_renderPass, packed.ccw, slot: dataSlot);
            _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
            geometry.draw(_renderPass, instanceCount: packed.ccwCount);
          }
          if (packed.cwCount > 0) {
            bindInstanceData(_renderPass, packed.cw, slot: dataSlot);
            _renderPass.setWindingOrder(gpu.WindingOrder.clockwise);
            geometry.draw(_renderPass, instanceCount: packed.cwCount);
          }
          return;
        }
        if (depthVertex == null && !geometry.drawsInstancesTogether) {
          final count = visible?.length ?? instances.length;
          for (var slot = 0; slot < count; slot++) {
            final instanceTransform = instances[visible?[slot] ?? slot];
            bindDraw(item.worldTransform * instanceTransform);
            final flip =
                item.windingFlipped != (instanceTransform.determinant() < 0);
            _renderPass.setWindingOrder(
              flip
                  ? gpu.WindingOrder.clockwise
                  : gpu.WindingOrder.counterClockwise,
            );
            geometry.draw(_renderPass);
          }
          return;
        }
        bindDraw(item.worldTransform);
        final packed = packInstanceTransforms(
          item.worldTransform,
          instances,
          nodeWindingFlipped: item.windingFlipped,
          indices: visible,
          scratch: transientInstancePackingScratch,
        );
        if (packed.ccwCount > 0) {
          bindInstanceTransforms(_renderPass, packed.ccw);
          _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
          geometry.draw(_renderPass, instanceCount: packed.ccwCount);
        }
        if (packed.cwCount > 0) {
          bindInstanceTransforms(_renderPass, packed.cw);
          _renderPass.setWindingOrder(gpu.WindingOrder.clockwise);
          geometry.draw(_renderPass, instanceCount: packed.cwCount);
        }
        return;
      }

      bindDraw(item.worldTransform);
      // Only bind a model-transform instance buffer when the geometry expects one
      // at the slot after its vertex streams. A geometry that supplies its own
      // per-instance buffer (a billboard batch) sets this false; binding here
      // would clobber slot 1 and the shader would read its instance attributes as
      // a transform matrix.
      if (dataSlot != null) {
        bindSingleInstanceData(
          _renderPass,
          item.worldTransform,
          slot: dataSlot,
        );
      } else if (depthVertex != null ||
          (geometry.instancedVertexLayout != null &&
              geometry.bindsModelTransformInstance)) {
        bindSingleInstanceTransform(_renderPass, item.worldTransform);
      }
      _renderPass.setWindingOrder(
        item.windingFlipped
            ? gpu.WindingOrder.clockwise
            : gpu.WindingOrder.counterClockwise,
      );
      geometry.draw(_renderPass);
    } finally {
      endMeshDraw(geometry);
    }
  }
}
