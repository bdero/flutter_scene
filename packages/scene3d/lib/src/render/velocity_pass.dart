import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/geometry/geometry.dart' show SkinnedGeometry;
import 'package:scene3d/src/geometry/joint_palette.dart';
import 'package:scene3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/importer/constants.dart' show kSkinnedPerVertexSize;
import 'package:scene3d/src/render/depth_prepass.dart'
    show
        kPrepassDepthStencilBlackboardKey,
        kPrepassMovingItemsBlackboardKey,
        kVelocityHandledBlackboardKey;
import 'package:scene3d/src/render/depth_raster.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/canvas_world_encoding.dart'
    show encodeCanvasWorldVelocity, hasCanvasWorld;
import 'package:scene3d/src/render/render_graph.dart';
import 'package:scene3d/src/render/render_layers.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/render/viewport_camera.dart';
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene3d/src/material/vertex_attributes.dart';
import 'package:scene3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key for the screen-space velocity buffer.
const String kVelocityBlackboardKey = 'velocity';

/// Whether [item] must be drawn by [VelocityPass]: a moving node or skinned
/// deformation, or a static node whose unskinned `.fmat` material displaces
/// vertices in a `vertex { }` hook and can animate through its parameters.
@internal
bool itemNeedsVelocity(RenderItem item) =>
    item.isMoving ||
    (item.instanceTransforms == null &&
        item.material.velocityVertexShaderForGeometry(item.geometry) != null);

final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

final VertexLayoutDescriptor _kSkinnedVelocityLayout = VertexLayoutDescriptor(
  buffers: const [
    VertexBufferDescriptor(
      strideInBytes: kSkinnedPerVertexSize,
      attributes: [
        VertexAttributeDescriptor(
          name: 'position',
          format: gpu.VertexFormat.float32x3,
        ),
        VertexAttributeDescriptor(
          name: 'joints',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 72,
        ),
        VertexAttributeDescriptor(
          name: 'weights',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 88,
        ),
      ],
    ),
  ],
);

/// Renders screen-space motion vectors for dynamic and deforming geometry.
///
/// Static objects are not rendered into this buffer; their motion is
/// reconstructed analytically in the TAA resolve pass from camera motion and
/// linear depth. A static node whose `.fmat` material displaces vertices in a
/// `vertex { }` hook is drawn too, because animating a material parameter can
/// move its vertices without touching the node transform.
class VelocityPass extends RenderGraphPass {
  VelocityPass({
    Camera? camera,
    required RenderScene renderScene,
    required Size2D dimensions,
    required Matrix4 currentViewProjection,
    required Matrix4 previousViewProjection,
    required Vector2 currentJitterNdc,
    required Vector2 previousJitterNdc,
    int layerMask = kRenderLayerAll,
    List<Plane> cullingPlanes = const [],
    Frustum? cullingFrustum,
    bool skinnedMotion = true,
    bool publishWhenStill = false,
    int frameSerial = 0,
    Vector3? previousCameraPosition,
  }) : _camera = camera,
       _cullingFrustum = cullingFrustum,
       _renderScene = renderScene,
       _dimensions = dimensions,
       _currentViewProjection = currentViewProjection,
       _previousViewProjection = previousViewProjection,
       _currentJitterNdc = currentJitterNdc,
       _previousJitterNdc = previousJitterNdc,
       _layerMask = layerMask,
       _cullingPlanes = cullingPlanes,
       _skinnedMotion = skinnedMotion,
       _publishWhenStill = publishWhenStill,
       _frameSerial = frameSerial,
       _previousCameraPosition = Vector3.copy(
         previousCameraPosition ?? camera?.position ?? Vector3.zero(),
       );

  // The view's camera, for its culling frustum and depth raster. Null draws
  // with the standard mapping and culls against [_currentViewProjection].
  final Camera? _camera;
  final Frustum? _cullingFrustum;
  final RenderScene _renderScene;
  final Size2D _dimensions;
  final Matrix4 _currentViewProjection;
  final Matrix4 _previousViewProjection;
  final Vector2 _currentJitterNdc;
  final Vector2 _previousJitterNdc;
  final int _layerMask;
  final List<Plane> _cullingPlanes;
  final bool _skinnedMotion;

  // Whether a frame where nothing moves still publishes a cleared buffer,
  // for a pass that declared the velocity input.
  final bool _publishWhenStill;

  // Advanced once per rendered frame, so a material snapshots the previous
  // frame's vertex-stage parameters once even across multiple views.
  final int _frameSerial;

  // The previous frame's camera position, for vertex hooks that displace
  // relative to the eye.
  final Vector3 _previousCameraPosition;

  static final gpu.Shader _unskinnedVertexShader =
      baseShaderLibrary['VelocityUnskinnedVertex']!;
  static final gpu.Shader _skinnedVertexShader =
      baseShaderLibrary['VelocitySkinnedVertex']!;
  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['VelocityFragment']!;

  @override
  String get name => 'VelocityPass';

  // Publishes a buffer cleared to no motion when nothing else wrote one.
  void _publishStill(RenderGraphContext context, int width, int height) {
    if (!_publishWhenStill) return;
    if (context.blackboard.get<gpu.Texture>(kVelocityBlackboardKey) != null) {
      return;
    }
    final texture = context.texturePool.acquire(
      TransientTextureDescriptor(
        width: width,
        height: height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'velocity_pass_output',
        attachmentKey: 'no_depth',
      ),
    );
    final commandBuffer = context.beginCommandBuffer();
    commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(
          texture: texture,
          loadAction: gpu.LoadAction.clear,
          clearValue: Vector4.zero(),
        ),
      ),
    );
    context.finishCommandBuffer(commandBuffer);
    context.blackboard.set(kVelocityBlackboardKey, texture);
  }

  // Draws one unskinned item whose material displaces vertices in a `.fmat`
  // vertex hook, evaluating the hook at the current and previous poses in the
  // generated velocity variant. Returns the pipeline left bound.
  gpu.RenderPipeline? _drawMaterialVelocity(
    RenderGraphContext context,
    gpu.RenderPass renderPass,
    DepthRaster raster,
    RenderItem item,
    gpu.Shader materialVertex,
    gpu.BufferView frameInfoView,
    gpu.BufferView materialInfoView,
    Float32List unskinnedModelInfo,
    gpu.RenderPipeline? boundPipeline,
  ) {
    final geometry = item.geometry;
    final attributes = item.material.vertexAttributesFor(materialVertex);
    final instanceSchema = item.material.instanceAttributes;
    final vertexLayout = geometry.velocityVertexLayoutFor(
      instanceSchema,
      attributes,
    );
    if (vertexLayout == null) return boundPipeline;
    final pipeline = resolvePipeline(
      materialVertex,
      _fragmentShader,
      vertexLayout: vertexLayout,
    );
    if (!identical(boundPipeline, pipeline)) {
      renderPass.clearBindings();
      renderPass.bindPipeline(pipeline);
      renderPass.bindUniform(
        materialVertex.cachedUniformSlot('VelocityFrameInfo'),
        frameInfoView,
      );
      renderPass.bindUniform(
        _fragmentShader.cachedUniformSlot('VelocityFrameInfo'),
        frameInfoView,
      );
    }
    renderPass.bindUniform(
      materialVertex.cachedUniformSlot('VelocityMaterialInfo'),
      materialInfoView,
    );
    renderPass.setPrimitiveType(geometry.primitiveType);
    renderPass.setCullMode(item.material.renderCullMode);
    setCurrentDrawDepthOffset(
      raster,
      item.material.depthLayer,
      item.material.tieBreakRank,
    );
    unskinnedModelInfo.setRange(0, 4, currentDrawDepthOffset);
    unskinnedModelInfo[4] = item.material.depthBias;
    renderPass.bindUniform(
      materialVertex.cachedUniformSlot('VelocityModelInfo'),
      context.transientsBuffer.emplace(
        ByteData.sublistView(unskinnedModelInfo),
      ),
    );

    geometry.useVertexAttributes(attributes);
    geometry.bindGeometryBuffers(renderPass);
    final attributeFloats = instanceSchema?.floatCount ?? 0;
    final recordFloats = 36 + attributeFloats;
    final scratch = _ensureInstanceScratch(recordFloats);
    scratch.setRange(0, 16, item.worldTransform.storage);
    scratch.setRange(
      16,
      32,
      (item.isMoving ? item.previousWorldTransform : item.worldTransform)
          .storage,
    );
    scratch[32] = 1.0;
    scratch[33] = 1.0;
    scratch[34] = 1.0;
    scratch[35] = 1.0;
    if (attributeFloats > 0) {
      scratch.fillRange(36, recordFloats, 0.0);
    }
    renderPass.bindVertexBuffer(
      instanceTransients.emplaceTyped(
        Float32List.sublistView(scratch, 0, recordFloats),
      ),
      slot: geometry.vertexStreamCount,
    );
    item.material.bindVelocityVertexStage(
      renderPass,
      materialVertex,
      context.transientsBuffer,
      frameSerial: _frameSerial,
    );
    renderPass.setWindingOrder(
      item.windingFlipped
          ? gpu.WindingOrder.clockwise
          : gpu.WindingOrder.counterClockwise,
    );
    geometry.draw(renderPass);
    geometry.useVertexAttributes(VertexAttributeSchema.none);
    return pipeline;
  }

  @override
  void execute(RenderGraphContext context) {
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    if (width <= 0 || height <= 0) return;
    if (context.blackboard.get<bool>(kVelocityHandledBlackboardKey) == true) {
      _publishStill(context, width, height);
      return;
    }

    final camera = _camera;
    final frustum =
        _cullingFrustum ??
        (camera == null
            ? cullingFrustum(_currentViewProjection)
            : cullingFrustumOf(camera, _dimensions));

    final preculledMoving = context.blackboard.get<List<RenderItem>>(
      kPrepassMovingItemsBlackboardKey,
    );
    final List<RenderItem> movingItems;
    if (preculledMoving != null) {
      movingItems = preculledMoving;
    } else {
      movingItems = <RenderItem>[];
      _renderScene.cull(frustum, (item) {
        if (!item.drawsColor) return;
        if ((item.layers & _layerMask) == 0) return;
        if (!itemNeedsVelocity(item)) return;
        movingItems.add(item);
      }, additionalPlanes: _cullingPlanes);
    }

    final canvasMoves =
        camera != null &&
        hasCanvasWorld(_renderScene, sceneReferred: true, cutout: true);
    if (movingItems.isEmpty && !canvasMoves) {
      _publishStill(context, width, height);
      return;
    }

    final existingVelocity = context.blackboard.get<gpu.Texture>(
      kVelocityBlackboardKey,
    );
    final depthTexture = context.blackboard.get<gpu.Texture>(
      kPrepassDepthStencilBlackboardKey,
    );
    final velocityTexture =
        existingVelocity ??
        context.texturePool.acquire(
          TransientTextureDescriptor(
            width: width,
            height: height,
            format: gpu.PixelFormat.r16g16b16a16Float,
            debugName: 'velocity_pass_output',
            attachmentKey: depthTexture != null ? 'prepass_depth' : 'no_depth',
          ),
        );
    context.blackboard.set(kVelocityBlackboardKey, velocityTexture);

    final target = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(
        texture: velocityTexture,
        loadAction: existingVelocity != null
            ? gpu.LoadAction.load
            : gpu.LoadAction.clear,
        clearValue: Vector4.zero(),
      ),
      depthStencilAttachment: depthTexture != null
          ? gpu.DepthStencilAttachment(
              texture: depthTexture,
              depthLoadAction: gpu.LoadAction.load,
              depthStoreAction: gpu.StoreAction.dontCare,
            )
          : null,
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(target);

    renderPass.setDepthWriteEnable(false);
    renderPass.setColorBlendEnable(false);
    if (depthTexture != null) {
      // TODO(depth-invariance): Metal compiles these shaders with fast math and
      // no invariance, so this pass and the prepass may round one position
      // differently and drop its motion vectors. Declare `invariant
      // gl_Position` in both once Impeller preserves invariance at runtime.
      renderPass.setDepthCompareOperation(gpu.CompareFunction.equal);
    } else {
      renderPass.setDepthCompareOperation(gpu.CompareFunction.always);
    }
    renderPass.setCullMode(gpu.CullMode.backFace);

    final raster = camera == null
        ? DepthRaster.standard
        : depthRasterOf(camera);
    final frameInfoData = Float32List(40);
    frameInfoData.setRange(0, 16, _currentViewProjection.storage);
    frameInfoData.setRange(16, 32, _previousViewProjection.storage);
    frameInfoData[32] = _currentJitterNdc.x;
    frameInfoData[33] = _currentJitterNdc.y;
    frameInfoData[34] = _previousJitterNdc.x;
    frameInfoData[35] = _previousJitterNdc.y;
    if (camera != null) {
      frameInfoData[36] = camera.position.x;
      frameInfoData[37] = camera.position.y;
      frameInfoData[38] = camera.position.z;
    }
    final frameInfoView = context.transientsBuffer.emplace(
      ByteData.sublistView(frameInfoData),
    );
    final materialInfoData = Float32List(4);
    materialInfoData[0] = _previousCameraPosition.x;
    materialInfoData[1] = _previousCameraPosition.y;
    materialInfoData[2] = _previousCameraPosition.z;
    final materialInfoView = context.transientsBuffer.emplace(
      ByteData.sublistView(materialInfoData),
    );

    final skinnedModelInfo = Float32List(40);
    final unskinnedModelInfo = Float32List(8);

    movingItems.sort((a, b) {
      var cmp = a.geometryIdentity.compareTo(b.geometryIdentity);
      if (cmp != 0) return cmp;
      cmp = (a.windingFlipped ? 1 : 0).compareTo(b.windingFlipped ? 1 : 0);
      if (cmp != 0) return cmp;
      cmp = a.material.depthLayer.compareTo(b.material.depthLayer);
      if (cmp != 0) return cmp;
      cmp = a.material.tieBreakRank.compareTo(b.material.tieBreakRank);
      if (cmp != 0) return cmp;
      return a.material.depthBias.compareTo(b.material.depthBias);
    });
    gpu.RenderPipeline? boundPipeline;

    var index = 0;
    while (index < movingItems.length) {
      final item = movingItems[index];
      final isSkinned =
          item.geometry is SkinnedGeometry &&
          item.jointsTexture != null &&
          _skinnedMotion;

      // Every branch below starts from the engine's default winding/cull
      // state; a material's vertex-hook branch overrides the cull mode for its
      // own draw and restores it on the next iteration.
      renderPass.setCullMode(gpu.CullMode.backFace);

      if (isSkinned) {
        final pipeline = resolvePipeline(
          _skinnedVertexShader,
          _fragmentShader,
          vertexLayout: _kSkinnedVelocityLayout,
        );
        if (!identical(boundPipeline, pipeline)) {
          renderPass.clearBindings();
          renderPass.bindPipeline(pipeline);
          renderPass.bindUniform(
            _skinnedVertexShader.cachedUniformSlot('VelocityFrameInfo'),
            frameInfoView,
          );
          renderPass.bindUniform(
            _fragmentShader.cachedUniformSlot('VelocityFrameInfo'),
            frameInfoView,
          );
          boundPipeline = pipeline;
        }
        renderPass.setPrimitiveType(item.geometry.primitiveType);
        setCurrentDrawDepthOffset(
          raster,
          item.material.depthLayer,
          item.material.tieBreakRank,
        );
        skinnedModelInfo.setRange(0, 16, item.worldTransform.storage);
        skinnedModelInfo.setRange(16, 32, item.previousWorldTransform.storage);
        skinnedModelInfo[32] = item.jointsTextureWidth.toDouble();
        skinnedModelInfo[33] = item.jointsTextureWidth.toDouble();
        skinnedModelInfo[34] = 1.0;
        skinnedModelInfo[35] = item.material.depthBias;
        skinnedModelInfo.setRange(36, 40, currentDrawDepthOffset);
        renderPass.bindUniform(
          _skinnedVertexShader.cachedUniformSlot('VelocitySkinnedModelInfo'),
          context.transientsBuffer.emplace(
            ByteData.sublistView(skinnedModelInfo),
          ),
        );
        final geometry = item.geometry as SkinnedGeometry;
        // The velocity shaders read no custom attributes.
        geometry
          ..useVertexAttributes(VertexAttributeSchema.none)
          ..bindGeometryBuffers(renderPass);
        final skin = item.skin;
        if (jointPaletteCapacity(_skinnedVertexShader) > 0 && skin != null) {
          geometry.bindVelocityPalettes(
            renderPass,
            context.transientsBuffer,
            _skinnedVertexShader,
            skin,
          );
        } else {
          // Where palettes are the norm, the texture uploads only when bound.
          skin?.flushJointsUpload();
          renderPass.bindTexture(
            _skinnedVertexShader.cachedUniformSlot('current_joints_texture'),
            item.jointsTexture!,
            sampler: _nearestClamp,
          );
          renderPass.bindTexture(
            _skinnedVertexShader.cachedUniformSlot('previous_joints_texture'),
            item.previousJointsTexture ?? item.jointsTexture!,
            sampler: _nearestClamp,
          );
        }
        renderPass.setWindingOrder(
          item.windingFlipped
              ? gpu.WindingOrder.clockwise
              : gpu.WindingOrder.counterClockwise,
        );
        geometry.draw(renderPass);
        index++;
        continue;
      }

      final materialVertex = item.material.velocityVertexShaderForGeometry(
        item.geometry,
      );
      if (materialVertex != null) {
        boundPipeline = _drawMaterialVelocity(
          context,
          renderPass,
          raster,
          item,
          materialVertex,
          frameInfoView,
          materialInfoView,
          unskinnedModelInfo,
          boundPipeline,
        );
        index++;
        continue;
      }

      final vertexLayout = item.geometry.depthVelocityLayout;
      if (vertexLayout == null) {
        index++;
        continue;
      }

      // Batch consecutive unskinned moving items sharing geometry and draw state.
      final geomId = item.geometryIdentity;
      final flipped = item.windingFlipped;
      final depthLayer = item.material.depthLayer;
      final tieBreakRank = item.material.tieBreakRank;
      final depthBias = item.material.depthBias;
      var end = index + 1;
      while (end < movingItems.length) {
        final next = movingItems[end];
        if (next.geometryIdentity != geomId ||
            (next.geometry is SkinnedGeometry &&
                next.jointsTexture != null &&
                _skinnedMotion) ||
            next.windingFlipped != flipped ||
            next.material.depthLayer != depthLayer ||
            next.material.tieBreakRank != tieBreakRank ||
            next.material.depthBias != depthBias ||
            next.material.velocityVertexShaderForGeometry(next.geometry) !=
                null) {
          break;
        }
        end++;
      }

      final pipeline = resolvePipeline(
        _unskinnedVertexShader,
        _fragmentShader,
        vertexLayout: vertexLayout,
      );
      if (!identical(boundPipeline, pipeline)) {
        renderPass.clearBindings();
        renderPass.bindPipeline(pipeline);
        renderPass.bindUniform(
          _unskinnedVertexShader.cachedUniformSlot('VelocityFrameInfo'),
          frameInfoView,
        );
        renderPass.bindUniform(
          _fragmentShader.cachedUniformSlot('VelocityFrameInfo'),
          frameInfoView,
        );
        boundPipeline = pipeline;
      }
      renderPass.setPrimitiveType(item.geometry.primitiveType);
      setCurrentDrawDepthOffset(raster, depthLayer, tieBreakRank);
      unskinnedModelInfo.setRange(0, 4, currentDrawDepthOffset);
      unskinnedModelInfo[4] = depthBias;
      renderPass.bindUniform(
        _unskinnedVertexShader.cachedUniformSlot('VelocityModelInfo'),
        context.transientsBuffer.emplace(
          ByteData.sublistView(unskinnedModelInfo),
        ),
      );
      final count = end - index;
      final floatCount = count * 32;
      final scratch = _ensureInstanceScratch(floatCount);
      for (var i = 0; i < count; i++) {
        final batchItem = movingItems[index + i];
        final base = i * 32;
        scratch.setRange(base, base + 16, batchItem.worldTransform.storage);
        scratch.setRange(
          base + 16,
          base + 32,
          batchItem.previousWorldTransform.storage,
        );
      }
      item.geometry.bindPositionStream(renderPass);
      renderPass.bindVertexBuffer(
        instanceTransients.emplaceTyped(
          Float32List.sublistView(scratch, 0, floatCount),
        ),
        slot: 1,
      );
      renderPass.setWindingOrder(
        flipped
            ? gpu.WindingOrder.clockwise
            : gpu.WindingOrder.counterClockwise,
      );
      item.geometry.draw(renderPass, instanceCount: count);
      index = end;
    }

    // Cut out canvas layers, which the depth prepass draws, move as their
    // nodes do.
    if (camera != null) {
      encodeCanvasWorldVelocity(
        renderPass,
        renderScene: _renderScene,
        camera: camera,
        currentViewProjection: _currentViewProjection,
        previousViewProjection: _previousViewProjection,
        previousJitter: _previousJitterNdc,
        targetSize: _dimensions,
        uniforms: context.transientsBuffer,
      );
    }

    context.finishCommandBuffer(commandBuffer);
  }

  static Float32List _instanceScratch = Float32List(32 * 64);

  static Float32List _ensureInstanceScratch(int floatCount) {
    if (_instanceScratch.length >= floatCount) return _instanceScratch;
    var next = _instanceScratch.length;
    while (next < floatCount) {
      next <<= 1;
    }
    return _instanceScratch = Float32List(next);
  }
}
