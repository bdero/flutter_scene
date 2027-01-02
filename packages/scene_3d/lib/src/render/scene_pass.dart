import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_3d/src/depth_conflicts.dart' show DepthConflictIds;
import 'package:scene_3d/src/render/viewport_camera.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/canvas_world_encoding.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/fog.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/environment.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/render/punctual_lights.dart';
import 'package:scene_3d/src/material/blend_state.dart';
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/shader_chunks.dart';
import 'package:scene_3d/src/render/depth_prepass.dart';
import 'package:scene_3d/src/render/display_referred_pass.dart';
import 'package:scene_3d/src/render/irradiance_field.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/render_layers.dart';
import 'package:scene_3d/src/render/render_profile.dart';
import 'package:scene_3d/src/render/render_stats.dart';
import 'package:scene_3d/src/render/debug_view.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/wireframe_overlay.dart';
import 'package:scene_3d/src/render/shadow_atlas_layout.dart';
import 'package:scene_3d/src/render/shadow_pass.dart';
import 'package:scene_3d/src/render/sh_composite.dart';
import 'package:scene_3d/src/render/skybox_encoder.dart';
import 'package:scene_3d/src/render/ssao_pass.dart';
import 'package:scene_3d/src/scene_encoder.dart';
import 'package:scene_3d/src/skybox.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key for the current scene-color texture.
///
/// [ScenePass] publishes the linear HDR scene color here. Post-processing
/// passes read it and republish their own output, so the resolve pass
/// reads whatever the last pass produced.
const String kSceneColorBlackboardKey = 'scene_color';

const int _maxTransmissionFilterBands = 8;
bool _reportedSceneColorPassCap = false;

/// Number of half-resolution rough-transmission bands for a viewport.
int transmissionFilterBandCount(int width, int height) {
  var size = math.min(width, height);
  var bands = 0;
  while (size >= 2 && bands < _maxTransmissionFilterBands) {
    bands++;
    size >>= 1;
  }
  return bands;
}

/// Horizontal pixel offset of a rough-transmission atlas band.
int transmissionFilterBandOffset(int width, int level) {
  assert(level >= 1);
  final divisor = 1 << (level - 1);
  return width - (width + divisor - 1) ~/ divisor;
}

/// Draws the scene's render items (opaque, then depth-sorted
/// translucent) into a floating-point HDR color target, publishing it on
/// the render-graph blackboard for the resolve pass to read. If a
/// [ShadowPass] ran earlier this frame its shadow map is picked up from
/// the blackboard and threaded into the per-draw [Lighting].
class ScenePass extends RenderGraphPass {
  // Whether this renders a screen view's camera, for [MeshDrawSelector]s.
  final bool _primaryView;

  static final RenderProfileAccumulator _profile = RenderProfileAccumulator();

  ScenePass({
    required Camera camera,
    required RenderScene renderScene,
    required Size2D dimensions,
    required EnvironmentMap environmentMap,
    EnvironmentMap? environmentMapB,
    double environmentBlend = 0.0,
    required double environmentIntensity,
    Matrix3? environmentTransform,
    Skybox? skybox,
    required bool enableMsaa,
    DirectionalLight? directionalLight,
    Vector3? directionalLightDirection,
    PunctualLighting punctualLighting = const PunctualLighting.empty(),
    List<ShadowCascade> cascades = const [],
    double specularOcclusionMode = 0.0,
    double ssaoDirectLightAffect = 0.0,
    double ssaoMultiBounce = 0.0,
    bool ssaoBentNormals = false,
    bool ssaoContactShadows = false,
    bool ssaoIndirectLight = false,
    IrradianceFieldBinding? irradianceField,
    int layerMask = kRenderLayerAll,
    Fog? fog,
    bool captureOpaqueColor = false,
    bool displayReferredLayer = false,
    gpu.PixelFormat? displayReferredFormat,
    bool orderIndependentLayer = false,
    int maxCaptureBatches = maxSceneColorCaptureBatches,
    bool bindSceneDepth = false,
    double time = 0.0,
    List<Plane> cullingPlanes = const [],
    Frustum? cullingFrustum,
    bool includeOffscreen = false,
    bool suppressPlanarReflections = false,
    Matrix4? cameraTransform,
    Matrix4? displayReferredCameraTransform,
    DebugViewFrame? debugView,
    bool primaryView = false,
    bool holdShadowVariant = false,
    bool hasColoredShadowTransmission = false,
    List<Vector3>? hemisphereSh,
    Set<Node>? excludeNodes,
    Vector4? clearColor,
    gpu.Texture? outputTarget,
    gpu.Texture? externalDepth,
    bool loadExternalDepth = false,
    bool disableDepth = false,
    bool isSubScene = false,
  }) : _debugView = debugView,
       _holdShadowVariant = holdShadowVariant,
       _hasColoredShadowTransmission = hasColoredShadowTransmission,
       _primaryView = primaryView,
       _hemisphereSh = hemisphereSh,
       _excludeNodes = excludeNodes,
       _clearColor = clearColor,
       _outputTarget = outputTarget,
       _externalDepth = externalDepth,
       _loadExternalDepth = loadExternalDepth,
       _disableDepth = disableDepth,
       _isSubScene = isSubScene,
       _cullingFrustum = cullingFrustum,
       _captureOpaqueColor = captureOpaqueColor,
       _displayReferredLayer = displayReferredLayer,
       _displayReferredFormat = displayReferredFormat,
       _orderIndependentLayer = orderIndependentLayer,
       _maxCaptureBatches = maxCaptureBatches,
       _suppressPlanarReflections = suppressPlanarReflections,
       _bindSceneDepth = bindSceneDepth,
       _time = time,
       _camera = camera,
       _cameraTransform = cameraTransform,
       _displayReferredCameraTransform = displayReferredCameraTransform,
       _layerMask = layerMask,
       _renderScene = renderScene,
       _dimensions = dimensions,
       _environmentMap = environmentMap,
       _environmentMapB = environmentMapB,
       _environmentBlend = environmentBlend,
       _environmentIntensity = environmentIntensity,
       _environmentTransform = environmentTransform,
       _skybox = skybox,
       _enableMsaa = enableMsaa,
       _directionalLight = directionalLight,
       _directionalLightDirection = directionalLightDirection,
       _punctualLighting = punctualLighting,
       _cascades = cascades,
       _specularOcclusionMode = specularOcclusionMode,
       _ssaoDirectLightAffect = ssaoDirectLightAffect,
       _ssaoMultiBounce = ssaoMultiBounce,
       _ssaoBentNormals = ssaoBentNormals,
       _ssaoContactShadows = ssaoContactShadows,
       _ssaoIndirectLight = ssaoIndirectLight,
       _irradianceField = irradianceField,
       _fog = fog,
       _cullingPlanes = cullingPlanes,
       _includeOffscreen = includeOffscreen;

  final Camera _camera;
  final Matrix4? _cameraTransform;

  // The unjittered transform the display-referred layer draws with under TAA;
  // null when there is no jitter to undo.
  final Matrix4? _displayReferredCameraTransform;
  final RenderScene _renderScene;
  // The frame's surface debug view state, or null when none is active.
  final DebugViewFrame? _debugView;
  final Size2D _dimensions;
  final EnvironmentMap _environmentMap;
  final EnvironmentMap? _environmentMapB;
  final double _environmentBlend;
  final double _environmentIntensity;
  final Matrix3? _environmentTransform;
  final Skybox? _skybox;
  final bool _enableMsaa;
  final DirectionalLight? _directionalLight;
  final Vector3? _directionalLightDirection;
  final List<Vector3>? _hemisphereSh;
  final Set<Node>? _excludeNodes;
  final Vector4? _clearColor;
  final gpu.Texture? _outputTarget;
  final gpu.Texture? _externalDepth;
  final bool _loadExternalDepth;
  final bool _disableDepth;
  final bool _isSubScene;
  final PunctualLighting _punctualLighting;
  final int _layerMask;
  final List<ShadowCascade> _cascades;
  // The sun's shadow is paused; see shadowMapForShading.
  final bool _holdShadowVariant;
  final bool _hasColoredShadowTransmission;
  final double _specularOcclusionMode;
  final double _ssaoDirectLightAffect;
  final double _ssaoMultiBounce;
  final bool _ssaoBentNormals;
  final bool _ssaoContactShadows;
  final bool _ssaoIndirectLight;
  final IrradianceFieldBinding? _irradianceField;
  final Fog? _fog;

  // Material scene inputs (see Material.sceneInputs): whether to capture
  // accumulated scene color, whether to hand materials the prepass linear
  // depth, and the engine time for material animation.
  final bool _captureOpaqueColor;

  // The scene holds a display-referred surface, so depth must survive the
  // scene's own passes and the extra layer is drawn after them.
  final bool _displayReferredLayer;

  // Whether the scene holds `MaterialBlending.orderIndependent` surfaces,
  // which draw into a layer of their own that is then laid over the scene.
  final bool _orderIndependentLayer;

  @override
  List<String> get shaderChunks =>
      _orderIndependentLayer ? const [ShaderChunk.transparency] : const [];

  // The display chain's color format, which the layer matches so the
  // composite blends two identically encoded images. The swapchain's own
  // default format is not necessarily creatable offscreen.
  final gpu.PixelFormat? _displayReferredFormat;

  // Overlap-safe capture batches this frame may open before the remaining
  // readers share the final snapshot. See Scene.sceneColorCaptureBatches.
  final int _maxCaptureBatches;
  final bool _bindSceneDepth;
  final bool _suppressPlanarReflections;
  final double _time;
  final List<Plane> _cullingPlanes;
  // Replaces the camera's frustum for culling when set (a view group's
  // combined frustum).
  final Frustum? _cullingFrustum;
  final bool _includeOffscreen;

  static const gpu.PixelFormat _hdrFormat = gpu.PixelFormat.r16g16b16a16Float;

  static EnvironmentMap? _cachedEmptyEnvironment;
  static final List<Vector3> _scaledHemiScratch = List<Vector3>.generate(
    4,
    (_) => Vector3.zero(),
    growable: false,
  );

  /// Scales a 4-coefficient hemisphere SH list by `1 / envIntensity` into
  /// [_scaledHemiScratch].
  static List<Vector3> _scaleHemisphereSh(
    List<Vector3> hemiSh,
    double envIntensity,
  ) {
    final inv = 1.0 / envIntensity;
    final count = hemiSh.length < _scaledHemiScratch.length
        ? hemiSh.length
        : _scaledHemiScratch.length;
    for (var i = 0; i < count; i++) {
      final src = hemiSh[i];
      _scaledHemiScratch[i].setValues(src.x * inv, src.y * inv, src.z * inv);
    }
    return _scaledHemiScratch;
  }

  /// Exposes [_scaleHemisphereSh] for CPU regression tests.
  @visibleForTesting
  static List<Vector3> scaleHemisphereShForTesting(
    List<Vector3> hemiSh,
    double envIntensity,
  ) => _scaleHemisphereSh(hemiSh, envIntensity);

  @override
  String get name => 'ScenePass';

  /// Whether draws in this pass suppress planar reflection sampling (the
  /// pass is itself a planar capture, which must not recurse).
  @visibleForTesting
  bool get debugSuppressesPlanarReflections => _suppressPlanarReflections;

  /// The node-layer mask this pass draws.
  @visibleForTesting
  int get debugLayerMask => _layerMask;

  /// Whether this pass renders with 4x MSAA.
  @visibleForTesting
  bool get debugEnableMsaa => _enableMsaa;

  @override
  void execute(RenderGraphContext context) {
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    _conflictIds = _renderDepthConflictIds(context);

    final capture = _captureOpaqueColor;
    // With MSAA the color targets are resolve destinations with no depth
    // attachment; without it they carry the scene depth, whose ring differs
    // between the captured and transient cases. Each setup keeps its own
    // pooled texture (see TransientTextureDescriptor.attachmentKey).
    final attachmentKey = _enableMsaa
        ? 'resolve'
        : capture || _displayReferredLayer || _orderIndependentLayer
        ? 'depth_stored'
        : 'depth_transient';
    final colorFormat = _outputTarget?.format ?? _hdrFormat;
    final hdrColor =
        _outputTarget ??
        context.texturePool.acquire(
          TransientTextureDescriptor.color(
            width: width,
            height: height,
            format: _hdrFormat,
            debugName: 'hdr_scene_color',
            attachmentKey: attachmentKey,
          ),
        );
    // Depth must outlive the render pass that wrote it whenever a later pass
    // re-attaches it: a capture splits the scene across passes, and the
    // display-referred layer draws in a pass of its own. Tile-transient
    // storage does not survive that, so those cases take device memory.
    // Shader-read usage is a separate question and only the capture path
    // samples it.
    final keepDepth =
        capture || _displayReferredLayer || _orderIndependentLayer;
    final subPrefix = _isSubScene ? 'sub_' : '';
    final gpu.Texture? depth = _disableDepth
        ? null
        : (_externalDepth ??
              context.texturePool.acquire(
                TransientTextureDescriptor(
                  width: width,
                  height: height,
                  format: depthRasterOf(_camera).depthStencilFormat,
                  sampleCount: _enableMsaa ? 4 : 1,
                  storageMode: keepDepth
                      ? gpu.StorageMode.devicePrivate
                      : gpu.StorageMode.deviceTransient,
                  enableShaderReadUsage: capture,
                  debugName: '${subPrefix}scene_depth',
                ),
              ));
    // Screen-reading translucent batches alternate between these targets so
    // each batch can sample the fully composed color behind it.
    final alternateColor = capture
        ? (_isSubScene
              ? context.texturePool.acquireScoped(
                  TransientTextureDescriptor.color(
                    width: width,
                    height: height,
                    format: colorFormat,
                    debugName: 'sub_alternate_scene_color',
                    attachmentKey: attachmentKey,
                  ),
                )
              : context.texturePool.acquire(
                  TransientTextureDescriptor.color(
                    width: width,
                    height: height,
                    format: colorFormat,
                    debugName: 'alternate_scene_color',
                    attachmentKey: attachmentKey,
                  ),
                ))
        : null;
    // Split passes seed this attachment from resolved scene color instead of
    // relying on multisample contents surviving between render passes.
    gpu.Texture? msaaColor;
    if (_enableMsaa) {
      msaaColor = context.texturePool.acquire(
        TransientTextureDescriptor(
          width: width,
          height: height,
          format: colorFormat,
          sampleCount: 4,
          storageMode: gpu.StorageMode.deviceTransient,
          enableShaderReadUsage: false,
          debugName: '${subPrefix}hdr_scene_color_msaa',
        ),
      );
    }

    final colorAttachment = gpu.ColorAttachment(
      texture: msaaColor ?? hdrColor,
      clearValue: _clearColor,
    );
    if (_enableMsaa) {
      colorAttachment.texture = msaaColor!;
      colorAttachment.resolveTexture = hdrColor;
      colorAttachment.storeAction = gpu.StoreAction.multisampleResolve;
    }
    final target = gpu.RenderTarget.singleColor(
      colorAttachment,
      depthStencilAttachment: depth == null
          ? null
          : gpu.DepthStencilAttachment(
              texture: depth,
              depthLoadAction: _loadExternalDepth
                  ? gpu.LoadAction.load
                  : gpu.LoadAction.clear,
              depthClearValue: depthRasterOf(_camera).clearDepth,
              depthStoreAction: keepDepth || _externalDepth != null
                  ? gpu.StoreAction.store
                  : gpu.StoreAction.dontCare,
            ),
    );

    final shadowAtlasTexture = context.blackboard.get<gpu.Texture>(
      kShadowMapBlackboardKey,
    );
    final ssaoMap = context.blackboard.get<gpu.Texture>(
      kSsaoTextureBlackboardKey,
    );
    // During an environment cross-fade or when a hemisphere light is active,
    // compose the 9x2 diffuse-SH strip so the lit shader reads everything
    // through the single sh_coefficients sampler. Without either, the
    // primary's own 9x1 texture is bound directly with zero extra pass.
    final envB = _environmentMapB;
    final hemiSh = _hemisphereSh;
    var effectiveEnvMap = _environmentMap;
    var effectiveEnvIntensity = _environmentIntensity;
    gpu.Texture? shComposite;
    if (envB != null || hemiSh != null) {
      shComposite = context.texturePool.acquire(
        TransientTextureDescriptor.color(
          width: 9,
          height: 2,
          format: gpu.PixelFormat.r16g16b16a16Float,
          debugName: '${subPrefix}sh_composite',
        ),
      );
      List<Vector3>? scaledHemi = hemiSh;
      var envScale = 1.0;
      if (hemiSh != null) {
        if (effectiveEnvIntensity > 1e-4) {
          scaledHemi = _scaleHemisphereSh(hemiSh, effectiveEnvIntensity);
        } else {
          // Environment intensity is zero; keep specular black and evaluate
          // only the hemisphere SH at unit scale.
          effectiveEnvMap = _cachedEmptyEnvironment ??= EnvironmentMap.empty();
          effectiveEnvIntensity = 1.0;
          envScale = 0.0;
        }
      }
      encodeShComposite(
        shComposite,
        _environmentMap.diffuseShTexture,
        (envB ?? _environmentMap).diffuseShTexture,
        transientsBuffer: context.transientsBuffer,
        hemisphereSh: scaledHemi,
        environmentScale: envScale,
      );
    }
    final camera = _camera;
    final cameraForward = camera.forward.normalized();
    final cameraRight = cameraForward.cross(camera.up)..normalize();
    final cameraUp = cameraRight.cross(cameraForward)..normalize();
    final projection = ProjectionParams.of(camera.projection, _dimensions);
    // Froxel clustering for this view; its data texture rides the per-object
    // index sampler slot.
    final froxels = _punctualLighting.internalBuffer?.buildFroxels(
      cameraPosition: camera.position,
      forward: cameraForward,
      right: cameraRight,
      up: cameraUp,
      projection: projection,
    );
    final lighting = Lighting(
      environmentMap: effectiveEnvMap,
      environmentMapB: _environmentMapB,
      diffuseShTexture: shComposite,
      irradianceField: _irradianceField,
      environmentBlend: _environmentBlend,
      environmentIntensity: effectiveEnvIntensity,
      environmentTransform: _environmentTransform,
      directionalLight: _directionalLight,
      directionalLightDirection: _directionalLightDirection,
      punctualParamsTexture: _punctualLighting.paramsTexture,
      punctualIndexTexture: froxels?.texture ?? _punctualLighting.indexTexture,
      punctualParamsCount: _punctualLighting.paramsCount,
      punctualIndexWidth: froxels?.width ?? _punctualLighting.indexWidth,
      punctualIndexHeight: froxels?.height ?? _punctualLighting.indexHeight,
      froxels: froxels,
      // Spot and point shadows share the atlas, so only sample them when it
      // was produced.
      spotShadowCount: shadowAtlasTexture == null
          ? 0
          : _punctualLighting.spotShadowCount,
      pointShadowTileCount: shadowAtlasTexture == null
          ? 0
          : _punctualLighting.pointShadowTileCount,
      rectAreaLightCount: _punctualLighting.rectAreaLightCount,
      shadowMap: shadowMapForShading(
        shadowAtlasTexture,
        holdShadowVariant: _holdShadowVariant,
      ),
      shadowAtlas: shadowAtlasTexture == null
          ? null
          : context.blackboard.get<ShadowAtlasLayout>(
              kShadowAtlasLayoutBlackboardKey,
            ),
      cascades: shadowAtlasTexture == null ? const [] : _cascades,
      hasColoredShadowTransmission:
          shadowAtlasTexture != null && _hasColoredShadowTransmission,
      ssaoMap: ssaoMap,
      specularOcclusionMode: ssaoMap == null ? 0.0 : _specularOcclusionMode,
      ssaoDirectLightAffect: ssaoMap == null ? 0.0 : _ssaoDirectLightAffect,
      ssaoMultiBounce: ssaoMap == null ? 0.0 : _ssaoMultiBounce,
      ssaoBentNormals: ssaoMap != null && _ssaoBentNormals,
      ssaoContactShadows: ssaoMap != null && _ssaoContactShadows,
      ssaoIndirectLight: ssaoMap != null && _ssaoIndirectLight,
      viewportSize: _dimensions,
      fog: _fog,
      sceneDepthLinear: _bindSceneDepth
          ? context.blackboard.get<gpu.Texture>(kLinearDepthBlackboardKey)
          : null,
      cameraPosition: camera.position,
      cameraForward: cameraForward,
      cameraRight: cameraRight,
      cameraUp: cameraUp,
      projectionScaleX: projection.scaleX,
      projectionScaleY: projection.scaleY,
      projectionOffsetX: projection.offsetX,
      projectionOffsetY: projection.offsetY,
      orthographic: projection.orthographic,
      time: _time,
      planarReflectionsSuppressed: _suppressPlanarReflections,
      surfaceDebugViews: _debugView?.drawsSurfaceViews ?? false,
    );
    // TODO(lighting-features-passes): skip the occlusion pass and irradiance
    // field updates for a compiled-out feature, whose output nothing reads.
    debugWarnCompiledOutLightingFeatures(
      lighting.usedLightingFeatures,
      compiledOutLightingFeatures,
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(target);

    // Draw the background first, behind the geometry. It writes no depth, so
    // the opaque phase (depth-tested against the cleared far value) draws
    // over it; the encoder constructor below re-asserts the opaque state.
    final skybox = _skybox;
    if (skybox != null) {
      encodeSkybox(
        renderPass,
        context.transientsBuffer,
        skybox,
        _environmentMap,
        _environmentIntensity,
        _environmentTransform,
        _camera,
        _dimensions,
        environmentMapB: _environmentMapB,
        environmentBlend: _environmentBlend,
      );
    }

    final encoder = SceneEncoder(
      renderPass,
      context.transientsBuffer,
      _camera,
      _dimensions,
      lighting,
      _layerMask,
      _cullingPlanes,
      !_includeOffscreen,
      cameraTransform: _cameraTransform,
      displayReferredCameraTransform: _displayReferredCameraTransform,
      debugView: _debugView,
      primaryView: _primaryView,
      cullingFrustum: _cullingFrustum,
      orderIndependentLayer: _orderIndependentLayer && depth != null,
    );
    final excluded = _excludeNodes;
    void submitItem(RenderItem item) {
      if (excluded != null && isNodeExcluded(item.sourceNode, excluded)) {
        return;
      }
      encoder.submit(item);
    }

    final cullWatch = profileRendering ? (Stopwatch()..start()) : null;
    if (_includeOffscreen) {
      for (final item
          in excluded == null ? _renderScene.items : _renderScene.sourceItems) {
        submitItem(item);
      }
    } else {
      final rejected = _renderScene.cull(
        encoder.frustum,
        excluded == null ? encoder.submit : submitItem,
        additionalPlanes: _cullingPlanes,
        // Leaving a node out means drawing its batch mates without it.
        sourceItems: excluded != null,
      );
      // A rejected subtree never reaches `encoder.submit`, so nothing else
      // counts the items in it.
      activeRenderCounters.submitted += rejected;
      activeRenderCounters.culled += rejected;
    }
    cullWatch?.stop();

    if (!capture || !encoder.hasPendingSceneColorReaders) {
      final flushWatch = profileRendering ? (Stopwatch()..start()) : null;
      encoder.flushOpaque();
      _encodeCanvasCutout(renderPass, context, encoder);
      _interleaveCanvasWorld(
        encoder,
        context,
        encoder.cameraTransform,
        sceneReferred: true,
      );
      encoder.flushTranslucent();
      encoder.flushInterleaved(renderPass);
      _encodeDebugOverlays(renderPass, context.transientsBuffer, encoder);
      flushWatch?.stop();
      if (profileRendering) {
        _recordProfile(
          cullWatch!.elapsedMicroseconds,
          flushWatch!.elapsedMicroseconds,
        );
      }
      context.finishCommandBuffer(commandBuffer);
      if (depth != null) {
        _encodeOrderIndependentLayer(context, encoder, depth, hdrColor);
        _encodeDisplayReferredLayer(context, encoder, depth, width, height);
      }
      // Kick the GPU on shadow/prepass/scene work while CPU encodes post-process.
      context.flushCommandBuffer();
      if (_isSubScene && alternateColor != null) {
        context.texturePool.releaseScoped(alternateColor);
      }
      if (ssaoMap != null) context.texturePool.releaseScoped(ssaoMap);
      context.blackboard.set(kSceneColorBlackboardKey, hdrColor);
      return;
    }

    final flushWatch = profileRendering ? (Stopwatch()..start()) : null;
    // Finish opaque draws and the backmost ordinary translucent run in the
    // initial target. Later screen-reading batches alternate targets. Readers
    // with disjoint projected bounds share a capture, while overlapping
    // readers get the accumulated color produced by the preceding batch.
    encoder.flushOpaque();
    _encodeCanvasCutout(renderPass, context, encoder);
    _interleaveCanvasWorld(
      encoder,
      context,
      encoder.cameraTransform,
      sceneReferred: true,
    );
    if (encoder.hasPendingTranslucent &&
        !encoder.nextTranslucentBatchReadsSceneColor) {
      encoder.flushNextTranslucentBatch();
    }
    if (!encoder.hasPendingTranslucent) {
      encoder.flushInterleaved(renderPass);
      _encodeDebugOverlays(renderPass, context.transientsBuffer, encoder);
    }
    context.finishCommandBuffer(commandBuffer);

    var currentColor = hdrColor;
    var nextColor = alternateColor!;
    gpu.Texture? transmissionAtlas;
    List<gpu.Texture>? transmissionMips;
    var captureBatch = 0;
    while (encoder.hasPendingTranslucent) {
      assert(encoder.nextTranslucentBatchReadsSceneColor);
      final shareFinalSnapshot =
          captureBatch == _maxCaptureBatches - 1 &&
          encoder.pendingSceneColorReaderCount > 1;
      // A cap the scene chose is not worth a warning; the built-in maximum is.
      if (shareFinalSnapshot &&
          _maxCaptureBatches == maxSceneColorCaptureBatches &&
          !_reportedSceneColorPassCap) {
        _reportedSceneColorPassCap = true;
        debugPrint(
          'Scene color readers exceeded $maxSceneColorCaptureBatches '
          'overlap-safe batches. Remaining layers share the final snapshot.',
        );
      }
      lighting.opaqueSceneColor = currentColor;
      lighting.filteredSceneColor = null;
      lighting.transmissionFilterBandCount = 0;
      final readsFilteredSceneColor = shareFinalSnapshot
          ? encoder.pendingTranslucentReadsFilteredSceneColor
          : encoder.nextSceneColorBatchReadsFilteredSceneColor;
      if (readsFilteredSceneColor) {
        final bands = transmissionFilterBandCount(width, height);
        if (bands > 0) {
          transmissionAtlas ??= context.texturePool.acquireScoped(
            TransientTextureDescriptor.color(
              width: width,
              height: math.max(1, height >> 1),
              format: _hdrFormat,
              debugName: 'filtered_scene_color',
            ),
          );
          transmissionMips ??= <gpu.Texture>[
            for (var level = 1; level <= bands; level++)
              context.texturePool.acquireScoped(
                TransientTextureDescriptor.color(
                  width: math.max(1, width >> level),
                  height: math.max(1, height >> level),
                  format: _hdrFormat,
                  debugName: 'transmission_filter_$level',
                ),
              ),
          ];
          _encodeTransmissionFilter(
            context,
            currentColor,
            transmissionAtlas,
            transmissionMips,
          );
          lighting.filteredSceneColor = transmissionAtlas;
          lighting.transmissionFilterBandCount = bands;
        }
      }

      final attachment = gpu.ColorAttachment(
        texture: _enableMsaa ? msaaColor! : nextColor,
      );
      if (_enableMsaa) {
        attachment.resolveTexture = nextColor;
        attachment.storeAction = gpu.StoreAction.multisampleResolve;
      }
      final translucentTarget = gpu.RenderTarget.singleColor(
        attachment,
        depthStencilAttachment: depth == null
            ? null
            : gpu.DepthStencilAttachment(
                texture: depth,
                depthLoadAction: gpu.LoadAction.load,
                depthStoreAction: gpu.StoreAction.store,
                depthClearValue: depthRasterOf(_camera).clearDepth,
              ),
      );
      final translucentCommands = context.beginCommandBuffer();
      final translucentPass = translucentCommands.createRenderPass(
        translucentTarget,
      );
      _encodeCopy(translucentPass, currentColor);
      if (shareFinalSnapshot) {
        // TODO(transmission-batching): replace the shared tail with a bounded
        // per-pixel resolve that preserves every overlapping layer.
        encoder.flushTranslucent(translucentPass: translucentPass);
      } else {
        encoder.flushNextSceneColorBatch(translucentPass: translucentPass);
      }
      if (!encoder.hasPendingTranslucent) {
        encoder.flushInterleaved(translucentPass);
        _encodeDebugOverlays(
          translucentPass,
          context.transientsBuffer,
          encoder,
        );
      }
      context.finishCommandBuffer(translucentCommands);

      final completedColor = nextColor;
      nextColor = currentColor;
      currentColor = completedColor;
      captureBatch++;
    }

    if (transmissionMips != null) {
      for (final mip in transmissionMips) {
        context.texturePool.releaseScoped(mip);
      }
    }
    if (transmissionAtlas != null) {
      context.texturePool.releaseScoped(transmissionAtlas);
    }

    // When rendering into a caller-supplied outputTarget (e.g. drawLitScene)
    // and an odd number of screen-reading translucent batches left the final
    // image on alternateColor, copy it back so the caller sees all layers.
    final explicitOutput = _outputTarget;
    if (explicitOutput != null && !identical(currentColor, explicitOutput)) {
      final copyTarget = gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: explicitOutput),
      );
      final copyCommands = context.beginCommandBuffer();
      final copyPass = copyCommands.createRenderPass(copyTarget);
      _encodeCopy(copyPass, currentColor);
      context.finishCommandBuffer(copyCommands);
      currentColor = explicitOutput;
    }
    if (_isSubScene) {
      context.texturePool.releaseScoped(alternateColor);
    }

    if (depth != null) {
      _encodeOrderIndependentLayer(context, encoder, depth, currentColor);
      _encodeDisplayReferredLayer(context, encoder, depth, width, height);
    }
    // Kick the GPU on shadow/prepass/scene work while CPU encodes post-process.
    context.flushCommandBuffer();
    if (ssaoMap != null) context.texturePool.releaseScoped(ssaoMap);
    context.blackboard.set(kSceneColorBlackboardKey, currentColor);
    flushWatch?.stop();
    if (profileRendering) {
      _recordProfile(
        cullWatch?.elapsedMicroseconds ?? 0,
        flushWatch?.elapsedMicroseconds ?? 0,
      );
    }
  }

  // Draws the scene-referred cut out world canvas layers into [pass] among
  // the opaque surfaces, after the opaque flush and before translucency,
  // which then sees their depth.
  void _encodeCanvasCutout(
    gpu.RenderPass pass,
    RenderGraphContext context,
    SceneEncoder encoder,
  ) {
    if (_encodeCanvasWorld(
      pass,
      context,
      encoder.cameraTransform,
      sceneReferred: true,
      cutout: true,
    )) {
      encoder.invalidateBoundState();
    }
  }

  // Places the blended world canvas layers of one color contract among
  // [encoder]'s next translucent or display-referred draws by depth, drawn
  // through [viewProjection]. Its flushInterleaved draws the rest.
  void _interleaveCanvasWorld(
    SceneEncoder encoder,
    RenderGraphContext context,
    Matrix4 viewProjection, {
    required bool sceneReferred,
  }) {
    final layers = CanvasWorldLayers(
      renderScene: _renderScene,
      camera: _camera,
      viewProjection: viewProjection,
      targetSize: _dimensions,
      uniforms: context.transientsBuffer,
      sceneReferred: sceneReferred,
      cutout: false,
    );
    if (layers.length == 0) return;
    encoder.interleave(layers.depths, layers.encode);
  }

  // Draws the world canvas layers of one color contract into [pass] through
  // [viewProjection], blended ones unless [cutout] is set. Returns whether
  // any drew.
  bool _encodeCanvasWorld(
    gpu.RenderPass pass,
    RenderGraphContext context,
    Matrix4 viewProjection, {
    required bool sceneReferred,
    bool cutout = false,
  }) => encodeCanvasWorld(
    pass,
    renderScene: _renderScene,
    camera: _camera,
    viewProjection: viewProjection,
    targetSize: _dimensions,
    uniforms: context.transientsBuffer,
    sceneReferred: sceneReferred,
    cutout: cutout,
  );

  // Draws the order-independent surfaces twice, each time into a target of
  // its own sharing the scene's depth, then lays the layer the two make over
  // [color]. The first draw sums premultiplied color and alpha, and the
  // second multiplies up how much of what is behind still shows. One target
  // cannot hold both, since a backend applies one blend to every attachment
  // of a pass (or has only one), and the two need different blends.
  void _encodeOrderIndependentLayer(
    RenderGraphContext context,
    SceneEncoder encoder,
    gpu.Texture depth,
    gpu.Texture color,
  ) {
    if (!encoder.hasOrderIndependent) return;
    final accumulation = _drawOrderIndependent(
      context,
      encoder,
      depth,
      'oit_accumulation',
      gpu.PixelFormat.r16g16b16a16Float,
      Vector4.zero(),
      MaterialBlendState.accumulate,
      last: false,
    );
    final revealage = _drawOrderIndependent(
      context,
      encoder,
      depth,
      'oit_revealage',
      gpu.PixelFormat.r8g8b8a8UNormInt,
      Vector4(1, 1, 1, 1),
      MaterialBlendState.reveal,
      last: true,
    );

    final commands = context.beginCommandBuffer();
    final pass = commands.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: color, loadAction: gpu.LoadAction.load),
      ),
    );
    final shader = baseShaderLibrary['OitCompositeFragment']!;
    pass.bindPipeline(resolvePipeline(_copyVertexShader, shader));
    pass.setDepthWriteEnable(false);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    pass.setCullMode(gpu.CullMode.none);
    pass.setColorBlendEnable(true);
    applyMaterialBlendState(pass, MaterialBlendState.premultiplied);
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(shader.cachedUniformSlot('accumulation'), accumulation);
    pass.bindTexture(shader.cachedUniformSlot('revealage'), revealage);
    drawCompat(pass, 6);
    context.finishCommandBuffer(commands);
  }

  // One of the order-independent layer's two draws, into a [format] target
  // cleared to [clear] and blended with [blend]. Returns the target.
  gpu.Texture _drawOrderIndependent(
    RenderGraphContext context,
    SceneEncoder encoder,
    gpu.Texture depth,
    String name,
    gpu.PixelFormat format,
    Vector4 clear,
    MaterialBlendState blend, {
    required bool last,
  }) {
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    final layer = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: format,
        debugName: name,
      ),
    );
    // The depth attachment carries the scene's sample count, so the color
    // beside it must match and resolve down, as the scene targets do.
    gpu.Texture? msaaLayer;
    if (_enableMsaa) {
      msaaLayer = context.texturePool.acquire(
        TransientTextureDescriptor(
          width: width,
          height: height,
          format: format,
          sampleCount: 4,
          storageMode: gpu.StorageMode.deviceTransient,
          enableShaderReadUsage: false,
          debugName: '${name}_msaa',
        ),
      );
    }
    final attachment = gpu.ColorAttachment(
      texture: msaaLayer ?? layer,
      clearValue: clear,
    );
    if (_enableMsaa) {
      attachment.resolveTexture = layer;
      attachment.storeAction = gpu.StoreAction.multisampleResolve;
    }
    final commands = context.beginCommandBuffer();
    final pass = commands.createRenderPass(
      gpu.RenderTarget.singleColor(
        attachment,
        depthStencilAttachment: gpu.DepthStencilAttachment(
          texture: depth,
          depthLoadAction: gpu.LoadAction.load,
          depthStoreAction: gpu.StoreAction.store,
          depthClearValue: depthRasterOf(_camera).clearDepth,
        ),
      ),
    );
    encoder.flushOrderIndependent(pass, blend, last: last);
    context.finishCommandBuffer(commands);
    return layer;
  }

  // Draws the display-referred surfaces into their own display-encoded layer,
  // sharing the scene's depth attachment so opaque geometry occludes them.
  // The layer is composited onto the resolved image by
  // DisplayReferredCompositePass, past the tone curve.
  void _encodeDisplayReferredLayer(
    RenderGraphContext context,
    SceneEncoder encoder,
    gpu.Texture depth,
    int width,
    int height,
  ) {
    if (!_displayReferredLayer ||
        !(encoder.hasDisplayReferred ||
            hasCanvasWorld(_renderScene, sceneReferred: false))) {
      return;
    }

    final format = _displayReferredFormat;
    if (format == null) return;
    final layer = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: format,
        debugName: 'display_referred_color',
      ),
    );
    // The depth attachment carries the scene's sample count, so the layer's
    // own color must match it and resolve down, exactly as the scene targets
    // do.
    gpu.Texture? msaaLayer;
    if (_enableMsaa) {
      msaaLayer = context.texturePool.acquire(
        TransientTextureDescriptor(
          width: width,
          height: height,
          format: format,
          sampleCount: 4,
          storageMode: gpu.StorageMode.deviceTransient,
          enableShaderReadUsage: false,
          debugName: 'display_referred_color_msaa',
        ),
      );
    }

    final attachment = gpu.ColorAttachment(
      texture: msaaLayer ?? layer,
      clearValue: Vector4.zero(),
    );
    if (_enableMsaa) {
      attachment.resolveTexture = layer;
      attachment.storeAction = gpu.StoreAction.multisampleResolve;
    }
    final commands = context.beginCommandBuffer();
    final pass = commands.createRenderPass(
      gpu.RenderTarget.singleColor(
        attachment,
        depthStencilAttachment: gpu.DepthStencilAttachment(
          texture: depth,
          depthLoadAction: gpu.LoadAction.load,
          depthStoreAction: gpu.StoreAction.dontCare,
          depthClearValue: depthRasterOf(_camera).clearDepth,
        ),
      ),
    );
    // Cut out layers first, so the surfaces blended after them see their
    // depth.
    final viewProjection =
        _displayReferredCameraTransform ?? encoder.cameraTransform;
    _encodeCanvasWorld(
      pass,
      context,
      viewProjection,
      sceneReferred: false,
      cutout: true,
    );
    _interleaveCanvasWorld(
      encoder,
      context,
      viewProjection,
      sceneReferred: false,
    );
    encoder.flushDisplayReferred(pass);
    encoder.flushInterleaved(pass);
    context.finishCommandBuffer(commands);

    context.blackboard.set(kDisplayReferredBlackboardKey, layer);
  }

  // The object-id images the depth conflict overlay compares (random nudges,
  // the same negated, and other nudges in reversed draw order), drawn before
  // the scene when the overlay is on, else null.
  List<gpu.Texture>? _conflictIds;

  // Seeds the overlay's nudges, new every frame so a pair nudged alike in
  // one frame is caught in the next.
  static int _conflictFrame = 0;

  static final gpu.Shader _conflictOverlayShader =
      baseShaderLibrary['DepthConflictOverlayFragment']!;

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    mipFilter: gpu.MipFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  List<gpu.Texture>? _renderDepthConflictIds(RenderGraphContext context) {
    final frame = _debugView;
    final camera = _camera;
    if (frame == null || camera is! ViewportBoundCamera) return null;
    if (!frame.overlays.contains(DebugOverlay.depthConflicts) &&
        !frame.splitOverlays.contains(DebugOverlay.depthConflicts)) {
      return null;
    }
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    final ids = DepthConflictIds(
      renderScene: _renderScene,
      camera: camera,
      size: _dimensions,
      layerMask: _layerMask,
      primaryView: _primaryView,
    );
    final random = math.Random(_conflictFrame++);
    final first = ids.randomNudges(random);
    final second = ids.randomNudges(random);
    final depth = context.texturePool.acquire(
      TransientTextureDescriptor.depth(
        width: width,
        height: height,
        format: depthRasterOf(camera).depthStencilFormat,
        debugName: 'depth_conflict_depth',
      ),
    );
    return [
      for (var i = 0; i < 3; i++)
        () {
          final target = context.texturePool.acquire(
            TransientTextureDescriptor.color(
              width: width,
              height: height,
              format: gpu.PixelFormat.r8g8b8a8UNormInt,
              debugName: 'depth_conflict_ids_$i',
            ),
          );
          ids.draw(
            target: target,
            depth: depth,
            transients: context.transientsBuffer,
            reverseOrder: i == 2,
            nudge: switch (i) {
              0 => (id) => first[id],
              1 => (id) => -first[id],
              _ => (id) => second[id],
            },
          );
          return target;
        }(),
    ];
  }

  // Marks the pixels the id images disagree on, over the finished scene.
  void _encodeDepthConflictOverlay(
    gpu.RenderPass pass,
    TransientWriter transients,
  ) {
    final ids = _conflictIds;
    if (ids == null) return;
    pass.clearBindings();
    pass.bindPipeline(
      resolvePipeline(_copyVertexShader, _conflictOverlayShader),
    );
    pass.setDepthWriteEnable(false);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    pass.setCullMode(gpu.CullMode.none);
    pass.setColorBlendEnable(true);
    pass.setColorBlendEquation(
      gpu.ColorBlendEquation(
        colorBlendOperation: gpu.BlendOperation.add,
        sourceColorBlendFactor: gpu.BlendFactor.one,
        destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
        alphaBlendOperation: gpu.BlendOperation.add,
        sourceAlphaBlendFactor: gpu.BlendFactor.one,
        destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
      ),
    );
    bindVertexBufferCompat(pass, _quadView, 6);
    const names = ['id_nudged', 'id_opposite', 'id_reordered'];
    for (var i = 0; i < 3; i++) {
      pass.bindTexture(
        _conflictOverlayShader.cachedUniformSlot(names[i]),
        ids[i],
        sampler: _nearestClamp,
      );
    }
    final info = Float32List(4)
      ..[0] = _time
      ..[1] = 6.0
      ..[2] = 0.85;
    pass.bindUniform(
      _conflictOverlayShader.cachedUniformSlot('DepthConflictInfo'),
      transients.emplace(ByteData.sublistView(info)),
    );
    drawCompat(pass, 6);
  }

  // Draws the debug overlays (wireframe) into the pass the scene finished
  // in, so they depth-test against the scene's own depth attachment.
  void _encodeDebugOverlays(
    gpu.RenderPass pass,
    TransientWriter transients,
    SceneEncoder encoder,
  ) {
    final frame = _debugView;
    if (frame == null) return;
    void encode(Set<DebugOverlay> overlays) {
      if (overlays.isEmpty) return;
      if (overlays.contains(DebugOverlay.depthConflicts)) {
        _encodeDepthConflictOverlay(pass, transients);
      }
      encodeWireframeOverlay(
        pass: pass,
        transients: transients,
        renderScene: _renderScene,
        frustum: encoder.frustum,
        cameraTransform: encoder.cameraTransform,
        raster: depthRasterOf(_camera),
        cameraPosition: _camera.position,
        layerMask: _layerMask,
        cullingPlanes: _cullingPlanes,
        includeOffscreen: _includeOffscreen,
        frame: frame,
        overlays: overlays,
      );
    }

    if (frame.splitPixels < 0) {
      encode(frame.overlays);
      return;
    }
    // Split: the view's overlays right of it, the split view's left.
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    final edge = frame.splitPixels.ceil().clamp(0, width);
    if (edge < width && frame.overlays.isNotEmpty) {
      pass.setScissor(
        gpu.Scissor(x: edge, width: width - edge, height: height),
      );
      encode(frame.overlays);
    }
    if (edge > 0 && frame.splitOverlays.isNotEmpty) {
      pass.setScissor(gpu.Scissor(width: edge, height: height));
      encode(frame.splitOverlays);
    }
    pass.setScissor(gpu.Scissor(width: width, height: height));
  }

  static void _recordProfile(int cullMicros, int flushMicros) {
    _profile.add('cull', cullMicros, trackMax: true);
    _profile.add('flush', flushMicros, trackMax: true);
    final snapshot = _profile.endSample();
    if (snapshot == null) return;
    // ignore: avoid_print
    print(
      'FLUTTER_SCENE_PROFILE_DETAIL '
      'cull_mean_us=${snapshot.mean('cull')} '
      'cull_max_us=${snapshot.max('cull')} '
      'flush_mean_us=${snapshot.mean('flush')} '
      'flush_max_us=${snapshot.max('flush')}',
    );
  }

  static final gpu.Shader _copyVertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _copyFragmentShader =
      baseShaderLibrary['CopyFragment']!;
  static final gpu.Shader _transmissionFilterShader =
      baseShaderLibrary['BloomDownsampleFragment']!;

  static final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  // Two triangles of NDC positions covering the screen (6 vec2s).
  static final gpu.DeviceBuffer _quadBuffer = gpu.gpuContext
      .createDeviceBufferWithCopy(
        ByteData.sublistView(
          Float32List.fromList(<double>[
            -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
            -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
          ]),
        ),
      );
  static final gpu.BufferView _quadView = gpu.BufferView(
    _quadBuffer,
    offsetInBytes: 0,
    lengthInBytes: 6 * 2 * 4,
  );

  /// Copies [source] over a whole color target.
  void _encodeCopy(gpu.RenderPass pass, gpu.Texture source) {
    final pipeline = resolvePipeline(_copyVertexShader, _copyFragmentShader);
    pass.bindPipeline(pipeline);
    pass.setDepthWriteEnable(false);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    pass.setColorBlendEnable(false);
    pass.setCullMode(gpu.CullMode.none);
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(
      _copyFragmentShader.cachedUniformSlot('source_texture'),
      source,
    );
    drawCompat(pass, 6);
  }

  /// Builds a compact horizontal atlas of recursively filtered scene color.
  void _encodeTransmissionFilter(
    RenderGraphContext context,
    gpu.Texture source,
    gpu.Texture atlas,
    List<gpu.Texture> mips,
  ) {
    final commandBuffer = context.beginCommandBuffer();
    var previous = source;
    for (final mip in mips) {
      _encodeTransmissionDownsample(context, commandBuffer, previous, mip);
      previous = mip;
    }

    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: atlas)),
    );
    pass.bindPipeline(resolvePipeline(_copyVertexShader, _copyFragmentShader));
    pass.setColorBlendEnable(false);
    pass.setDepthWriteEnable(false);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    pass.setCullMode(gpu.CullMode.none);
    bindVertexBufferCompat(pass, _quadView, 6);

    for (var index = 0; index < mips.length; index++) {
      final level = index + 1;
      final mip = mips[index];
      pass.setViewport(
        gpu.Viewport(
          x: transmissionFilterBandOffset(source.width, level),
          y: 0,
          width: mip.width,
          height: mip.height,
        ),
      );
      pass.bindTexture(
        _copyFragmentShader.cachedUniformSlot('source_texture'),
        mip,
        sampler: _linearClamp,
      );
      drawCompat(pass, 6);
    }
    context.finishCommandBuffer(commandBuffer);
  }

  void _encodeTransmissionDownsample(
    RenderGraphContext context,
    gpu.CommandBuffer commandBuffer,
    gpu.Texture source,
    gpu.Texture target,
  ) {
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
    );
    pass.bindPipeline(
      resolvePipeline(_copyVertexShader, _transmissionFilterShader),
    );
    pass.setColorBlendEnable(false);
    pass.setDepthWriteEnable(false);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    pass.setCullMode(gpu.CullMode.none);
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(
      _transmissionFilterShader.cachedUniformSlot('source'),
      source,
      sampler: _linearClamp,
    );
    final filterInfo = Float32List(4)
      ..[0] = 1.0 / source.width
      ..[1] = 1.0 / source.height;
    pass.bindUniform(
      _transmissionFilterShader.cachedUniformSlot('BloomFilterInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(filterInfo)),
    );
    drawCompat(pass, 6);
  }
}
