import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/geometry/geometry.dart' show SkinnedGeometry;
import 'package:scene3d/src/geometry/joint_palette.dart';
import 'package:scene3d/src/geometry/morphed_geometry.dart'
    show vertexStageAppliesMorphTargets;
import 'package:scene3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/importer/constants.dart' show kSkinnedPerVertexSize;
import 'package:scene3d/src/render/depth_prepass.dart'
    show
        kLinearDepthBlackboardKey,
        kPrepassDepthStencilBlackboardKey,
        kPrepassMovingItemsBlackboardKey,
        kVelocityHandledBlackboardKey;
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/clip_state.dart';
import 'package:scene3d/src/clipping.dart' show materialClipInUse;
import 'package:scene3d/src/render/instance_packing.dart'
    show bindSingleInstanceData;
import 'package:scene3d/src/render/canvas_world_encoding.dart'
    show encodeCanvasWorldVelocity, hasCanvasWorld;
import 'package:scene3d/src/render/render_graph.dart';
import 'package:scene3d/src/render/render_layers.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/render/viewport_camera.dart';
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/material/vertex_attributes.dart';
import 'package:scene3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key for the screen-space velocity buffer.
const String kVelocityBlackboardKey = 'velocity';

/// Whether [VelocityPass] draws [item]. It moved or deformed, or it stands
/// still while its material's vertex stage moves its vertices (see
/// [Material.vertexStageMoved], which takes [frameSerial] and [cameraMoved]).
@internal
bool itemNeedsVelocity(
  RenderItem item, {
  required int frameSerial,
  required bool cameraMoved,
}) =>
    item.needsVelocity ||
    (item.instanceTransforms == null &&
        item.material.vertexStageMoved(
          item.geometry,
          frameSerial: frameSerial,
          cameraMoved: cameraMoved,
        ));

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
/// linear depth. A static node is drawn too on a frame its `.fmat` material's
/// `vertex { }` hook moved its vertices, by a parameter the hook reads or by
/// the camera position.
// TODO(vertex-stage-velocity): three cases still report only the node's
// motion. An instanced mesh needs the hook run per instance with each
// instance's previous transform. A skinned mesh with a hook needs a skinned
// velocity variant. A hook driven by a vertex attribute or a vertex texture
// needs last frame's copy of it bound beside this frame's.
class VelocityPass extends RenderGraphPass {
  VelocityPass({
    Camera? camera,
    required Vector3 cameraForward,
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
    int frameSerial = -1,
    Vector3? previousCameraPosition,
  }) : _camera = camera,
       _cameraForward = cameraForward,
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
  final Vector3 _cameraForward;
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

  // Counts drawn frames, so a material keeps one set of last-frame
  // parameters per frame across views. Negative with no frame to count.
  final int _frameSerial;

  // The previous frame's camera position, for vertex hooks that displace
  // relative to the eye.
  final Vector3 _previousCameraPosition;

  static final gpu.Shader _unskinnedVertexShader =
      baseShaderLibrary['VelocityUnskinnedVertex']!;
  static final gpu.Shader _skinnedVertexShader =
      baseShaderLibrary['VelocitySkinnedVertex']!;
  static final gpu.Shader _morphedUnskinnedVertexShader =
      baseShaderLibrary['VelocityMorphedUnskinnedVertex']!;
  static final gpu.Shader _morphedSkinnedVertexShader =
      baseShaderLibrary['VelocityMorphedSkinnedVertex']!;
  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['VelocityFragment']!;

  // Whether the depth prepass applies the morph targets of [item]. A material
  // with a vertex stage of its own does only when that stage morphs.
  static bool _drawsMorphTargets(RenderItem item) {
    if (item.morphWeights == null || !item.geometry.usesGpuMorphing) {
      return false;
    }
    final vertex = item.material.vertexShaderForGeometry(item.geometry);
    return vertex == null || vertexStageAppliesMorphTargets(vertex);
  }

  static void _bindMorphVelocity(
    gpu.RenderPass renderPass,
    TransientWriter transients,
    gpu.Shader shader,
    RenderItem item,
  ) => item.geometry.bindMorphVelocity(
    renderPass,
    transients,
    shader,
    item.morphWeights!,
    item.previousMorphWeights ?? item.morphWeights!,
  );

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

  // Draws one unskinned item through its material's velocity variant, which
  // runs the `.fmat` vertex hook at this frame and at the last one. It takes
  // the color variant's vertex layout. Returns the pipeline left bound.
  gpu.RenderPipeline? _drawMaterialVelocity(
    RenderGraphContext context,
    gpu.RenderPass renderPass,
    RenderItem item,
    gpu.Shader materialVertex,
    gpu.BufferView frameInfoView,
    gpu.Texture? linearDepth,
    gpu.RenderPipeline? boundPipeline,
  ) {
    final geometry = item.geometry;
    final material = item.material;
    final attributes = material.vertexAttributesFor(materialVertex);
    final instanceSchema = material.instanceAttributes;
    geometry.useVertexAttributes(attributes);
    final pipeline = resolvePipeline(
      materialVertex,
      _fragmentShader,
      vertexLayout: geometry.instancedVertexLayoutFor(
        instanceSchema,
        attributes,
      ),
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
      renderPass.bindTexture(
        _fragmentShader.cachedUniformSlot('linear_depth'),
        linearDepth ?? Material.getWhitePlaceholderTexture(),
        sampler: _nearestClamp,
      );
    }
    _materialInfo.setRange(
      0,
      16,
      (item.isMoving ? item.previousWorldTransform : item.worldTransform)
          .storage,
    );
    _materialInfo[16] = _previousCameraPosition.x;
    _materialInfo[17] = _previousCameraPosition.y;
    _materialInfo[18] = _previousCameraPosition.z;
    renderPass.bindUniform(
      materialVertex.cachedUniformSlot('VelocityMaterialInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(_materialInfo)),
    );
    renderPass.setPrimitiveType(geometry.primitiveType);

    geometry.bindGeometryBuffers(renderPass);
    // One record with no per-instance source, so declared attributes read
    // zero as in the color pass.
    bindSingleInstanceData(
      renderPass,
      item.worldTransform,
      slot: geometry.vertexStreamCount,
      attributeFloats: instanceSchema?.floatCount ?? 0,
    );
    material.bindVelocityVertexStage(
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

  // The last frame's model transform, then its camera position.
  static final Float32List _materialInfo = Float32List(20);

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
    final cameraMoved =
        camera != null && camera.position != _previousCameraPosition;
    List<RenderItem> movingItems;
    if (preculledMoving != null) {
      movingItems = preculledMoving;
    } else {
      movingItems = <RenderItem>[];
      _renderScene.cull(frustum, (item) {
        if (!item.drawsColor) return;
        if ((item.layers & _layerMask) == 0) return;
        if (!itemNeedsVelocity(
          item,
          frameSerial: _frameSerial,
          cameraMoved: cameraMoved,
        )) {
          return;
        }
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
    renderPass.setDepthCompareOperation(gpu.CompareFunction.always);

    final linearDepth = context.blackboard.get<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );
    // A fragment the user clip planes cut is dropped by matching the prepass
    // depth. With no prepass it would still write motion, so a cut item
    // writes none.
    if (linearDepth == null &&
        (!identical(FrameClip.current, FrameClip.none) || materialClipInUse)) {
      movingItems = [
        for (final item in movingItems)
          if (!clipCutsDraw(item.geometry, item.material)) item,
      ];
    }
    final frameInfoData = Float32List(44);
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
      frameInfoData[40] = _cameraForward.x;
      frameInfoData[41] = _cameraForward.y;
      frameInfoData[42] = _cameraForward.z;
      frameInfoData[43] = linearDepth == null ? 0.0 : 1.0;
    }
    final frameInfoView = context.transientsBuffer.emplace(
      ByteData.sublistView(frameInfoData),
    );

    final skinnedModelInfo = Float32List(4);

    movingItems.sort((a, b) {
      final cmp = a.geometryIdentity.compareTo(b.geometryIdentity);
      if (cmp != 0) return cmp;
      return (a.windingFlipped ? 1 : 0).compareTo(b.windingFlipped ? 1 : 0);
    });
    gpu.RenderPipeline? boundPipeline;
    void bindLinearDepth() => renderPass.bindTexture(
      _fragmentShader.cachedUniformSlot('linear_depth'),
      linearDepth ?? Material.getWhitePlaceholderTexture(),
      sampler: _nearestClamp,
    );

    var index = 0;
    while (index < movingItems.length) {
      final item = movingItems[index];
      renderPass.setCullMode(item.material.renderCullMode);
      final isSkinned =
          item.geometry is SkinnedGeometry &&
          item.jointsTexture != null &&
          _skinnedMotion;
      final isMorphed = _drawsMorphTargets(item);

      if (isSkinned) {
        final vertexShader = isMorphed
            ? _morphedSkinnedVertexShader
            : _skinnedVertexShader;
        final pipeline = resolvePipeline(
          vertexShader,
          _fragmentShader,
          vertexLayout: _kSkinnedVelocityLayout,
        );
        if (!identical(boundPipeline, pipeline)) {
          renderPass.clearBindings();
          renderPass.bindPipeline(pipeline);
          renderPass.bindUniform(
            vertexShader.cachedUniformSlot('VelocityFrameInfo'),
            frameInfoView,
          );
          renderPass.bindUniform(
            _fragmentShader.cachedUniformSlot('VelocityFrameInfo'),
            frameInfoView,
          );
          bindLinearDepth();
          boundPipeline = pipeline;
        }
        renderPass.setPrimitiveType(item.geometry.primitiveType);
        skinnedModelInfo[0] = item.jointsTextureWidth.toDouble();
        skinnedModelInfo[1] = item.jointsTextureWidth.toDouble();
        skinnedModelInfo[2] = 1.0;
        renderPass.bindUniform(
          vertexShader.cachedUniformSlot('VelocitySkinnedModelInfo'),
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
        if (jointPaletteCapacity(vertexShader) > 0 && skin != null) {
          geometry.bindVelocityPalettes(
            renderPass,
            context.transientsBuffer,
            vertexShader,
            skin,
          );
        } else {
          // Where palettes are the norm, the texture uploads only when bound.
          skin?.flushJointsUpload();
          renderPass.bindTexture(
            vertexShader.cachedUniformSlot('current_joints_texture'),
            item.jointsTexture!,
            sampler: _nearestClamp,
          );
          renderPass.bindTexture(
            vertexShader.cachedUniformSlot('previous_joints_texture'),
            item.previousJointsTexture ?? item.jointsTexture!,
            sampler: _nearestClamp,
          );
        }
        if (isMorphed) {
          _bindMorphVelocity(
            renderPass,
            context.transientsBuffer,
            vertexShader,
            item,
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
          item,
          materialVertex,
          frameInfoView,
          linearDepth,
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
      final cullMode = item.material.renderCullMode;
      var end = index + 1;
      while (!isMorphed && end < movingItems.length) {
        final next = movingItems[end];
        if (next.geometryIdentity != geomId ||
            (next.geometry is SkinnedGeometry &&
                next.jointsTexture != null &&
                _skinnedMotion) ||
            _drawsMorphTargets(next) ||
            next.windingFlipped != flipped ||
            next.material.renderCullMode != cullMode ||
            next.material.velocityVertexShaderForGeometry(next.geometry) !=
                null) {
          break;
        }
        end++;
      }

      final vertexShader = isMorphed
          ? _morphedUnskinnedVertexShader
          : _unskinnedVertexShader;
      final pipeline = resolvePipeline(
        vertexShader,
        _fragmentShader,
        vertexLayout: vertexLayout,
      );
      if (!identical(boundPipeline, pipeline)) {
        renderPass.clearBindings();
        renderPass.bindPipeline(pipeline);
        renderPass.bindUniform(
          vertexShader.cachedUniformSlot('VelocityFrameInfo'),
          frameInfoView,
        );
        renderPass.bindUniform(
          _fragmentShader.cachedUniformSlot('VelocityFrameInfo'),
          frameInfoView,
        );
        bindLinearDepth();
        boundPipeline = pipeline;
      }
      renderPass.setPrimitiveType(item.geometry.primitiveType);
      if (isMorphed) {
        _bindMorphVelocity(
          renderPass,
          context.transientsBuffer,
          vertexShader,
          item,
        );
      }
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
      if (depthTexture != null) {
        // TODO(depth-invariance): Metal compiles these shaders with fast math
        // and no invariance, so this pass and the prepass may round one
        // position differently and drop its motion vectors. Declare `invariant
        // gl_Position` in both once Impeller preserves invariance at runtime.
        renderPass.setDepthCompareOperation(gpu.CompareFunction.equal);
      }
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
