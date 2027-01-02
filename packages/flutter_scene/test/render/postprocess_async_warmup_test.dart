// Behavioral tests for resolvePipelineOrDefer and skip-safe post-process
// passes under withUnreadyPipelinesHeld and withPipelineBuildBudget.
// ignore_for_file: implementation_imports
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart'
    show
        AmbientOcclusionMethod,
        AmbientOcclusionSettings,
        AutoExposureSettings,
        BloomSettings,
        DepthOfField,
        ScreenSpaceReflectionsSettings,
        ToneMappingMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/generated_assets/lighting_features.dart'
    show LightingFeature;
import 'package:scene_3d/src/light.dart' show Lighting;
import 'package:scene_3d/src/material/material.dart' show Material;
import 'package:scene_3d/src/material/shader_features.dart'
    show ShaderFeature3D;
import 'package:scene_3d/src/post_process/post_process.dart';
import 'package:scene_3d/src/render/auto_exposure_pass.dart';
import 'package:scene_3d/src/render/bloom_pass.dart';
import 'package:scene_3d/src/render/depth_prepass.dart'
    show kLinearDepthBlackboardKey;
import 'package:scene_3d/src/render/dof_pass.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/resolve_pass.dart';
import 'package:scene_3d/src/render/scene_pass.dart'
    show kSceneColorBlackboardKey;
import 'package:scene_3d/src/render/ssao_pass.dart';
import 'package:scene_3d/src/render/ssr_pass.dart';
import 'package:scene_3d/src/render/svgf_pass.dart' show SvgfHistoryState;
import 'package:scene_3d/src/render/taa_pass.dart';
import 'package:scene_3d/src/render/temporal_anti_aliasing.dart';
import 'package:scene_3d/src/scene_encoder.dart'
    show
        deferredPipelineBuilds,
        deferredPipelineCount,
        evictPipelinesForShaders,
        resolvePipelineOrDefer,
        withPipelineBuildBudget,
        withUnreadyPipelinesHeld;
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

const _kSize = Size2D(128, 72);
const _kProjection = ProjectionParams(
  scaleX: 1.0,
  scaleY: 1.0,
  offsetX: 0.0,
  offsetY: 0.0,
  orthographic: false,
  near: 0.1,
  far: 100.0,
);

final class _FakeSlot extends gpu.UniformSlot {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeShader extends gpu.Shader {
  _FakeShader(this.name);
  final String name;
  @override
  gpu.UniformSlot getUniformSlot(String name) => _FakeSlot();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeLibrary extends gpu.ShaderLibrary {
  final Map<String, _FakeShader> _shaders = {};
  // No marker entries, so no lighting feature reads as compiled out.
  @override
  gpu.Shader? operator [](String name) =>
      LightingFeature.values.any((f) => f.markerEntryName == name)
      ? null
      : _shaders.putIfAbsent(name, () => _FakeShader(name));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakePipeline extends gpu.RenderPipeline {
  _FakePipeline(this.fragmentName);
  final String fragmentName;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeBuffer extends gpu.DeviceBuffer {
  _FakeBuffer(this.sizeInBytes);
  @override
  final int sizeInBytes;
  @override
  bool overwrite(ByteData bytes, {int destinationOffsetInBytes = 0}) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeTexture extends gpu.Texture {
  _FakeTexture(this.format, {this.width = 128, this.height = 72});
  @override
  final int width;
  @override
  final int height;
  @override
  final gpu.PixelFormat format;
  @override
  int get mipLevelCount => 1;
  @override
  bool get enableRenderTargetUsage => true;
  @override
  gpu.StorageMode get storageMode => gpu.StorageMode.devicePrivate;
  @override
  gpu.TextureType get textureType => gpu.TextureType.texture2D;
  @override
  int get sampleCount => 1;
  @override
  int get layerCount => 1;
  @override
  int get sliceCount => 1;
  @override
  int get bytesPerTexel => 4;
  @override
  bool get isValid => true;
  @override
  int getMipLevelSizeInBytes(int mipLevel) => width * height * 4;
  @override
  void overwrite(ByteData bytes, {int mipLevel = 0, int slice = 0}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakePass extends gpu.RenderPass {
  _FakePass(this._backend);
  final _FakeBackend _backend;
  @override
  void bindPipeline(gpu.RenderPipeline pipeline) =>
      _backend.boundPipelines.add(pipeline as _FakePipeline);
  @override
  void bindVertexBuffer(gpu.BufferView view, {int slot = 0}) {}
  @override
  void bindUniform(gpu.UniformSlot slot, gpu.BufferView view) {}
  @override
  void bindTexture(
    gpu.UniformSlot slot,
    gpu.Texture texture, {
    gpu.SamplerOptions? sampler,
  }) {}
  @override
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) {}
  @override
  void setCullMode(gpu.CullMode cullMode) {}
  @override
  void setPrimitiveType(gpu.PrimitiveType primitiveType) {}
  @override
  void draw(int vertexCount, {int instanceCount = 1}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeCommandBuffer extends gpu.CommandBuffer {
  _FakeCommandBuffer(this._backend);
  final _FakeBackend _backend;
  @override
  gpu.RenderPass createRenderPass(gpu.RenderTarget target) =>
      _FakePass(_backend);
  @override
  void submit({gpu.CompletionCallback? completionCallback}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeContext extends gpu.GpuContext {
  _FakeContext(this._backend);
  final _FakeBackend _backend;
  @override
  int get minimumUniformByteAlignment => 256;
  @override
  bool get doesSupportFramebufferRenderMipmap => false;
  @override
  gpu.DeviceBuffer createDeviceBufferWithCopy(ByteData data) =>
      _FakeBuffer(data.lengthInBytes);
  @override
  gpu.Texture createTexture(
    gpu.StorageMode storageMode,
    int width,
    int height, {
    gpu.PixelFormat format = gpu.PixelFormat.r8g8b8a8UNormInt,
    int sampleCount = 1,
    gpu.TextureType? textureType,
    bool enableRenderTargetUsage = true,
    bool enableShaderReadUsage = true,
    bool enableShaderWriteUsage = false,
    int mipLevelCount = 1,
    int layerCount = 1,
  }) {
    _backend.textureAllocations++;
    return _FakeTexture(format, width: width, height: height);
  }

  @override
  gpu.CommandBuffer createCommandBuffer() {
    _backend.commandBuffersCreated++;
    return _FakeCommandBuffer(_backend);
  }

  @override
  gpu.RenderPipeline createRenderPipeline(
    gpu.Shader vertexShader,
    gpu.Shader fragmentShader, {
    gpu.VertexLayout? vertexLayout,
  }) {
    final name = (fragmentShader as _FakeShader).name;
    _backend.createdFragments.add(name);
    return _FakePipeline(name);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHost extends gpu.GpuHost {
  @override
  gpu.GpuCapabilities get capabilities => const gpu.GpuCapabilities(
    textureToImage: false,
    imageToTexture: false,
    presentAsImage: false,
    compute: false,
  );
  @override
  void releaseTexture(gpu.Texture texture) {}
  @override
  void releaseBuffer(gpu.DeviceBuffer buffer) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeBackend extends gpu.GpuBackend {
  late final _FakeContext fakeContext = _FakeContext(this);
  final _FakeHost fakeHost = _FakeHost();
  final _FakeLibrary fakeLibrary = _FakeLibrary();

  bool pipelinesReady = false;
  int commandBuffersCreated = 0;
  int textureAllocations = 0;
  final List<String> createdFragments = [];
  final List<_FakePipeline> boundPipelines = [];

  void resetCounters() {
    commandBuffersCreated = 0;
    textureAllocations = 0;
    createdFragments.clear();
    boundPipelines.clear();
  }

  @override
  Future<void> initialize() async {}
  @override
  gpu.GpuContext get context => fakeContext;
  @override
  gpu.GpuHost get host => fakeHost;
  @override
  bool isPipelineReady(gpu.RenderPipeline pipeline) => pipelinesReady;
  @override
  Future<gpu.ShaderLibrary?> loadShaderLibraryAsync(String assetName) async =>
      fakeLibrary;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RecordingWriter implements TransientWriter {
  final List<Float32List> emplacedFloats = [];
  @override
  gpu.BufferView emplace(ByteData bytes) {
    final copy = Uint8List.fromList(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    if (copy.lengthInBytes % 4 == 0) {
      emplacedFloats.add(Float32List.view(copy.buffer));
    }
    return gpu.BufferView(
      _FakeBuffer(copy.lengthInBytes),
      offsetInBytes: 0,
      lengthInBytes: copy.lengthInBytes,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeBackend backend;

  setUpAll(() async {
    backend = _FakeBackend();
    gpu.installGpuBackend(backend);
    await loadBaseShaderLibrary();
    await Material.initializeStaticResources();
  });

  setUp(() {
    backend.pipelinesReady = false;
    backend.resetCounters();
  });

  tearDown(() {
    evictPipelinesForShaders({baseShaderLibrary['FullscreenVertex']!});
    // Reset module-global _starved after zero-budget slices.
    withPipelineBuildBudget(const Duration(seconds: 1), () {});
  });

  (RenderGraphContext, _RecordingWriter, gpu.Texture) makeContext({
    gpu.PixelFormat depthFormat = gpu.PixelFormat.r32g32b32a32Float,
  }) {
    final writer = _RecordingWriter();
    final sceneColor = _FakeTexture(gpu.PixelFormat.r16g16b16a16Float);
    final depth = _FakeTexture(depthFormat);
    final ctx = RenderGraphContext(
      transientsBuffer: writer,
      texturePool: TransientTexturePool(framesInFlight: 2),
      blackboard: Blackboard()
        ..set(kSceneColorBlackboardKey, sceneColor)
        ..set(kLinearDepthBlackboardKey, depth),
    );
    return (ctx, writer, sceneColor);
  }

  void expectNoGpuWork() {
    expect(backend.commandBuffersCreated, 0);
    expect(backend.textureAllocations, 0);
    expect(backend.boundPipelines, isEmpty);
  }

  test(
    'resolvePipelineOrDefer holds unready misses and cache hits until ready',
    () {
      final v = _FakeShader('CustomV');
      final f = _FakeShader('CustomF');
      addTearDown(() => evictPipelinesForShaders({v, f}));

      final start = deferredPipelineBuilds;
      gpu.RenderPipeline? p1, p2, p3;
      expect(
        withUnreadyPipelinesHeld(() => p1 = resolvePipelineOrDefer(v, f)),
        hasLength(1),
      );
      expect(p1, isNull);
      expect(deferredPipelineBuilds - start, 1);

      // Cache hit while still compiling stays held without rebuilding.
      expect(
        withUnreadyPipelinesHeld(() => p2 = resolvePipelineOrDefer(v, f)),
        hasLength(1),
      );
      expect(p2, isNull);
      expect(deferredPipelineBuilds - start, 2);
      expect(backend.createdFragments, ['CustomF']);

      backend.pipelinesReady = true;
      expect(
        withUnreadyPipelinesHeld(() => p3 = resolvePipelineOrDefer(v, f)),
        isEmpty,
      );
      expect(p3, isNotNull);
    },
  );

  test(
    'resolvePipelineOrDefer recovers from budget starvation across held slices',
    () {
      final v = _FakeShader('BudgetV');
      final f1 = _FakeShader('BudgetF1');
      final f2 = _FakeShader('BudgetF2');
      addTearDown(() => evictPipelinesForShaders({v, f1, f2}));
      backend.pipelinesReady = true;

      withPipelineBuildBudget(Duration.zero, () {
        expect(resolvePipelineOrDefer(v, f1), isNull);
        expect(resolvePipelineOrDefer(v, f2), isNull);
      });
      expect(deferredPipelineCount, 2);
      expect(backend.createdFragments, isEmpty);

      // Slice 1 builds f1 and holds it; slice 2 hits cache for f1 and marks
      // starved; slice 3 breaks starvation and starts f2 while holding both.
      backend.pipelinesReady = false;
      Set<gpu.RenderPipeline> runSlice() => withUnreadyPipelinesHeld(() {
        withPipelineBuildBudget(Duration.zero, () {
          resolvePipelineOrDefer(v, f1);
          resolvePipelineOrDefer(v, f2);
        });
      });

      expect(runSlice(), hasLength(1));
      expect(backend.createdFragments, ['BudgetF1']);
      expect(deferredPipelineCount, 1);

      expect(runSlice(), hasLength(1));
      expect(deferredPipelineCount, 1);

      expect(runSlice(), hasLength(2));
      expect(backend.createdFragments, ['BudgetF1', 'BudgetF2']);
      expect(deferredPipelineCount, 0);
    },
  );

  test(
    'SsrPass defers active pipelines without allocations and runs once ready',
    () {
      final (ctx, _, sceneColor) = makeContext();
      final svgfHistory = SvgfHistoryState();
      addTearDown(svgfHistory.dispose);
      final pass = SsrPass(
        dimensions: _kSize,
        settings: ScreenSpaceReflectionsSettings()
          ..enabled = true
          ..resolutionScale = 0.5
          ..temporalDenoise = true,
        projection: _kProjection,
        svgfState: svgfHistory,
        currentToPreviousViewProjection: Matrix4.identity(),
      );
      Material.getDefaultEnvironmentMap();
      evictPipelinesForShaders({baseShaderLibrary['FullscreenVertex']!});
      backend.resetCounters();

      expect(withUnreadyPipelinesHeld(() => pass.execute(ctx)), hasLength(6));
      expectNoGpuWork();
      expect(
        ctx.blackboard.get<gpu.Texture>(kSceneColorBlackboardKey),
        sceneColor,
      );

      backend.pipelinesReady = true;
      expect(withUnreadyPipelinesHeld(() => pass.execute(ctx)), isEmpty);
      expect(backend.commandBuffersCreated, greaterThan(0));
      expect(
        ctx.blackboard.get<gpu.Texture>(kSceneColorBlackboardKey),
        isNot(same(sceneColor)),
      );
    },
  );

  test(
    'SsaoPass, SsaoBlurPass (SVGF and bilateral), and SceneColorHistoryPass defer cleanly',
    () {
      final (ctxSvgf, _, _) = makeContext();
      final aoSvgfState = SvgfHistoryState();
      addTearDown(aoSvgfState.dispose);
      final gtao = AmbientOcclusionSettings()
        ..enabled = true
        ..method = AmbientOcclusionMethod.groundTruth
        ..halfResolution = true
        ..depthMipChain = true
        ..temporalDenoise = true;
      final ssao = SsaoPass(
        dimensions: _kSize,
        settings: gtao,
        projection: _kProjection,
      );
      final blurSvgf = SsaoBlurPass(
        dimensions: _kSize,
        settings: gtao,
        svgfState: aoSvgfState,
        currentToPreviousViewProjection: Matrix4.identity(),
        projection: _kProjection,
      );
      gpu.Texture? storedHistory;
      final history = SceneColorHistoryPass(
        current: null,
        store: (t) => storedHistory = t,
      );

      // Made ahead, so the skips below create no texture.
      final placeholder = Material.getWhitePlaceholderTexture();
      backend.resetCounters();

      final heldSvgf = withUnreadyPipelinesHeld(() {
        ssao.execute(ctxSvgf);
        blurSvgf.execute(ctxSvgf);
        history.execute(ctxSvgf);
      });
      expect(heldSvgf, hasLength(5));
      expectNoGpuWork();
      expect(
        ctxSvgf.blackboard.get<gpu.Texture>(kSsaoTextureBlackboardKey),
        same(placeholder),
      );
      expect(storedHistory, isNull);

      backend.pipelinesReady = true;
      final readySvgf = withUnreadyPipelinesHeld(() {
        ssao.execute(ctxSvgf);
        blurSvgf.execute(ctxSvgf);
        history.execute(ctxSvgf);
      });
      expect(readySvgf, isEmpty);
      expect(
        ctxSvgf.blackboard.get<gpu.Texture>(kSsaoTextureBlackboardKey),
        allOf(isNotNull, isNot(same(placeholder))),
      );
      expect(storedHistory, isNotNull);

      // Bilateral blur path.
      evictPipelinesForShaders({baseShaderLibrary['FullscreenVertex']!});
      backend.pipelinesReady = false;
      backend.resetCounters();
      final (ctxBi, _, _) = makeContext();
      final bi = AmbientOcclusionSettings()
        ..enabled = true
        ..method = AmbientOcclusionMethod.obscurance
        ..halfResolution = false
        ..depthMipChain = false
        ..temporalDenoise = false;
      final heldBi = withUnreadyPipelinesHeld(() {
        SsaoPass(
          dimensions: _kSize,
          settings: bi,
          projection: _kProjection,
        ).execute(ctxBi);
        SsaoBlurPass(dimensions: _kSize, settings: bi).execute(ctxBi);
      });
      expect(heldBi, hasLength(2));
      expectNoGpuWork();
      expect(
        ctxBi.blackboard.get<gpu.Texture>(kSsaoTextureBlackboardKey),
        same(placeholder),
      );
    },
  );

  test('a skipped ambient occlusion pass keeps the lit shader variant', () {
    final (ctx, _, _) = makeContext();
    final settings = AmbientOcclusionSettings()..enabled = true;
    void encode() {
      SsaoPass(
        dimensions: _kSize,
        settings: settings,
        projection: _kProjection,
      ).execute(ctx);
      SsaoBlurPass(dimensions: _kSize, settings: settings).execute(ctx);
    }

    // The occlusion bit of the lit variant the scene pass picks from the
    // frame's occlusion texture.
    int occlusionBit() =>
        Lighting(
          environmentMap: Material.getDefaultEnvironmentMap(),
          ssaoMap: ctx.blackboard.get<gpu.Texture>(kSsaoTextureBlackboardKey),
        ).lightingShaderFeatureBits &
        ShaderFeature3D.ambientOcclusion.bit;

    expect(withUnreadyPipelinesHeld(encode), isNotEmpty);
    final skipped = occlusionBit();

    backend.pipelinesReady = true;
    expect(withUnreadyPipelinesHeld(encode), isEmpty);
    expect(skipped, isNot(0));
    expect(skipped, occlusionBit());
  });

  test(
    'BloomPass skips while unready and ResolvePass clears bloom flag when missing',
    () {
      final (ctx, writer, _) = makeContext(
        depthFormat: gpu.PixelFormat.r32Float,
      );
      final bloom = BloomPass(
        dimensions: _kSize,
        settings: BloomSettings()..enabled = true,
      );
      final resolve = ResolvePass(
        outputColor: _FakeTexture(gpu.PixelFormat.r8g8b8a8UNormInt),
        exposure: 1.0,
        toneMappingMode: ToneMappingMode.agx,
        agxWhite: 16.29,
        agxContrast: 1.0,
        postProcess: PostProcessSettings()..bloom.enabled = true,
      );

      expect(withUnreadyPipelinesHeld(() => bloom.execute(ctx)), hasLength(3));
      expectNoGpuWork();
      expect(
        ctx.blackboard.get<gpu.Texture>(kBloomTextureBlackboardKey),
        isNull,
      );

      backend.pipelinesReady = true;
      resolve.execute(ctx);
      expect(writer.emplacedFloats.last[36], 0.0);

      withUnreadyPipelinesHeld(() => bloom.execute(ctx));
      expect(
        ctx.blackboard.get<gpu.Texture>(kBloomTextureBlackboardKey),
        isNotNull,
      );
      resolve.execute(ctx);
      expect(writer.emplacedFloats.last[36], 1.0);
    },
  );

  test(
    'DofPass, TaaPass, and AutoExposurePass defer without mutating state',
    () {
      final (ctx, _, sceneColor) = makeContext(
        depthFormat: gpu.PixelFormat.r32Float,
      );
      final dof = DofPass(
        settings: DepthOfField()..enabled = true,
        dimensions: _kSize,
        projection: _kProjection,
      );
      final taaState = TaaHistoryState();
      final taa = TaaPass(
        state: taaState,
        settings: TemporalAntiAliasingSettings(),
        dimensions: _kSize,
        currentToPreviousViewProjection: Matrix4.identity(),
        cameraPosition: Vector3.zero(),
        projection: _kProjection,
        currentJitterNdc: Vector2.zero(),
        previousJitterNdc: Vector2.zero(),
      );
      final aeSettings = AutoExposureSettings()
        ..enabled = true
        ..reset();
      final aeState = AutoExposureState();
      final ae = AutoExposurePass(state: aeState, settings: aeSettings);

      final held = withUnreadyPipelinesHeld(() {
        dof.execute(ctx);
        taa.execute(ctx);
        ae.execute(ctx);
      });
      expect(held, hasLength(9));
      expectNoGpuWork();
      expect(
        ctx.blackboard.get<gpu.Texture>(kSceneColorBlackboardKey),
        sceneColor,
      );
      expect(taaState.hasHistory, isFalse);
      expect(taaState.previousLinearDepth, isNull);
      expect(aeState.hasAdaptedFactor, isFalse);

      backend.pipelinesReady = true;
      final readyHeld = withUnreadyPipelinesHeld(() {
        dof.execute(ctx);
        taa.execute(ctx);
        ae.execute(ctx);
      });
      expect(readyHeld, isEmpty);
      expect(taaState.hasHistory, isTrue);
      expect(aeState.hasAdaptedFactor, isTrue);
      expect(
        ctx.blackboard.get<gpu.Texture>(kAutoExposureFactorBlackboardKey),
        isNotNull,
      );
      expect(aeSettings.takeResetRequest(), isFalse);
    },
  );
}
