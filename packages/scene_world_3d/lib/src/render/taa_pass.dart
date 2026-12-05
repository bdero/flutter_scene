import 'dart:typed_data';

import '../node.dart';
import 'strand_taa_frame.dart';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/render_pass_compat.dart';
import 'package:scene_world_3d/src/render/projection_params.dart';
import 'package:scene_world_3d/src/render/depth_prepass.dart'
    show kLinearDepthBlackboardKey;
import 'package:scene_world_3d/src/render/render_graph.dart';
import 'package:scene_world_3d/src/render/scene_pass.dart'
    show kSceneColorBlackboardKey;
import 'package:scene_world_3d/src/render/temporal_anti_aliasing.dart';
import 'package:scene_world_3d/src/render/velocity_pass.dart'
    show kVelocityBlackboardKey;
import 'package:scene_world_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_world_3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';

final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

// Fullscreen NDC triangles for the TAA resolve.
final gpu.DeviceBuffer _taaFullscreenBuffer = gpu.gpuContext
    .createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
final gpu.BufferView _taaFullscreenView = gpu.BufferView(
  _taaFullscreenBuffer,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

/// Persistent state of the temporal anti-aliasing history across frames.
class TaaHistoryState {
  gpu.Texture? _historyA;
  gpu.Texture? _historyB;
  gpu.Texture? _previousLinearDepth;
  gpu.Texture? _strandHistoryA;
  gpu.Texture? _strandHistoryB;
  bool _hasStrandHistory = false;
  Map<Node, Matrix4> _previousStrandModels = const {};
  Map<Object, double> _previousStrandWetness = const {};
  bool _historyIsA = true;
  int _width = 0;
  int _height = 0;
  bool _hasHistory = false;

  Matrix4? previousViewTransform;

  /// Frames this history has rendered, which indexes the jitter sequence.
  int frameIndex = 0;
  Vector2 previousJitterNdc = Vector2.zero();
  Vector2 previousJitterUv = Vector2.zero();

  gpu.Texture get currentHistory => _historyIsA ? _historyA! : _historyB!;
  gpu.Texture get writeHistory => _historyIsA ? _historyB! : _historyA!;
  gpu.Texture? get previousLinearDepth => _previousLinearDepth;
  bool get hasHistory => _hasHistory;
  bool get hasStrandHistory => _hasHistory && _hasStrandHistory;
  gpu.Texture? get currentStrands =>
      _historyIsA ? _strandHistoryA : _strandHistoryB;
  gpu.Texture? get writeStrands =>
      _historyIsA ? _strandHistoryB : _strandHistoryA;

  StrandTaaFrame createStrandFrame() => StrandTaaFrame(
    previousViewProjection: previousViewTransform,
    previousModels: _previousStrandModels,
    previousWetness: _previousStrandWetness,
  );

  void ensureStrandTextures() {
    gpu.Texture create() => gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      _width,
      _height,
      format: gpu.PixelFormat.r16g16b16a16Float,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    _strandHistoryA ??= create();
    _strandHistoryB ??= create();
  }

  void ensureSize(int width, int height) {
    if (_width == width && _height == height && _historyA != null) return;
    _width = width;
    _height = height;
    _historyA = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      width,
      height,
      format: gpu.PixelFormat.r16g16b16a16Float,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    _historyB = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      width,
      height,
      format: gpu.PixelFormat.r16g16b16a16Float,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    _previousLinearDepth = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      width,
      height,
      format: gpu.PixelFormat.r32Float,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    _historyIsA = true;
    invalidate();
    _strandHistoryA = null;
    _strandHistoryB = null;
  }

  void finishResolve(StrandTaaFrame? strands) {
    _historyIsA = !_historyIsA;
    _hasHistory = true;
    _hasStrandHistory = strands?.metadata != null;
    _previousStrandModels = strands?.currentModels ?? const {};
    _previousStrandWetness = strands?.currentWetness ?? const {};
  }

  void invalidate() {
    _hasHistory = false;
    _hasStrandHistory = false;
    _previousStrandModels = const {};
    _previousStrandWetness = const {};
  }

  void reset() {
    invalidate();
    previousViewTransform = null;
    frameIndex = 0;
    previousJitterNdc = Vector2.zero();
    previousJitterUv = Vector2.zero();
  }

  void dispose() {
    _historyA = null;
    _historyB = null;
    _previousLinearDepth = null;
    _strandHistoryA = null;
    _strandHistoryB = null;
    invalidate();
    _width = 0;
    _height = 0;
  }
}

/// Render-graph pass resolving temporal anti-aliasing on HDR scene color.
class TaaPass extends RenderGraphPass {
  TaaPass({
    required this.dimensions,
    required this.settings,
    required this.state,
    this.strandFrame,
    required this.currentToPreviousViewProjection,
    required this.cameraPosition,
    required this.projection,
    required this.currentJitterNdc,
    required this.previousJitterNdc,
  });

  final Size2D dimensions;
  final TemporalAntiAliasingSettings settings;
  final TaaHistoryState state;
  final StrandTaaFrame? strandFrame;
  final Matrix4 currentToPreviousViewProjection;
  final Vector3 cameraPosition;
  final ProjectionParams projection;
  final Vector2 currentJitterNdc;
  final Vector2 previousJitterNdc;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _fragmentShader = baseShaderLibrary['TaaFragment']!;
  static gpu.Shader get _strandFragmentShader =>
      baseShaderLibrary['StrandTaaFragment']!;

  @override
  String get name =>
      strandFrame?.metadata != null ? 'StrandTaaPass' : 'TaaPass';

  @override
  void execute(RenderGraphContext context) {
    final currentColor = context.blackboard.get<gpu.Texture>(
      kSceneColorBlackboardKey,
    );
    final depthNormal = context.blackboard.get<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );
    if (currentColor == null || depthNormal == null) return;

    final width = dimensions.width.toInt();
    final height = dimensions.height.toInt();
    state.ensureSize(width, height);

    final velocityTexture = context.blackboard.get<gpu.Texture>(
      kVelocityBlackboardKey,
    );
    final velocity = velocityTexture ?? depthNormal;

    final writeHistory = state.writeHistory;
    final readHistory = state.hasHistory ? state.currentHistory : currentColor;
    final prevDepth = state.previousLinearDepth ?? depthNormal;

    final strands = strandFrame?.metadata;
    final previousStrands = strandFrame != null && state.hasStrandHistory
        ? state.currentStrands
        : null;
    final useStrands = strands != null || previousStrands != null;
    if (useStrands) state.ensureStrandTextures();
    final fragment = useStrands ? _strandFragmentShader : _fragmentShader;
    final targetTexture = writeHistory;

    final commandBuffer = context.beginCommandBuffer();
    final attachments = [
      gpu.ColorAttachment(texture: targetTexture),
      if (useStrands) gpu.ColorAttachment(texture: state.writeStrands!),
    ];
    final renderPass = commandBuffer.createRenderPass(
      useStrands
          ? gpu.RenderTarget(colorAttachments: attachments)
          : gpu.RenderTarget.singleColor(attachments.first),
    );

    renderPass.setColorBlendEnable(false);
    if (useStrands) {
      renderPass.setColorBlendEnable(false, colorAttachmentIndex: 1);
    }
    renderPass.setCullMode(gpu.CullMode.none);
    renderPass.setPrimitiveType(gpu.PrimitiveType.triangle);
    renderPass.bindPipeline(resolvePipeline(_vertexShader, fragment));
    bindVertexBufferCompat(renderPass, _taaFullscreenView, 6);

    final infoData = Float32List(40);
    infoData.setRange(0, 16, currentToPreviousViewProjection.storage);
    infoData[16] = cameraPosition.x;
    infoData[17] = cameraPosition.y;
    infoData[18] = cameraPosition.z;
    infoData[19] = 1.0;
    infoData[20] = projection.scaleX;
    infoData[21] = projection.scaleY;
    infoData[22] = projection.far;
    infoData[23] = projection.near;
    infoData[24] = currentJitterNdc.x;
    infoData[25] = currentJitterNdc.y;
    infoData[26] = previousJitterNdc.x;
    infoData[27] = previousJitterNdc.y;
    infoData[28] = state.hasHistory ? settings.minimumCurrentWeight : 1.0;
    infoData[29] = settings.varianceGamma;
    infoData[30] = settings.sharpness;
    infoData[31] = (settings.objectMotion && velocityTexture != null)
        ? 1.0
        : 0.0;
    infoData[32] = width.toDouble();
    infoData[33] = height.toDouble();
    infoData[34] = 1.0 / width;
    infoData[35] = 1.0 / height;
    infoData[36] = projection.offsetX;
    infoData[37] = projection.offsetY;
    infoData[38] = projection.orthographicFlag;
    infoData[39] =
        (strands != null ? 1 : 0) + (previousStrands != null ? 2 : 0);

    renderPass.bindUniform(
      fragment.cachedUniformSlot('TaaInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(infoData)),
    );

    renderPass.bindTexture(
      fragment.cachedUniformSlot('current_color'),
      currentColor,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      fragment.cachedUniformSlot('history_color'),
      readHistory,
      sampler: _linearClamp,
    );
    renderPass.bindTexture(
      fragment.cachedUniformSlot('velocity_texture'),
      velocity,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      fragment.cachedUniformSlot('current_depth'),
      depthNormal,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      fragment.cachedUniformSlot('previous_depth'),
      prevDepth,
      sampler: _nearestClamp,
    );

    if (useStrands) {
      renderPass
        ..bindTexture(
          fragment.cachedUniformSlot('current_strands'),
          strands ?? depthNormal,
          sampler: _nearestClamp,
        )
        ..bindTexture(
          fragment.cachedUniformSlot('previous_strands'),
          previousStrands ?? depthNormal,
          sampler: _nearestClamp,
        );
    }

    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);

    final prevDepthTexture = state.previousLinearDepth;
    if (prevDepthTexture != null) {
      final depthCopyBuffer = context.beginCommandBuffer();
      final depthCopyPass = depthCopyBuffer.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: prevDepthTexture,
            loadAction: gpu.LoadAction.clear,
            clearValue: Vector4.zero(),
          ),
        ),
      );
      depthCopyPass.setColorBlendEnable(false);
      depthCopyPass.setCullMode(gpu.CullMode.none);
      depthCopyPass.setPrimitiveType(gpu.PrimitiveType.triangle);
      final copyPipeline = resolvePipeline(
        _vertexShader,
        baseShaderLibrary['CopyFragment']!,
      );
      depthCopyPass.bindPipeline(copyPipeline);
      bindVertexBufferCompat(depthCopyPass, _taaFullscreenView, 6);
      depthCopyPass.bindTexture(
        baseShaderLibrary['CopyFragment']!.cachedUniformSlot('source_texture'),
        depthNormal,
        sampler: _nearestClamp,
      );
      drawCompat(depthCopyPass, 6);
      context.finishCommandBuffer(depthCopyBuffer);
    }

    context.texturePool.releaseScoped(currentColor);
    state.finishResolve(strandFrame);
    context.blackboard.set(kSceneColorBlackboardKey, targetTexture);
  }
}
