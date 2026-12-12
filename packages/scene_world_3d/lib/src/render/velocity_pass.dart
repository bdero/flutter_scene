import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_world_3d/src/camera.dart';
import 'package:scene_world_3d/src/geometry/geometry.dart' show SkinnedGeometry;
import 'package:scene_world_3d/src/geometry/joint_palette.dart';
import 'package:scene_world_3d/src/geometry/strand_geometry.dart';
import 'package:scene_world_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/importer/constants.dart'
    show kSkinnedPerVertexSize;
import 'package:scene_world_3d/src/render/depth_prepass.dart'
    show
        kPrepassDepthStencilBlackboardKey,
        kPrepassMovingItemsBlackboardKey,
        kVelocityHandledBlackboardKey;
import 'package:scene_world_3d/src/render/depth_raster.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:scene_world_3d/src/render/canvas_world_encoding.dart'
    show encodeCanvasWorldVelocity, hasCanvasWorld;
import 'package:scene_world_3d/src/render/render_graph.dart';
import 'package:scene_world_3d/src/render/render_layers.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:scene_world_3d/src/render/viewport_camera.dart';
import 'package:scene_world_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_world_3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_world_3d/src/material/vertex_attributes.dart';
import 'package:scene_world_3d/src/material/preprocessed_material.dart';
import 'package:scene_world_3d/src/mesh_draw.dart';
import 'mesh_draw_selection.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key for the screen-space velocity buffer.
const String kVelocityBlackboardKey = 'velocity';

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

const _strandVelocityAttributes = {
  'position',
  'texture_coords',
  'texture_coords_1',
  'tangent',
  'joints',
  'weights',
};
typedef _StrandVelocityBinding = ({
  VertexLayoutDescriptor layout,
  List<int> streams,
});

final _strandVelocityBindings = Expando<_StrandVelocityBinding>();

_StrandVelocityBinding _strandVelocityBinding(VertexLayoutDescriptor base) =>
    _strandVelocityBindings[base] ??= _buildStrandVelocityBinding(base);

_StrandVelocityBinding _buildStrandVelocityBinding(
  VertexLayoutDescriptor base,
) {
  final buffers = <VertexBufferDescriptor>[];
  final streams = <int>[];
  for (final (slot, buffer) in base.buffers.indexed) {
    if (buffer.stepMode != gpu.VertexStepMode.vertex) continue;
    final attributes = buffer.attributes
        .where(
          (attribute) => _strandVelocityAttributes.contains(attribute.name),
        )
        .toList();
    // Metal requires every declared stream to supply a shader attribute.
    if (attributes.isEmpty) continue;
    buffers.add(
      VertexBufferDescriptor(
        strideInBytes: buffer.strideInBytes,
        attributes: attributes,
      ),
    );
    streams.add(slot);
  }
  return (layout: VertexLayoutDescriptor(buffers: buffers), streams: streams);
}

/// Renders screen-space motion vectors for dynamic and deforming geometry.
///
/// Static objects are not rendered into this buffer; their motion is
/// reconstructed analytically in the TAA resolve pass from camera motion and
/// linear depth.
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
       _skinnedMotion = skinnedMotion;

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

  static final gpu.Shader _unskinnedVertexShader =
      baseShaderLibrary['VelocityUnskinnedVertex']!;
  static final gpu.Shader _skinnedVertexShader =
      baseShaderLibrary['VelocitySkinnedVertex']!;
  static final gpu.Shader _strandRigidShader =
      baseShaderLibrary['StrandVelocityRigidVertex']!;
  static final gpu.Shader _strandSkinnedShader =
      baseShaderLibrary['StrandVelocitySkinnedVertex']!;
  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['VelocityFragment']!;

  @override
  String get name => 'VelocityPass';

  @override
  void execute(RenderGraphContext context) {
    if (context.blackboard.get<bool>(kVelocityHandledBlackboardKey) == true) {
      return;
    }
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    if (width <= 0 || height <= 0) return;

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
        if (!item.isMoving) return;
        movingItems.add(item);
      }, additionalPlanes: _cullingPlanes);
    }

    final canvasMoves =
        camera != null &&
        hasCanvasWorld(_renderScene, sceneReferred: true, cutout: true);
    if (movingItems.isEmpty && !canvasMoves) return;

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

    final previousEye = Matrix4.inverted(
      _previousViewProjection,
    ).transform(Vector4(0, 0, 1, 0));
    final strandInfo = Float32List(44);
    if (previousEye.w.abs() > 1e-6) {
      for (var axis = 0; axis < 3; axis++) {
        strandInfo[40 + axis] = previousEye[axis] / previousEye.w;
      }
    } else {
      strandInfo.setRange(40, 43, frameInfoData, 36);
    }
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

      final geometry = item.geometry;
      final material = item.material;
      if (geometry is StrandGeometry &&
          material is PreprocessedMaterial &&
          material.usesStrandRibbons) {
        if (geometry is SkinnedGeometry && !isSkinned) {
          index++;
          continue;
        }
        final vertexShader = isSkinned
            ? _strandSkinnedShader
            : _strandRigidShader;
        final binding = _strandVelocityBinding(geometry.instancedVertexLayout!);
        final pipeline = resolvePipeline(
          vertexShader,
          _fragmentShader,
          vertexLayout: binding.layout,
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
          boundPipeline = pipeline;
        }
        renderPass
          ..setPrimitiveType(geometry.primitiveType)
          ..setCullMode(material.renderCullMode)
          ..setWindingOrder(
            item.windingFlipped
                ? gpu.WindingOrder.clockwise
                : gpu.WindingOrder.counterClockwise,
          );
        setCurrentDrawDepthOffset(
          raster,
          material.depthLayer,
          material.tieBreakRank,
        );
        strandInfo.setRange(0, 16, item.worldTransform.storage);
        strandInfo.setRange(16, 32, item.previousWorldTransform.storage);
        strandInfo.setRange(32, 36, currentDrawDepthOffset);
        strandInfo[36] = material.depthBias;
        strandInfo[37] = item.jointsTextureWidth.toDouble();
        renderPass.bindUniform(
          vertexShader.cachedUniformSlot('StrandVelocityModelInfo'),
          context.transientsBuffer.emplace(ByteData.sublistView(strandInfo)),
        );
        beginMeshDraw(
          item,
          geometry,
          MeshDrawPass.depth,
          camera?.position ?? Vector3.zero(),
          true,
        );
        try {
          geometry
            ..useVertexAttributes(VertexAttributeSchema.none)
            ..bindVertexStreams(renderPass, binding.streams);
          if (isSkinned) {
            final skin = item.skin;
            if (skin != null && jointPaletteCapacity(vertexShader) > 0) {
              (geometry as SkinnedGeometry).bindVelocityPalettes(
                renderPass,
                context.transientsBuffer,
                vertexShader,
                skin,
              );
            } else {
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
          }
          geometry.draw(renderPass);
        } finally {
          endMeshDraw(geometry);
        }
        renderPass.setCullMode(gpu.CullMode.backFace);
        index++;
        continue;
      }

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
            next.material.depthBias != depthBias) {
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
