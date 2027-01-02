import 'dart:async' show Completer, FutureExtensions, Timer;
import 'dart:developer';
import 'dart:math' as math;

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/listenable.dart';
import 'package:scene_core/src/base/host.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:scene3d/src/hot_reload/hot_reload_coordinator.dart';
import 'package:scene3d/src/dev/dev_build.dart';
import 'package:scene3d/src/dev/dev_clock.dart';
import 'package:scene3d/src/dev/dev_service.dart';
import 'package:scene3d/src/coplanar_overlaps.dart'
    as coplanar
    show CoplanarOverlap, CoplanarOverlapScan, describeCoplanarOverlaps;
import 'package:scene3d/src/geometry/winding_audit.dart'
    as winding_audit
    show WindingIssue, findInvertedMeshes;
import 'package:scene3d/src/depth_conflicts.dart'
    as depth_conflicts
    show DepthConflictReport, probeDepthConflicts;
import 'package:scene3d/src/render/compute_skinning.dart';
import 'package:scene3d/src/render/engine_compute_shaders.dart';
import 'package:scene3d/src/render/depth_raster.dart';
import 'package:scene3d/src/render/render_layers.dart';
import 'package:scene3d/src/render/near_fit.dart';
import 'package:scene3d/src/render/view_sizing.dart';
import 'package:scene3d/src/render/viewport_camera.dart';
import 'package:scene3d/src/render/projection_params.dart';
import 'package:scene3d/src/render/region_copy.dart';
import 'package:scene3d/src/render/view_group.dart';
import 'package:scene_core/src/base/view_presenter.dart';
import 'package:scene3d/src/external_render_target.dart';
import 'package:scene3d/src/live_texture.dart';
import 'package:scene3d/src/render/debug_view.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/canvas_world_encoding.dart'
    show nearestCanvasWorldDepth;
import 'package:scene3d/src/render/instance_packing.dart'
    show beginRetainedInstanceFrame;
import 'package:scene3d/src/render/mip_sampling_probe.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/raster_sync.dart';
import 'package:scene_core/src/gpu/shared/live_objects.dart';
import 'package:vector_math/vector_math.dart'
    show
        Aabb3,
        Frustum,
        Matrix3,
        Matrix4,
        Plane,
        Ray,
        Vector2,
        Vector3,
        Vector4;

import 'ambient_occlusion.dart';
import 'global_illumination.dart';
import 'audio/audio_engine.dart';
import 'auto_exposure.dart';
import 'camera.dart';
import 'components/camera_component.dart';
import 'components/directional_light_component.dart';
import 'components/hemisphere_light_component.dart';
import 'components/irradiance_volume_component.dart';
import 'components/planar_reflector_component.dart';
import 'components/reflection_probe_component.dart';
import 'fog.dart';
import 'god_rays.dart';
import 'hdr_output.dart';
import 'light.dart';
import 'scene_features.dart';
import 'canvas/canvas_encoder.dart' show CanvasEncoder;
import 'canvas/canvas_layer.dart' show subpixelScrollOf;
import 'chunked_shader_library.dart' show shaderChunkMissed;
import 'canvas/canvas_shaders.dart'
    show
        canvasShaderLibraryLoad,
        canvasShaderLibraryPending,
        canvasShadersReady,
        initializeCanvasShaderLibrary;
import 'points/points_shaders.dart'
    show
        initializePointsShaderLibrary,
        pointsShaderLibraryLoad,
        pointsShaderLibraryPending;
import 'material/engine_lighting.dart' show EngineLightingUniforms;
import 'material/environment.dart';
import 'material/material.dart';
import 'material/fmat_material.dart'
    show fmatMaterialLoadsPending, fmatMaterialLoadsSettled;
import 'material/physical_material_variant.dart'
    show
        initializePhysicalMaterialResources,
        physicalMaterialResourcesLoad,
        physicalMaterialResourcesPending,
        physicalShaderChunksLoad;
import 'material/on_demand_shader_bundle.dart';
import 'material/parallax_shaders.dart' show initializeParallaxShaderLibrary;
import 'material/triplanar_shaders.dart' show triplanarShaderBundle;
import 'material/shader_interface.dart'
    show stageInterfacesLoad, stageInterfacesPending;
import 'memory_pressure.dart';
import 'mesh.dart';
import 'node.dart';
import 'clipping.dart';
import 'raycast.dart';
import 'render/clip_state.dart';
import 'render/scene_scale.dart';
import 'render/section_caps.dart';
import 'scene_tick_listener.dart';
import 'physics/physics_world.dart';
import 'environment_settings.dart';
import 'environment_volume.dart';
import 'post_process/post_effect.dart';
import 'post_process/post_process.dart';
import 'render/auto_exposure_pass.dart';
import 'render/bloom_pass.dart';
import 'render/custom_render_pass.dart';
import 'render/depth_prepass.dart';
import 'render/fxaa_pass.dart';
import 'render/scene_color_blit_pass.dart';
import 'render/sky_bake.dart'
    show
        buildEnvironmentFromFaces,
        createHdrCaptureTarget,
        createProbeCaptureTargets,
        cubeFaceBases,
        cubeFaceOverscan;
import 'render/smaa_pass.dart';
import 'render/post_effect_pass.dart';
import 'render/scene_pick.dart' show ScenePickHit, ScenePicker;
import 'render/irradiance_field.dart';
import 'render/irradiance_pass.dart';
import 'render/irradiance_trace.dart';
import 'render/render_graph.dart';
import 'render/render_graph_capture.dart';
import 'render/render_stats.dart';
import 'scene_encoder.dart'
    show
        awaitPipelinesReady,
        beginDrawFailureFrame,
        deferredPipelineBuilds,
        deferredPipelineCount,
        pipelineCacheSize,
        withPipelineBuildBudget,
        withUnreadyPipelinesHeld;
import 'render/render_scene.dart';
import 'render/planar_reflection.dart';
import 'render/planar_reflection_pass.dart';
import 'render/shadow_caster_selection.dart';
import 'render/punctual_lights.dart';
import 'render/point_shadow.dart';
import 'render/spot_shadow.dart';
import 'render/scene_pass.dart';
import 'render/render_quality.dart';
import 'scene_encoder.dart' show SceneEncoder, maxSceneColorCaptureBatches;
import 'render/ssr_pass.dart';
import 'screen_space_reflections.dart';
import 'render/canvas_overlay_pass.dart';
import 'render/display_referred_pass.dart';
import 'render/selection_outline_pass.dart';
import 'depth_of_field.dart';
import 'render/dof_pass.dart';
import 'material/shadow_catcher_material.dart';
import 'render/shadow_catcher_bake_pass.dart';
import 'render/shadow_cache.dart';
import 'render/shadow_atlas_layout.dart';
import 'render/shadow_pass.dart';
import 'render/shadow_receiver_culling.dart';
import 'render/ssao_pass.dart';
import 'render/svgf_pass.dart';
import 'render/resolve_pass.dart';
import 'render_texture.dart';
import 'render_view.dart';
import 'warm_up_progress.dart';
import 'screen_distortion.dart';
import 'shader_chunks.dart' show ShaderChunk;
import 'shaders.dart';
import 'sky_environment.dart';
import 'skybox.dart';
import 'sun_light.dart';
import 'surface.dart';
import 'tone_mapping.dart';
import 'render/temporal_anti_aliasing.dart';
import 'render/velocity_pass.dart';
import 'render/taa_pass.dart';
import 'render/irradiance_bake.dart';
import 'package:scene3d/src/shader_variants/scene_entry_points.dart';
import 'package:scene3d/src/shader_variants/exact_variants.dart';
import 'terrain/terrain_material.dart';

/// Defines a common interface for managing a scene graph, allowing the addition and removal of [Nodes].
///
/// `SceneGraph` provides a set of methods that can be implemented by a class
/// to manage a hierarchy of nodes within a 3D scene.
/// {@category Scene graph}
mixin SceneGraph {
  /// Add a child node.
  void add(Node child);

  /// Add a list of child nodes.
  void addAll(Iterable<Node> children);

  /// Add a mesh as a child node.
  void addMesh(Mesh mesh);

  /// Remove a child node.
  void remove(Node child);

  /// Remove all children nodes.
  void removeAll();
}

/// Anti-aliasing strategy used when rendering a [Scene].
///
/// Set on a [Scene] via [Scene.antiAliasingMode]. The default is [auto],
/// which selects [msaa] when the GPU backend supports offscreen MSAA and
/// [fxaa] otherwise, so every backend gets anti-aliasing out of the box.
/// Query support with [Scene.isAntiAliasingModeSupported] and read the
/// technique that actually runs from [Scene.effectiveAntiAliasingMode].
/// {@category Scene graph}
enum AntiAliasingMode {
  /// No anti-aliasing. Geometry edges are rendered at the render target's
  /// native resolution.
  none,

  /// 4x multi-sample anti-aliasing on the scene pass. The highest quality
  /// option for geometry edges, and cheap on mobile GPUs. Not supported
  /// on every Flutter GPU backend; where it is unavailable, rendering
  /// falls back to [fxaa] (see [Scene.effectiveAntiAliasingMode]).
  msaa,

  /// Fast approximate anti-aliasing, a single post-process pass over the
  /// tone-mapped image. Supported on every backend. Softens all
  /// high-contrast edges, including texture detail, so prefer [msaa]
  /// where it is available.
  fxaa,

  /// Enhanced subpixel morphological anti-aliasing (SMAA 1x), three
  /// post-process passes over the tone-mapped image. Supported on every
  /// backend. Reconstructs edge shapes from their neighborhood, so edges
  /// come out cleaner than [fxaa] with far less blurring of texture
  /// detail, at roughly three times the anti-aliasing cost.
  smaa,

  /// Temporal anti-aliasing. Jitters the camera each frame and resolves
  /// against a reprojected history, so edges, specular shimmer, and
  /// screen-space effect noise all resolve. Needs the depth prepass, and
  /// adds a velocity pass when the scene has moving geometry. Tuned by
  /// [Scene.temporalAntiAliasing].
  taa,

  /// Selects [msaa] when the backend supports it and [fxaa] otherwise.
  auto,
}

/// Packs the frame's shadows into the shared atlas: the primary directional
/// light's cascades when [sunShadow] is active, then each casting spot and
/// point light at its own `shadowMapResolution`. Pure, and [sunShadow] is
/// decided once per frame, so every view and capture of a frame plans the
/// same layout the punctual light rows were stamped with. Transmission tiles
/// are added when [hasColoredShadowCasters] and the light draws them (see
/// [usesColoredShadowTransmission]).
///
/// [deviceMaxDimension] is the device's texture size limit. It is asked for
/// only when something casts, as finding it can take trial textures.
@visibleForTesting
ShadowAtlasLayout? planShadowAtlas(
  DirectionalLightComponent? lightComponent,
  DirectionalShadowState sunShadow,
  SpotShadowFrame? spotShadowFrame,
  PointShadowFrame? pointShadowFrame, {
  bool hasColoredShadowCasters = false,
  int Function()? deviceMaxDimension,
}) {
  final light = lightComponent?.light;
  final cascaded = light != null && sunShadow == DirectionalShadowState.active;
  ShadowAtlasLayout? plan(int maxDimension) => ShadowAtlasLayout.plan(
    maxDimension: maxDimension,
    cascadeCount: cascaded ? light.shadowCascadeCount.clamp(1, 4) : 0,
    cascadeResolution: cascaded ? light.shadowMapResolution : 0,
    includeTransmissionTiles:
        cascaded &&
        usesColoredShadowTransmission(
          hasColoredCasters: hasColoredShadowCasters,
          filter: light.shadowFilter,
          compiledOut: compiledOutLightingFeatures,
        ),
    spotResolutions: [
      for (final caster in spotShadowFrame?.casters ?? const [])
        caster.light.shadowMapResolution,
    ],
    pointFaceResolutions: [
      for (final caster in pointShadowFrame?.casters ?? const [])
        caster.light.shadowMapResolution,
    ],
  );
  final layout = plan(kShadowAtlasMaxDimension);
  if (layout == null || deviceMaxDimension == null) return layout;
  final limit = deviceMaxDimension();
  return math.max(layout.width, layout.height) > limit ? plan(limit) : layout;
}

/// The default [Scene.maxGpuFramesInFlight] for this platform, 2 on iOS,
/// macOS, and web, and 1 elsewhere.
// TODO(gpu-pacing): Re-measure Android Vulkan once Flutter GPU submits off the
// calling thread (flutter/flutter#194882), and measure Windows.
@internal
int get defaultMaxGpuFramesInFlight {
  if (kIsWeb) return 2;
  return switch (hostPlatform) {
    HostPlatform.iOS || HostPlatform.macOS => 2,
    _ => 1,
  };
}

/// The region [Scene.warmUp] renders, 64 wide at the presented view's aspect
/// (16 to 128 tall) so cached shadow cascades stay valid, or 64x64 before any
/// frame has presented.
@visibleForTesting
Rect2D resolveWarmUpRegion({
  required int lastSwapchainWidth,
  required int lastSwapchainHeight,
}) {
  if (lastSwapchainWidth > 0 && lastSwapchainHeight > 0) {
    final scaledH = (64.0 * lastSwapchainHeight / lastSwapchainWidth)
        .round()
        .clamp(16, 128)
        .toDouble();
    return Rect2D.fromLTWH(0, 0, 64, scaledH);
  }
  return const Rect2D.fromLTWH(0, 0, 64, 64);
}

// The frame's view-independent lighting inputs (see _prepareFrameLighting).
typedef _FrameLighting = ({
  DirectionalLightComponent? lightComponent,
  DirectionalShadowState sunShadow,
  PunctualLighting punctualLighting,
  SpotShadowFrame? spotShadowFrame,
  PointShadowFrame? pointShadowFrame,
});

// What one render group shares among its views this frame.
typedef _GroupShared = ({
  Frustum? cullingFrustum,
  List<ShadowCascade>? cascades,
  _GroupShadows? shadows,
});

// A render group's shadow atlas for one frame, rendered by whichever of its
// views draws first and sampled by the rest.
class _GroupShadows {
  _GroupShadows(this.atlas, this.receiverCamera, this.receiverSize);

  final SharedShadowAtlas atlas;

  // A camera whose frustum contains every view's, bounding the receivers the
  // cascades can shadow. Null when the atlas holds no cascades.
  final Camera? receiverCamera;
  final Size2D receiverSize;

  // What the first view decided, reused by the rest: the static caster
  // plan, the cascades it samples through, and the receiver culling planes.
  bool planned = false;
  ShadowCachePlan? cachePlan;
  SpotShadowCachePlan? spotCachePlan;
  PointShadowCachePlan? pointCachePlan;
  List<ShadowCascade> effectiveCascades = const [];
  List<List<Plane>>? receiverPlanes;
}

// A pinhole projection's clip range and widest half-angle tangents.
typedef _PinholeClip = ({double near, double far, double tanX, double tanY});

/// Represents a 3D scene, which is a collection of nodes that can be rendered onto the screen.
///
/// `Scene` manages the scene graph and handles rendering operations.
/// It contains a root [Node] that serves as the entry point for all nodes in this `Scene`, and
/// it provides methods for adding and removing nodes from the scene graph.
/// {@category Scene graph}
base class Scene implements SceneGraph {
  int _renderMetadataStructureRevision = -1;
  int _materialInputStructureRevision = -1;
  int _materialInputMaterialRevision = -1;
  int _renderMetadataStaticShadowRevision = -1;
  Set<RenderInput> _cachedWholeSceneMaterialInputs = const {};
  int _cachedStaticShadowSignature = 0;
  bool _cachedHasStaticShadowCasters = false;

  Scene() {
    // Kicked off, not awaited: rendering is gated on isReadyToRender, and a
    // SceneView shows its loadingBuilder until then. initializeStaticResources
    // completes with its error for callers that do await it, and has already
    // logged the failure by the time this handler runs, so this only keeps an
    // unawaited future from being reported a second time as an unhandled error.
    initializeStaticResources().ignore();
    _liveScenes.add(this);
    renderScene.onSceneMutated = _onSceneMutated;
    root.registerAsRoot(this);
    renderQuality.changes.addListener(renderStats.restartRate);
    if (kSceneDevService) SceneDevService.ensureRegistered();
  }

  // Scenes to repair when the browser restores the graphics context.
  static final LiveObjects<Scene> _liveScenes = _watchGraphicsContext();

  /// Every scene not yet collected, oldest first, disposed ones included.
  @internal
  static List<Scene> get liveScenes => _liveScenes.all;

  /// Pauses, scales and steps this scene's implicit ticks, in builds that
  /// carry the dev service.
  @internal
  late final SceneDevClock devClock = SceneDevClock();

  /// CPU time burned in each frame, in builds that carry the dev service. A
  /// test hook that makes this device look slow to the adaptive controller.
  @internal
  Duration devFrameLoad = Duration.zero;

  static LiveObjects<Scene> _watchGraphicsContext() {
    final scenes = LiveObjects<Scene>();
    gpu.contextRestoredHooks.add(() {
      _hasPresentedFrame = false;
      for (final scene in scenes.all) {
        scene._onGraphicsContextRestored();
      }
    });
    gpu.graphicsContextLost.addListener(() {
      if (gpu.graphicsContextLost.value) return;
      for (final scene in scenes.all) {
        if (!scene._disposed) scene._repaintRequested.notify();
      }
    });
    return scenes;
  }

  // Everything this scene accumulated on the GPU is blank. Uploaded textures
  // and meshes are back by now, and other textures drawn on the GPU restore
  // themselves (`Texture.restoreContents`).
  void _onGraphicsContextRestored() {
    if (_disposed) return;
    for (final state in _liveTaaStates) {
      state.invalidate();
    }
    for (final state in _liveSvgfStates) {
      state.invalidate();
    }
    for (final store in _liveCustomHistoryStores) {
      store.dispose();
    }
    _irradianceField.invalidate();
    _autoExposureState = null;
    _directionalShadowCache?.dispose();
    _directionalShadowCache = null;
    _spotShadowCache?.dispose();
    _spotShadowCache = null;
    _pointShadowCache?.dispose();
    _pointShadowCache = null;
    _ssgiHistoryColor = null;
    _ssgiHistoryViewProjection = null;
    for (final probe in renderScene.reflectionProbeComponents) {
      probe.internalClearCapture();
      probe.internalTimeSliceFaceIndex = 0;
    }
    _probesAwaitRadiance = true;
  }

  // After a restored graphics context, probes wait for the environment that
  // lights their captures to finish baking again.
  bool _probesAwaitRadiance = false;

  late final _SceneMaterialListener _materialListener = _SceneMaterialListener(
    this,
  );
  int _renderingDepth = 0;
  bool _mutationNotifiedSinceRender = false;

  void _onRepaintListenersChanged(bool active) {
    if (active && !_disposed) {
      addMaterialMutationListener(_materialListener);
    } else {
      removeMaterialMutationListener(_materialListener);
    }
  }

  /// Asks the views showing this scene for a frame, for a change made by the
  /// engine through a setting that does not ask for one itself.
  @internal
  void requestRepaintForChange() => _onSceneMutated();

  void _onSceneMutated() {
    if (_renderingDepth > 0 || _disposed || _mutationNotifiedSinceRender) {
      return;
    }
    _mutationNotifiedSinceRender = true;
    _repaintRequested.notify(sceneChange: true);
  }

  static Future<void>? _initializeStaticResources;
  static bool _readyToRender = false;
  static Object? _debugNextLoadError;

  /// Forgets the loaded static resources and fails the next
  /// [initializeStaticResources] with [error], for tests of a failed load.
  @visibleForTesting
  static void debugFailNextStaticResourcesLoad(Object error) {
    _initializeStaticResources = null;
    _readyToRender = false;
    _debugNextLoadError = error;
  }

  static Future<void> _initializeGpuBackend() {
    final error = _debugNextLoadError;
    _debugNextLoadError = null;
    return error == null
        ? gpu.initializeGpuBackend()
        : Future<void>.error(error);
  }

  /// Whether the engine's shared shader libraries and material lookup
  /// resources have finished loading, so any scene can render this frame.
  ///
  /// Rendering is gated on this: a `SceneView` shows its loading widget, and a
  /// direct [render] call is skipped, until it is `true`. Await
  /// [initializeStaticResources] (or use a `SceneView` with a `loadingBuilder`)
  /// to react to it. Resources that load on first use are not covered; see
  /// [preload].
  /// {@category Assets and loading}
  static bool get isReadyToRender => _readyToRender;

  /// Loads engine resources that otherwise load the first time something needs
  /// them, along with [initializeStaticResources], so a loading screen absorbs
  /// the cost.
  ///
  /// [physicalMaterials] loads the shaders behind [PhysicallyBasedMaterial]'s
  /// extensions (clearcoat, sheen, transmission, and the rest) and
  /// [ShadowCatcherMaterial]. [parallaxOcclusion] loads the shaders behind
  /// [PhysicallyBasedMaterial.parallaxScale], which load only when asked for
  /// since few scenes use them. [triplanar] does the same for the shaders
  /// behind [PhysicallyBasedMaterial.triplanarScale]. [canvas] loads the
  /// shaders text and 2D drawing use, likewise loaded only when asked for.
  /// [points] loads the shaders of `PointsComponent`, `EyeDomeLighting` and
  /// splat picking, which load the same way. [terrain] loads the
  /// shaders of `TerrainComponent`. [smaa] loads the tables
  /// [AntiAliasingMode.smaa] needs. [compute] loads the compute shaders
  /// behind [IrradianceFeed.rayTraced] and compute skinning, where the device
  /// supports compute. Without this, a scene holds its last frame while one
  /// of its materials waits for those shaders, renders without SMAA until the
  /// tables arrive, and feeds the irradiance field from screen space until
  /// the compute shaders do. Await it before a one-shot render or capture
  /// that uses any of them. It also waits for the shader reflection a
  /// [ShaderMaterial] created beforehand reads to check its stage interfaces
  /// on Apple platforms.
  ///
  /// [areaLights] loads the tables rect, tube and sphere area lights are
  /// shaded with, which a web page otherwise fetches when a scene first holds
  /// one, holding its last frame meanwhile. Elsewhere they load with the rest.
  ///
  /// On the web the engine's shaders are fetched, in a part every scene draws
  /// with and one part for each lit shader variant and each screen-space
  /// effect. [effects] and [shaderVariants] both default to fetching all of
  /// them up front. With [effects] false, the shaders of ambient occlusion,
  /// screen-space reflections, the irradiance field, depth of field and each
  /// anti-aliasing mode are fetched when a scene first turns the effect on.
  /// With [shaderVariants] false, each lit shader is fetched when a draw
  /// first needs it, which for most pages is one or two of several dozen. A
  /// scene holds its last frame while one of them is on its way, the same as
  /// for the resources above. Both take effect only in a call made before
  /// the first [Scene] is constructed, and change nothing off the web.
  ///
  /// Safe to call more than once. Retries a load that failed, and completes
  /// with its error, except the compute shaders, whose failure is reported
  /// once and leaves their features on their fallback paths.
  /// {@category Assets and loading}
  static Future<void> preload({
    bool physicalMaterials = true,
    bool parallaxOcclusion = false,
    bool triplanar = false,
    bool canvas = false,
    bool points = false,
    bool terrain = false,
    bool smaa = false,
    bool compute = false,
    bool effects = true,
    bool shaderVariants = true,
    bool areaLights = false,
  }) async {
    // Only a first call, before any scene exists, still has the choice.
    if (_initializeStaticResources == null) {
      effectShadersLoadOnFirstUse = !effects;
      litShadersLoadOnFirstUse = !shaderVariants;
    }
    // Listed outside the try, where dart2js would keep the loaders an app
    // turns off, 7 KB of a small page.
    final loads = [
      initializeStaticResources(),
      if (physicalMaterials) initializePhysicalMaterialResources(),
      if (parallaxOcclusion) initializeParallaxShaderLibrary(),
      if (triplanar) triplanarShaderBundle.initialize(),
      if (canvas) initializeCanvasShaderLibrary(),
      if (points) initializePointsShaderLibrary(),
      if (terrain) TerrainMaterial.preload(),
      if (smaa) SmaaPass.initializeStaticResources(),
      if (compute) EngineComputeShaders.whenLoaded(),
      if (areaLights) Material.loadAreaLightTables(),
      ?stageInterfacesLoad,
    ];
    _preloadsRunning++;
    try {
      await Future.wait(loads);
    } finally {
      _preloadsRunning--;
    }
  }

  static int _preloadsRunning = 0;

  // Whether shaders are loading for anything in the app. A scene that does
  // not need them still shares this thread with their arrival.
  static bool get _shadersLoading =>
      _preloadsRunning > 0 ||
      physicalMaterialResourcesPending ||
      OnDemandShaderBundle.anyPending ||
      pointsShaderLibraryPending ||
      canvasShaderLibraryPending ||
      fmatMaterialLoadsPending ||
      stageInterfacesPending;

  // The on-demand loads this scene already repaints for, so a frame that asks
  // again does not chain another listener.
  final Set<Future<void>> _repaintOnLoad = {};

  // Repaints once [load] lands, so a scene that paints on demand picks up what
  // it was waiting for.
  void _repaintWhenLoaded(Future<void>? load) {
    if (load == null || !_repaintOnLoad.add(load)) return;
    load.whenComplete(() {
      _repaintOnLoad.remove(load);
      _repaintRequested.notify();
    });
  }

  static bool _awaitsDeferredResources(Material material) =>
      material.awaitsDeferredResources;

  // Whether one of this scene's materials is waiting on the physical,
  // parallax or canvas bundle. Only walks the materials while a load is in
  // flight.
  bool get _awaitingPhysicalResources =>
      (physicalMaterialResourcesPending ||
          physicalShaderChunksLoad != null ||
          OnDemandShaderBundle.anyPending ||
          canvasShaderLibraryPending ||
          pointsShaderLibraryPending ||
          fmatMaterialLoadsPending) &&
      renderScene.anyMaterial(_awaitsDeferredResources);

  // Whether this scene holds an area light and the tables it is shaded with
  // are still on their way. Starts them loading.
  bool get _awaitingAreaLightTables {
    if (Material.areaLightTablesReady) return false;
    if (renderScene.rectAreaLights.isEmpty &&
        renderScene.tubeAreaLights.isEmpty &&
        renderScene.sphereAreaLights.isEmpty) {
      return false;
    }
    Material.requestAreaLightTables();
    return Material.awaitsAreaLightTables;
  }

  // The load of shader chunks this scene's last frame found missing.
  // While it is in flight the scene holds its last frame without drawing
  // another that could not be shown either.
  Future<void>? _missedShaderChunks;

  bool get _awaitingShaderChunks {
    final missed = _missedShaderChunks;
    if (missed == null) return false;
    if (identical(missed, shaderChunksLoad)) return true;
    _missedShaderChunks = null;
    return false;
  }

  // Notes that the frame just drawn found a shader chunk still to arrive, and
  // repaints once the loads now in flight settle.
  void _noteMissedShaderChunks() {
    final load = shaderChunksLoad;
    _missedShaderChunks = load;
    if (load == null) {
      // It arrived while the frame drew.
      _repaintRequested.notify();
      return;
    }
    _repaintWhenLoaded(load);
  }

  // Whether one of this scene's materials is waiting on the shader reflection
  // a ShaderMaterial's stage interface check reads.
  bool get _awaitingStageInterfaces =>
      stageInterfacesPending &&
      renderScene.anyMaterial(_awaitsDeferredResources);

  /// Completes once the on-demand loads this scene's content and [views] need
  /// have settled, so a reveal or warm-up sees the frame as it will draw.
  /// Never fails; a failed load is reported where it started.
  @internal
  Future<void> deferredResourcesSettled([
    List<RenderView> views = const [],
  ]) async {
    final physical = _awaitingPhysicalResources
        ? physicalMaterialResourcesLoad
        : null;
    final onDemand = _awaitingPhysicalResources
        ? OnDemandShaderBundle.pendingLoad
        : null;
    final canvas = _awaitingPhysicalResources ? canvasShaderLibraryLoad : null;
    final points = _awaitingPhysicalResources ? pointsShaderLibraryLoad : null;
    final materials = _awaitingPhysicalResources
        ? fmatMaterialLoadsSettled
        : null;
    final interfaces = _awaitingStageInterfaces ? stageInterfacesLoad : null;
    final physicalChunks = _awaitingPhysicalResources
        ? physicalShaderChunksLoad
        : null;
    // Asks for the light formers' shader, if one is wanted.
    skyEnvironment?.awaitsShaders;
    final baseChunks = shaderChunksLoad;
    final areaLightTables = _awaitingAreaLightTables
        ? Material.areaLightTablesLoad
        : null;
    final wantsSmaa =
        effectiveAntiAliasingMode == AntiAliasingMode.smaa ||
        [...this.views, ...views].any(
          (view) =>
              _resolveAntiAliasingMode(
                view.antiAliasingMode ?? _antiAliasingMode,
              ) ==
              AntiAliasingMode.smaa,
        );
    final smaa = wantsSmaa ? SmaaPass.request() : null;
    final compute = _wantsTracedIrradiance
        ? EngineComputeShaders.whenLoaded()
        : null;
    await Future.wait([
      ?physical,
      ?onDemand,
      ?canvas,
      ?points,
      ?materials,
      ?interfaces,
      ?physicalChunks,
      ?baseChunks,
      ?areaLightTables,
      ?smaa,
      ?compute,
    ]);
  }

  bool get _wantsTracedIrradiance =>
      globalIllumination.enabled &&
      globalIllumination.feed == IrradianceFeed.rayTraced;

  static bool _warnedTracingUnsupported = false;

  static void _warnTracingUnsupported() {
    if (_warnedTracingUnsupported) return;
    _warnedTracingUnsupported = true;
    debugPrint(
      'flutter_scene: IrradianceFeed.rayTraced needs compute, which this '
      'device lacks, so the irradiance field is off. Check '
      'IrradianceFeed.rayTraced.isSupported to pick a feed.',
    );
  }

  /// Computes the linear exposure multiplier for a physical pinhole
  /// camera, the way photographers reason about it: [aperture] (f-stops),
  /// [shutterSpeed] (seconds), and sensor [iso].
  ///
  /// Returns `1 / (1.2 * 2^EV100)` with
  /// `EV100 = log2(aperture^2 / shutterSpeed * 100 / iso)`, matching
  /// Filament's exposure model. Assign the result to [exposure].
  ///
  /// Reference values (sunlit exterior): `aperture: 16, shutterSpeed:
  /// 1/125, iso: 100`. Lower the aperture or ISO, or lengthen the
  /// shutter, to brighten.
  static double physicalCameraExposure({
    required double aperture,
    required double shutterSpeed,
    required double iso,
  }) {
    final ev100 =
        math.log(aperture * aperture / shutterSpeed * 100.0 / iso) / math.ln2;
    return 1.0 / (1.2 * math.pow(2.0, ev100));
  }

  // Resolved once at construction; the capability is fixed per context, so
  // this avoids a backend query per frame. The eager read also makes
  // Scene() fail fast when no usable Flutter GPU context exists, which the
  // GPU-gated test suites rely on to skip without a device.
  final bool _offscreenMsaaSupported = gpu.gpuContext.doesSupportOffscreenMSAA;

  AntiAliasingMode _antiAliasingMode = AntiAliasingMode.auto;
  bool _warnedUnsupportedAntiAliasing = false;
  bool _warnedUnsupportedCaptureMsaa = false;
  bool _warnedMsaaLoadSceneDepth = false;

  // Whether a capture pass that asks for MSAA gets it. Falls back to a single
  // sample, warning once, where the backend cannot multisample offscreen.
  bool _resolveCaptureMsaa(bool requested, String requester) {
    if (!requested || _offscreenMsaaSupported) return requested;
    if (!_warnedUnsupportedCaptureMsaa) {
      _warnedUnsupportedCaptureMsaa = true;
      debugPrint(
        '$requester: enableMsaa is not supported by the active GPU backend; '
        'capturing without MSAA instead.',
      );
    }
    return false;
  }

  // Latches the "nothing was drawn" diagnostic so a one-frame layout transient
  // does not spam. Reset whenever a frame draws, so a later regression prints
  // again. See _reportBlankFrame.
  bool _warnedBlankFrame = false;

  /// The requested anti-aliasing strategy for this [Scene].
  ///
  /// Defaults to [AntiAliasingMode.auto]. The requested mode is always
  /// kept; when it isn't supported by the active Flutter GPU backend
  /// (currently only [AntiAliasingMode.msaa] can be unsupported),
  /// rendering uses [AntiAliasingMode.fxaa] instead and a warning is
  /// printed once in debug mode. Read [effectiveAntiAliasingMode] for the
  /// technique that actually runs, and check support up front with
  /// [isAntiAliasingModeSupported].
  set antiAliasingMode(AntiAliasingMode value) {
    _antiAliasingMode = value;
    if (_resolveAntiAliasingMode(value) == AntiAliasingMode.smaa) {
      _repaintWhenLoaded(SmaaPass.request());
    }
    final supported = value != AntiAliasingMode.msaa || _offscreenMsaaSupported;
    if (!supported && !_warnedUnsupportedAntiAliasing) {
      _warnedUnsupportedAntiAliasing = true;
      debugPrint(
        'Scene.antiAliasingMode: $value is not supported by the active GPU '
        'backend; rendering with $effectiveAntiAliasingMode instead. Use '
        'Scene.isAntiAliasingModeSupported to query support.',
      );
    }
  }

  AntiAliasingMode get antiAliasingMode {
    return _antiAliasingMode;
  }

  /// Whether overlay canvas layers draw with 4x multisampling where the
  /// backend offers it offscreen, which smooths every edge the 2D content
  /// has. On by default.
  ///
  /// Multisampling costs more on some mobile GPUs than everything it
  /// smooths. With it off, sprites and tiles on the pixel grid, analytic
  /// shapes and text draw as before, a path smooths its own edges when drawn
  /// with `smoothEdges`, and rotated sprite edges are left hard.
  bool canvasMultisampling = true;

  /// The anti-aliasing technique that actually runs when this [Scene]
  /// renders.
  ///
  /// Resolves the requested [antiAliasingMode] against the quality tier and
  /// backend support: [AntiAliasingMode.auto] follows
  /// [effectiveRenderQualityTier] ([RenderQualityTier.high] picks
  /// [AntiAliasingMode.msaa] where offscreen MSAA is supported and
  /// [AntiAliasingMode.fxaa] otherwise, medium picks fxaa, low picks none),
  /// and an unsupported [AntiAliasingMode.msaa] request resolves to
  /// [AntiAliasingMode.fxaa]. Never returns [AntiAliasingMode.auto].
  AntiAliasingMode get effectiveAntiAliasingMode =>
      _resolveAntiAliasingMode(_antiAliasingMode);

  AntiAliasingMode _resolveAntiAliasingMode(AntiAliasingMode requested) {
    switch (requested) {
      case AntiAliasingMode.none:
        return AntiAliasingMode.none;
      case AntiAliasingMode.fxaa:
        return AntiAliasingMode.fxaa;
      case AntiAliasingMode.smaa:
        return AntiAliasingMode.smaa;
      case AntiAliasingMode.taa:
        return AntiAliasingMode.taa;
      case AntiAliasingMode.msaa:
        return _offscreenMsaaSupported
            ? AntiAliasingMode.msaa
            : AntiAliasingMode.fxaa;
      case AntiAliasingMode.auto:
        switch (effectiveRenderQualityTier) {
          case RenderQualityTier.low:
            return AntiAliasingMode.none;
          case RenderQualityTier.medium:
            return AntiAliasingMode.fxaa;
          case RenderQualityTier.high:
            return _offscreenMsaaSupported
                ? AntiAliasingMode.msaa
                : AntiAliasingMode.fxaa;
        }
    }
  }

  /// Whether [mode] is supported by the active Flutter GPU backend.
  ///
  /// Every mode except [AntiAliasingMode.msaa] is supported everywhere;
  /// MSAA requires offscreen MSAA support, which a subset of GLES-only
  /// devices lacks. [AntiAliasingMode.auto] always reports supported
  /// since it resolves to a supported technique by definition. Useful for
  /// building settings UI without touching the Flutter GPU API directly.
  static bool isAntiAliasingModeSupported(AntiAliasingMode mode) {
    return mode != AntiAliasingMode.msaa ||
        gpu.gpuContext.doesSupportOffscreenMSAA;
  }

  double _renderScale = 1.0;

  /// Scales the resolution screen views render at, relative to the
  /// display's native resolution. Defaults to `1.0`.
  ///
  /// Values below `1.0` trade sharpness for proportionally less fragment
  /// work on every device (the multiplier applies on top of the device
  /// pixel ratio, so the cost saving is display-relative); values above
  /// `1.0` supersample. Combine a low scale with
  /// [SamplingQuality.none] in [filterQuality] for a pixelated look.
  ///
  /// Per-view overrides via `RenderView.renderScale`. Ignored by views
  /// targeting a `RenderTexture`, whose resolution is the texture's
  /// explicit size. Changing the scale reallocates the view's swapchain
  /// at the new size, so treat it as a settings-style knob rather than a
  /// per-frame animation target.
  double get renderScale => _renderScale;

  set renderScale(double value) {
    assert(
      value.isFinite && value > 0.0,
      'renderScale must be a positive, finite number.',
    );
    if (value != _renderScale) renderStats.restartRate();
    _renderScale = value;
  }

  /// The sampling quality used when compositing screen views onto the
  /// canvas. Defaults to [SamplingQuality.medium].
  ///
  /// This matters most when [renderScale] is not `1.0`. The values map to
  /// concrete sampling modes, [SamplingQuality.none] is nearest-neighbor
  /// (hard pixel blocks), [SamplingQuality.low] is bilinear,
  /// [SamplingQuality.medium] adds mipmaps, and [SamplingQuality.high]
  /// is bicubic where the backend implements it. On native (Impeller),
  /// `high` currently behaves like `medium`, and since the composited
  /// image has no mipmaps every value except `none` resolves to plain
  /// bilinear there; the web renderers (CanvasKit and Skwasm, both
  /// Skia-backed) implement the tiers distinctly, including bicubic.
  ///
  /// Per-view overrides via `RenderView.filterQuality`. Ignored by views
  /// targeting a `RenderTexture` (display filtering belongs to the
  /// consumer there, for example `RenderTextureView.filterQuality`).
  SamplingQuality filterQuality = SamplingQuality.medium;

  /// Views this scene owns and renders every frame, in addition to the
  /// views passed to each [renderViews] call.
  ///
  /// This is the home for views targeting a [RenderTexture]
  /// ([RenderView.target]): add one here and it re-renders whenever the
  /// scene renders, subject to the target's [RenderTexture.update] policy,
  /// without being threaded through every render call. Views in this list
  /// without a target are ignored by [renderViews] (the screen views come
  /// from the call's argument).
  final List<RenderView> views = [];

  /// Casts [ray] through the scene's render geometry and returns the nearest
  /// hit, or null.
  ///
  /// Tests the meshes as rendered (no colliders or physics setup), with the
  /// hit's texture coordinate interpolated from the vertex data. Invisible
  /// subtrees are skipped unless [includeInvisible] is set; nodes must
  /// intersect [layerMask] (against [Node.layers]), have [Node.raycastable]
  /// set, and pass [where] when provided. Distinct from the physics queries
  /// (`PhysicsWorld.raycast`), which test collision shapes.
  SceneRaycastHit? raycast(
    Ray ray, {
    double maxDistance = double.infinity,
    int layerMask = 0xFFFFFFFF,
    bool Function(Node node)? where,
    bool includeInvisible = false,
  }) => raycastNode(
    root,
    ray,
    maxDistance: maxDistance,
    layerMask: layerMask,
    where: where,
    includeInvisible: includeInvisible,
    clipPlanes: clipPlanes,
    sectionBox: sectionBox,
  );

  /// Casts [ray] through the scene's render geometry and returns every hit,
  /// sorted nearest-first. Parameters as in [raycast].
  List<SceneRaycastHit> raycastAll(
    Ray ray, {
    double maxDistance = double.infinity,
    int layerMask = 0xFFFFFFFF,
    bool Function(Node node)? where,
    bool includeInvisible = false,
  }) => raycastNodeAll(
    root,
    ray,
    maxDistance: maxDistance,
    layerMask: layerMask,
    where: where,
    includeInvisible: includeInvisible,
    clipPlanes: clipPlanes,
    sectionBox: sectionBox,
  );

  /// Prepares the rendering resources, such as textures and shaders,
  /// that are used to display models in this [Scene].
  ///
  /// This method ensures all necessary resources are loaded and ready to be
  /// used in the rendering pipeline.
  ///
  /// Returns a [Future] that completes when the initialization is finished,
  /// and that completes with the load's error when it fails. A failure also
  /// resets the resources and leaves the scene not ready to render, so a
  /// caller that awaits this without catching gets the error rather than a
  /// misleading one from the first draw. A later call retries. `SceneView`
  /// passes it to its `errorBuilder`, or reports it and stays on its loading
  /// builder.
  static Future<void> initializeStaticResources() {
    listenForMemoryPressure();
    // A completed future still notifies through the zone that created it, so
    // once loaded each caller gets one of its own.
    if (_readyToRender) return Future<void>.value();
    if (_initializeStaticResources != null) {
      return _initializeStaticResources!;
    }
    _initializeStaticResources = _initializeGpuBackend()
        .then(
          (_) => Future.wait([
            // The app's own variants are extra and never fail the load.
            loadBaseShaderLibrary().then((_) => loadExactShaderVariants()),
            Material.initializeStaticResources(),
            // The physical material shaders and the SMAA tables load on
            // first use or through preload, so a scene using neither never
            // pays for them.
          ]),
        )
        // The probe and environment builds draw outside a frame, which must
        // wait until the GPU can take them.
        .then((_) => awaitGpuReady())
        // Needs the shader library, so it runs after the load and before
        // rendering unblocks (environment radiance builds consult it).
        .then((_) => probePlatformMipSampling())
        .then((_) {
          _readyToRender = true;
        })
        .onError<Object>((e, stacktrace) {
          // Only a successful load marks the scene ready to render;
          // rendering with these resources missing throws mid-frame.
          // The memoized future is reset so a later call retries.
          log(
            'Failed to initialize static Flutter Scene resources',
            error: e,
            stackTrace: stacktrace,
          );
          _initializeStaticResources = null;
          // Rethrow so an awaiting caller sees the real cause. Completing
          // normally here left the failure visible only through
          // `dart:developer` log(), which web does not surface, and sent
          // the developer to the baseShaderLibrary getter's "await
          // initializeStaticResources()" instead, the call they just made.
          Error.throwWithStackTrace(e, stacktrace);
        });
    return _initializeStaticResources!;
  }

  /// The root [Node] of the scene graph.
  ///
  /// All [Node] objects in the scene are connected to this node, either directly or indirectly.
  /// Transformations applied to this [Node] affect all child [Node] objects.
  final Node root = Node();

  /// The flat list of drawable items the render passes iterate.
  ///
  /// Kept in sync by the node graph as mesh-bearing nodes are added and
  /// removed. Engine-internal; not part of the stable public API.
  final RenderScene renderScene = RenderScene();

  // Builds the per-frame data texture carrying the scene's point, spot, and
  // extra directional lights. Rebuilt once per frame in [render].
  final PunctualLightBuffer _punctualLightBuffer = PunctualLightBuffer();

  /// How many drawable items (or, under clustered lighting, screen froxels)
  /// dropped punctual lights last frame because more lights reached them than
  /// the per-slice budget can shade. Zero when everything fit. A persistent
  /// nonzero value means light ranges need authoring (an unranged light
  /// reaches everything) or large meshes need splitting.
  /// {@category Lighting and environment}
  int get punctualLightOverflowCount =>
      _punctualLightBuffer.overflowedItemCount;

  // The lights that held a shadow slot last frame, and the in-view ones that
  // asked for one and missed, by identity. Refreshed once per frame alongside
  // the caster selection; empty until the first frame renders.
  final Set<Object> _grantedShadowCasters = Set.identity();
  final Set<Object> _droppedShadowCasters = Set.identity();

  /// How many lights asked to cast a shadow last frame but got no slot in the
  /// shared shadow atlas, which caps shadow-casting spots and point lights
  /// separately (see `kMaxSpotShadows` and `kMaxPointShadows`).
  ///
  /// Only lights whose range reaches what a view sees compete; the slots go
  /// to the ones that appear largest. The losers still light the scene; they
  /// just throw no shadow, silently. A nonzero value means more shadowed
  /// local lights are in view than the atlas holds, so some authored shadows
  /// are not being drawn.
  /// {@category Lighting and environment}
  int get shadowCasterOverflowCount => _droppedShadowCasters.length;

  /// Whether [lightComponent] (a `SpotLightComponent` or
  /// `PointLightComponent`) held a shadow slot last frame.
  ///
  /// False for a light that does not cast at all, one whose range misses
  /// every view (its shadow could not be seen), and one that lost the slot to
  /// the budget. [isShadowCasterDropped] picks out only the last.
  /// {@category Lighting and environment}
  bool isShadowCasterGranted(Object lightComponent) =>
      _grantedShadowCasters.contains(lightComponent);

  /// Whether [lightComponent] (a `SpotLightComponent` or
  /// `PointLightComponent`) asked for a shadow last frame, was in view, and
  /// got no slot, one of the lights [shadowCasterOverflowCount] counts.
  ///
  /// Unlike a false [isShadowCasterGranted], this excludes lights whose
  /// shadow could not have been seen anyway, so editors can flag exactly the
  /// shadows the budget is hiding.
  /// {@category Lighting and environment}
  bool isShadowCasterDropped(Object lightComponent) =>
      _droppedShadowCasters.contains(lightComponent);

  // Records this frame's caster selection for the two queries above.
  void _recordShadowCasterBudget({
    required SpotShadowFrame? spotShadows,
    required PointShadowFrame? pointShadows,
  }) {
    _grantedShadowCasters.clear();
    _droppedShadowCasters.clear();
    if (spotShadows != null) {
      _grantedShadowCasters.addAll(spotShadows.casters);
      _droppedShadowCasters.addAll(spotShadows.dropped);
    }
    if (pointShadows != null) {
      _grantedShadowCasters.addAll(pointShadows.casters);
      _droppedShadowCasters.addAll(pointShadows.dropped);
    }
  }

  // The union of what this frame's views see: every screen, external and
  // texture view, their planar reflections, and any pending reflection-probe
  // capture (which sees everything). [viewSizeOf] sizes a view without a
  // render texture.
  ShadowViewVolumes _shadowViewVolumes(
    List<RenderView> views,
    Size2D Function(RenderView view) viewSizeOf,
  ) {
    final eyes = <Vector3>[];
    final frustums = <Frustum>[];
    void add(Camera camera, Size2D size) {
      if (size.isEmpty) return;
      eyes.add(camera.position);
      frustums.add(cullingFrustumOf(camera, size));
    }

    for (final view in this.views) {
      final target = view.target;
      if (target == null) continue;
      add(
        view.camera,
        Size2D(target.width.toDouble(), target.height.toDouble()),
      );
    }
    for (final view in views) {
      final target = view.target;
      add(
        view.camera,
        target != null
            ? Size2D(target.width.toDouble(), target.height.toDouble())
            : viewSizeOf(view),
      );
    }
    var omnidirectional = false;
    for (final probe in renderScene.reflectionProbeComponents) {
      if (!probe.capturePending) continue;
      omnidirectional = true;
      eyes.add(probe.worldCenter);
    }
    return ShadowViewVolumes(
      eyes: eyes,
      frustums: omnidirectional ? null : frustums,
      mirrors: [
        for (final reflector in renderScene.planarReflectorComponents)
          if (reflector.enabled && reflector.node.internalEffectiveVisible)
            reflector.worldPlane(),
      ],
    );
  }

  /// Whether punctual lights shade through per-view froxel clustering (the
  /// view frustum subdivided into screen tiles and depth slices, each shading
  /// only the lights that reach it) instead of per-object light lists. On by
  /// default for perspective and orthographic views, and it honors light
  /// channels. A frame falls back to the per-object path only when a light
  /// and a node both carry a channel mask that is negative or sets a bit
  /// above 23. Clustering removes the per-object light cap, so a large mesh
  /// reached by many lights shades them all. Disable to compare, or to force
  /// the per-object path.
  /// {@category Lighting and environment}
  bool punctualLightClustering = true;

  /// How many frames of GPU work may be outstanding before a screen view
  /// presents its previous image again instead of encoding a new frame.
  ///
  /// The Vulkan and Metal backends encode and queue GPU work on the thread
  /// that calls [render]. Once the GPU falls behind, Android's Vulkan drivers
  /// block that thread for the backlog (the queue is serialized with the
  /// raster thread's own submissions), so a GPU-bound scene stalls the UI
  /// thread and everything else on it. Pacing instead re-presents the last frame
  /// once [maxGpuFramesInFlight] frames are still running; the scene updates
  /// at the rate the GPU finishes frames, which it did anyway. Scene time
  /// still advances on a paced frame.
  ///
  /// Defaults to 2 on iOS and macOS, where Metal queues a second frame
  /// without stalling either thread. There a limit of 1 can halve the frame
  /// rate of a scene the GPU has room for, since the GPU clocks down until
  /// each frame barely fits a vsync and a held frame then misses the next.
  /// It is also 2 on web, where completion is only seen after a trip through
  /// the event loop, so a limit of 1 holds frames the GPU has already finished.
  /// Elsewhere it defaults to 1. On Android's Vulkan backend a second frame
  /// blocks this thread or the raster thread once the GPU falls behind, which
  /// slows the whole app, and on GLES it gains little. An Android game whose
  /// 3D view matters more than the rest of its UI can still set 2. Set to 0 to
  /// always encode. Only screen views pace; render-to-texture views always
  /// render.
  /// {@category Rendering}
  int get maxGpuFramesInFlight => _maxGpuFramesInFlight;
  int _maxGpuFramesInFlight = defaultMaxGpuFramesInFlight;
  set maxGpuFramesInFlight(int value) {
    _maxGpuFramesInFlight = value;
    if (_paceHeld &&
        (value <= 0 || rendererSubmissions.framesInFlight < value)) {
      _releasePace(notify: !_disposed);
    }
  }

  // The frame's shared spot and point shadow tiles while render() runs.
  SharedShadowAtlas? _sharedShadowAtlas;
  RenderView? _sharedShadowAnchor;

  /// Frames a screen view has presented from its previous image because the
  /// GPU was [maxGpuFramesInFlight] frames behind. A diagnostic counter.
  /// {@category Rendering}
  int get pacedFrameCount => _pacedFrameCount;
  int _pacedFrameCount = 0;

  // The part of each screen view's image last presented, by view index.
  final Map<int, Rect2D> _presentedSource = {};

  /// Notifies when the scene wants painting again outside any repaint the
  /// app drives: a screen view held its previous image because the GPU was
  /// [maxGpuFramesInFlight] frames behind, and that work has now finished.
  /// [SceneView] listens. A custom painter that repaints only on demand
  /// should pass this as its `repaint`, or the held frame never shows.
  /// {@category Rendering}
  SceneListenable get repaintRequested => _repaintRequested;

  /// Whether the [repaintRequested] notification being delivered reports a
  /// change to the scene, which a view that already renders every frame it
  /// paces picks up without a repaint of its own.
  @internal
  bool get repaintRequestIsSceneChange => _repaintRequested.isSceneChange;
  late final _RepaintRequest _repaintRequested = _RepaintRequest(
    _onRepaintListenersChanged,
  );
  bool _paceHeld = false;

  // Asks for a repaint once the GPU work that paced a frame completes. The
  // listener lives only while a frame is held.
  void _holdPace() {
    if (_paceHeld) return;
    _paceHeld = true;
    rendererSubmissions.addCompletionListener(_onPaceRelease);
  }

  void _releasePace({required bool notify}) {
    if (!_paceHeld) return;
    rendererSubmissions.removeCompletionListener(_onPaceRelease);
    _paceHeld = false;
    if (notify) {
      _repaintRequested.notify();
    }
  }

  void _onPaceRelease() {
    if (_disposed) {
      _releasePace(notify: false);
      return;
    }
    if (_maxGpuFramesInFlight > 0 &&
        rendererSubmissions.framesInFlight >= _maxGpuFramesInFlight) {
      return;
    }
    _releasePace(notify: true);
  }

  /// How many overlap-safe scene color captures a frame may open for
  /// materials that read the opaque scene behind them (transmission), from 1
  /// to [maxSceneColorCaptureBatches]. Readers whose screen bounds overlap
  /// each get a fresh capture of everything drawn before them, and each
  /// capture is a full-resolution copy plus a new render pass. Once the cap
  /// is reached the remaining readers share the last snapshot, so they stop
  /// seeing each other through glass. Null (the default) follows
  /// [effectiveRenderQualityTier]: the full budget on high, two on medium,
  /// one on low (every reader shares one capture, the cost of a single
  /// reader). See [effectiveSceneColorCaptureBatches].
  /// {@category Rendering}
  int? sceneColorCaptureBatches;

  /// The capture budget in effect, [sceneColorCaptureBatches] clamped, or the
  /// tier's default when it is null.
  /// {@category Rendering}
  int get effectiveSceneColorCaptureBatches {
    final explicit = sceneColorCaptureBatches;
    if (explicit != null) return explicit.clamp(1, maxSceneColorCaptureBatches);
    switch (effectiveRenderQualityTier) {
      case RenderQualityTier.low:
        return 1;
      case RenderQualityTier.medium:
        return 2;
      case RenderQualityTier.high:
        return maxSceneColorCaptureBatches;
    }
  }

  /// The scene's primary camera.
  ///
  /// A `SceneView` with no `camera`, `cameraBuilder`, or `viewsBuilder`
  /// renders through this. It resolves to an explicit override (assign any
  /// [Camera] here) if set, otherwise to the first [CameraComponent] mounted
  /// in the scene (auto-promotion), otherwise to the current `Camera2D`'s 3D
  /// camera, otherwise null. When it is null, a
  /// `SceneView` falls back to a default camera so a scene with no camera set
  /// up still renders.
  ///
  /// Assigning a value sets the override; assign null to clear it and revert
  /// to auto-promotion. See also [CameraComponent.makeActive].
  /// {@category Rendering}
  Camera? get camera => renderScene.primaryCamera;
  set camera(Camera? value) => renderScene.cameraOverride = value;

  /// Handles the creation and management of render targets for this [Scene].
  final Surface surface = Surface();

  bool _disposed = false;

  /// Whether [dispose] has run.
  bool get isDisposed => _disposed;

  /// Releases the render targets this scene keeps across frames: each view's
  /// output ring and transient attachment pool, and the history textures of
  /// temporal anti-aliasing, global illumination, auto exposure,
  /// screen-space indirect light, cached shadows, punctual lights, probe
  /// captures, and planar reflections.
  ///
  /// The textures become unreachable from the scene at this call, even if the
  /// scene object lives on. The GPU memory itself frees once those textures
  /// are collected. The scene graph is left as it is.
  ///
  /// A pending [captureRenderGraph] completes with a [StateError], and a
  /// [warmUp] in progress stops. A later [render], [renderViews], [warmUp],
  /// [captureRenderGraph], [captureEnvironment], [bakeIrradianceField], or a
  /// bake stepper taken before the call throws a [StateError]. Calling dispose
  /// again does nothing.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _picker.dispose();
    removeMaterialMutationListener(_materialListener);
    EngineLightingUniforms.forgetLighting();
    _releasePace(notify: false);
    surface.dispose();
    _externalSurface.dispose();
    // The targets an upscaled view renders into at its own size.
    renderQuality.upscaler?.source.dispose();
    _disposeTaaStates();
    _disposeCustomHistoryStores();
    _disposeSvgfStates();
    _irradianceField.dispose();
    _punctualLightBuffer.releaseTextures();
    _autoExposureState = null;
    _directionalShadowCache?.dispose();
    _directionalShadowCache = null;
    _spotShadowCache?.dispose();
    _spotShadowCache = null;
    _pointShadowCache?.dispose();
    _pointShadowCache = null;
    _ssgiHistoryColor = null;
    _ssgiHistoryViewProjection = null;
    _probeCapturePool?.clear();
    _probeCapturePool = null;
    _liveTextureMipPool?.clear();
    _liveTextureMipPool = null;
    _liveTextureMipIdleFrames = 0;
    for (final reflector in renderScene.planarReflectorComponents) {
      reflector.internalDistributeFrame(null);
    }
    _planarCaptureResources.clear();
    debugLastPlanarCapturePasses = const [];
    final pending = _pendingGraphCapture;
    _pendingGraphCapture = null;
    _graphCaptureTimeout?.cancel();
    _graphCaptureTimeout = null;
    pending?.completer.completeError(
      StateError('The scene was disposed before a frame was captured'),
    );
  }

  /// The history holders that keep textures across frames, by name.
  @visibleForTesting
  Set<String> get debugHeldHistoryTargets => {
    if (_liveTaaStates.isNotEmpty) 'taa',
    if (_liveCustomHistoryStores.any((s) => s.isNotEmpty)) 'customHistory',
    if (_liveSvgfStates.any((s) => s.isAllocated)) 'svgf',
    if (_irradianceField.layout != null) 'irradiance',
    if (_autoExposureState != null) 'autoExposure',
    if (_directionalShadowCache != null) 'shadowCache',
    if (_spotShadowCache?.hasTextures == true) 'spotShadowCache',
    if (_pointShadowCache?.hasTextures == true) 'pointShadowCache',
    if (_ssgiHistoryColor != null) 'ssgi',
    if (_punctualLightBuffer.debugHoldsTextures) 'punctualLights',
    if (_probeCapturePool != null) 'probe',
    if (_liveTextureMipPool != null) 'liveTextureMip',
    if (_planarCaptureResources.isNotEmpty) 'planar',
  };

  void _checkNotDisposed(String operation) {
    if (_disposed) {
      throw StateError('Scene.$operation called after Scene.dispose');
    }
  }

  /// Transient-uniform allocator, created once and reused every frame.
  /// The image-based-lighting environment, or null to use the engine's
  /// default (the built-in procedural [EnvironmentMap.studio], built
  /// lazily on first render).
  ///
  /// Assign an [EnvironmentMap] to override it. A [PhysicallyBasedMaterial]
  /// can override this per material.
  EnvironmentMap? environment;

  /// Scalar multiplier applied to [environment]'s contribution. `1.0`
  /// (the default) is neutral.
  double environmentIntensity = 1.0;

  /// Rotation applied to the image-based-lighting [environment] when it is
  /// sampled. Identity (the default) leaves the environment unrotated.
  Matrix3 environmentTransform = Matrix3.identity();

  /// The visible background drawn behind the scene, or null (the default)
  /// to clear to transparent.
  ///
  /// Decoupled from the image-based lighting ([environment]): a default
  /// [Skybox] with an [EnvironmentSkySource] shows that same environment
  /// (optionally blurred), but the two can be set independently. The engine
  /// draws the skybox behind all geometry; you do not place any geometry.
  Skybox? skybox;

  /// Loads an equirectangular image ([EnvironmentMap.fromEquirectImageAsset],
  /// so Radiance `.hdr`, OpenEXR `.exr`, or a standard sRGB image), lights the
  /// scene with it, and (when [showSkybox]) shows it as the [skybox]. A
  /// one-call setup so [environment] and [skybox] cannot drift apart.
  ///
  /// [skyBlur] blurs the visible sky (0 sharp, 1 fully blurred) without
  /// touching the lighting. [intensity], [exposure], and [rotationY] set
  /// [environmentIntensity], [exposure], and [environmentTransform]; each
  /// defaults to null, which leaves the scene's current value untouched.
  /// [maxWidth] caps the working equirect for high-dynamic-range sources
  /// (see [EnvironmentMap.fromEquirectImageBytes]).
  ///
  /// Clears [skyEnvironment], which would otherwise own [environment] and
  /// re-bake over the loaded image on its next refresh. In debug builds the
  /// load re-runs automatically when the asset's content changes on hot
  /// reload, as long as the loaded environment is still active.
  ///
  /// Overlapping calls resolve to the most recent one; an earlier call that
  /// finishes late does not clobber a later call's environment.
  Future<void> loadEnvironment(
    String assetPath, {
    bool showSkybox = true,
    double skyBlur = 0.0,
    double? intensity,
    double? exposure,
    double? rotationY,
    int maxWidth = 4096,
    AssetSource? bundle,
  }) async {
    final epoch = ++_environmentLoadEpoch;
    final map = await EnvironmentMap.fromEquirectImageAsset(
      assetPath: assetPath,
      maxWidth: maxWidth,
      bundle: bundle,
    );
    if (epoch != _environmentLoadEpoch) return;
    skyEnvironment = null;
    environment = map;
    if (intensity != null) environmentIntensity = intensity;
    if (exposure != null) this.exposure = exposure;
    if (rotationY != null) environmentTransform = Matrix3.rotationY(rotationY);
    skybox = showSkybox
        ? Skybox(EnvironmentSkySource(blurriness: skyBlur))
        : null;
    if (!kDebugMode) return;
    // Weak captures so the registration never keeps the scene (or a replaced
    // environment) alive; the coordinator prunes it once the scene is gone.
    final weakScene = WeakReference(this);
    final weakMap = WeakReference(map);
    HotReloadCoordinator.instance.registerEnvironment(
      this,
      assetKey: assetPath,
      bundle: bundle,
      onReload: () async {
        final scene = weakScene.target;
        // Reload only while the loaded environment is still active; an
        // environment the caller swapped in manually is left alone.
        if (scene == null || !identical(scene.environment, weakMap.target)) {
          return;
        }
        await scene.loadEnvironment(
          assetPath,
          showSkybox: showSkybox,
          skyBlur: skyBlur,
          intensity: intensity,
          exposure: exposure,
          rotationY: rotationY,
          maxWidth: maxWidth,
          bundle: bundle,
        );
      },
    );
  }

  // Orders overlapping loadEnvironment calls; only the newest applies.
  int _environmentLoadEpoch = 0;

  /// Drives [environment] from a sky on a refresh policy, or null (the
  /// default) to leave [environment] caller-managed.
  ///
  /// While set, the binding owns [environment]: the sky is baked into the
  /// image-based lighting when the binding is assigned, then re-baked per
  /// [SkyEnvironment.refresh] (manually invalidated, on an interval, or every
  /// frame). Setting it back to null keeps the last baked environment.
  SkyEnvironment? skyEnvironment;

  SunLight? _sunLight;

  /// Aims [directionalLight] at a sky's sun so cast shadows track the sky.
  ///
  /// While set, the binding owns [directionalLight]: each frame the engine
  /// points the light opposite the sky's sun and recolors it. Clearing it
  /// (setting null) removes the light the binding was driving. Pair it with a
  /// [skyEnvironment] on the same sky so soft IBL and the hard shadow agree.
  SunLight? get sunLight => _sunLight;

  set sunLight(SunLight? value) {
    markSceneEntryPoint(SceneEntryPoint.directionalLight);
    // The binding owns the convenience light; when it is cleared, retire the
    // light it was driving so shadows stop.
    if (value == null &&
        _sunLight != null &&
        identical(directionalLight, _sunLight!.light)) {
      _setDirectionalLight(null);
    }
    _sunLight = value;
  }

  // The component backing the [directionalLight] convenience: a single
  // light attached to [root]. Null when no scene-level light is set.
  DirectionalLightComponent? _directionalLightComponent;

  /// A single analytic directional light (e.g. a sun) layered on top of
  /// the image-based lighting. Null (the default) means IBL only.
  ///
  /// This is a convenience over attaching a [DirectionalLightComponent] to
  /// a node: the light is attached to [root] (so its direction is the
  /// light's own [DirectionalLight.direction], unaffected by any node
  /// transform). For lights that should move or aim with a node, attach a
  /// [DirectionalLightComponent] to that node instead. The renderer selects
  /// the highest-priority directional light for cascaded shadows and other
  /// single-sun features; all directional lights contribute direct lighting.
  DirectionalLight? get directionalLight => _directionalLightComponent?.light;

  set directionalLight(DirectionalLight? value) {
    markSceneEntryPoint(SceneEntryPoint.directionalLight);
    _setDirectionalLight(value);
  }

  // [directionalLight]'s setter for the engine's own use, which does not
  // tell the build the app sets one.
  void _setDirectionalLight(DirectionalLight? value) {
    final existing = _directionalLightComponent;
    if (existing != null) {
      root.removeComponent(existing);
      _directionalLightComponent = null;
    }
    if (value != null) {
      final component = DirectionalLightComponent.fromLightDirection(value);
      root.addComponent(component);
      _directionalLightComponent = component;
    }
  }

  HemisphereLightComponent? _hemisphereLightComponent;

  /// Optional two-tone ambient hemisphere light layered on top of the scene's
  /// diffuse image-based lighting. Null (the default) adds no pass or cost.
  ///
  /// Convenience over attaching a [HemisphereLightComponent] to [root].
  /// {@category Lighting and environment}
  HemisphereLight? get hemisphereLight => _hemisphereLightComponent?.light;

  set hemisphereLight(HemisphereLight? value) {
    final existing = _hemisphereLightComponent;
    if (existing != null) {
      root.removeComponent(existing);
      _hemisphereLightComponent = null;
    }
    if (value != null) {
      final component = HemisphereLightComponent(
        value,
        useLightDirection: true,
      );
      root.addComponent(component);
      _hemisphereLightComponent = component;
    }
  }

  /// Whether camera passes store depth reversed, 1 at the near plane and 0 at
  /// the far plane.
  ///
  /// A float depth buffer has fine steps near zero, and reversing puts them
  /// in the distance, where the standard mapping is coarsest. With float
  /// depth (Metal, and the web on browsers with clip control) this spreads
  /// precision almost evenly over distance, so distant surfaces a few
  /// centimetres apart stay distinct instead of flickering (z-fighting). On
  /// 24-bit depth it changes nothing. Shadow maps, the public projection,
  /// and every depth effect read the same values either way.
  ///
  /// It costs nothing per frame. Turn it off only for a custom
  /// `ShaderMaterial` vertex shader that writes clip-space depth assuming the
  /// standard mapping (a sky drawn at `z = w`, say), or override
  /// [RenderView.reversedDepth] on the view that needs the standard mapping
  /// while other views keep reversed depth. Defaults to true.
  bool reversedDepth = true;

  /// Whether exactly coplanar surfaces of different materials resolve to a
  /// stable winner instead of flickering (z-fighting).
  ///
  /// Each material without an explicit `Material.depthLayer` gets an
  /// automatic rank from its creation order, and each instance one from its
  /// position, and is pushed back from the camera by up to half a pixel of
  /// its depth slope by rank, so overlapping faces in one plane stop trading
  /// pixels as the camera moves. Positive layers always draw over every rank.
  /// The rank is arbitrary, so an overlay that should show can end up
  /// consistently hidden, and surfaces a sliver apart (a road a centimetre
  /// above the ground, far off) can swap. Prefer fixing the overlap or
  /// setting `depthLayer`, and use this as a safety net for generated
  /// content. Experimental. Defaults to false.
  bool coplanarTieBreak = false;

  /// Whether perspective views rasterize with a near plane fitted to the
  /// content they draw, each frame.
  ///
  /// Depth precision scales with the near plane, so a camera that never gets
  /// close to anything (a chase, orbit, or aerial camera) wastes most of it on
  /// the default `0.1`, and surfaces a few centimetres apart flicker
  /// (z-fighting) in the distance. With this on, the projection's `near` is a
  /// floor: the engine raises the plane it rasterizes with to just short of
  /// the nearest thing the view draws, judged from bounds, so nothing visible
  /// is ever clipped and the image changes only in precision. Picking, the
  /// public projection, and shadow cascades keep the authored plane.
  ///
  /// Costs one bounds query per view per frame. Turn it off when something
  /// draws near the camera outside the scene's bounds (a custom pass, or a
  /// vertex shader that moves geometry beyond its bounds), or override
  /// [RenderView.fitNearPlane] on the view that needs its authored near plane
  /// while other views keep fitting. Defaults to true.
  ///
  /// The fitted plane moves from frame to frame, so `gl_FragCoord.z` in a
  /// material or pass does not match the camera's own projection matrix. Read
  /// `RenderPassContext.sceneDepthLinear` or compute depth from a matrix
  /// instead.
  bool fitNearPlane = true;

  /// Linear exposure multiplier applied to the HDR scene color before
  /// tone mapping. `1.0` (the default) is neutral; see
  /// [physicalCameraExposure] to derive a value from camera settings.
  double exposure = 1.0;

  /// Tone mapping operator used when resolving the HDR scene color to the
  /// display image. Defaults to [ToneMappingMode.pbrNeutral], which rolls off
  /// highlights, so even unlit white resolves below 255.
  ///
  /// To match Flutter widget colors exactly, use [ToneMappingMode.linear] at
  /// an [exposure] of 1 with colors set through `setBaseColor`, or keep the
  /// curve and mark just those surfaces `UnlitMaterial.displayReferred`.
  ToneMappingMode toneMapping = ToneMappingMode.pbrNeutral;

  /// World-space planes that cut the scene. Whatever lies on the negative
  /// side of any of them (where [Plane.distanceToVector3] is below zero) is
  /// not drawn, casts no shadow and is missed by [raycast]. At most
  /// [kMaxClipPlanes] apply.
  ///
  /// Assign a list, since the default is empty and fixed. The planes in it
  /// are read every frame, so moving one in place animates the cut. A
  /// material opts out with `Material.clipsToScene` and adds planes of its
  /// own with `Material.clipPlanes`, which also says what is not cut.
  // TODO(clip-planes): traced global illumination and baked irradiance still
  // see the whole mesh.
  List<Plane> get clipPlanes => _clipPlanes;
  List<Plane> _clipPlanes = const [];
  set clipPlanes(List<Plane> value) {
    _clipPlanes = value;
    clipInUse = true;
    _clipResolver = _resolveClipPlanes;
  }

  /// A box that cuts away whatever of the scene lies outside it, on top of
  /// [clipPlanes]. Null for none.
  SectionBox? get sectionBox => _sectionBox;
  SectionBox? _sectionBox;
  set sectionBox(SectionBox? value) {
    _sectionBox = value;
    if (value != null) {
      clipInUse = true;
      _clipResolver = _resolveClipPlanes;
    }
  }

  /// Fills the faces [clipPlanes] and [sectionBox] cut through closed meshes
  /// with this material, so a sectioned model reads as solid. Null leaves
  /// them open.
  ///
  /// The fill is one polygon a plane, in world space with texture
  /// coordinates in world units along the plane, so a hatch pattern keeps
  /// its scale. It is drawn for opaque meshes whose material leaves
  /// `Material.capsSections` on, and only a mesh that is closed gets a clean
  /// fill. Caps are drawn in the color pass alone, so they cast no shadow.
  // TODO(section-caps): write caps into the depth prepass and the shadow
  // maps too, so ambient occlusion sees them and a cut mesh shadows as a
  // solid.
  // TODO(section-caps): cap each mesh with a material of its own, for a cut
  // that shows what each part is made of.
  Material? get sectionCapMaterial => _sectionCapMaterial;
  Material? _sectionCapMaterial;
  set sectionCapMaterial(Material? value) {
    _sectionCapMaterial = value;
    if (value != null) {
      SceneEncoder.sectionCapPass = SceneEncoder.encodeSectionCaps;
      _capFitter = _fitSectionCaps;
    }
  }

  int _clipSignature = 0;
  int _clipOwnEpoch = 0;
  SectionCaps? _sectionCaps;
  final Aabb3 _capBounds = Aabb3();

  // What resolves the clip planes and fits the section caps each frame.
  // Each is set by the setter that first gives it something to do, so an
  // app that never clips, or never caps, has no path to that code at all.
  void Function()? _clipResolver;
  void Function(FrameClip clip)? _capFitter;

  void _resolveClip() {
    final resolve = _clipResolver;
    if (resolve != null) {
      resolve();
      return;
    }
    if (!clipInUse) return;
    // Another scene's planes may still be the current ones. This scene has
    // none, though one of its materials may.
    FrameClip.current = FrameClip.none;
    if (FrameClip.ownEpoch != _clipOwnEpoch) {
      _clipOwnEpoch = FrameClip.ownEpoch;
      renderScene.markStaticShadowDirty();
    }
  }

  /// Resolves this scene's clip planes as the start of a frame does.
  @visibleForTesting
  void debugResolveClip() => _resolveClip();

  // Fits a cap polygon to each scene plane, out to the scene's bounds.
  void _fitSectionCaps(FrameClip clip) {
    final capMaterial = _sectionCapMaterial;
    if (capMaterial == null || clip.sceneCount == 0) return;
    _capBounds.min.setValues(double.infinity, double.infinity, double.infinity);
    _capBounds.max.setValues(
      -double.infinity,
      -double.infinity,
      -double.infinity,
    );
    if (!renderScene.bvh.expandToInclude(_capBounds)) return;
    final caps = _sectionCaps ??= SectionCaps();
    caps.update(clip.sceneRows, clip.sceneCount, _capBounds);
    clip
      ..caps = caps
      ..capMaterial = capMaterial;
  }

  // Packs the clip planes for the passes about to cull and draw, and drops
  // the cached shadows a moved plane leaves stale.
  void _resolveClipPlanes() {
    final clip = FrameClip.resolve(clipPlanes, sectionBox);
    FrameClip.current = clip;
    _capFitter?.call(clip);
    if (clip.sceneSignature != _clipSignature ||
        FrameClip.ownEpoch != _clipOwnEpoch) {
      _clipSignature = clip.sceneSignature;
      _clipOwnEpoch = FrameClip.ownEpoch;
      renderScene.markStaticShadowDirty();
    }
  }

  /// The lighting features this scene turns on, as the app declared them
  /// with [SceneFeatures.define], or null for none declared.
  ///
  /// It changes nothing about how the scene draws. With
  /// `shader_variants: exact` the build compiles a shader variant for each
  /// declared set, and a debug build says when a frame uses a feature this
  /// one leaves out, which then draws with a broader shader.
  SceneFeatures? features;

  /// AgX reference white. Only used by [ToneMappingMode.agx].
  double agxWhite = 16.29;

  /// AgX curve contrast. Only used by [ToneMappingMode.agx].
  double agxContrast = 1.25;

  /// Built-in post-processing settings, such as color grading. Every
  /// effect is off by default.
  final PostProcessSettings postProcess = PostProcessSettings();

  /// Surface debug views: show a resolved material channel, a geometry
  /// attribute, an identity color, or a validation flag in place of the lit
  /// result, optionally split against it, plus overlays such as wireframe.
  ///
  /// Works in every build. While anything here is active the frame skips
  /// its post effects, temporal and post anti-aliasing, so the pixels on
  /// screen are the values the materials produced. A `Node.debugView`
  /// overrides [SceneDebugSettings.view] for its subtree.
  /// {@category Rendering}
  final SceneDebugSettings debug = SceneDebugSettings();

  /// The id of the active surface debug view in [DebugViewRegistry], or
  /// `none`. Setting an unknown id throws an [ArgumentError].
  /// {@category Rendering}
  String get debugViewId => debug.viewId;
  set debugViewId(String id) {
    markSceneEntryPoint(SceneEntryPoint.debugViews);
    final entry = DebugViewRegistry.byId(id);
    if (entry == null) {
      throw ArgumentError.value(id, 'id', 'Not a registered debug view');
    }
    debug.view = entry.view;
  }

  // The per-frame debug view state, or null when nothing debug-related is
  // active (the common case, which costs nothing).
  DebugViewFrame? _debugViewFrame(Size2D pixelSize) {
    final hasOverrides = Node.debugViewOverrideCount > 0;
    if (!debug.isActive && !hasOverrides) return null;
    final split = debug.split;
    return DebugViewFrame(
      sceneView: debug.view,
      splitPixels: split == null
          ? -1.0
          : split.clamp(0.0, 1.0) * pixelSize.width,
      splitView: debug.splitView?.isActive == true ? debug.splitView : null,
      hasNodeOverrides: hasOverrides,
      overlays: Set.of(debug.overlays),
      splitOverlays: split == null ? const {} : Set.of(debug.splitOverlays),
      wireframeColor: debug.wireframeColor,
    );
  }

  /// The scene's blendable look (image-based lighting, exposure, tone mapping,
  /// and post-processing) as a copyable value.
  ///
  /// Reading snapshots the current look; assigning applies one. Use
  /// [EnvironmentSettings.lerp] to interpolate between two looks for a scripted
  /// transition (drive `t` from an animation each frame).
  EnvironmentSettings get environmentSettings =>
      EnvironmentSettings.fromScene(this);
  set environmentSettings(EnvironmentSettings value) {
    markSceneEntryPoint(SceneEntryPoint.environmentSettings);
    value.applyTo(this);
  }

  /// The global base look that [environmentVolumes] blend over.
  ///
  /// Set this and add volumes to drive the scene look spatially: each frame the
  /// engine blends the volumes over this base by the camera position and
  /// applies the result to the live look fields. Null (the default) disables
  /// volume blending, the live fields are used directly.
  EnvironmentSettings? baseEnvironment;

  /// Environment volumes blended over [baseEnvironment] by camera position, so
  /// the look transitions as the camera moves between areas. Ignored when
  /// [baseEnvironment] is null. See [EnvironmentVolume].
  final List<EnvironmentVolume> environmentVolumes = [];

  // The secondary image-based-lighting environment and the factor blending the
  // live [environment] toward it this frame, resolved from the volume blend so
  // reflections and ambient cross-fade instead of switching. Null/0 when a
  // single environment is in effect. Read by the render path into ScenePass.
  // Last frame's scene color, held one frame for the screen-space
  // indirect-light gather (the transient pool's two-frame ring keeps the
  // texture valid until then).
  gpu.Texture? _ssgiHistoryColor;

  // The view-projection that rendered [_ssgiHistoryColor], so the gather can
  // reproject its radiance taps to where each point sat last frame. Null
  // until the first indirect-light frame stores one.
  Matrix4? _ssgiHistoryViewProjection;

  EnvironmentMap? _crossfadeEnvironment;
  double _crossfadeBlend = 0.0;

  // Reused across probe-capture faces; each face's beginFrame recycles the
  // previous face's intermediate attachments, which is safe on one
  // submission queue (the GPU executes the faces in submission order).
  TransientTexturePool? _probeCapturePool;
  TransientTexturePool? _liveTextureMipPool;
  int _liveTextureMipIdleFrames = 0;

  // Cross-frame planar reflection capture targets, one per active reflection
  // group, keyed by the shared group id (or the reflector component for an
  // ungrouped one). Pruned as groups disappear.
  final Map<Object, _PlanarCaptureResources> _planarCaptureResources = {};

  /// The planar reflection capture passes built for the most recent capturing
  /// view, for tests that assert graph composition. Empty when no reflector
  /// captured.
  @visibleForTesting
  List<PlanarReflectionCapturePass> debugLastPlanarCapturePasses = const [];

  /// Called with every shadow atlas layout the scene plans: the frame's, each
  /// view's, and each capture's.
  @visibleForTesting
  void Function(ShadowAtlasLayout? layout)? debugOnShadowAtlasPlanned;

  /// Called with each view's resolved depth settings when its passes are
  /// encoded: whether depth is reversed, whether it is stored as float, and
  /// the fitted near plane (null to keep the projection's).
  @visibleForTesting
  void Function({
    required bool reversed,
    required bool floatDepth,
    required double? near,
  })?
  debugOnDepthSettingsPlanned;

  bool _sceneHasColoredShadowCasters() {
    for (final item in renderScene.items) {
      if (item.visible &&
          item.castsShadows &&
          !item.material.isOpaque() &&
          item.material.shadowTransmissionColor != null) {
        return true;
      }
    }
    return false;
  }

  ShadowAtlasLayout? _planShadowAtlas(
    DirectionalLightComponent? lightComponent,
    DirectionalShadowState sunShadow,
    SpotShadowFrame? spotShadowFrame,
    PointShadowFrame? pointShadowFrame,
  ) {
    final layout = planShadowAtlas(
      lightComponent,
      sunShadow,
      spotShadowFrame,
      pointShadowFrame,
      hasColoredShadowCasters: _sceneHasColoredShadowCasters(),
      deviceMaxDimension: () => gpu.gpuContext.maxTextureSize,
    );
    debugOnShadowAtlasPlanned?.call(layout);
    return layout;
  }

  // Builds this frame's planar reflection capture passes for the primary
  // view: groups the visible reflectors, allocates or reuses each group's
  // capture target, routes the resulting frame to the mirror surfaces'
  // materials, and returns one capture pass per group. Distributes a null
  // frame to reflectors that do not capture this frame so their surfaces
  // fall back to the base look.
  List<PlanarReflectionCapturePass> _buildPlanarCapturePasses({
    required RenderView view,
    required Camera camera,
    required Size2D pixelSize,
    required EnvironmentMap environmentMap,
    required DirectionalLightComponent? lightComponent,
    required DirectionalShadowState sunShadow,
    required PunctualLighting punctualLighting,
    required List<ShadowCascade> cascades,
    required double time,
  }) {
    final reflectors = renderScene.planarReflectorComponents;
    if (reflectors.isEmpty) {
      _planarCaptureResources.clear();
      debugLastPlanarCapturePasses = const [];
      return const [];
    }
    final projection = ProjectionParams.of(camera.projection, pixelSize);
    final orthographic = projection.orthographic;
    final groups = <Object, List<PlanarReflectorComponent>>{};
    Frustum? frustum;
    for (final reflector in reflectors) {
      var active =
          reflector.enabled &&
          reflector.node.internalEffectiveVisible &&
          (reflector.node.layers & view.layerMask) != 0;
      if (active) {
        // A camera on or behind the mirror plane sees the surface's back (or
        // nothing), so there is no reflection to capture. Parallel view rays
        // all share one direction, so an orthographic camera faces the mirror
        // exactly when it looks against the plane normal.
        final plane = reflector.worldPlane();
        final facesBack = orthographic
            ? plane.normal.dot(camera.forward) >= 0.0
            : plane.normal.dot(camera.position) + plane.constant <= 0.0;
        if (facesBack) {
          active = false;
        }
      }
      if (active) {
        final bounds = reflector.node.combinedWorldBounds;
        if (bounds != null) {
          frustum ??= camera.getFrustum(pixelSize);
          if (!frustum.intersectsWithAabb3(bounds)) {
            active = false;
          }
        }
      }
      if (!active) {
        reflector.internalDistributeFrame(null);
        continue;
      }
      final Object key = reflector.reflectionGroupId >= 0
          ? reflector.reflectionGroupId
          : reflector;
      groups.putIfAbsent(key, () => []).add(reflector);
    }
    _planarCaptureResources.removeWhere((key, _) => !groups.containsKey(key));
    if (groups.isEmpty) {
      debugLastPlanarCapturePasses = const [];
      return const [];
    }

    final light = lightComponent?.light;
    final lightDirection = lightComponent?.worldDirection;
    final passes = <PlanarReflectionCapturePass>[];
    groups.forEach((key, members) {
      // Members of a shared group are co-planar by contract; the first one
      // supplies the plane and capture settings.
      final lead = members.first;
      final plane = lead.worldPlane();
      final scale = lead.resolutionScale.clamp(0.1, 1.0);
      final width = scaledResolutionDimension(pixelSize.width.floor(), scale);
      final height = scaledResolutionDimension(pixelSize.height.floor(), scale);
      final captureSize = Size2D(width.toDouble(), height.toDouble());
      final resources = _planarCaptureResources.putIfAbsent(
        key,
        _PlanarCaptureResources.new,
      );
      final mipCount =
          lead.prefilterRoughness && EnvironmentMap.mipRadianceLayoutSupported
          ? planarReflectionMipCount(width, height, lead.blurMipLevels)
          : 1;
      final texture = resources.acquire(width, height, mipCount: mipCount);
      final reflectedCamera = PlanarReflectionCamera(
        source: camera,
        plane: plane,
        clipBias: lead.clipBias,
        overscan: lead.overscan,
      );
      // The capture rasterizes with the view's depth convention; its oblique
      // projection replaces the near plane, so no fitted near applies.
      final viewRaster = depthRasterOf(camera);
      final captureCamera = ViewportBoundCamera(
        reflectedCamera,
        captureSize,
        raster: DepthRaster(
          reversed: viewRaster.reversed,
          floatDepth: viewRaster.floatDepth,
          tieBreak: viewRaster.tieBreak,
        ),
      );
      final frame = PlanarReflectionFrame(
        texture: texture,
        viewProjection: reflectedCamera.getViewTransform(captureSize),
        maxMipLevel: (mipCount - 1).toDouble(),
        maxRoughness: lead.maxRoughness.clamp(0.0, 1.0),
      );
      var needsDepth = false;
      for (final member in members) {
        needsDepth |= member.internalDistributeFrame(frame);
      }
      final planes = [
        Plane.normalconstant(plane.normal, plane.constant - lead.clipBias),
      ];
      passes.add(
        PlanarReflectionCapturePass(
          frame: frame,
          depthPrepass: needsDepth
              ? DepthPrepass(
                  camera: captureCamera,
                  renderScene: renderScene,
                  dimensions: captureSize,
                  cameraForward: captureCamera.forward,
                  farDepth: projection.far,
                  layerMask: lead.layerMask,
                  excludeNodes: lead.excludeNodes,
                  cullingPlanes: planes,
                )
              : null,
          scenePass: ScenePass(
            camera: captureCamera,
            renderScene: renderScene,
            dimensions: captureSize,
            environmentMap: environmentMap,
            environmentMapB: _crossfadeEnvironment,
            environmentBlend: _crossfadeBlend,
            environmentIntensity: environmentIntensity,
            environmentTransform: environmentTransform,
            skybox: skybox,
            enableMsaa: _resolveCaptureMsaa(
              lead.enableMsaa,
              'PlanarReflectorComponent',
            ),
            directionalLight: light,
            directionalLightDirection: lightDirection,
            hemisphereSh: renderScene.activeHemisphereSh(
              environmentTransform: environmentTransform,
            ),
            excludeNodes: lead.excludeNodes,
            punctualLighting: punctualLighting,
            cascades: cascades,
            layerMask: lead.layerMask,
            fog: fog,
            time: time,
            // Rejects whole objects behind the mirror on the CPU; the
            // oblique projection clips whatever straddles the plane.
            cullingPlanes: planes,
            suppressPlanarReflections: true,
            holdShadowVariant: sunShadow == DirectionalShadowState.paused,
          ),
          pool: resources.pool,
          groupKey: key,
          layerMask: lead.layerMask,
          dimensions: captureSize,
          mipCount: mipCount,
          mipmapFilter: lead.mipmapFilter,
        ),
      );
    });
    debugLastPlanarCapturePasses = passes;
    return passes;
  }

  /// Captures the scene's linear HDR lighting at [position] into a new
  /// [EnvironmentMap]: renders the scene into six cube faces (with shadows
  /// and analytic lights, without screen-space effects or post-processing),
  /// then prefilters the result like any other environment.
  ///
  /// The returned environment reflects the scene at the moment of capture;
  /// nothing re-captures it. For a node-anchored probe with
  /// parallax-corrected sampling and automatic blending, use
  /// [ReflectionProbeComponent] instead.
  ///
  /// The engine resources must be loaded ([isReadyToRender]); throws
  /// [StateError] otherwise.
  /// {@category Lighting and environment}
  EnvironmentMap captureEnvironment({
    required Vector3 position,
    int faceResolution = 128,
    int equirectWidth = 512,
    int layerMask = 0xFFFFFFFF,
    Set<Node>? excludeNodes,
    double near = 0.1,
    double far = 100.0,
    bool specularOnly = false,
  }) {
    _checkNotDisposed('captureEnvironment');
    if (!isReadyToRender) {
      throw StateError(
        'Scene.captureEnvironment requires the engine resources; await '
        'Scene.initializeStaticResources() first.',
      );
    }
    assert(() {
      if (_awaitingPhysicalResources) {
        debugPrint(
          'Scene.captureEnvironment ran while the physical material shaders '
          'were still loading, so materials that need them drew without '
          'them. Await Scene.preload() first.',
        );
      }
      if (_awaitingStageInterfaces) {
        debugPrint(
          'Scene.captureEnvironment ran while the shader reflection a '
          'ShaderMaterial is checked against was still loading, so its '
          'draws were skipped. Await Scene.preload() first.',
        );
      }
      return true;
    }());
    root.syncRenderItems();
    renderScene.rebuildIfDirty();
    final lightComponent = renderScene.primaryDirectionalLight;
    // The capture sees every direction, so only distance ranks the casters.
    final captureViews = ShadowViewVolumes(eyes: [position]);
    final spotShadowFrame = collectSpotShadows(
      renderScene.spotLights,
      views: captureViews,
    );
    final pointShadowFrame = collectPointShadows(
      renderScene.pointLights,
      views: captureViews,
    );
    final sunShadow = directionalShadowStateOf(lightComponent?.light);
    final shadowAtlas = _planShadowAtlas(
      lightComponent,
      sunShadow,
      spotShadowFrame,
      pointShadowFrame,
    );
    final punctualLighting = _punctualLightBuffer.build(
      directionals: renderScene.directionalLights,
      primaryDirectional: lightComponent,
      points: renderScene.pointLights,
      spots: renderScene.spotLights,
      areas: renderScene.rectAreaLights,
      sphereAreas: renderScene.sphereAreaLights,
      tubeAreas: renderScene.tubeAreaLights,
      items: renderScene.items,
      bvh: renderScene.bvh,
      spotShadows: spotShadowFrame,
      pointShadows: pointShadowFrame,
      shadowAtlas: shadowAtlas,
      enableFroxels: punctualLightClustering,
    );
    final activeEnv = environment ?? Material.getDefaultEnvironmentMap();
    return _captureEnvironmentAt(
      position: position,
      faceResolution: faceResolution,
      equirectWidth: equirectWidth,
      layerMask: layerMask,
      excludeNodes: excludeNodes,
      near: near,
      far: far,
      specularOnly: specularOnly,
      fallbackDiffuseSh: specularOnly ? activeEnv.diffuseShTexture : null,
      environmentMap: activeEnv,
      transientsBuffer: uniformTransients,
      lightComponent: lightComponent,
      sunShadow: sunShadow,
      punctualLighting: punctualLighting,
      spotShadowFrame: spotShadowFrame,
      pointShadowFrame: pointShadowFrame,
    );
  }

  void _captureEnvironmentFace({
    required Vector3 position,
    required int faceIndex,
    required gpu.Texture face,
    required int faceResolution,
    required int layerMask,
    required Set<Node>? excludeNodes,
    required double near,
    required double far,
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required DirectionalLightComponent? lightComponent,
    required DirectionalShadowState sunShadow,
    required PunctualLighting punctualLighting,
    required SpotShadowFrame? spotShadowFrame,
    required PointShadowFrame? pointShadowFrame,
  }) {
    final pool = _probeCapturePool ??= TransientTexturePool();
    // Faces render with the cube-seam overscan widening so the assembled
    // equirect's edge texel centers land on the cube-edge directions.
    final fov = 2.0 * math.atan(1.0 / cubeFaceOverscan(faceResolution));
    final size = Size2D(faceResolution.toDouble(), faceResolution.toDouble());
    final (forward, up) = cubeFaceBases[faceIndex];
    pool.beginFrame();
    _renderViewToTexture(
      view: RenderView(
        camera: PerspectiveCamera(
          fovRadiansY: fov,
          position: position,
          target: position + forward,
          up: up,
          fovNear: near,
          fovFar: far,
        ),
        layerMask: layerMask,
      ),
      outputColor: face,
      pixelSize: size,
      pool: pool,
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      lightComponent: lightComponent,
      sunShadow: sunShadow,
      punctualLighting: punctualLighting,
      spotShadowFrame: spotShadowFrame,
      pointShadowFrame: pointShadowFrame,
      captureLinearColor: true,
      excludeNodes: excludeNodes,
    );
  }

  EnvironmentMap _captureEnvironmentAt({
    required Vector3 position,
    required int faceResolution,
    required int equirectWidth,
    required int layerMask,
    Set<Node>? excludeNodes,
    double near = 0.1,
    double far = 100.0,
    bool specularOnly = false,
    gpu.Texture? fallbackDiffuseSh,
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required DirectionalLightComponent? lightComponent,
    required DirectionalShadowState sunShadow,
    required PunctualLighting punctualLighting,
    required SpotShadowFrame? spotShadowFrame,
    required PointShadowFrame? pointShadowFrame,
  }) {
    final faces = <gpu.Texture>[];
    for (var i = 0; i < cubeFaceBases.length; i++) {
      final face = createHdrCaptureTarget(faceResolution);
      _captureEnvironmentFace(
        position: position,
        faceIndex: i,
        face: face,
        faceResolution: faceResolution,
        layerMask: layerMask,
        excludeNodes: excludeNodes,
        near: near,
        far: far,
        environmentMap: environmentMap,
        transientsBuffer: transientsBuffer,
        lightComponent: lightComponent,
        sunShadow: sunShadow,
        punctualLighting: punctualLighting,
        spotShadowFrame: spotShadowFrame,
        pointShadowFrame: pointShadowFrame,
      );
      faces.add(face);
    }
    return buildEnvironmentFromFaces(
      faces,
      faceResolution,
      equirectWidth: equirectWidth,
      specularOnly: specularOnly,
      fallbackDiffuseSh: fallbackDiffuseSh,
    );
  }

  /// Bakes the irradiance field by rendering the scene from every probe in the
  /// active volume.
  ///
  /// Runs [probesPerStep] probes per call to the returned stepper so a load
  /// screen can stay responsive.
  /// {@category Lighting and environment}
  IrradianceFieldBakeStepper bakeIrradianceField({
    int faceResolution = 16,
    int probesPerStep = 8,
    int layerMask = 0xFFFFFFFF,
  }) {
    _checkNotDisposed('bakeIrradianceField');
    if (!isReadyToRender) {
      throw StateError(
        'Scene.bakeIrradianceField requires the engine resources; await '
        'Scene.initializeStaticResources() first.',
      );
    }
    assert(() {
      if (_awaitingPhysicalResources) {
        debugPrint(
          'Scene.bakeIrradianceField ran while the physical material shaders '
          'were still loading, so materials that need them drew without '
          'them. Await Scene.preload() first.',
        );
      }
      if (_awaitingStageInterfaces) {
        debugPrint(
          'Scene.bakeIrradianceField ran while the shader reflection a '
          'ShaderMaterial is checked against was still loading, so its '
          'draws were skipped. Await Scene.preload() first.',
        );
      }
      return true;
    }());
    root.syncRenderItems();
    renderScene.rebuildIfDirty();
    final lightComponent = renderScene.primaryDirectionalLight;
    final spotShadowFrame = collectSpotShadows(renderScene.spotLights);
    final pointShadowFrame = collectPointShadows(renderScene.pointLights);
    final sunShadow = directionalShadowStateOf(lightComponent?.light);
    final shadowAtlas = _planShadowAtlas(
      lightComponent,
      sunShadow,
      spotShadowFrame,
      pointShadowFrame,
    );
    final punctualLighting = _punctualLightBuffer.build(
      directionals: renderScene.directionalLights,
      primaryDirectional: lightComponent,
      points: renderScene.pointLights,
      spots: renderScene.spotLights,
      areas: renderScene.rectAreaLights,
      sphereAreas: renderScene.sphereAreaLights,
      tubeAreas: renderScene.tubeAreaLights,
      items: renderScene.items,
      bvh: renderScene.bvh,
      spotShadows: spotShadowFrame,
      pointShadows: pointShadowFrame,
      shadowAtlas: shadowAtlas,
      enableFroxels: punctualLightClustering,
    );
    final chosen = renderScene.irradianceVolumeComponents.isNotEmpty
        ? renderScene.irradianceVolumeComponents.first
        : null;
    final center = chosen != null ? chosen.worldCenter : Vector3.zero();
    final extents = chosen != null
        ? chosen.extents * 2.0
        : globalIllumination.extents;
    final resolution = chosen != null
        ? chosen.resolution
        : globalIllumination.resolution;
    final layout = IrradianceFieldLayout(resolution);
    final origin = center - extents * 0.5;
    final spacing = Vector3(
      resolution.x > 1 ? extents.x / (resolution.x - 1) : extents.x,
      resolution.y > 1 ? extents.y / (resolution.y - 1) : extents.y,
      resolution.z > 1 ? extents.z / (resolution.z - 1) : extents.z,
    );
    return IrradianceFieldBakeStepper(
      layout: layout,
      origin: origin,
      spacing: spacing,
      faceResolution: faceResolution,
      probesPerStep: probesPerStep,
      layerMask: layerMask,
      renderScene: renderScene,
      environmentMap: environment ?? Material.getDefaultEnvironmentMap(),
      transientsBuffer: uniformTransients,
      lightComponent: lightComponent,
      sunShadow: sunShadow,
      punctualLighting: punctualLighting,
      spotShadowFrame: spotShadowFrame,
      pointShadowFrame: pointShadowFrame,
      renderView: _renderViewToTexture,
    );
  }

  // Applies the camera-position blend of the manual [environmentVolumes] and
  // the mounted environment-volume components over [baseEnvironment] to the
  // live look fields, before the environment is used this frame. A no-op unless
  // a base is set and there is at least one volume.
  void _applyEnvironmentVolumes(Camera camera) {
    final base = baseEnvironment;
    final components = renderScene.environmentVolumeComponents;
    final probes = <ReflectionProbeComponent>[
      for (final p in renderScene.reflectionProbeComponents)
        if (p.internalCrossfadeSettings != null) p,
    ];
    final hasVolumes = environmentVolumes.isNotEmpty || components.isNotEmpty;
    if ((base == null && probes.isEmpty) || (!hasVolumes && probes.isEmpty)) {
      _crossfadeEnvironment = null;
      _crossfadeBlend = 0.0;
      return;
    }
    final position = camera.position;
    final contributions = <EnvironmentContribution>[
      for (final v in environmentVolumes)
        EnvironmentContribution(
          v.settings,
          (v.coverage(position) * v.weight).clamp(0.0, 1.0),
          v.priority,
        ),
      for (final c in components)
        EnvironmentContribution(
          c.settings,
          (c.coverage(position) * c.weight).clamp(0.0, 1.0),
          c.priority,
        ),
    ];
    if (base != null && contributions.isNotEmpty) {
      blendEnvironmentContributions(base, contributions).applyTo(this);
    }
    // Reflection probes join only the image-based-lighting cross-fade; their
    // settings carry nothing but the captured environment, so they never
    // drag the scene's other look fields. Without a base environment
    // snapshot, the current environment stands in as the cross-fade base.
    final crossfadeBase =
        base ??
        EnvironmentSettings(
          environment: environment ?? Material.getDefaultEnvironmentMap(),
          skyEnvironment: skyEnvironment,
        );
    final crossfadeContributions = <EnvironmentContribution>[
      ...contributions,
      for (final p in probes)
        EnvironmentContribution(
          p.internalCrossfadeSettings!,
          (p.coverage(position) * p.weight).clamp(0.0, 1.0),
          p.priority,
        ),
    ];
    // Keep the image-based lighting continuous across the midpoint: hold the
    // primary environment and pass the secondary plus a blend factor to the
    // material, rather than letting applyTo switch it.
    final crossfade = resolveEnvironmentCrossfadeFromContributions(
      crossfadeBase,
      crossfadeContributions,
    );
    if (crossfade.secondary != null) {
      environment = crossfade.primary;
      _crossfadeEnvironment = crossfade.secondary;
      _crossfadeBlend = crossfade.blend;
    } else {
      _crossfadeEnvironment = null;
      _crossfadeBlend = 0.0;
    }
  }

  /// How the selection outline is drawn around nodes that have a
  /// [Node.highlightColor]. No outline is drawn when no node is highlighted.
  final HighlightStyle highlightStyle = HighlightStyle();

  final List<CustomRenderPass> _renderPasses = [];

  /// The custom render passes inserted into the pipeline, in the order they
  /// were added. Use [addRenderPass] / [removeRenderPass] to change the set.
  /// {@category Rendering}
  List<CustomRenderPass> get renderPasses =>
      List<CustomRenderPass>.unmodifiable(_renderPasses);

  /// Inserts [pass] into the render pipeline at its [CustomRenderPass.stage].
  /// Passes at the same stage run in the order they were added. Adding the
  /// same pass twice is a no-op.
  /// {@category Rendering}
  void addRenderPass(CustomRenderPass pass) {
    if (_renderPasses.contains(pass)) return;
    _renderPasses.add(pass);
  }

  /// Removes a previously [addRenderPass]ed [pass]. Returns whether it was
  /// present.
  /// {@category Rendering}
  bool removeRenderPass(CustomRenderPass pass) => _renderPasses.remove(pass);

  /// Steady-state rendering statistics: the last frame's draw, culling,
  /// batching, and pipeline counters broken down by view and by pass, with
  /// CPU times, plus a bounded history. Always collected.
  /// {@category Debugging and profiling}
  final RenderStats renderStats = RenderStats();

  /// Opt-in for [captureRenderGraph] and the render-graph debug hooks.
  /// False (the shipping default) keeps the capture branch tree-shakeable;
  /// an editor or debugging host sets it at startup.
  /// {@category Rendering}
  static bool get debugAllowRenderGraphCapture => RenderGraphDebug.enabled;
  static set debugAllowRenderGraphCapture(bool value) =>
      RenderGraphDebug.enabled = value;

  ({
    int viewIndex,
    RenderGraphCaptureRequest request,
    Completer<RenderGraphCaptureResult> completer,
  })?
  _pendingGraphCapture;

  // Fails [_pendingGraphCapture] if no frame takes it. Cancelled once one does,
  // so a test's fake clock is not left holding it.
  Timer? _graphCaptureTimeout;

  /// Captures the next rendered frame of screen view [viewIndex]: the pass
  /// list with CPU timings, the blackboard data flow, and (per [request])
  /// GPU copies of the textures each pass wrote. Resolves after that frame's
  /// graph executes; the caller must ensure a frame renders (schedule one).
  ///
  /// Requires [debugAllowRenderGraphCapture]. A second call before the
  /// pending one resolves replaces it, and a capture no frame fulfills
  /// within [timeout] (the view hidden, zero-sized, or the scene not ready)
  /// fails instead of hanging its caller; either way the first future
  /// completes with an error.
  /// {@category Rendering}
  Future<RenderGraphCaptureResult> captureRenderGraph({
    int viewIndex = 0,
    RenderGraphCaptureRequest request = const RenderGraphCaptureRequest(),
    Duration timeout = const Duration(seconds: 5),
  }) {
    _checkNotDisposed('captureRenderGraph');
    if (!debugAllowRenderGraphCapture) {
      throw StateError(
        'Render graph capture is disabled; set '
        'Scene.debugAllowRenderGraphCapture first.',
      );
    }
    final pending = _pendingGraphCapture;
    if (pending != null) {
      _pendingGraphCapture = null;
      pending.completer.completeError(
        StateError('Superseded by a newer render graph capture'),
      );
    }
    final completer = Completer<RenderGraphCaptureResult>();
    final armed = (
      viewIndex: viewIndex,
      request: request,
      completer: completer,
    );
    _pendingGraphCapture = armed;
    _graphCaptureTimeout?.cancel();
    _graphCaptureTimeout = Timer(timeout, () {
      if (!identical(_pendingGraphCapture, armed)) return;
      _pendingGraphCapture = null;
      _graphCaptureTimeout = null;
      completer.completeError(
        StateError(
          'Render graph capture timed out; no frame rendered view '
          '$viewIndex (is the viewport visible and the scene ready?)',
        ),
      );
    });
    return completer.future;
  }

  Iterable<CustomRenderPass> _passesAt(RenderStage stage) =>
      _renderPasses.where((p) => p.enabled && p.stage == stage);

  // The enabled passes whose [CustomRenderPass.inputs] the engine produces:
  // every stage but [RenderStage.beforeScene], which runs before any of them
  // exists.
  Iterable<CustomRenderPass> get _passesWithInputs => _renderPasses.where(
    (p) => p.enabled && p.stage != RenderStage.beforeScene,
  );

  /// Screen-space ambient occlusion settings. Off by default; set
  /// [AmbientOcclusionSettings.enabled] to turn it on. Works with perspective
  /// and orthographic cameras.
  final AmbientOcclusionSettings ambientOcclusion = AmbientOcclusionSettings();

  /// Screen-space reflection settings. Off by default; set
  /// [ScreenSpaceReflectionsSettings.enabled] to turn it on. Works with
  /// perspective and orthographic cameras.
  final ScreenSpaceReflectionsSettings screenSpaceReflections =
      ScreenSpaceReflectionsSettings();

  /// World-space global illumination settings. Off by default; set
  /// [GlobalIlluminationSettings.enabled] to turn the irradiance field on.
  /// Works with perspective and orthographic cameras, and forces the depth
  /// prepass with normals on.
  final GlobalIlluminationSettings globalIllumination =
      GlobalIlluminationSettings();

  final IrradianceFieldState _irradianceField = IrradianceFieldState();
  final IrradianceTraceState _irradianceTrace = IrradianceTraceState();

  /// The probe lattice the global-illumination field is filling this frame,
  /// or null when the field is off or has not run a frame yet.
  ///
  /// The placement depends on the volume mode, the camera, and the scene
  /// bounds, and is resolved per frame inside the renderer, so this is the
  /// only reliable source for drawing where the probes actually are.
  /// {@category Lighting and environment}
  IrradianceProbeGrid? get globalIlluminationProbeGrid {
    final placement = _irradianceField.placement;
    final layout = _irradianceField.layout;
    if (placement == null || layout == null) return null;
    return IrradianceProbeGrid(
      origin: placement.origin,
      spacing: placement.spacing,
      counts: layout.resolution,
    );
  }

  /// Discards the accumulated irradiance field so it refills from scratch,
  /// for a hard camera cut or a wholesale lighting change that should not
  /// converge in over the hysteresis tail.
  void invalidateGlobalIllumination() => _irradianceField.invalidate();

  /// Where this scene's automatic settings sit on the quality ladder, and
  /// whether the renderer may lower them itself when frames overrun a
  /// target. See [RenderQualitySettings]; [effectiveRenderQualityTier] and
  /// [adaptiveRenderScale] report what is in effect.
  /// {@category Rendering}
  final RenderQualitySettings renderQuality = RenderQualitySettings();

  // The adaptive steps the last rendered field offered.
  int _irradianceAdaptiveSteps = 0;
  final Stopwatch _frameClock = Stopwatch()..start();
  // When the last measured frame rendered, or null when the next one has
  // nothing to measure from.
  int? _lastFrameMicros;
  int _warmUpsRunning = 0;
  int _lastPipelineBuilds = 0;

  /// Replaces the clock frame periods are measured with, for tests.
  @visibleForTesting
  int Function()? debugFrameMicros;

  /// The quality tier in effect, [RenderQualitySettings.effectiveTier].
  /// {@category Rendering}
  RenderQualityTier get effectiveRenderQualityTier =>
      renderQuality.effectiveTier;

  /// The multiplier the adaptive controller currently applies on top of
  /// [renderScale]; 1.0 unless [RenderQualitySettings.adaptive] has stepped
  /// it down.
  /// {@category Rendering}
  double get adaptiveRenderScale => renderQuality.renderScale;

  // Feeds the adaptive controller one frame period, measured between
  // consecutive frames on this thread (a GPU-bound frame stalls it too).
  void _tickAdaptiveQuality() {
    final giSteps = _irradianceAdaptiveSteps;
    _irradianceAdaptiveSteps = 0;
    // The count is process wide, and so is the stall.
    final builds = activeRenderCounters.pipelineBuilds;
    final builtPipelines = builds != _lastPipelineBuilds;
    _lastPipelineBuilds = builds;
    // Loading shaders, compiling pipelines, and frames a tool holds or steps
    // say nothing about what the scene costs.
    if (_warmUpsRunning > 0 ||
        _shadersLoading ||
        (kSceneDevService && devClock.isHeld)) {
      discardFrameTiming();
      return;
    }
    final now = debugFrameMicros?.call() ?? _frameClock.elapsedMicroseconds;
    final last = _lastFrameMicros;
    _lastFrameMicros = now;
    renderQuality.frameRendered(
      last == null ? null : (now - last) / 1e6,
      globalIlluminationSteps: giSteps,
      builtPipelines: builtPipelines,
    );
  }

  /// Runs the frame timing a rendered frame runs, for tests without a GPU.
  @visibleForTesting
  void debugFrameRendered() => _tickAdaptiveQuality();

  /// Leaves the time until the next frame out of the adaptive controller's
  /// measurement, for a view that stopped drawing on purpose.
  @internal
  void breakFrameTiming() {
    _lastFrameMicros = null;
    renderStats.breakRate();
  }

  /// Drops the adaptive controller's current window and the measured frame
  /// rate, and restarts the controller's grace period.
  @internal
  void discardFrameTiming() {
    breakFrameTiming();
    renderStats.restartRate();
    renderQuality.restartMeasurement();
  }

  /// Temporal anti-aliasing settings. Active when [antiAliasingMode] is
  /// [AntiAliasingMode.taa].
  final TemporalAntiAliasingSettings temporalAntiAliasing =
      TemporalAntiAliasingSettings();

  /// SMAA quality settings. Active when [antiAliasingMode] is
  /// [AntiAliasingMode.smaa].
  final SmaaSettings smaa = SmaaSettings();

  // TODO(taa-multiview): track TAA history and jitter per view rather than
  // per scene so multiview configurations do not share history.
  // Temporal anti-aliasing history, one per view (see _taaStateFor). Two
  // views sharing one would reproject each other's frames.
  final Map<int, TaaHistoryState> _screenTaaStates = {};
  final Expando<TaaHistoryState> _offscreenTaaStates = Expando('taa');
  final List<TaaHistoryState> _liveTaaStates = [];

  // What a view's frame-to-frame state is kept under, or null for a view
  // that keeps it in the slot of its index.
  Object? _historyKeyOf(RenderView view, int viewIndex) {
    final scope = view.historyScope;
    if (scope != null) return scope;
    if (viewIndex >= 0) return null;
    return view.target ?? view.camera;
  }

  /// Releases the frame-to-frame state kept under [scope], a
  /// [RenderView.historyScope] no view will draw with again.
  @internal
  void discardViewHistory(Object scope) {
    final taa = _offscreenTaaStates[scope];
    if (taa != null) {
      taa.dispose();
      _liveTaaStates.remove(taa);
      _offscreenTaaStates[scope] = null;
    }
    final custom = _offscreenCustomHistory[scope];
    if (custom != null) {
      custom.dispose();
      _liveCustomHistoryStores.remove(custom);
      _offscreenCustomHistory[scope] = null;
    }
    for (final states in [_offscreenAoSvgfStates, _offscreenSsrSvgfStates]) {
      final svgf = states[scope];
      if (svgf == null) continue;
      svgf.dispose();
      _liveSvgfStates.remove(svgf);
      states[scope] = null;
    }
    _offscreenPreviousViewProj[scope] = null;
    _offscreenPreviousCameraPosition[scope] = null;
    _offscreenNearFits[scope] = null;
    _scopedAutoExposure[scope] = null;
    _scopedNoiseFrames[scope] = null;
  }

  // Adapted exposure and the stochastic noise frame for a view with a
  // history scope, which the scene otherwise keeps one of.
  final Expando<AutoExposureState> _scopedAutoExposure = Expando('exposure');
  final Expando<_NoiseFrame> _scopedNoiseFrames = Expando('noise frame');

  TaaHistoryState _taaStateFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      return _screenTaaStates.putIfAbsent(viewIndex, _newTaaState);
    }
    return _offscreenTaaStates[key] ??= _newTaaState();
  }

  TaaHistoryState _newTaaState() {
    final state = TaaHistoryState();
    _liveTaaStates.add(state);
    return state;
  }

  void _disposeTaaStates() {
    for (final state in _liveTaaStates) {
      state.dispose();
    }
    _liveTaaStates.clear();
    _screenTaaStates.clear();
  }

  // Per-view persistent history stores for CustomRenderPass.getHistoryTarget
  // and previous unjittered view-projection matrices for motion reprojection
  // when TAA is disabled.
  final Map<int, CustomHistoryStore> _screenCustomHistory = {};
  final Expando<CustomHistoryStore> _offscreenCustomHistory = Expando(
    'custom_history',
  );
  final List<CustomHistoryStore> _liveCustomHistoryStores = [];
  final Map<int, Matrix4> _screenPreviousViewProj = {};
  final Expando<Matrix4> _offscreenPreviousViewProj = Expando('custom_prev_vp');
  // Counts the frames that drew, leaving out the ones held, so a material
  // can tell its last frame's vertex-stage parameters from older ones.
  int _drawnFrameSerial = 0;
  final Map<int, Vector3> _screenPreviousCameraPosition = {};
  final Expando<Vector3> _offscreenPreviousCameraPosition = Expando(
    'custom_prev_camera_position',
  );

  CustomHistoryStore _customHistoryStoreFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      return _screenCustomHistory.putIfAbsent(viewIndex, () {
        final store = CustomHistoryStore();
        _liveCustomHistoryStores.add(store);
        return store;
      });
    }
    return _offscreenCustomHistory[key] ??= () {
      final store = CustomHistoryStore();
      _liveCustomHistoryStores.add(store);
      return store;
    }();
  }

  Matrix4? _previousViewProjFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) return _screenPreviousViewProj[viewIndex];
    return _offscreenPreviousViewProj[key];
  }

  void _setPreviousViewProjFor(RenderView view, int viewIndex, Matrix4 vp) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      _screenPreviousViewProj[viewIndex] = vp;
    } else {
      _offscreenPreviousViewProj[key] = vp;
    }
  }

  Vector3? _previousCameraPositionFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) return _screenPreviousCameraPosition[viewIndex];
    return _offscreenPreviousCameraPosition[key];
  }

  void _setPreviousCameraPositionFor(
    RenderView view,
    int viewIndex,
    Vector3 position,
  ) {
    final copy = position.clone();
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      _screenPreviousCameraPosition[viewIndex] = copy;
    } else {
      _offscreenPreviousCameraPosition[key] = copy;
    }
  }

  void _disposeCustomHistoryStores() {
    for (final store in _liveCustomHistoryStores) {
      store.dispose();
    }
    _liveCustomHistoryStores.clear();
    _screenCustomHistory.clear();
    _screenPreviousViewProj.clear();
    _screenPreviousCameraPosition.clear();
  }

  // Per-view SVGF temporal denoiser states for ambient occlusion and
  // screen-space reflections, allocated lazily when temporalDenoise is enabled.
  final Map<int, SvgfHistoryState> _screenAoSvgfStates = {};
  final Expando<SvgfHistoryState> _offscreenAoSvgfStates = Expando('ao_svgf');
  final Map<int, SvgfHistoryState> _screenSsrSvgfStates = {};
  final Expando<SvgfHistoryState> _offscreenSsrSvgfStates = Expando('ssr_svgf');
  final List<SvgfHistoryState> _liveSvgfStates = [];
  int _stochasticSsrFrame = 0;

  int _nextNoiseFrame(RenderView view) {
    final scope = view.historyScope;
    if (scope == null) return _stochasticSsrFrame++;
    return (_scopedNoiseFrames[scope] ??= _NoiseFrame()).next++;
  }

  int _svgfRenderFrame = 0;

  SvgfHistoryState _aoSvgfStateFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      return _screenAoSvgfStates.putIfAbsent(viewIndex, () {
        final state = SvgfHistoryState();
        _liveSvgfStates.add(state);
        return state;
      });
    }
    return _offscreenAoSvgfStates[key] ??= () {
      final state = SvgfHistoryState();
      _liveSvgfStates.add(state);
      return state;
    }();
  }

  SvgfHistoryState _ssrSvgfStateFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      return _screenSsrSvgfStates.putIfAbsent(viewIndex, () {
        final state = SvgfHistoryState();
        _liveSvgfStates.add(state);
        return state;
      });
    }
    return _offscreenSsrSvgfStates[key] ??= () {
      final state = SvgfHistoryState();
      _liveSvgfStates.add(state);
      return state;
    }();
  }

  void _disposeSvgfStates() {
    for (final state in _liveSvgfStates) {
      state.dispose();
    }
    _liveSvgfStates.clear();
    _screenAoSvgfStates.clear();
    _screenSsrSvgfStates.clear();
  }

  /// Distance fog. Off by default; set [Fog.enabled] and a [Fog.mode] to turn it
  /// on. Applied per-fragment by every material in linear HDR before tone
  /// mapping, so it works on any camera type.
  final Fog fog = Fog();

  /// Directional volumetric god rays. Off by default; set
  /// [GodRaysSettings.enabled] to turn them on. Requires a shadow-casting
  /// [DirectionalLight] and a [PerspectiveCamera] (they march the cascaded
  /// shadow map against the camera depth); skipped otherwise.
  final GodRaysSettings godRays = GodRaysSettings();

  /// Extended range output, highlights brighter than display white where the
  /// frame goes straight to a page canvas on the WebGPU backend. Off by
  /// default. See [HdrOutputSettings].
  final HdrOutputSettings hdrOutput = HdrOutputSettings();

  // Whether the frame being rendered is handed to a page canvas, which can
  // show it in extended range.
  bool _pageCanvasFrame = false;
  late final GodRaysPass _godRaysPass = GodRaysPass(godRays);
  // When each screen view last had motion blur asked of it, on the scene's
  // clock, so a view back from a pause or a warm-up never blurs against a
  // camera it did not show.
  final Map<int, double> _motionBlurLastFrame = {};
  static const double _motionBlurStaleSeconds = 0.25;

  /// Parametric radial screen distortion pulses. Off by default; set
  /// [ScreenDistortionSettings.enabled] and add a [DistortionPulse] to turn
  /// it on. Runs on the display-referred image after tone mapping.
  final ScreenDistortionSettings screenDistortion = ScreenDistortionSettings();
  late final ScreenDistortionPass _screenDistortionPass = ScreenDistortionPass(
    screenDistortion,
  );

  /// Depth of field with bokeh. Off by default; set [DepthOfField.enabled]
  /// to turn it on. Requires a [PerspectiveCamera] (it reconstructs blur from
  /// camera depth); skipped otherwise.
  final DepthOfField depthOfField = DepthOfField();

  /// Automatic exposure (eye adaptation). Off by default; set
  /// [AutoExposureSettings.enabled] to turn it on. Meters the rendered HDR
  /// image on the GPU each frame and eases a correction factor the resolve
  /// multiplies with [exposure], so [exposure] stays the artistic base.
  final AutoExposureSettings autoExposure = AutoExposureSettings();

  // Cross-frame auto exposure adaptation state (the persistent 1x1 factor
  // ping-pong), created the first enabled frame and dropped when disabled,
  // so re-enabling starts fresh and snaps to the metered target.
  AutoExposureState? _autoExposureState;

  AutoExposureState _autoExposureStateFor(RenderView view) {
    final scope = view.historyScope;
    if (scope == null) return _autoExposureState ??= AutoExposureState();
    return _scopedAutoExposure[scope] ??= AutoExposureState();
  }

  // Cross-frame cache for the directional light's shadow tiles, created the
  // first frame any visible caster is `shadowStatic` and dropped when none
  // are (or the light stops casting). See DirectionalShadowCache.
  DirectionalShadowCache? _directionalShadowCache;

  // Cross-frame cache for shadow-casting spot lights' static or on-demand
  // shadow tiles. Created lazily and dropped when no spot caches a tile.
  SpotShadowCache? _spotShadowCache;

  // Cross-frame cache for shadow-casting point lights' static faces. Created
  // lazily and dropped when no point light caches its faces.
  PointShadowCache? _pointShadowCache;

  @override
  void add(Node child) {
    root.add(child);
    _repaintRequested.notify(sceneChange: true);
  }

  @override
  void addAll(Iterable<Node> children) {
    root.addAll(children);
    _repaintRequested.notify(sceneChange: true);
  }

  @override
  void addMesh(Mesh mesh) {
    final node = Node(mesh: mesh);
    add(node);
  }

  @override
  void remove(Node child) {
    root.remove(child);
    _repaintRequested.notify(sceneChange: true);
  }

  @override
  void removeAll() {
    root.removeAll();
    _repaintRequested.notify(sceneChange: true);
  }

  /// Whether the scene has active time-varying work (awake physics bodies,
  /// playing animations, active particles, or pending reflection probes) that
  /// requires continuous ticking in [SceneRenderMode.onDemand].
  @internal
  bool get needsContinuousTick {
    for (final probe in renderScene.reflectionProbeComponents) {
      if (probe.capturePending) return true;
    }
    return root.hasActiveWork;
  }

  // Whether the per-frame tick already ran for the upcoming render.
  bool _tickedThisFrame = false;

  // Wall-clock timestamp of the previous tick, used to derive a delta
  // when only [render] is called.
  int? _lastTickMillis;
  double _lastTickSeconds = 0.0;

  /// The multiplier on scene time, 1.0 by default. Below 1 plays in slow
  /// motion and 0 freezes, as for a hit stop.
  ///
  /// It scales the implicit tick a render runs, so animation, physics,
  /// particles, components, shader time and `SceneView.onTick`'s delta all
  /// follow. An explicit [update] advances by exactly what it is given. Real
  /// time keeps passing in a frozen scene, so code that ends the freeze
  /// needs its own clock.
  /// {@category Rendering}
  double get timeScale => _timeScale;
  double _timeScale = 1.0;
  set timeScale(double value) {
    if (!(value >= 0) || !value.isFinite) {
      throw ArgumentError.value(
        value,
        'timeScale',
        'Must be finite and 0 or more',
      );
    }
    _timeScale = value;
  }

  /// The longest step, in seconds, an implicit tick takes, before
  /// [timeScale]. A longer gap between frames loses the rest, so a hitch does
  /// not throw everything forward. Defaults to 0.25. An explicit [update] is
  /// not limited.
  /// {@category Rendering}
  double get maxTickDelta => _maxTickDelta;
  double _maxTickDelta = 0.25;
  set maxTickDelta(double value) {
    if (!(value > 0)) {
      throw ArgumentError.value(value, 'maxTickDelta', 'Must be above 0');
    }
    _maxTickDelta = value;
  }

  // Unconsumed wall-clock time carried between frames so the fixed-step
  // physics driver can take an integer number of steps per frame.
  double _physicsAccumulator = 0;

  final SceneTickListeners _tickListeners = SceneTickListeners();

  /// Registers [listener] to run at the start of every tick and before every
  /// fixed step, ahead of all components. Listeners run in the order added.
  ///
  /// Adding a listener that is already registered does nothing.
  void addTickListener(SceneTickListener listener) =>
      _tickListeners.add(listener);

  /// Unregisters [listener]. Returns whether it was registered.
  bool removeTickListener(SceneTickListener listener) =>
      _tickListeners.remove(listener);

  double _elapsedSeconds = 0;

  /// The scene's own clock, in seconds. It is the sum of every delta the
  /// scene has been ticked by, through [update] or the tick a render makes
  /// on its own.
  ///
  /// Everything a frame draws that moves with time reads this clock and
  /// never the wall clock (the time shaders see, film grain, auto exposure,
  /// and how often a sky or a render texture refreshes). So a scene stepped
  /// by [update] at a fixed delta draws the same frames whenever it runs,
  /// and a scene that is not ticked holds still.
  /// {@category Rendering}
  double get elapsedSeconds => _elapsedSeconds;

  // [elapsedSeconds] as shaders take it, wrapped to keep float precision.
  double get _shaderTime => _elapsedSeconds % 100.0;

  // [elapsedSeconds] for the refresh policies that compare two instants.
  DateTime get _sceneNow => DateTime.fromMicrosecondsSinceEpoch(
    (_elapsedSeconds * 1e6).round(),
    isUtc: true,
  );

  void _tick(double deltaSeconds) {
    _lastTickMillis = DateTime.now().millisecondsSinceEpoch;
    _lastTickSeconds = deltaSeconds;
    _elapsedSeconds += deltaSeconds;
    _tickListeners.beforeTick(deltaSeconds);
    _stepPhysics(deltaSeconds);
    // Before the walk, so a pose reaches the descendants of the nodes it
    // moves this frame.
    renderScene.animationResolver?.update(deltaSeconds);
    root.scenePrePass(deltaSeconds);
    _syncAudio(deltaSeconds);
  }

  // Syncs the active [AudioEngine] (if any) after component ticks, so
  // source transforms pushed during the tick land in the same frame's
  // backend flush.
  void _syncAudio(double frameDt) {
    root.getComponent<AudioEngine>()?.frameSync(
      frameDt,
      fallbackCamera: renderScene.listenerCamera,
    );
  }

  // Advances the active [PhysicsWorld] (if any) on a fixed timestep.
  void _stepPhysics(double frameDt) {
    final world = root.getComponent<PhysicsWorld>();
    if (world == null) {
      // Reset the accumulator so the first frame after a world is added
      // does not consume stale wall-clock time.
      _physicsAccumulator = 0;
      return;
    }
    _physicsAccumulator = advancePhysics(
      world: world,
      fixedUpdateWalk: _fixedStep,
      accumulator: _physicsAccumulator,
      frameDt: frameDt,
    );
  }

  void _fixedStep(double fixedDt) {
    _tickListeners.beforeFixedStep(fixedDt);
    root.sceneFixedPass(fixedDt);
  }

  /// Fixed-step substepping driver. Adds [frameDt] to [accumulator],
  /// takes up to [PhysicsWorld.maxSubsteps] fixed steps to consume it
  /// (walking [fixedUpdateWalk] then [world.step] each step), drops
  /// leftover time when the renderer falls far behind, and finishes by
  /// calling [world.interpolateTransforms] with the residual fraction.
  ///
  /// Returns the new accumulator value. Exposed as a static method so
  /// the loop can be exercised without constructing a [Scene] (which
  /// otherwise requires a live Flutter GPU context).
  @visibleForTesting
  static double advancePhysics({
    required PhysicsWorld world,
    required void Function(double fixedDt) fixedUpdateWalk,
    required double accumulator,
    required double frameDt,
  }) {
    accumulator += frameDt;
    final fixed = world.fixedTimestep;
    var steps = 0;
    while (accumulator >= fixed && steps < world.maxSubsteps) {
      fixedUpdateWalk(fixed);
      world.step(fixed);
      accumulator -= fixed;
      steps++;
    }
    if (accumulator > fixed * world.maxSubsteps) {
      // Drop unconsumed time to avoid spiralling when the renderer is
      // running far behind the physics rate.
      accumulator = 0;
    }
    final alpha = (accumulator / fixed).clamp(0.0, 1.0);
    world.interpolateTransforms(alpha);
    return accumulator;
  }

  /// Advances the scene by [deltaSeconds]: ticks every node's components
  /// and animation players, and refreshes the flat render layer.
  ///
  /// Calling this is optional. A caller that only calls [render] gets an
  /// implicit tick with a wall-clock delta, held to [maxTickDelta] and
  /// multiplied by [timeScale]. Call [update] explicitly to
  /// drive the scene with a fixed or supplied timestep, then call
  /// [render]; the render then skips its implicit tick.
  void update(double deltaSeconds) {
    _tick(deltaSeconds);
    _tickedThisFrame = true;
  }

  /// Renders [camera]'s view of this scene and shows it through
  /// [presenter].
  ///
  /// [viewport] limits the area drawn, in the presenter's logical pixels, and
  /// defaults to the presenter's bounds.
  ///
  /// [pixelRatio] is the multiplier from logical to physical pixels used
  /// when allocating the offscreen render target. It defaults to the host's
  /// device pixel ratio, so the scene is rasterized at the density the
  /// surrounding UI is composited at. Pass a smaller value to trade fidelity
  /// for performance, or a larger one for supersampling.
  ///
  /// This is the single-view convenience over [presentViews]. A Flutter app
  /// calls `render` with a canvas, which builds the presenter.
  void presentView(
    Camera camera,
    ViewPresenter presenter, {
    Rect2D? viewport,
    double? pixelRatio,
  }) {
    presentViews(
      [RenderView(camera: camera)],
      presenter,
      region: viewport,
      pixelRatio: pixelRatio,
    );
  }

  /// Renders [camera]'s view into a [viewport]-sized frame like [render],
  /// handing the finished texture to [present] in place of drawing it on a
  /// canvas. A frame held for GPU pacing or on-demand shaders presents
  /// nothing, so the consumer keeps showing the previous one.
  @internal
  void renderToPresenter(
    Camera camera,
    void Function(gpu.Texture texture) present, {
    required Rect2D viewport,
    double? pixelRatio,
    bool pageCanvas = false,
  }) {
    _checkNotDisposed('renderToPresenter');
    _pageCanvasFrame = pageCanvas;
    try {
      _renderViewGroupsInternal(
        [
          RenderViewGroup([RenderView(camera: camera)]),
        ],
        null,
        region: viewport,
        pixelRatio: pixelRatio,
        present: present,
      );
    } finally {
      _pageCanvasFrame = false;
    }
  }

  /// Compiles the render pipelines and uploads the GPU resources this scene
  /// needs, by encoding one frame offscreen and discarding it, so the first
  /// visible frame does not stall while shaders compile or textures upload.
  ///
  /// Pass the same [views] the scene will be shown with: their cameras,
  /// anti-aliasing, render targets, and this scene's lights and post-process
  /// settings determine which pipeline variants compile, so a warm-up frame
  /// must match the real one (the offscreen frame is rendered tiny, since a
  /// pipeline's identity does not depend on resolution). Populate the scene
  /// first; warm-up encodes whatever is attached when it runs.
  ///
  /// A `SceneView` with `warmUp: true` calls this before it reveals the scene.
  /// Awaiting it is optional and safe to repeat. It awaits
  /// [initializeStaticResources] first, and whatever on-demand shaders and
  /// tables the scene and [views] have started loading (see [preload]). On backends that compile pipelines
  /// lazily on first draw (the common case) this front-loads that cost. On a
  /// backend that compiles in parallel (WebGL2 with
  /// `KHR_parallel_shader_compile`), it starts every compile before drawing
  /// with any, then waits for them without blocking, so the warm-up takes
  /// about as long as the slowest one rather than their sum.
  ///
  /// Set [includeOffscreen] to encode every render item once. This costs more
  /// during loading, but avoids later pipeline stalls as a moving camera first
  /// reaches parts of a large scene.
  ///
  /// With [sliceBudget], the warm-up builds new pipelines for at most that
  /// long per offscreen frame, skips the draws that still need one, and
  /// yields to the event loop before the next, until nothing is left. A slow
  /// device then keeps answering input and animating its loading screen
  /// instead of blocking for the whole compile (Android declares an app
  /// that ignores input for ten seconds not responding). A single build
  /// longer than the budget still runs whole.
  ///
  /// Lit materials draw with a lean shader while the scene uses none of the
  /// features it leaves out (ambient occlusion, rect area lights, the
  /// irradiance field, environment cross-fades, parallax reflection boxes, and
  /// point-light shadows), and otherwise with one that has them. Set
  /// [allShadingTiers] to compile every one the build has now, so turning one
  /// of those features on or off later does not stall a frame on its first
  /// draw. That is the lean shader and the full one, or, in an app that
  /// builds its own shader variants (`shader_variants: exact`), the lean one
  /// and each of the app's. It roughly doubles the lit pipelines warm-up
  /// compiles.
  ///
  /// [onProgress] is called with how far the warm-up has got, and last with
  /// [WarmUpProgress.done]. See [WarmUpProgress] for when it reports.
  ///
  /// [extraNodes] draw in the warm-up frames as if the scene held them, so
  /// content added later (a spawned prefab, an editor's new primitive)
  /// compiles now. [prepare] does this for one node while the scene is
  /// already showing. Each frame attaches them in front of the first view's
  /// camera and detaches them before it ends, so they never show in a visible
  /// frame. Pass nodes no scene holds.
  /// {@category Assets and loading}
  Future<void> warmUp(
    List<RenderView> views, {
    bool includeOffscreen = false,
    Duration? sliceBudget,
    bool allShadingTiers = false,
    List<Node> extraNodes = const [],
    void Function(WarmUpProgress progress)? onProgress,
  }) async {
    _checkNotDisposed('warmUp');
    _warmUpsRunning++;
    try {
      await _runWarmUp(
        views,
        includeOffscreen: includeOffscreen,
        sliceBudget: sliceBudget,
        allShadingTiers: allShadingTiers,
        extraNodes: extraNodes,
        onProgress: onProgress,
      );
    } finally {
      _warmUpsRunning--;
      discardFrameTiming();
    }
  }

  Future<void> _runWarmUp(
    List<RenderView> views, {
    required bool includeOffscreen,
    required Duration? sliceBudget,
    required bool allShadingTiers,
    required List<Node> extraNodes,
    required void Function(WarmUpProgress progress)? onProgress,
  }) async {
    await initializeStaticResources();
    if (views.isEmpty || _disposed) {
      onProgress?.call(const WarmUpProgress(prepared: 0, total: 0, done: true));
      return;
    }
    final cacheSizeAtStart = pipelineCacheSize;
    var total = 0;
    void report({int compiling = 0, int waiting = 0, bool done = false}) {
      if (onProgress == null) return;
      final built = pipelineCacheSize - cacheSizeAtStart;
      // A finished warm-up has everything it found. Until then the total
      // never shrinks, though it can grow.
      total = done ? built : math.max(total, built + waiting);
      onProgress(
        WarmUpProgress(
          prepared: math.max(0, built - compiling),
          total: total,
          done: done,
        ),
      );
    }

    // A frame held for on-demand shaders compiles nothing.
    await deferredResourcesSettled(views);
    // On GLES the engine compiles a pipeline on the raster thread and blocks
    // this thread on the result
    // (`flutter::gpu::RenderPass::GetOrCreatePipeline`), so a raster thread
    // parked in `eglSwapBuffers` would freeze Dart for the whole swap. Await
    // it first so the compiles find it idle.
    await awaitGpuReady();
    await awaitRasterThread();
    if (_disposed) return;
    // Encode real frames into a scratch surface that is never presented, so
    // the live surface keeps its targets. A small area is enough because
    // pipeline identity is resolution-independent.
    final warmUpRegion = resolveWarmUpRegion(
      lastSwapchainWidth: surface.lastSwapchainColorTexture(0)?.width ?? 0,
      lastSwapchainHeight: surface.lastSwapchainColorTexture(0)?.height ?? 0,
    );
    final warmUpSurface = Surface();
    void encode() {
      _warmUpIncludeOffscreen = includeOffscreen;
      _inWarmUp = true;
      // The tier frames follow the first while its GPU work still runs, and a
      // paced frame encodes nothing, so pacing is off while they encode.
      final framesInFlight = maxGpuFramesInFlight;
      if (allShadingTiers) maxGpuFramesInFlight = 0;
      final holder = extraNodes.isEmpty
          ? null
          : (Node(
              name: 'warm-up',
              localTransform: _warmUpPlacement(views.first.camera),
            )..addAll(extraNodes));
      if (holder != null) add(holder);
      try {
        // With allShadingTiers, the frame encodes once under each lighting
        // feature combination the build has a lit variant for (one of them
        // is usually the frame's own), so a later feature toggle that
        // switches variants finds its pipelines built.
        for (final int? bits
            in allShadingTiers ? builtLightingFeatureBitSets() : const [null]) {
          lightingFeatureBitsOverride = bits;
          // A zero step, so warm-up frames never move the scene's clock
          // before the first real frame (render then skips its wall-clock
          // tick).
          update(0.0);
          _renderViewGroupsInternal(
            [
              for (final view in views) RenderViewGroup([view]),
            ],
            null,
            region: warmUpRegion,
            pixelRatio: 1.0,
            surfaceOverride: warmUpSurface,
          );
        }
      } finally {
        if (holder != null) {
          remove(holder);
          extraNodes.forEach(holder.remove);
        }
        lightingFeatureBitsOverride = null;
        maxGpuFramesInFlight = framesInFlight;
        _warmUpIncludeOffscreen = false;
        _inWarmUp = false;
        // Warm-up poses are not frames the viewer saw.
        _motionBlurLastFrame.clear();
      }
    }

    try {
      // Draws whose pipeline is still compiling are skipped, so one frame
      // starts every compile it needs before any draw waits on one; the next
      // frame, after they finish, draws with them.
      if (sliceBudget == null) {
        for (var frame = 0; frame < 100; frame++) {
          if (frame > 0) await awaitRasterThread();
          if (_disposed) return;
          final paced = _pacedFrameCount;
          final held = withUnreadyPipelinesHeld(encode);
          if (held.isEmpty && _pacedFrameCount == paced) return;
          report(compiling: held.length);
          await awaitPipelinesReady(held);
        }
        return;
      }
      // Each slice is a whole offscreen frame; stop once one encodes every view
      // and skips nothing, or after a generous cap if something never finishes
      // building. A view paced by GPU backpressure re-presents its last image
      // and resolves no pipelines, so it proves nothing.
      for (var slice = 0; slice < 1000; slice++) {
        // Each slice compiles pipelines after a yield, so rendezvous again.
        if (slice > 0) await awaitRasterThread();
        if (_disposed) return;
        final paced = _pacedFrameCount;
        final held = withUnreadyPipelinesHeld(
          () => withPipelineBuildBudget(sliceBudget, encode),
        );
        if (_pacedFrameCount == paced && deferredPipelineBuilds == 0) return;
        report(compiling: held.length, waiting: deferredPipelineCount);
        if (held.isNotEmpty) await awaitPipelinesReady(held);
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    } finally {
      report(done: true);
      warmUpSurface.dispose();
      _warmUpTaaState?.dispose();
      _warmUpTaaState = null;
      if (_warmUpSsgiHistoryColor != null) {
        gpu.gpuHost.releaseTexture(_warmUpSsgiHistoryColor!);
        _warmUpSsgiHistoryColor = null;
      }
    }
  }

  /// Compiles the pipelines and uploads the resources [node] needs before it
  /// joins the scene, so adding it later does not stall a frame.
  ///
  /// [node] is content no scene holds yet, a spawned prefab or a level
  /// chunk. It draws in offscreen warm-up frames only and is detached again
  /// before this returns, so it never shows. This is [warmUp] with the node
  /// as its extra content: it warms the scene as it is now together with
  /// [node], through [views] or else the views the scene last rendered.
  /// Throws a [StateError] when there are neither, since the views decide
  /// which pipelines compile.
  ///
  /// Compiles in slices of [sliceBudget] so the frames in between keep
  /// drawing. [allShadingTiers] and [onProgress] are [warmUp]'s.
  /// {@category Assets and loading}
  Future<void> prepare(
    Node node, {
    List<RenderView>? views,
    Duration sliceBudget = const Duration(milliseconds: 8),
    bool allShadingTiers = false,
    void Function(WarmUpProgress progress)? onProgress,
  }) {
    _checkNotDisposed('prepare');
    if (node.parent != null) {
      throw StateError(
        'Scene.prepare takes a node that is not in a scene yet. Prepare it '
        'before adding it.',
      );
    }
    final warmUpViews = views ?? _lastRenderedViews;
    if (warmUpViews == null || warmUpViews.isEmpty) {
      throw StateError(
        'Scene.prepare needs the views the node will be drawn through, and '
        'this scene has not rendered yet. Pass views.',
      );
    }
    return warmUp(
      warmUpViews,
      sliceBudget: sliceBudget,
      allShadingTiers: allShadingTiers,
      extraNodes: [node],
      onProgress: onProgress,
    );
  }

  List<RenderView>? _lastRenderedViews;
  bool _warmUpIncludeOffscreen = false;
  bool _inWarmUp = false;
  TaaHistoryState? _warmUpTaaState;
  gpu.Texture? _warmUpSsgiHistoryColor;

  // Just past the camera's near plane on its view axis, so every pass that
  // culls to the view draws warm-up's extra nodes.
  static Matrix4 _warmUpPlacement(Camera camera) {
    final near = switch (camera.projection) {
      PerspectiveProjection(:final near) => near,
      OrthographicProjection(:final near) => near,
      OffAxisProjection(:final near) => near,
      _ => 0.0,
    };
    return Matrix4.translation(camera.position + camera.forward * (near + 2.0));
  }

  /// Renders a list of [views] of this scene and shows them through
  /// [presenter].
  ///
  /// Each [RenderView] binds a camera to a normalized sub-rectangle of
  /// [region] (its [RenderView.viewport]), a [RenderView.layerMask], and a
  /// compositing [RenderView.order]. Views are drawn lowest order first.
  /// This is how split-screen and picture-in-picture are rendered.
  /// [presentView] is the single-view convenience over this.
  ///
  /// Each view renders into its own offscreen target (its own swapchain
  /// texture and transient texture pool), so simultaneous views never share
  /// a render target within a frame.
  ///
  /// [region] is the rectangle the views subdivide, in the presenter's
  /// logical pixels. It defaults to the presenter's bounds. [pixelRatio] is
  /// the logical-to-physical multiplier for the offscreen render targets
  /// (defaults to the host's device pixel ratio).
  ///
  /// The scene is advanced once per call (a single per-frame tick), then
  /// every view is rendered from that shared scene state.
  void presentViews(
    List<RenderView> views,
    ViewPresenter presenter, {
    Rect2D? region,
    double? pixelRatio,
  }) => presentViewGroups(
    [
      for (final view in views) RenderViewGroup([view]),
    ],
    presenter,
    region: region,
    pixelRatio: pixelRatio,
  );

  /// Renders [groups] of views and shows them through [presenter], each
  /// group sharing the work that does not depend on which of its views looks
  /// (see [RenderViewGroup]).
  ///
  /// Otherwise [presentViews], which is this with one group per view.
  void presentViewGroups(
    List<RenderViewGroup> groups,
    ViewPresenter presenter, {
    Rect2D? region,
    double? pixelRatio,
  }) {
    _checkNotDisposed('presentViewGroups');
    _renderViewGroupsInternal(
      groups,
      presenter,
      region: region,
      pixelRatio: pixelRatio,
    );
  }

  void _renderViewGroupsInternal(
    List<RenderViewGroup> groups,
    ViewPresenter? presenter, {
    Rect2D? region,
    double? pixelRatio,
    Surface? surfaceOverride,
    void Function(gpu.Texture texture)? present,
  }) {
    if (_renderingDepth == 0) {
      _mutationNotifiedSinceRender = false;
      listenForMemoryPressure();
    }
    _renderingDepth++;
    try {
      _renderViewGroupsBody(
        groups,
        presenter,
        region: region,
        pixelRatio: pixelRatio,
        surfaceOverride: surfaceOverride,
        present: present,
      );
    } finally {
      _renderingDepth--;
    }
  }

  void _renderViewGroupsBody(
    List<RenderViewGroup> groups,
    ViewPresenter? presenter, {
    Rect2D? region,
    double? pixelRatio,
    Surface? surfaceOverride,
    void Function(gpu.Texture texture)? present,
  }) {
    final views = <RenderView>[for (final group in groups) ...group.views];
    renderScene.recordRenderedViews(views);
    // Warm-up frames render the views they are given, not the scene's own.
    if (!_inWarmUp && views.isNotEmpty) _lastRenderedViews = views;
    if (!isReadyToRender) {
      discardFrameTiming();
      debugPrint('Flutter Scene is not ready to render. Skipping frame.');
      debugPrint(
        'You may wait on the Future returned by Scene.initializeStaticResources() before rendering.',
      );
      return;
    }
    if (gpu.graphicsContextLost.value) return;

    final drawArea = region ?? presenter!.bounds;
    if (drawArea.isEmpty || views.isEmpty) {
      assert(() {
        _reportBlankFrame(
          const <RenderView>[],
          regionEmpty: drawArea.isEmpty,
          noViews: views.isEmpty,
        );
        return true;
      }());
      return;
    }

    renderStats.beginFrame();
    beginDrawFailureFrame();

    // Blend the environment volumes over the base by the primary view's camera
    // position, before the environment, sky bake, and sun light are read.
    _applyEnvironmentVolumes(views.first.camera);

    final dpr = pixelRatio ?? defaultPixelRatio;

    final environmentMap = _resolveFrameEnvironment();

    final transientsBuffer = _beginFrameTransients();

    // A frame whose screen views will all re-present their previous images
    // (the held frame below) skips the texture views too. Rendering them
    // anyway keeps the GPU a frame behind, so the screen views would pace
    // indefinitely.
    final pacingFrame =
        maxGpuFramesInFlight > 0 &&
        _hasPresentedFrame &&
        _pendingGraphCapture == null &&
        views.any((view) => view.target == null) &&
        rendererSubmissions.priorFramesInFlight >= maxGpuFramesInFlight;
    // When every screen view can re-present, the frame holds before any
    // per-frame upload: on Vulkan each texture upload is a synchronous submit
    // that waits for the GPU backlog, which pacing exists to avoid.
    final holdFrame = pacingFrame && _canPresentHeldFrame(views, drawArea, dpr);

    // A capture has the scene, so the screen keeps what it last showed.
    if (_captureHolds > 0 && presenter != null) {
      _presentHeldFrame(views, presenter, drawArea);
      renderStats.endFrame(pipelineCacheSize: pipelineCacheSize);
      rendererSubmissions.endFrame();
      return;
    }

    _tickFrame();
    declaredSceneFeatureBits = features?.bits;
    _beginCanvasFrame();

    // A material waiting on the physical shaders would draw with the wrong
    // one, and one waiting on its interface check would draw a pairing that
    // may crash, so hold the previous frame until they land. After the tick,
    // which can give a material a feature that needs them.
    if (_awaitingPhysicalResources ||
        _awaitingStageInterfaces ||
        _awaitingShaderChunks ||
        (skyEnvironment?.awaitsShaders ?? false) ||
        _awaitingAreaLightTables) {
      discardFrameTiming();
      _repaintWhenLoaded(Material.areaLightTablesLoad);
      _repaintWhenLoaded(physicalMaterialResourcesLoad);
      _repaintWhenLoaded(physicalShaderChunksLoad);
      _repaintWhenLoaded(OnDemandShaderBundle.pendingLoad);
      _repaintWhenLoaded(pointsShaderLibraryLoad);
      _repaintWhenLoaded(fmatMaterialLoadsSettled);
      _repaintWhenLoaded(stageInterfacesLoad);
      _repaintWhenLoaded(shaderChunksLoad);
      if (presenter != null) {
        _presentHeldFrame(views, presenter, drawArea);
      }
      renderStats.endFrame(pipelineCacheSize: pipelineCacheSize);
      rendererSubmissions.endFrame();
      return;
    }

    if (holdFrame) {
      for (final view in views) {
        if (view.target == null) _pacedFrameCount++;
      }
      _holdPace();
      if (presenter != null) {
        _presentHeldFrame(views, presenter, drawArea);
      }
      renderStats.endFrame(pipelineCacheSize: pipelineCacheSize);
      rendererSubmissions.endFrame();
      return;
    }

    final lighting = _prepareFrameLighting(
      views,
      viewSizeOf: (view) => _viewDrawArea(drawArea, view.viewport).size,
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      pacingFrame: pacingFrame,
    );
    final (
      :lightComponent,
      :sunShadow,
      :punctualLighting,
      :spotShadowFrame,
      :pointShadowFrame,
    ) = lighting;
    final shared = _prepareGroupShared(
      groups,
      lighting,
      (view) => _viewDrawArea(drawArea, view.viewport).size,
    );

    final planarCaptureView = _renderTextureViews(
      views,
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      lighting: lighting,
    );

    // Composite lower-order screen views first.
    final screenViews = [
      for (final view in views)
        if (view.target == null) view,
    ];
    final ordered = screenViews.length == 1
        ? screenViews
        : (screenViews..sort((a, b) => a.order.compareTo(b.order)));

    for (var i = 0; i < ordered.length; i++) {
      final view = ordered[i];
      final viewArea = _viewDrawArea(drawArea, view.viewport);
      if (viewArea.isEmpty) {
        continue;
      }
      _renderViewToCanvas(
        view: view,
        presenter: presenter,
        drawArea: viewArea,
        dpr: dpr,
        viewIndex: i,
        environmentMap: environmentMap,
        transientsBuffer: transientsBuffer,
        lightComponent: lightComponent,
        sunShadow: sunShadow,
        punctualLighting: punctualLighting,
        spotShadowFrame: spotShadowFrame,
        pointShadowFrame: pointShadowFrame,
        capturePlanarReflections: identical(view, planarCaptureView),
        groupShared: shared[view],
        surfaceOverride: surfaceOverride,
        present: present,
      );
    }

    _endFrame();

    assert(() {
      _reportBlankFrame(ordered, regionEmpty: false, noViews: false);
      _maybeReportCoplanarOverlaps();
      return true;
    }());
  }

  // The environment this frame lights with, after the sky re-bake, the sun
  // aim, the web context warm-up, and the lazy default environment.
  EnvironmentMap _resolveFrameEnvironment() {
    // Re-bake the sky-driven environment when its refresh policy says one is
    // due. The bake submits its own passes, so like the lazy default-prefilter
    // below it must run before this frame's render graph is built.
    final skyEnv = skyEnvironment;
    if (skyEnv != null) {
      final baked = skyEnv.bakeIfDue(_sceneNow);
      if (baked != null) {
        environment = baked;
        // When volume blending holds a sky-lit base, the base snapshot's
        // environment is captured once and would otherwise go stale as the sky
        // re-bakes. Refresh it, but only while the active binding is the base's
        // own (not a volume's), so a volume's bake never overwrites the base.
        final base = baseEnvironment;
        if (base != null && identical(skyEnv, base.skyEnvironment)) {
          base.environment = baked;
        }
      }
    }

    // Aim the sky-driven sun light before the tick collects lights, so its
    // direction/color follow the sky this frame. The binding mutates one light
    // in place, so it is registered with the graph once and updated thereafter.
    final sun = _sunLight;
    if (sun != null) {
      final resolved = sun.resolve(environmentTransform: environmentTransform);
      if (!identical(directionalLight, resolved)) {
        _setDirectionalLight(resolved);
      }
    }

    // The web radiance prefilter is degenerate when built on a cold WebGL
    // context (before the first frame composites); environments built then
    // (the lazily built default below, or any the app built up front) are
    // re-baked once a frame has been presented and the context is warm. No-op
    // on other backends and after the one-time rebuild. See
    // EnvironmentMap.markContextWarmAndRebakeRadiance.
    if (_hasPresentedFrame) {
      EnvironmentMap.markContextWarmAndRebakeRadiance();
    }

    // Resolve the IBL environment up front (before building any render
    // graph): the default is built lazily here on first use, which submits
    // a one-time prefilter pass that must not be nested inside the frame's
    // render passes. Doing this in the constructor instead would break the
    // OpenGL ES backend, which sets up its context lazily on the raster
    // thread only after the first frame.
    return environment ?? Material.getDefaultEnvironmentMap();
  }

  // Advances the per-frame transient arenas and the submission tracker, and
  // returns the writer every view's passes emplace uniforms into.
  TransientWriter _beginFrameTransients() {
    // Advance the per-frame transient arenas (uniform blocks and
    // instance-rate vertex data): recycle blocks whose GPU work completed
    // and reset the frame stats. Shared by every view this frame.
    uniformTransients.beginFrame();
    instanceTransients.beginFrame();
    beginRetainedInstanceFrame();
    // Scenes painting in one display frame pace together, so one does not
    // count another's work this frame as a frame behind and starve.
    rendererSubmissions.beginFrame(
      isSceneHostInstalled ? sceneHost.paintingFrameTimeStamp : null,
    );
    return uniformTransients;
  }

  // Builds every 2D layer's records once for all of this frame's passes and
  // views, then uploads the glyphs they added, before any pass opens.
  void _beginCanvasFrame() {
    final canvas = renderScene.canvas;
    if (canvas.isEmpty || !canvasShadersReady()) return;
    canvas
      ..trackMotion =
          temporalAntiAliasing.objectMotion ||
          _passesWithInputs.any(
            (pass) => pass.inputs.contains(RenderInput.velocity),
          )
      ..beginFrame();
    for (final view in canvas.layersInDrawOrder()) {
      view.collectRecords();
    }
    CanvasEncoder.materialTime = _shaderTime;
    CanvasEncoder.prepare();
  }

  int _captureHolds = 0;

  /// Gives the scene to a capture until [releaseCaptureHold]. A view of the
  /// scene that is on screen meanwhile shows its last image and neither
  /// ticks nor draws, so the capture is the only thing moving the scene's
  /// clock and the only thing advancing what one frame hands the next.
  @internal
  void holdForCapture() => _captureHolds++;

  /// Undoes one [holdForCapture].
  @internal
  void releaseCaptureHold() {
    assert(_captureHolds > 0);
    _captureHolds--;
    if (_captureHolds > 0) return;
    // The next tick a render makes starts from now, not from before the hold.
    _lastTickMillis = null;
    _repaintRequested.notify();
  }

  /// The pixel ratio a render given none draws at, the host's own held to
  /// [RenderQualitySettings.maxPixelRatio].
  @internal
  double get defaultPixelRatio => renderQuality.capPixelRatio(
    isSceneHostInstalled ? sceneHost.devicePixelRatio : 1.0,
  );

  /// Runs the per-frame tick a render runs, for tests without a GPU.
  @visibleForTesting
  void debugTickFrame() => _tickFrame();

  /// The delta an implicit tick advances by after [wallDelta] seconds of wall
  /// time, for code that runs ahead of the tick in the same frame.
  @internal
  double tickDeltaFor(double wallDelta) {
    final delta = _limitTickDelta(wallDelta);
    return (kSceneDevService ? devClock.peekFrameDelta(delta) : delta) *
        _timeScale;
  }

  // A clock set back would give a negative delta.
  double _limitTickDelta(double wallDelta) =>
      math.max(0.0, math.min(wallDelta, _maxTickDelta));

  /// Starts the implicit tick's clock afresh, so time spent not drawing does
  /// not count toward the next tick.
  @internal
  void restartTickClock() {
    if (_lastTickMillis == null) return;
    _lastTickMillis = DateTime.now().millisecondsSinceEpoch;
  }

  // Spins rather than sleeps, since a sleeping thread would not hold the
  // frame up on the web.
  void _burnDevFrameLoad() {
    if (devFrameLoad <= Duration.zero || _inWarmUp) return;
    final watch = Stopwatch()..start();
    while (watch.elapsed < devFrameLoad) {}
  }

  // Ticks the scene once for this frame unless update() already did.
  void _tickFrame() {
    if (kSceneDevService) _burnDevFrameLoad();
    // Advance the scene once per frame (not once per view): tick components
    // and animations and refresh the flat render list before the passes
    // iterate it. Skipped when update() already ran the tick this frame.
    if (!_tickedThisFrame && _captureHolds == 0) {
      final nowMillis = DateTime.now().millisecondsSinceEpoch;
      final lastMillis = _lastTickMillis ?? nowMillis;
      final wallDelta = (nowMillis - lastMillis) / 1000.0;
      final limited = _limitTickDelta(wallDelta);
      final delta =
          (kSceneDevService ? devClock.takeFrameDelta(limited) : limited) *
          _timeScale;
      _tick(delta);
    }
    _tickedThisFrame = false;
  }

  // The frame's view-independent lighting work: joint uploads, the spatial
  // structure, the visible lights, the shadow-casting spots and points, the
  // shared shadow atlas anchor, the punctual light buffer, and pending
  // reflection-probe captures. Once per frame, before any view renders.
  _FrameLighting _prepareFrameLighting(
    List<RenderView> views, {
    required Size2D Function(RenderView view) viewSizeOf,
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required bool pacingFrame,
  }) {
    _drawnFrameSerial++;
    // The frame draws from here on, so the joint matrices the tick computed
    // (here or in update()) upload now, not on frames held above.
    renderScene.flushJointUploads();
    // Generate pending LiveTexture mipmaps before reflection probes, texture
    // views, or main views can sample them.
    _flushLiveTextureMipmaps(transientsBuffer);
    // Skinned once here for every pass that draws the frame, when the traced
    // feed needs the posed vertices.
    ComputeSkinning.instance.dispatch(
      renderScene,
      needed: _wantsTracedIrradiance,
    );

    // A paced frame renders nothing, so the adaptive controller measures the
    // period between rendered frames rather than the vsync it ticks at.
    if (!pacingFrame) {
      _svgfRenderFrame++;
      _tickAdaptiveQuality();
      if (!_inWarmUp) renderStats.activeFrame?.drewScene = true;
    }

    // Meshes that have held still join a batch here, and a debug view takes
    // the batches apart so it shows each mesh as itself.
    // The library that does it is asked for once a scene is large enough
    // to want it.
    final batch = SceneScale.updateBatches;
    if (batch != null) {
      batch(renderScene, debug.isActive || Node.debugViewOverrideCount > 0);
    } else if (SceneScale.compiled &&
        renderScene.items.length >= SceneScale.itemThreshold) {
      SceneScale.request();
    }
    // Rebuild the spatial culling structure once if the pre-pass changed the
    // scene, before the views' render passes query it.
    renderScene.rebuildIfDirty();
    _resolveClip();

    // A hidden node's lights stop contributing, matching its meshes.
    final visibleDirectionals = [
      for (final light in renderScene.directionalLights)
        if (light.node.internalEffectiveVisible) light,
    ];
    final visiblePoints = [
      for (final light in renderScene.pointLights)
        if (light.node.internalEffectiveVisible) light,
    ];
    final visibleSpots = [
      for (final light in renderScene.spotLights)
        if (light.node.internalEffectiveVisible) light,
    ];
    final visibleAreas = [
      for (final light in renderScene.rectAreaLights)
        if (light.node.internalEffectiveVisible) light,
    ];
    final visibleSphereAreas = [
      for (final light in renderScene.sphereAreaLights)
        if (light.node.internalEffectiveVisible) light,
    ];
    final visibleTubeAreas = [
      for (final light in renderScene.tubeAreaLights)
        if (light.node.internalEffectiveVisible) light,
    ];

    // Cascaded shadows and other single-sun features use the selected primary.
    // All other directional lights remain in the additional-light buffer.
    final lightComponent = renderScene.primaryDirectionalLight;
    // Whether the sun's cascades render, decided once here for every view,
    // capture, and the punctual light rows, so their atlas layouts agree.
    final sunShadow = directionalShadowStateOf(lightComponent?.light);

    // Select this frame's shadow-casting spots and point lights. Every view
    // shares the selection, so it favors lights any of them can see.
    // Built only when a light asks, so scenes without local shadows skip it.
    final shadowViews =
        visibleSpots.any((spot) => spot.light.castsShadow) ||
            visiblePoints.any((point) => point.light.castsShadow)
        ? _shadowViewVolumes(views, viewSizeOf)
        : null;
    final spotShadowFrame = collectSpotShadows(
      visibleSpots,
      views: shadowViews,
      previous: _grantedShadowCasters,
    );
    final pointShadowFrame = collectPointShadows(
      visiblePoints,
      views: shadowViews,
      previous: _grantedShadowCasters,
    );
    final shadowAtlas = _planShadowAtlas(
      lightComponent,
      sunShadow,
      spotShadowFrame,
      pointShadowFrame,
    );

    // Without directional cascades the atlas holds only spot and point tiles,
    // so the texture views and the first screen view share one render of it,
    // with casters drawn from that screen view's camera (the first texture
    // view's in a frame with no screen view). Other screen views render their
    // own.
    RenderView? anchor;
    for (final view in views) {
      if (view.target == null) {
        anchor = view;
        break;
      }
    }
    if (anchor == null) {
      for (final view in [...this.views, ...views]) {
        if (view.target == null) continue;
        if (anchor == null || view.order < anchor.order) anchor = view;
      }
    }
    _sharedShadowAnchor = anchor;
    _sharedShadowAtlas =
        !debugDisableSharedShadowTiles &&
            anchor != null &&
            sunShadow != DirectionalShadowState.active &&
            (spotShadowFrame != null || pointShadowFrame != null)
        ? SharedShadowAtlas(
            anchor.camera.position,
            lodProjection: ProjectionParams.of(
              anchor.camera.projection,
              anchor.target == null
                  ? viewSizeOf(anchor)
                  : Size2D(
                      anchor.target!.width.toDouble(),
                      anchor.target!.height.toDouble(),
                    ),
            ),
          )
        : null;

    _recordShadowCasterBudget(
      spotShadows: spotShadowFrame,
      pointShadows: pointShadowFrame,
    );

    // The additional analytic lights (point, spot, and directional lights past
    // the first) are view-independent, so build their shared data texture once
    // per frame here rather than per view.
    final punctualLighting = _punctualLightBuffer.build(
      directionals: visibleDirectionals,
      primaryDirectional: lightComponent,
      points: visiblePoints,
      spots: visibleSpots,
      areas: visibleAreas,
      sphereAreas: visibleSphereAreas,
      tubeAreas: visibleTubeAreas,
      items: renderScene.items,
      bvh: renderScene.bvh,
      spotShadows: spotShadowFrame,
      pointShadows: pointShadowFrame,
      shadowAtlas: shadowAtlas,
      enableFroxels: punctualLightClustering,
    );

    // Pending reflection-probe captures render before any view. The frame's
    // cross-fade was resolved before this point, so a probe's very first
    // capture reaches the lighting one frame later.
    if (_probesAwaitRadiance) {
      if (environmentMap.isRadianceComplete) {
        _probesAwaitRadiance = false;
      } else {
        _repaintWhenLoaded(environmentMap.radianceComplete);
      }
    }
    for (final probe in renderScene.reflectionProbeComponents) {
      if (!probe.capturePending || _probesAwaitRadiance) {
        continue;
      }
      final specularOnly = !probe.affectDiffuse;
      final fallbackDiffuseSh = specularOnly
          ? environmentMap.diffuseShTexture
          : null;
      const equirectWidth = 512;
      final cubeLayout = EnvironmentMap.effectiveMipRadianceLayout;
      var targets = probe.internalCaptureTargets;
      if (targets == null ||
          !targets.matches(
            faceResolution: probe.faceResolution,
            equirectWidth: equirectWidth,
            specularOnly: specularOnly,
            cubeLayout: cubeLayout,
          )) {
        if (targets != null) {
          targets.dispose();
          probe.internalClearCapture();
        }
        targets = createProbeCaptureTargets(
          faceResolution: probe.faceResolution,
          equirectWidth: equirectWidth,
          specularOnly: specularOnly,
        );
        probe.internalCaptureTargets = targets;
        probe.internalTimeSliceFaceIndex = 0;
      }
      final useTimeSlice =
          probe.refreshMode == ReflectionProbeRefreshMode.everyFrame &&
          probe.timeSlice &&
          probe.environment != null;
      // A sliced warm-up skips draws still waiting on pipelines, so a face
      // that missed any renders again rather than being stored.
      final deferred = deferredPipelineBuilds;
      if (useTimeSlice) {
        final faceIndex = probe.internalTimeSliceFaceIndex;
        _captureEnvironmentFace(
          position: probe.worldCenter,
          faceIndex: faceIndex,
          face: targets.faces[faceIndex],
          faceResolution: probe.faceResolution,
          layerMask: probe.layerMask,
          excludeNodes: probe.excludeNodes,
          near: probe.near,
          far: probe.far,
          environmentMap: environmentMap,
          transientsBuffer: transientsBuffer,
          lightComponent: lightComponent,
          sunShadow: sunShadow,
          punctualLighting: punctualLighting,
          spotShadowFrame: spotShadowFrame,
          pointShadowFrame: pointShadowFrame,
        );
        if (deferredPipelineBuilds > deferred) continue;
        if (faceIndex + 1 >= cubeFaceBases.length) {
          probe.internalTimeSliceFaceIndex = 0;
          probe.internalStoreCapture(
            buildEnvironmentFromFaces(
              targets.faces,
              probe.faceResolution,
              equirectWidth: equirectWidth,
              specularOnly: specularOnly,
              fallbackDiffuseSh: fallbackDiffuseSh,
              reuseTargets: targets,
            ),
          );
        } else {
          probe.internalTimeSliceFaceIndex = faceIndex + 1;
        }
        continue;
      }
      for (var i = 0; i < cubeFaceBases.length; i++) {
        _captureEnvironmentFace(
          position: probe.worldCenter,
          faceIndex: i,
          face: targets.faces[i],
          faceResolution: probe.faceResolution,
          layerMask: probe.layerMask,
          excludeNodes: probe.excludeNodes,
          near: probe.near,
          far: probe.far,
          environmentMap: environmentMap,
          transientsBuffer: transientsBuffer,
          lightComponent: lightComponent,
          sunShadow: sunShadow,
          punctualLighting: punctualLighting,
          spotShadowFrame: spotShadowFrame,
          pointShadowFrame: pointShadowFrame,
        );
      }
      // The probe stays pending, so it captures again next frame.
      if (deferredPipelineBuilds > deferred) continue;
      probe.internalStoreCapture(
        buildEnvironmentFromFaces(
          targets.faces,
          probe.faceResolution,
          equirectWidth: equirectWidth,
          specularOnly: specularOnly,
          fallbackDiffuseSh: fallbackDiffuseSh,
          reuseTargets: targets,
        ),
      );
    }
    return (
      lightComponent: lightComponent,
      sunShadow: sunShadow,
      punctualLighting: punctualLighting,
      spotShadowFrame: spotShadowFrame,
      pointShadowFrame: pointShadowFrame,
    );
  }

  void _flushLiveTextureMipmaps(
    TransientWriter transientsBuffer, {
    bool countIdleFrame = true,
  }) {
    if (LiveTexture.hasPendingMipmaps) {
      _liveTextureMipIdleFrames = 0;
      final pool = _liveTextureMipPool ??= TransientTexturePool();
      pool.beginFrame();
      try {
        LiveTexture.flushPendingMipmaps((texture) {
          generateTextureMipmaps(
            texture,
            pool,
            transientsBuffer,
            debugPrefix: 'live_texture_mip',
          );
        });
      } finally {
        pool.pruneUnusedScoped();
      }
    } else if (countIdleFrame && _liveTextureMipPool != null) {
      // Release staging targets after two idle frames (matching framesInFlight)
      // so occasional updates do not pin GPU memory while steady updates reuse
      // the pool without reallocation.
      if (++_liveTextureMipIdleFrames >= 2) {
        _liveTextureMipPool!.clear();
        _liveTextureMipPool = null;
        _liveTextureMipIdleFrames = 0;
      }
    }
  }

  // Renders the render-texture views (this scene's and the call's) before the
  // on-screen or external views that composite them, and picks the view whose
  // camera drives this frame's planar reflection captures.
  RenderView? _renderTextureViews(
    List<RenderView> views, {
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required _FrameLighting lighting,
  }) {
    final (
      :lightComponent,
      :sunShadow,
      :punctualLighting,
      :spotShadowFrame,
      :pointShadowFrame,
    ) = lighting;
    // Texture-target views render first so screen views (and the HUD)
    // composite this frame's captures, the simple form of the
    // produce-before-consume rule.
    // TODO(rendertarget): order texture views among themselves by
    // resource read/write edges once materials can sample render textures.
    final textureViews = <RenderView>[
      for (final view in this.views)
        if (view.target != null) view,
      for (final view in views)
        if (view.target != null) view,
    ]..sort((a, b) => a.order.compareTo(b.order));

    // Planar reflection captures follow one view's camera: the first screen
    // view, or the first texture view of a frame with no screen views.
    // Texture views render before the screen views' captures, so they
    // composite the previous frame's capture.
    RenderView? planarCaptureView;
    for (final view in views) {
      if (view.target == null) {
        planarCaptureView = view;
        break;
      }
    }
    planarCaptureView ??= textureViews.isNotEmpty ? textureViews.first : null;

    final now = _sceneNow;
    for (final view in textureViews) {
      final target = view.target!;
      // A frame that gets here is not held, so its texture views render even
      // while a screen view of it re-presents.
      if (!target.shouldUpdate(now)) {
        continue;
      }
      final deferred = deferredPipelineBuilds;
      final outputTexture = target.acquireNextTexture();
      final outputDepth = target.captureDepth
          ? target.acquireNextDepthTexture()
          : null;
      _renderViewToTexture(
        view: view,
        outputColor: outputTexture,
        outputDepth: outputDepth,
        pixelSize: Size2D(target.width.toDouble(), target.height.toDouble()),
        pool: target.transientTexturePool,
        environmentMap: environmentMap,
        transientsBuffer: transientsBuffer,
        lightComponent: lightComponent,
        sunShadow: sunShadow,
        punctualLighting: punctualLighting,
        spotShadowFrame: spotShadowFrame,
        pointShadowFrame: pointShadowFrame,
        captureLinearColor: target.linearColor,
        capturePlanarReflections:
            !target.linearColor && identical(view, planarCaptureView),
      );
      // A sliced warm-up skipped draws still waiting on pipelines, so keep
      // the last image and render this target again next frame.
      if (deferredPipelineBuilds > deferred) {
        target.requestUpdate();
        continue;
      }
      if (target.generateMipmaps) {
        generateTextureMipmaps(
          outputTexture,
          target.transientTexturePool,
          transientsBuffer,
          debugPrefix: 'render_texture_mip',
        );
      }
      target.markUpdated(now);
    }
    return planarCaptureView;
  }

  // Closes the frame's bookkeeping after the last view has rendered.
  void _endFrame() {
    _sharedShadowAtlas = null;
    _sharedShadowAnchor = null;
    renderStats.endFrame(pipelineCacheSize: pipelineCacheSize);
    rendererSubmissions.endFrame();
    _repaintWhenLoaded(takeUploadLanding());
    // A frame has now been submitted; the next one runs on a warm context (see
    // the rebuild in _resolveFrameEnvironment).
    _hasPresentedFrame = true;
  }

  /// Renders [groups] of views into the targets their views own, for a frame
  /// loop that is not Flutter's (an XR session handing out swapchain images,
  /// a headless capture).
  ///
  /// Every view must carry a [RenderView.externalTarget]; its
  /// [RenderView.viewport] selects the region of that target it fills. The
  /// scene's own render-texture views ([views]) render first, as in
  /// [renderViewGroups]. Nothing here touches a presenter, Flutter's frame
  /// scheduler, or GPU pacing, so it may be called from any callback; the
  /// runtime owns the cadence. [pixelRatio] is the view's logical size per
  /// target pixel, which only size-dependent projections and picking read.
  ///
  /// A target built around a surface frame
  /// ([ExternalRenderTarget.surfaceFrame]) is presented on the frame's last
  /// GPU submission, or discarded when the frame is skipped or throws, so
  /// the surface always gets its image back.
  ///
  /// Returns at once. The result says whether the frame drew and completes
  /// when its GPU work has finished, which is when a runtime may release the
  /// targets. A frame whose shaders are still loading is skipped and the
  /// targets keep their previous contents.
  FrameCompletion renderViewsToTargets(
    List<RenderViewGroup> groups, {
    double pixelRatio = 1.0,
  }) {
    _checkNotDisposed('renderViewsToTargets');
    final views = <RenderView>[for (final group in groups) ...group.views];
    // The distinct targets, in first-use order.
    final targets = <ExternalRenderTarget>[];
    for (final view in views) {
      final target = view.externalTarget;
      if (target != null && !targets.any((other) => identical(other, target))) {
        targets.add(target);
      }
    }
    try {
      for (final view in views) {
        if (view.externalTarget == null) {
          throw ArgumentError(
            'renderViewsToTargets needs an externalTarget on every view; use '
            'renderViews or renderViewGroups for views drawn to a canvas.',
          );
        }
      }
      for (final target in targets) {
        if (target.isSpent) {
          throw StateError(
            'An ExternalRenderTarget.surfaceFrame renders once; build a new '
            'target around the next frame the surface vends.',
          );
        }
      }
      // Same bracket as _renderViewGroupsInternal, so mutations raised while
      // rendering do not request a repaint.
      if (_renderingDepth == 0) {
        _mutationNotifiedSinceRender = false;
      }
      _renderingDepth++;
      try {
        return _renderViewsToTargets(groups, views, targets, pixelRatio);
      } finally {
        _renderingDepth--;
      }
    } finally {
      // Whatever was not presented (a skipped frame, a throw) goes back to
      // its surface.
      for (final target in targets) {
        target.discardSurfaceFrame();
      }
    }
  }

  FrameCompletion _renderViewsToTargets(
    List<RenderViewGroup> groups,
    List<RenderView> views,
    List<ExternalRenderTarget> targets,
    double pixelRatio,
  ) {
    renderScene.recordRenderedViews(views);
    if (!isReadyToRender) {
      discardFrameTiming();
      debugPrint('Flutter Scene is not ready to render. Skipping frame.');
      return FrameCompletion.skipped();
    }
    if (views.isEmpty || gpu.graphicsContextLost.value) {
      return FrameCompletion.skipped();
    }

    renderStats.beginFrame();
    beginDrawFailureFrame();
    _applyEnvironmentVolumes(views.first.camera);
    final environmentMap = _resolveFrameEnvironment();
    final transientsBuffer = _beginFrameTransients();
    _tickFrame();
    declaredSceneFeatureBits = features?.bits;
    _beginCanvasFrame();

    // TODO(external-target-shader-chunks): a frame drawn here that finds a
    // lit shader still on its way is presented without that draw. Skip it
    // after the fact, as the canvas path does, once a surface frame can be
    // handed back unpresented from inside the graph.
    if (_awaitingPhysicalResources ||
        _awaitingStageInterfaces ||
        _awaitingShaderChunks ||
        (skyEnvironment?.awaitsShaders ?? false) ||
        _awaitingAreaLightTables) {
      discardFrameTiming();
      _repaintWhenLoaded(physicalMaterialResourcesLoad);
      _repaintWhenLoaded(physicalShaderChunksLoad);
      _repaintWhenLoaded(OnDemandShaderBundle.pendingLoad);
      _repaintWhenLoaded(pointsShaderLibraryLoad);
      _repaintWhenLoaded(fmatMaterialLoadsSettled);
      _repaintWhenLoaded(stageInterfacesLoad);
      _repaintWhenLoaded(shaderChunksLoad);
      _repaintWhenLoaded(Material.areaLightTablesLoad);
      renderStats.endFrame(pipelineCacheSize: pipelineCacheSize);
      rendererSubmissions.endFrame();
      return FrameCompletion.skipped();
    }

    final lighting = _prepareFrameLighting(
      views,
      viewSizeOf: (view) => _externalPixelRect(view).size / pixelRatio,
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      pacingFrame: false,
    );
    final shared = _prepareGroupShared(
      groups,
      lighting,
      (view) => _externalPixelRect(view).size / pixelRatio,
    );
    final planarCaptureView = _renderTextureViews(
      views,
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      lighting: lighting,
    );

    for (var i = 0; i < views.length; i++) {
      final view = views[i];
      _renderViewToExternal(
        view: view,
        viewIndex: i,
        pixelRatio: pixelRatio,
        environmentMap: environmentMap,
        transientsBuffer: transientsBuffer,
        lighting: lighting,
        capturePlanarReflections: identical(view, planarCaptureView),
        groupShared: shared[view],
      );
    }

    _endFrame();
    return FrameCompletion.afterSubmissions(present: targets);
  }

  // The pixel rectangle of [view]'s external target that the view fills.
  Rect2D _externalPixelRect(RenderView view) {
    final target = view.externalTarget!;
    final whole = Rect2D.fromLTWH(
      0,
      0,
      target.width.toDouble(),
      target.height.toDouble(),
    );
    final viewport = view.viewport;
    if (viewport == null) return whole;
    return Rect2D.fromLTWH(
      (viewport.left * whole.width).roundToDouble(),
      (viewport.top * whole.height).roundToDouble(),
      (viewport.width * whole.width).roundToDouble(),
      (viewport.height * whole.height).roundToDouble(),
    );
  }

  // Renders [view] into the region of its external target. A view filling
  // the whole target at its native size renders straight into it; any other
  // renders into a ring texture of the region's size and copies into place,
  // so views sharing one image never clear each other. The copy is also
  // where a background goes under the image and where an sRGB target gets
  // linear color, so a target wanting either always takes it.
  // TODO(xr-output-fold): fold the background and the sRGB decode into the
  // last display step, so a full-size sRGB target renders without the copy.
  void _renderViewToExternal({
    required RenderView view,
    required int viewIndex,
    required double pixelRatio,
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required _FrameLighting lighting,
    required bool capturePlanarReflections,
    required _GroupShared? groupShared,
  }) {
    final target = view.externalTarget!;
    final region = _externalPixelRect(view);
    if (region.isEmpty) return;
    final scale = (view.renderScale ?? _renderScale) * adaptiveRenderScale;
    final pixelSize = Size2D(
      math.max(1.0, (region.width * scale).ceilToDouble()),
      math.max(1.0, (region.height * scale).ceilToDouble()),
    );
    final viewportSize = region.size / pixelRatio;
    final background = target.backgroundColor;
    final decodeSrgb = target.encodesSrgb;
    final direct =
        background == null &&
        !decodeSrgb &&
        region.left == 0 &&
        region.top == 0 &&
        region.width == target.width &&
        region.height == target.height &&
        pixelSize.width == region.width &&
        pixelSize.height == region.height;
    final pool = _externalSurface.transientTexturePool(viewIndex);
    final gpu.Texture output = direct
        ? target.color
        : _externalSurface.getNextSwapchainColorTexture(pixelSize, viewIndex);
    _renderViewToTexture(
      view: view,
      outputColor: output,
      pixelSize: pixelSize,
      viewportSize: viewportSize,
      pool: pool,
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      lightComponent: lighting.lightComponent,
      sunShadow: lighting.sunShadow,
      punctualLighting: lighting.punctualLighting,
      spotShadowFrame: lighting.spotShadowFrame,
      pointShadowFrame: lighting.pointShadowFrame,
      viewIndex: viewIndex,
      capturePlanarReflections: capturePlanarReflections,
      groupShared: groupShared,
    );
    if (!direct) {
      copyTextureToRegion(
        output,
        target.color,
        region,
        background: background,
        decodeSrgb: decodeSrgb,
      );
    }
  }

  // Render targets and transient pools for the external-target path, one
  // ring per view index, kept apart from the screen rings so a frame that
  // renders both never shares an attachment between them.
  final Surface _externalSurface = Surface();

  // What each view of a multi-view group shares this frame, keyed by view.
  // Single-view groups share nothing and are left out.
  Map<RenderView, _GroupShared> _prepareGroupShared(
    List<RenderViewGroup> groups,
    _FrameLighting lighting,
    Size2D Function(RenderView view) viewSizeOf,
  ) {
    final shared = <RenderView, _GroupShared>{};
    for (final group in groups) {
      if (group.views.length < 2) continue;
      if (!group.sharedCulling && !group.sharedShadows) continue;
      final cameras = [for (final view in group.views) view.camera];
      final sizes = [for (final view in group.views) viewSizeOf(view)];
      if (sizes.any((size) => size.isEmpty)) continue;
      final frustum = group.sharedCulling
          ? combinedCullingFrustum(cameras, sizes)
          : null;
      List<ShadowCascade>? cascades;
      Camera? combined;
      final light = lighting.lightComponent?.light;
      final castsDirectional =
          light != null && lighting.sunShadow == DirectionalShadowState.active;
      if (group.sharedShadows && castsDirectional) {
        combined = combinedViewCamera(cameras, sizes);
        if (combined != null) {
          // The combined projection ignores the aspect ratio, so any will do.
          cascades = light.computeCascades(
            combined,
            1.0,
            lighting.lightComponent!.worldDirection,
          );
        }
      }
      // One atlas serves the group when its cascades were fitted to every
      // view, or when it holds only spot and point tiles, which fit any.
      _GroupShadows? shadows;
      final spotOrPointOnly =
          !castsDirectional &&
          (lighting.spotShadowFrame != null ||
              lighting.pointShadowFrame != null);
      if (group.sharedShadows &&
          !debugDisableSharedShadowTiles &&
          (cascades != null || spotOrPointOnly)) {
        // The frame's own spot and point atlas already serves its anchor
        // view, so a group holding the anchor joins it.
        final frameAtlas = _sharedShadowAtlas;
        final atlas =
            spotOrPointOnly &&
                frameAtlas != null &&
                group.views.any((view) => identical(view, _sharedShadowAnchor))
            ? frameAtlas
            : SharedShadowAtlas(
                cameras.first.position,
                lodProjection: ProjectionParams.of(
                  cameras.first.projection,
                  sizes.first,
                ),
              );
        shadows = _GroupShadows(atlas, combined, sizes.first);
      }
      if (frustum == null && cascades == null && shadows == null) continue;
      for (final view in group.views) {
        shared[view] = (
          cullingFrustum: frustum,
          cascades: cascades,
          shadows: shadows,
        );
      }
    }
    return shared;
  }

  /// Whether a debug build checks the scene for surfaces that overlap in one
  /// plane once it has held still for a moment, and prints what it finds
  /// (see [findCoplanarOverlaps]). The check runs a couple of milliseconds
  /// per frame until it is through the scene, and again whenever nodes are
  /// added or removed. Debug builds only; defaults to true.
  bool debugCheckCoplanarOverlaps = true;

  // The render-scene structure the coplanar check last ran on, the frames it
  // has held still since, the check in progress, and the report it printed.
  int _coplanarCheckedRevision = -1;
  int _coplanarStableFrames = 0;
  int _coplanarWatchedRevision = -1;
  coplanar.CoplanarOverlapScan? _coplanarScan;
  String? _coplanarLastReport;

  // How long the coplanar check may run per frame.
  static const Duration _coplanarSlice = Duration(milliseconds: 2);

  // Debug-only. Runs the coplanar check after the scene's structure has held
  // for a second of frames, a slice per frame so a large scene never stalls
  // one.
  void _maybeReportCoplanarOverlaps() {
    if (!debugCheckCoplanarOverlaps) return;
    final revision = renderScene.structureRevision;
    if (revision != _coplanarWatchedRevision) {
      _coplanarWatchedRevision = revision;
      _coplanarStableFrames = 0;
      _coplanarScan = null;
      return;
    }
    if (revision == _coplanarCheckedRevision) return;
    if (++_coplanarStableFrames < 60) return;
    final scan = _coplanarScan ??= _coplanarOverlapScan();
    if (!scan.advance(_coplanarSlice)) return;
    _coplanarScan = null;
    _coplanarCheckedRevision = revision;
    final report = coplanar.describeCoplanarOverlaps(scan.result!);
    if (report == null || report == _coplanarLastReport) return;
    _coplanarLastReport = report;
    debugPrint(report);
  }

  /// Finds surfaces that overlap in one plane and so flicker against each
  /// other (z-fighting), from the scene's geometry, without rendering.
  ///
  /// Compares the faces of every drawn mesh and instance (meshes that keep
  /// their CPU data, up to 20,000 triangles each) and reports pairs from
  /// different nodes or instances that face the same way and overlap by
  /// more than 0.01 m² in one plane. From a [camera] (the last on-screen
  /// view's, then the primary camera, when omitted), it also reports pairs
  /// whose planes sit closer than the depth buffer can separate at their
  /// distance from it, given the scene's depth settings. Pairs whose
  /// `Material.depthLayer` differs are left out, since the layer resolves
  /// them; pairs sharing a material are not, since vertex colors, texture
  /// coordinates, or normals can still tell their pixels apart.
  ///
  /// Each overlap names its nodes and, for repeated pieces longer than their
  /// spacing, the fix. [probeDepthConflicts] finds the same fights by
  /// rendering, including ones in meshes this skips.
  List<coplanar.CoplanarOverlap> findCoplanarOverlaps({Camera? camera}) {
    final scan = _coplanarOverlapScan(camera: camera);
    scan.advance();
    return scan.result!;
  }

  /// Audits single-sided triangle meshes in the scene for inverted winding,
  /// without rendering.
  ///
  /// Checks every drawn mesh that retains CPU data (up to 20,000 triangles)
  /// for triangles wound opposite to authored normals and closed watertight
  /// solids with negative signed volume. Double-sided and front-culled
  /// materials are skipped.
  List<winding_audit.WindingIssue> findInvertedMeshes() =>
      winding_audit.findInvertedMeshes(renderScene.sourceItems);

  coplanar.CoplanarOverlapScan _coplanarOverlapScan({Camera? camera}) {
    final view = camera ?? _probeCamera;
    double Function(double)? separationAt;
    if (view != null && view.projection.runtimeType == PerspectiveProjection) {
      final projection = view.projection as PerspectiveProjection;
      final raster = DepthRaster(
        reversed: reversedDepth,
        floatDepth:
            DepthRaster.depthStencilFormatFor(reversed: reversedDepth) ==
            gpu.PixelFormat.d32FloatS8UInt,
      );
      final near = fitNearPlane
          ? (debugFittedNearPlane() ?? projection.near)
          : projection.near;
      separationAt = (distance) =>
          kDepthLayerSteps * raster.worldStepAt(distance, near);
    }
    return coplanar.CoplanarOverlapScan(
      renderScene.sourceItems,
      eye: view?.position,
      separationAt: separationAt,
    );
  }

  // Debug-only. Detects a frame that issued zero draw calls and, once per
  // occurrence, prints a message naming the causes it can tell apart, so a
  // blank frame is not left unexplained. The latch resets whenever a frame
  // draws, so a later regression prints again. Called only inside asserts, so
  // it never runs in a release build; even in debug it stops at the first
  // visible on-layer node, doing no extra work on a frame that draws.
  void _reportBlankFrame(
    List<RenderView> screenViews, {
    required bool regionEmpty,
    required bool noViews,
  }) {
    // Cheap draw test. A skybox or a view's clear color fills the frame;
    // otherwise a frame draws when some on-screen view has a visible node on
    // its layer mask. A blank frame from a degenerate camera basis or a
    // frustum-excluded camera aim is left to the camera asserts (a per-frame
    // frustum cull here would tax the drawing path), so this test
    // intentionally ignores the frustum.
    var drewSomething = false;
    if (!regionEmpty && !noViews && screenViews.isNotEmpty) {
      final hasSkybox = skybox != null;
      if (screenViews.any(
        (view) =>
            (hasSkybox && view.includeSkybox) ||
            (view.clearColor?.w ?? 0.0) > 0.0,
      )) {
        drewSomething = true;
      } else {
        outer:
        for (final view in screenViews) {
          if (view.layerMask == 0) continue;
          for (final item in renderScene.items) {
            if (item.visible && (item.layers & view.layerMask) != 0) {
              drewSomething = true;
              break outer;
            }
          }
        }
      }
    }

    // Only tallied when nothing drew (the broken case); skipped entirely on a
    // frame that drew.
    var visibleMeshCount = 0;
    var visibleLayersUnion = 0;
    if (!drewSomething) {
      for (final item in renderScene.items) {
        if (item.visible) {
          visibleMeshCount++;
          visibleLayersUnion |= item.layers;
        }
      }
    }

    final result = debugEmptyFrameDiagnosis(
      warned: _warnedBlankFrame,
      drewSomething: drewSomething,
      regionEmpty: regionEmpty,
      noViews: noViews,
      noScreenViews: !regionEmpty && !noViews && screenViews.isEmpty,
      meshCount: renderScene.items.length,
      visibleMeshCount: visibleMeshCount,
      anyLayerMaskZero: screenViews.any((v) => v.layerMask == 0),
      screenViewMasks: [for (final v in screenViews) v.layerMask],
      visibleLayersUnion: visibleLayersUnion,
    );
    _warnedBlankFrame = result.warned;
    final message = result.message;
    if (message != null) debugPrint(message);
  }

  /// Diagnoses a frame that issued zero draw calls, for [renderViews].
  ///
  /// Returns the message to print (null when nothing should print) and the
  /// next state of the once-only latch. A frame that drew ([drewSomething])
  /// clears the latch so a later regression prints again; a blank frame prints
  /// one message the first time and stays silent until a frame draws. The
  /// caller invokes this inside an assert, so neither it nor the scan feeding
  /// it costs anything in a release build.
  @visibleForTesting
  static ({String? message, bool warned}) debugEmptyFrameDiagnosis({
    required bool warned,
    required bool drewSomething,
    required bool regionEmpty,
    required bool noViews,
    required bool noScreenViews,
    required int meshCount,
    required int visibleMeshCount,
    required bool anyLayerMaskZero,
    required List<int> screenViewMasks,
    required int visibleLayersUnion,
  }) {
    if (drewSomething) return (message: null, warned: false);
    if (warned) return (message: null, warned: true);
    final cause = _blankFrameCause(
      regionEmpty: regionEmpty,
      noViews: noViews,
      noScreenViews: noScreenViews,
      meshCount: meshCount,
      visibleMeshCount: visibleMeshCount,
      anyLayerMaskZero: anyLayerMaskZero,
      screenViewMasks: screenViewMasks,
      visibleLayersUnion: visibleLayersUnion,
    );
    return (
      message: 'Flutter Scene rendered a blank frame (zero draw calls). $cause',
      warned: true,
    );
  }

  // Names the most specific blank-frame cause that the given facts pin down.
  // Every rung is a fact the diagnostic actually checked, in priority order,
  // so the message never guesses. A degenerate camera basis and a
  // frustum-excluded camera aim are handled by the camera asserts, not here.
  static String _blankFrameCause({
    required bool regionEmpty,
    required bool noViews,
    required bool noScreenViews,
    required int meshCount,
    required int visibleMeshCount,
    required bool anyLayerMaskZero,
    required List<int> screenViewMasks,
    required int visibleLayersUnion,
  }) {
    if (noViews) {
      return 'No RenderViews were supplied. Pass at least one RenderView to '
          'renderViews, or use render for the single-camera case.';
    }
    if (regionEmpty) {
      return 'The draw region is zero-sized, so there is nowhere to draw. Pass '
          'an explicit region to renderViews, or check the widget constraints '
          '(a collapsed or unconstrained layout gives an empty presenter clip).';
    }
    if (noScreenViews) {
      return 'Every RenderView has a target, so nothing composites to the '
          'screen. Add a RenderView whose target is null for the on-screen '
          'view.';
    }
    if (meshCount == 0) {
      return 'The scene graph holds no meshes. Add a Node with a Mesh under '
          'the scene root before rendering.';
    }
    if (visibleMeshCount == 0) {
      return 'Every mesh in the scene is hidden. Node.visible is false on each '
          'mesh or on an ancestor; set visible to true on the nodes to draw.';
    }
    if (anyLayerMaskZero) {
      return 'A RenderView.layerMask is 0, which matches no Node.layers, so '
          'that view draws nothing. Use kRenderLayerAll to see every layer, or '
          'a bitmask such as (1 << 2) to select layer 2.';
    }
    final masks = screenViewMasks.map(_hexMask).join(', ');
    return 'No visible node is on any view layerMask (view masks $masks, node '
        'layers ${_hexMask(visibleLayersUnion)}). Node.layers is not inherited '
        'by children, so set it on each node the view should see, or widen the '
        'view mask.';
  }

  static String _hexMask(int mask) =>
      '0x${(mask & 0xFFFFFFFF).toRadixString(16)}';

  // Whether at least one frame has been rendered and presented, so the web
  // GL context is warm enough for a correct radiance prefilter.
  static bool _hasPresentedFrame = false;

  // Maps a view's normalized viewport rectangle (0..1) into a presenter
  // sub-rectangle of [area]; a null viewport fills [area].
  Rect2D _viewDrawArea(Rect2D area, Rect2D? viewport) {
    if (viewport == null) return area;
    return Rect2D.fromLTWH(
      area.left + viewport.left * area.width,
      area.top + viewport.top * area.height,
      viewport.width * area.width,
      viewport.height * area.height,
    );
  }

  // Whether a screen view at [scaleFactor] of the display's resolution is
  // upscaled to it by a pass, in place of being stretched by the display.
  bool _upscalesView(double scaleFactor) =>
      scaleFactor < 0.999 && renderQuality.upscaler != null;

  // Whether every screen view has a previous image at the size it would
  // render this frame, so the whole frame can re-present (see
  // _renderViewToCanvas, which paces per view by the same test).
  bool _canPresentHeldFrame(
    List<RenderView> views,
    Rect2D drawArea,
    double dpr,
  ) {
    final screenViews = [
      for (final view in views)
        if (view.target == null) view,
    ]..sort((a, b) => a.order.compareTo(b.order));
    for (var i = 0; i < screenViews.length; i++) {
      final view = screenViews[i];
      final viewArea = _viewDrawArea(drawArea, view.viewport);
      if (viewArea.isEmpty) continue;
      final factor = (view.renderScale ?? _renderScale) * adaptiveRenderScale;
      // An upscaled view's image is at the display's resolution.
      final scale = dpr * (_upscalesView(factor) ? 1.0 : factor);
      final previous = surface.lastSwapchainColorTexture(i);
      // A view rendered with a margin shows less than its whole image.
      final shown = _presentedSource[i];
      if (previous == null ||
          (shown?.width ?? previous.width) != (viewArea.width * scale).ceil() ||
          (shown?.height ?? previous.height) !=
              (viewArea.height * scale).ceil()) {
        return false;
      }
    }
    return true;
  }

  // Draws each screen view's previous image in place of a new frame, or
  // nothing for a view that has not drawn one yet. Texture views keep theirs.
  void _presentHeldFrame(
    List<RenderView> views,
    ViewPresenter presenter,
    Rect2D drawArea,
  ) {
    final screenViews = [
      for (final view in views)
        if (view.target == null) view,
    ]..sort((a, b) => a.order.compareTo(b.order));
    for (var i = 0; i < screenViews.length; i++) {
      final view = screenViews[i];
      final previous = surface.lastSwapchainColorTexture(i);
      final viewArea = _viewDrawArea(drawArea, view.viewport);
      if (previous == null || viewArea.isEmpty) continue;
      presenter.present(
        previous,
        i,
        _presentedSource[i] ??
            Rect2D.fromLTWH(
              0,
              0,
              previous.width.toDouble(),
              previous.height.toDouble(),
            ),
        viewArea,
        view.filterQuality ?? filterQuality,
      );
    }
  }

  // Renders one [view] into [drawArea] on [canvas], using that view's own
  // swapchain texture and transient texture pool (so simultaneous views in a
  // frame do not share render targets). The per-frame work (tick, spatial
  // rebuild, environment resolve, host-buffer reset) is done once by the
  // caller; this builds and submits one view's render graph and composites
  // the result.
  void _renderViewToCanvas({
    required RenderView view,
    required ViewPresenter? presenter,
    required Rect2D drawArea,
    required double dpr,
    required int viewIndex,
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required DirectionalLightComponent? lightComponent,
    required DirectionalShadowState sunShadow,
    required PunctualLighting punctualLighting,
    required SpotShadowFrame? spotShadowFrame,
    required PointShadowFrame? pointShadowFrame,
    bool capturePlanarReflections = false,
    _GroupShared? groupShared,
    Surface? surfaceOverride,
    void Function(gpu.Texture texture)? present,
  }) {
    final activeSurface = surfaceOverride ?? surface;
    // Allocate the offscreen render target at physical-pixel resolution so
    // the rasterized 3D content matches Flutter's framebuffer density.
    // Without this, the texture is sized in logical pixels and the
    // framebuffer compositor upscales it (visible as pixelation on
    // high-DPI devices). See: https://github.com/bdero/flutter_scene/issues/60
    // The render scale multiplies on top, trading resolution for fragment
    // work (or supersampling above 1.0).
    final scaleFactor =
        (view.renderScale ?? _renderScale) * adaptiveRenderScale;
    final scale = dpr * scaleFactor;
    final pixelSize = Size2D(
      (drawArea.width * scale).ceilToDouble(),
      (drawArea.height * scale).ceilToDouble(),
    );
    if (pixelSize.width < 1 || pixelSize.height < 1) {
      return;
    }
    // A subpixel-scrolling 2D camera renders a pixel of margin all around
    // and is shown shifted by the part of a pixel its snap took off.
    var renderSize = pixelSize;
    var renderViewport = drawArea.size;
    var srcRect = Rect2D.fromLTWH(0, 0, pixelSize.width, pixelSize.height);
    if (present == null) {
      final marginSize = Size2D(pixelSize.width + 2, pixelSize.height + 2);
      final marginViewport = Size2D(
        drawArea.width * marginSize.width / pixelSize.width,
        drawArea.height * marginSize.height / pixelSize.height,
      );
      final scroll = subpixelScrollOf(view.camera, marginViewport, marginSize);
      if (scroll != null) {
        renderSize = marginSize;
        renderViewport = marginViewport;
        srcRect = Rect2D.fromLTWH(
          1 + scroll.x,
          1 - scroll.y,
          pixelSize.width,
          pixelSize.height,
        );
      }
    }
    // A view under the display's resolution can be brought up to it by a
    // pass of its own, in which case its swapchain is the display's size and
    // it renders into targets the upscaler keeps.
    // TODO(upscale-subpixel-scroll): a subpixel-scrolling 2D view renders a
    // margin the upscaler would have to crop, so it is left to the display.
    final upscaler =
        _upscalesView(scaleFactor) &&
            renderSize.width == pixelSize.width &&
            surfaceOverride == null
        ? renderQuality.upscaler
        : null;
    var outputSize = renderSize;
    if (upscaler != null) {
      outputSize = Size2D(
        (drawArea.width * dpr).ceilToDouble(),
        (drawArea.height * dpr).ceilToDouble(),
      );
      srcRect = Rect2D.fromLTWH(0, 0, outputSize.width, outputSize.height);
      upscaler.noteUsed();
    } else if (viewIndex == 0) {
      renderQuality.upscaler?.noteIdle();
    }
    // A frame bound for a page canvas can be drawn in extended range, into a
    // half-float swapchain the canvas shows as it is.
    final hdrHeadroom =
        surfaceOverride == null &&
            (present != null
                ? _pageCanvasFrame
                : presenter is PageCanvasPresenter)
        ? hdrOutput.activeHeadroom
        : 1.0;
    final swapchainFormat = hdrHeadroom > 1.0
        ? gpu.PixelFormat.r16g16b16a16Float
        : null;
    final previousSource = _presentedSource[viewIndex];
    _presentedSource[viewIndex] = srcRect;

    final pendingCapture = _pendingGraphCapture;
    final captureThisView =
        pendingCapture != null && pendingCapture.viewIndex == viewIndex;

    // Pace the GPU: with enough frames still running, present the previous
    // image rather than queue work the calling thread would block on. A
    // pending capture must observe a rendered frame, so it is never paced.
    final previous = activeSurface.lastSwapchainColorTexture(viewIndex);
    if (!captureThisView &&
        maxGpuFramesInFlight > 0 &&
        previous != null &&
        previous.width == outputSize.width.toInt() &&
        previous.height == outputSize.height.toInt() &&
        rendererSubmissions.priorFramesInFlight >= maxGpuFramesInFlight) {
      _pacedFrameCount++;
      _holdPace();
      if (presenter != null) {
        presenter.present(
          previous,
          viewIndex,
          srcRect,
          drawArea,
          view.filterQuality ?? filterQuality,
        );
      }
      return;
    }

    // Consume a pending render-graph capture aimed at this screen view.
    RenderGraphCapturer? capturer;
    if (captureThisView) {
      _pendingGraphCapture = null;
      _graphCaptureTimeout?.cancel();
      _graphCaptureTimeout = null;
      capturer = RenderGraphCapturer(request: pendingCapture.request);
    }
    final gpu.Texture swapchainColor = activeSurface
        .getNextSwapchainColorTexture(outputSize, viewIndex, swapchainFormat);
    final renderSurface = upscaler?.source ?? activeSurface;
    final gpu.Texture renderColor = upscaler == null
        ? swapchainColor
        : renderSurface.getNextSwapchainColorTexture(
            renderSize,
            viewIndex,
            swapchainFormat,
          );
    shaderChunkMissed = false;
    _renderViewToTexture(
      view: view,
      outputColor: renderColor,
      pixelSize: renderSize,
      viewportSize: renderViewport,
      pool: renderSurface.transientTexturePool(viewIndex),
      environmentMap: environmentMap,
      transientsBuffer: transientsBuffer,
      lightComponent: lightComponent,
      sunShadow: sunShadow,
      punctualLighting: punctualLighting,
      spotShadowFrame: spotShadowFrame,
      pointShadowFrame: pointShadowFrame,
      capturer: capturer,
      viewIndex: viewIndex,
      capturePlanarReflections: capturePlanarReflections,
      groupShared: groupShared,
      hdrHeadroom: hdrHeadroom,
    );
    if (capturer != null) {
      pendingCapture!.completer.complete(
        capturer.finish(
          pixelWidth: renderSize.width.toInt(),
          pixelHeight: renderSize.height.toInt(),
        ),
      );
    }

    if (upscaler != null && !shaderChunkMissed) {
      if (upscaler.ready) {
        upscaler.upscale(
          renderColor,
          swapchainColor,
          transientsBuffer,
          renderQuality.upscaleSharpness,
        );
      } else {
        shaderChunkMissed = true;
      }
    }

    // A frame that found a shader still on its way is missing what draws
    // with it, so the view keeps its last frame until the shader arrives.
    if (shaderChunkMissed) {
      shaderChunkMissed = false;
      activeSurface.discardLastSwapchainColorTexture(viewIndex);
      if (previousSource == null) {
        _presentedSource.remove(viewIndex);
      } else {
        _presentedSource[viewIndex] = previousSource;
      }
      _noteMissedShaderChunks();
      final held = activeSurface.lastSwapchainColorTexture(viewIndex);
      if (held != null && presenter != null && present == null) {
        presenter.present(
          held,
          viewIndex,
          previousSource ??
              Rect2D.fromLTWH(
                0,
                0,
                held.width.toDouble(),
                held.height.toDouble(),
              ),
          drawArea,
          view.filterQuality ?? filterQuality,
        );
      }
      return;
    }

    if (viewIndex == 0) _shownFrameCount++;
    if (present != null) {
      present(swapchainColor);
      return;
    }
    if (presenter == null) {
      return;
    }

    presenter.present(
      swapchainColor,
      viewIndex,
      srcRect,
      drawArea,
      view.filterQuality ?? filterQuality,
    );
  }

  /// How many frames this scene has drawn and shown on screen.
  ///
  /// A frame the scene held while it waited on something it draws with (its
  /// last frame shown again, or nothing before the first) is not counted, so
  /// this stays at zero until the first real frame is up, which is when a
  /// loading screen can go.
  int get shownFrameCount => _shownFrameCount;
  int _shownFrameCount = 0;

  // How [view]'s passes rasterize depth for a view of [viewportSize] logical
  // pixels: the depth convention, and a near plane fitted to its content.
  DepthRaster _depthRasterFor(
    RenderView view,
    Size2D viewportSize,
    int viewIndex, [
    Frustum? cullingFrustum,
  ]) {
    final projection = view.camera.projection;
    final clip = viewportSize.width > 0 && viewportSize.height > 0
        ? _pinholeClipOf(projection, viewportSize)
        : null;
    final fittable = clip != null;
    final state = _nearFitStateFor(view, viewIndex);
    final reversed = reversedDepthForView(view, sceneDefault: reversedDepth);
    final fitEnabled = fitNearPlaneForView(view, sceneDefault: fitNearPlane);
    final near = fitEnabled && fittable
        ? _fitNear(view, viewportSize, state, clip, cullingFrustum)
        : null;
    final floatDepth =
        DepthRaster.depthStencilFormatFor(reversed: reversed) ==
        gpu.PixelFormat.d32FloatS8UInt;
    if (fittable) {
      assert(() {
        if (!fitEnabled) {
          // Measure what a fit would gain, for the advisory only.
          final previous = state.fitted;
          _fitNear(view, viewportSize, state, clip, cullingFrustum);
          state.fitted = previous;
        }
        final fit = state.last;
        if (fit != null) {
          _reportNearPlane(
            fit,
            fitEnabled: fitEnabled,
            reversedFloatDepth: reversed && floatDepth,
          );
        }
        return true;
      }());
    }
    final raster = DepthRaster(
      reversed: reversed,
      near: near,
      floatDepth: floatDepth,
      tieBreak: coplanarTieBreak,
    );
    assert(() {
      if (fittable && viewIndex >= 0 && _reportedPrecision.add(viewIndex)) {
        debugPrint(
          depthPrecisionSummary(
            reversed: raster.reversed,
            floatDepth: raster.floatDepth,
            authoredNear: clip.near,
            fittedNear: near,
          ),
        );
      }
      return true;
    }());
    debugOnDepthSettingsPlanned?.call(
      reversed: raster.reversed,
      floatDepth: raster.floatDepth,
      near: raster.near,
    );
    return raster;
  }

  // Debug-only. The screen views whose depth precision line has printed, once
  // each.
  final Set<int> _reportedPrecision = {};

  // Near-plane fit state that persists across frames for one view. Apps
  // often build a new camera and view every frame, so screen views are
  // keyed by index and offscreen views by their render target (or camera).
  final Map<int, _NearFitState> _screenNearFits = {};
  final Expando<_NearFitState> _offscreenNearFits = Expando('near fit');

  _NearFitState _nearFitStateFor(RenderView view, int viewIndex) {
    final key = _historyKeyOf(view, viewIndex);
    if (key == null) {
      return _screenNearFits.putIfAbsent(viewIndex, _NearFitState.new);
    }
    return _offscreenNearFits[key] ??= _NearFitState();
  }

  /// Finds the surfaces that flicker against each other (z-fighting) in
  /// [camera]'s view, and reports them by node.
  ///
  /// Renders an object-id image of the view several times, changing the
  /// depth mapping by amounts too small to move anything on screen, nudging
  /// surfaces two depth steps toward or away from the camera, and reversing
  /// the draw order, and reports each pair of nodes whose pixels change
  /// hands: what camera motion does to surfaces closer together than the
  /// depth buffer can tell apart. It uses this scene's depth settings, so
  /// `Material.depthLayer`, [reversedDepth], [fitNearPlane], and
  /// [coplanarTieBreak] all count and a reported pair still flickers. A
  /// single screenshot cannot show this, since a fight can resolve one way in
  /// any one frame. Every image is drawn from one snapshot of the scene, so
  /// motion while the probe waits for the GPU does not count. Alpha-masked
  /// materials cover only what they show. Blended surfaces, which never hide
  /// what is behind them, and a `.fmat` whose own `Surface()` cuts it are
  /// listed in `DepthConflictReport.untested` instead.
  ///
  /// Call it after the scene has rendered at least one frame. It renders
  /// offscreen at [width] by [height] (the view's aspect ratio is [width] over
  /// [height]) and waits for the GPU, so it takes a few frames' time; it is a
  /// verification tool, not something to run every frame. [camera] defaults
  /// to the camera of the last view drawn on screen, then the scene's
  /// primary camera.
  Future<depth_conflicts.DepthConflictReport> probeDepthConflicts({
    Camera? camera,
    int width = 960,
    int height = 540,
    int layerMask = kRenderLayerAll,
    int minPixels = 4,
  }) async {
    await initializeStaticResources();
    renderScene.rebuildIfDirty();
    final view = RenderView(
      camera: camera ?? _probeCamera ?? PerspectiveCamera(),
      layerMask: layerMask,
    );
    final size = Size2D(width.toDouble(), height.toDouble());
    final bound = ViewportBoundCamera(
      view.camera,
      size,
      raster: _depthRasterFor(view, size, -1),
    );
    return depth_conflicts.probeDepthConflicts(
      renderScene: renderScene,
      camera: bound,
      width: width,
      height: height,
      transients: uniformTransients,
      layerMask: layerMask,
      minPixels: minPixels,
    );
  }

  final ScenePicker _picker = ScenePicker();

  /// Finds what this scene draws under [position] in a view, including
  /// geometry a ray cannot hit, the points of a `PointsComponent` and the
  /// splats of a `SplatComponent`.
  ///
  /// [position] is in logical pixels from the top left of a view [viewSize]
  /// logical pixels large, drawn through [camera] (what `SceneView` passes to
  /// `Camera.screenPointToRay`). The result is the nearest surface within
  /// [radius] logical pixels of it, or null when nothing is there. For a
  /// point or a splat it names the element and where its center is; for a
  /// mesh it names the node, and [raycast] places the hit.
  ///
  /// The pick draws the pixels around [position] offscreen, as the view last
  /// drew them, and reads them back without blocking, so the answer arrives
  /// a frame or so later. It is cheap enough to ask for on every pointer
  /// move. No more than three picks wait on the GPU at once; one asked for
  /// past that completes with the newest of them.
  ///
  /// [pixelRatio] is the view's physical pixels per logical pixel, by
  /// default the display's. It matters to sprites sized in pixels.
  /// {@category Picking and input}
  Future<ScenePickHit?> pick(
    Camera camera,
    Vector2 position,
    Size2D viewSize, {
    double radius = 2.0,
    double? pixelRatio,
    int layerMask = kRenderLayerAll,
  }) async {
    await preload(physicalMaterials: false, points: true);
    if (_disposed || viewSize.width <= 0 || viewSize.height <= 0) return null;
    renderScene.rebuildIfDirty();
    final ratio =
        pixelRatio ?? (isSceneHostInstalled ? sceneHost.devicePixelRatio : 1.0);
    final size = Size2D(viewSize.width * ratio, viewSize.height * ratio);
    final view = RenderView(camera: camera, layerMask: layerMask);
    return _picker.pick(
      renderScene: renderScene,
      camera: ViewportBoundCamera(
        view.camera,
        size,
        raster: _depthRasterFor(view, size, -1),
      ),
      viewSize: viewSize,
      position: position,
      radius: radius,
      transients: uniformTransients,
      layerMask: layerMask,
    );
  }

  // The camera the depth checks look through by default: the last on-screen
  // view's, since an app that hands `SceneView` a camera leaves [camera]
  // unset, then the primary camera.
  Camera? get _probeCamera {
    final last = renderScene.lastViewCamera;
    if (last is ViewportBoundCamera) return last.inner;
    return last ?? camera;
  }

  /// The near plane screen view [viewIndex] last rasterized with under
  /// [fitNearPlane], or null before its first frame.
  @visibleForTesting
  double? debugFittedNearPlane([int viewIndex = 0]) =>
      _screenNearFits[viewIndex]?.last?.fittedNear;

  // The largest near plane, at least the authored one, that clips nothing
  // [view] draws, or null to keep the authored plane.
  // The clip range and the widest half-angle tangents of a pinhole projection
  // the near fit can reason about, or null for a parallel or custom one.
  _PinholeClip? _pinholeClipOf(CameraProjection projection, Size2D size) {
    if (projection.runtimeType == PerspectiveProjection) {
      final perspective = projection as PerspectiveProjection;
      final tanY = math.tan(perspective.fovRadiansY * 0.5);
      return (
        near: perspective.near,
        far: perspective.far,
        tanX: tanY * size.width / size.height,
        tanY: tanY,
      );
    }
    if (projection.runtimeType == OffAxisProjection) {
      final offAxis = (projection as OffAxisProjection).fittedTo(
        size.width / size.height,
      );
      return (
        near: offAxis.near,
        far: offAxis.far,
        tanX: math.max(offAxis.tanLeft.abs(), offAxis.tanRight.abs()),
        tanY: math.max(offAxis.tanDown.abs(), offAxis.tanUp.abs()),
      );
    }
    return null;
  }

  double? _fitNear(
    RenderView view,
    Size2D viewportSize,
    _NearFitState state,
    _PinholeClip projection,
    Frustum? cullingFrustum,
  ) {
    final camera = view.camera;
    final tanX = projection.tanX;
    final tanY = projection.tanY;
    final cosHalfAngle = 1.0 / math.sqrt(1.0 + tanX * tanX + tanY * tanY);
    final result = renderScene.nearestVisibleDepth(
      frustum: cullingFrustum ?? cullingFrustumOf(camera, viewportSize),
      eye: camera.position,
      forward: camera.forward,
      cosHalfAngle: cosHalfAngle,
      layerMask: view.layerMask,
      additionalPlanes: view.cullingPlanes,
      // Nearer than this the fit keeps the authored plane anyway.
      floor: projection.near / kNearFitSafety,
    );
    // World canvas layers are no render items, but clip at the near plane
    // all the same.
    final canvas = nearestCanvasWorldDepth(
      renderScene,
      eye: camera.position,
      forward: camera.forward,
      viewportSize: viewportSize,
      camera: camera,
    );
    final canvasNearer = canvas.depth < result.depth;
    final visibleDepth = canvasNearer ? canvas.depth : result.depth;
    final fitted = fittedNearPlane(
      visibleDepth: visibleDepth,
      authoredNear: projection.near,
      far: projection.far,
      previous: state.fitted,
    );
    state.fitted = fitted;
    final nearestBounds = canvasNearer ? null : result.nearest?.worldBounds;
    final fit = NearPlaneFit(
      authoredNear: projection.near,
      fittedNear: fitted,
      visibleDepth: visibleDepth,
      nearestNode: canvasNearer ? canvas.node : result.nearest?.sourceNode,
      nearestContainsEye:
          nearestBounds != null &&
          nearestBounds.containsVector3(camera.position),
      nearestExtent: nearestBounds == null
          ? 0.0
          : (nearestBounds.max - nearestBounds.min).storage.reduce(math.max),
    );
    state.last = fit;
    return fitted > projection.near ? fitted : null;
  }

  // Near-plane advisories already printed, by kind (and node), so each
  // prints once per scene however often views and cameras are rebuilt.
  final Set<String> _warnedNearPlane = {};

  // Debug-only. Prints the near-plane advisory for [fit] once.
  void _reportNearPlane(
    NearPlaneFit fit, {
    required bool fitEnabled,
    required bool reversedFloatDepth,
  }) {
    final node = fit.nearestNode;
    final nodeName = node is Node ? node.name : null;
    final latch = fitEnabled ? 'pinned:${nodeName ?? ''}' : 'unfitted';
    if (_warnedNearPlane.contains(latch)) return;
    final message = nearPlaneAdvisory(
      fit,
      fitEnabled: fitEnabled,
      nodeName: nodeName,
      reversedFloatDepth: reversedFloatDepth,
    );
    if (message == null) return;
    _warnedNearPlane.add(latch);
    debugPrint(message);
  }

  // Builds and submits one view's render graph into [outputColor] (a
  // swapchain texture for screen views, or a [RenderTexture] ring slot).
  // [pool] supplies the view's transient attachments; each view (and each
  // render texture) has its own so simultaneous renders never share one.
  void _renderViewToTexture({
    required RenderView view,
    required gpu.Texture outputColor,
    gpu.Texture? outputDepth,
    required Size2D pixelSize,
    // The view's logical size, which the camera projection resolves against
    // (see CameraProjection.getProjectionMatrixForViewport). Defaults to
    // [pixelSize] for views with no logical size (render textures, probes).
    Size2D? viewportSize,
    required TransientTexturePool pool,
    required EnvironmentMap environmentMap,
    required TransientWriter transientsBuffer,
    required DirectionalLightComponent? lightComponent,
    // The frame's decision on the sun's cascades (see _planShadowAtlas).
    required DirectionalShadowState sunShadow,
    required PunctualLighting punctualLighting,
    required SpotShadowFrame? spotShadowFrame,
    required PointShadowFrame? pointShadowFrame,
    RenderGraphCapturer? capturer,
    // The screen view index for stats attribution, or -1 for an offscreen
    // render (a render texture, a probe, a warm-up frame).
    int viewIndex = -1,
    // A linear-HDR capture (environment probes): the graph stops after the
    // scene pass and blits the lit scene color into [outputColor], with no
    // reflections, indirect-light history, post-processing, anti-aliasing,
    // or display-referred chain.
    bool captureLinearColor = false,
    // Whether this view renders the frame's planar reflection captures (the
    // primary view only; captures follow its camera and other views reuse
    // its result). Never set for a linear-color capture.
    bool capturePlanarReflections = false,
    // What the view's render group shares with it: a culling frustum
    // containing every view in the group, and cascades fitted once for all
    // of them. Null when the view renders alone.
    _GroupShared? groupShared,
    // Optional nodes (and subtrees) skipped while encoding the scene pass.
    Set<Node>? excludeNodes,
    // The brightest the resolved image may go, as a multiple of display
    // white. Above 1 only for an extended range [outputColor].
    double hdrHeadroom = 1.0,
  }) {
    _resolveClip();
    // Captures and bakes render outside the frame, so their pending
    // LiveTexture mipmaps are generated here.
    _flushLiveTextureMipmaps(transientsBuffer, countIdleFrame: false);
    // The entry points check first with their own names; this catches a bake
    // stepper taken before dispose.
    if (_disposed) {
      throw StateError('A disposed Scene cannot render');
    }
    // A capture frame observes the pool from graph construction on, so
    // display-chain and custom-pass destinations acquired before execute are
    // attributed and identified by their descriptor debug names.
    if (capturer != null) {
      pool = ObservedTexturePool(pool, capturer);
    }
    final viewStats = renderStats.beginView(
      viewIndex: viewIndex,
      width: pixelSize.width.toInt(),
      height: pixelSize.height.toInt(),
      offscreen: viewIndex < 0,
    );
    final viewWatch = viewStats == null ? null : (Stopwatch()..start());
    // Bound to the logical size so every pass renders the volume picking
    // hits, whatever render-target size it passes.
    // The view's own frustum override wins over the group's.
    final cullingFrustum = view.cullingFrustum ?? groupShared?.cullingFrustum;
    final camera = ViewportBoundCamera(
      view.camera,
      viewportSize ?? pixelSize,
      raster: _depthRasterFor(
        view,
        viewportSize ?? pixelSize,
        viewIndex,
        cullingFrustum,
      ),
      targetSize: pixelSize,
    );
    setCurrentViewSizing(
      view.camera.getViewTransform(viewportSize ?? pixelSize),
      viewportSize ?? pixelSize,
      targetSize: pixelSize,
    );
    // A linear capture skips every resampling pass, but multisampling
    // resolves inside the scene pass, so a view that asks for it keeps it.
    final effectiveAa = captureLinearColor
        ? (view.antiAliasingMode == AntiAliasingMode.msaa
              ? _resolveAntiAliasingMode(AntiAliasingMode.msaa)
              : AntiAliasingMode.none)
        : _resolveAntiAliasingMode(view.antiAliasingMode ?? _antiAliasingMode);
    // A surface debug view or overlay turns the frame into a measurement:
    // every post effect and every anti-aliasing pass that resamples the
    // image is skipped so the pixels are the values the materials wrote
    // (multisampling stays, it never moves a value between pixels).
    final debugFrame = _debugViewFrame(pixelSize);
    final debugActive = debugFrame != null;
    // The view's large occluders, drawn on the CPU, let its passes drop
    // what they hide. A view that leaves nodes out, culls with a frustum of
    // its own, or shows a debug view draws everything the frustum keeps.
    if (excludeNodes == null && cullingFrustum == null && !debugActive) {
      final viewProjection = view.camera.getViewTransform(
        viewportSize ?? pixelSize,
      );
      renderScene.beginOcclusion(
        viewProjection,
        Frustum.matrix(viewProjection),
        view.camera.position,
        view.layerMask,
      );
    } else {
      renderScene.endOcclusion();
    }
    final wantDof = depthOfField.enabled && !debugActive;
    // Translucent depth-writing surfaces (glass, fish) join the linear depth
    // after the opaque-only consumers (occlusion, reflections) and before
    // everything that wants the visible surface: custom passes that read
    // depth at any stage (a water composite fogs to the nearest surface, so
    // a translucent fish must be in it) and depth of field.
    final patchTranslucentDepth =
        outputDepth != null ||
        wantDof ||
        _passesWithInputs.any(
          (pass) => pass.inputs.contains(RenderInput.depth),
        );
    final enableMsaa = effectiveAa == AntiAliasingMode.msaa;
    final enableFxaa = effectiveAa == AntiAliasingMode.fxaa && !debugActive;
    if (effectiveAa == AntiAliasingMode.smaa) {
      _repaintWhenLoaded(SmaaPass.request());
    }
    final enableSmaa =
        effectiveAa == AntiAliasingMode.smaa &&
        SmaaPass.isInitialized &&
        !debugActive;

    final light = lightComponent?.light;
    final lightDirection = lightComponent?.worldDirection;
    // Every depth-reconstructing effect reads the projection through these
    // terms, so perspective, orthographic, and custom projections all take
    // the same paths. A degenerate projection (zero extent) skips them.
    final projection = ProjectionParams.of(camera.projection, pixelSize);
    final projectionValid =
        projection.scaleX > 0.0 &&
        projection.scaleY > 0.0 &&
        projection.far > projection.near;
    final cascades =
        light != null &&
            sunShadow == DirectionalShadowState.active &&
            projectionValid
        ? groupShared?.cascades ??
              light.computeCascades(
                camera,
                pixelSize.width / pixelSize.height,
                lightDirection,
              )
        : const <ShadowCascade>[];

    // God rays march the cascaded shadow map against the camera depth, so they
    // need both and a shadow-casting directional light.
    final wantGodRays =
        godRays.enabled &&
        projectionValid &&
        cascades.isNotEmpty &&
        !debugActive;

    // A pure display-referred image warp; no depth, shadow, or camera
    // projection needed.
    final wantScreenDistortion =
        screenDistortion.enabled &&
        screenDistortion.pulses.isNotEmpty &&
        !debugActive;

    // The geometry buffers the enabled custom passes (and god rays) request, so
    // the engine produces depth/normals even without AO/SSR and publishes the
    // shadow uniform for depth-aware passes.
    final customInputs = <RenderInput>{};
    for (final pass in _passesWithInputs) {
      customInputs.addAll(pass.inputs);
    }
    if (wantGodRays) customInputs.addAll(_godRaysPass.inputs);
    for (final effect in postProcess.customEffects) {
      if (effect.enabled && !debugActive) customInputs.addAll(effect.inputs);
    }

    // Offscreen views (reflections, probes, captures) are not frames a viewer
    // follows, so only screen views blur.
    final motionBlurPass = postProcess.motionBlur.pass;
    final wantMotionBlur =
        motionBlurPass != null &&
        projectionValid &&
        !debugActive &&
        !captureLinearColor &&
        viewIndex >= 0;
    var motionBlurFresh = false;
    if (wantMotionBlur) {
      customInputs.addAll(motionBlurPass.inputs);
      final now = _elapsedSeconds;
      final last = _motionBlurLastFrame[viewIndex];
      _motionBlurLastFrame[viewIndex] = now;
      motionBlurFresh = last != null && now - last <= _motionBlurStaleSeconds;
    } else if (motionBlurPass == null) {
      _motionBlurLastFrame.clear();
    }

    // Most scenes request no material scene inputs. Cache that whole-scene
    // answer across movement, then cull per view only when at least one
    // material can need an attachment. Opaque occlusion remains a GPU
    // depth-test concern because an AABB cannot prove a mesh is hidden.
    // TODO(occlusion-culling): occluders also hide a material's scene-input
    // request, which still reserves its attachment here.
    final structureRevision = renderScene.structureRevision;
    final materialRevision = materialSceneInputsRevision;
    if (_materialInputStructureRevision != structureRevision ||
        _materialInputMaterialRevision != materialRevision) {
      _cachedWholeSceneMaterialInputs = renderScene.collectAllMaterialInputs();
      _materialInputStructureRevision = structureRevision;
      _materialInputMaterialRevision = materialRevision;
    }
    final wholeSceneMaterialInputs = _cachedWholeSceneMaterialInputs;
    final materialInputs = wholeSceneMaterialInputs.isEmpty
        ? wholeSceneMaterialInputs
        : renderScene.collectMaterialInputs(
            cullingFrustum ?? camera.getFrustum(pixelSize),
            layerMask: view.layerMask,
            additionalPlanes: view.cullingPlanes,
            includeOffscreen: _warmUpIncludeOffscreen,
          );

    // The retained metadata below fingerprints static shadow casters.
    final staticShadowRevision = renderScene.staticShadowRevision;
    final refreshStaticShadows =
        _renderMetadataStructureRevision != structureRevision ||
        _renderMetadataStaticShadowRevision != staticShadowRevision;
    if (refreshStaticShadows) {
      var staticShadowSignature = _cachedStaticShadowSignature;
      var hasStaticShadowCasters = _cachedHasStaticShadowCasters;
      staticShadowSignature = 0;
      hasStaticShadowCasters = false;
      for (final item in renderScene.items) {
        if (item.shadowStatic && item.castsShadows && item.visible) {
          hasStaticShadowCasters = true;
          staticShadowSignature =
              0x3fffffff &
              (staticShadowSignature * 31 + hashStaticShadowItem(item));
        }
      }
      _cachedStaticShadowSignature = staticShadowSignature;
      _cachedHasStaticShadowCasters = hasStaticShadowCasters;
      _renderMetadataStaticShadowRevision = staticShadowRevision;
      _renderMetadataStructureRevision = structureRevision;
    }
    // Clip planes cut casters, so a moved plane redraws the cached maps.
    final staticShadowSignature = clipInUse
        ? _cachedStaticShadowSignature ^
              FrameClip.current.sceneSignature ^
              (0x3fffffff & (FrameClip.ownEpoch * 2654435))
        : _cachedStaticShadowSignature;
    final hasStaticShadowCasters = _cachedHasStaticShadowCasters;
    // A display-referred surface pays for an extra layer and forces the
    // scene depth to be stored, so the frame checks for one up front. A world
    // canvas layer keeping authored colors draws into the same layer.
    final displayReferredActive =
        sceneHasDisplayReferred(renderScene) ||
        (renderScene.canvas.hasWorldContent(sceneReferred: false) &&
            canvasShadersReady());
    // Order-independent surfaces pay for two targets and a stored depth too.
    final orderIndependentActive =
        !captureLinearColor && sceneHasOrderIndependent(renderScene);
    final captureOpaqueColor =
        materialInputs.contains(RenderInput.opaqueSceneColor) ||
        materialInputs.contains(RenderInput.filteredSceneColor);
    final bindSceneDepth = materialInputs.contains(RenderInput.depth);
    if (bindSceneDepth) customInputs.add(RenderInput.depth);
    // Depth of field reconstructs blur from camera depth.
    if (wantDof) customInputs.add(RenderInput.depth);

    // When any visible caster is static, route the cascades through the
    // shadow cache: static casters render into persistent tiles only when
    // coverage or content changes, and every consumer samples through the
    // cached matrices. Without static casters the cache is dropped and the
    // shadow pass renders everything per frame, exactly as before.
    // The group's atlas applies when this view samples exactly what it
    // holds: the group's cascades, or none on either side.
    final groupCascades = groupShared?.cascades;
    final groupShadows =
        (groupCascades == null
            ? cascades.isEmpty
            : identical(cascades, groupCascades))
        ? groupShared?.shadows
        : null;
    final onDemandShadows =
        light != null && light.shadowRefreshMode == ShadowRefreshMode.onDemand;
    var hasColoredShadowCasters = false;
    for (final item in renderScene.items) {
      if (item.visible &&
          item.castsShadows &&
          !item.material.isOpaque() &&
          item.material.shadowTransmissionColor != null) {
        hasColoredShadowCasters = true;
        break;
      }
    }
    final useColoredShadowTransmission =
        light != null &&
        usesColoredShadowTransmission(
          hasColoredCasters: hasColoredShadowCasters,
          filter: light.shadowFilter,
          compiledOut: compiledOutLightingFeatures,
        );

    // Directional cascades, shadow-casting spots, and shadow-casting point
    // lights share one atlas (and so one sampler in the lit shader), each
    // light at its own resolution. Plan it before the shadow cache so cached
    // tiles track the planned tile edge (which can shrink when transmission
    // tiles are added).
    final shadowAtlas = _planShadowAtlas(
      lightComponent,
      sunShadow,
      spotShadowFrame,
      pointShadowFrame,
    );

    ShadowCachePlan? shadowCachePlan;
    SpotShadowCachePlan? spotShadowCachePlan;
    PointShadowCachePlan? pointShadowCachePlan;
    var effectiveCascades = cascades;
    if (groupShadows != null && groupShadows.planned) {
      // A sibling view planned the group's tiles this frame. Its refreshes
      // are that view's to render, so this one carries none.
      final plan = groupShadows.cachePlan;
      shadowCachePlan =
          plan != null && plan.entries.every((e) => e.tile != null)
          ? ShadowCachePlan(plan.cascades, const [], plan.entries, plan.cache)
          : null;
      final spotPlan = groupShadows.spotCachePlan;
      spotShadowCachePlan = spotPlan == null
          ? null
          : SpotShadowCachePlan(
              tiles: [
                for (final t in spotPlan.tiles)
                  t.cached && t.entry?.tile != null && t.entry!.hasContent
                      ? SpotShadowTilePlan(
                          slot: t.slot,
                          component: t.component,
                          matrix: t.matrix,
                          tileResolution: t.tileResolution,
                          casterFaces: t.casterFaces,
                          casterChannelMask: t.casterChannelMask,
                          cached: true,
                          onDemand: t.onDemand,
                          entry: t.entry,
                          renderTile: false,
                        )
                      : SpotShadowTilePlan.uncached(
                          slot: t.slot,
                          component: t.component,
                          matrix: t.matrix,
                          tileResolution: t.tileResolution,
                          casterFaces: t.casterFaces,
                          casterChannelMask: t.casterChannelMask,
                        ),
              ],
              cache: spotPlan.cache,
            );
      final pointPlan = groupShadows.pointCachePlan;
      pointShadowCachePlan = pointPlan == null
          ? null
          : PointShadowCachePlan(
              tiles: [
                for (final t in pointPlan.tiles)
                  t.cached &&
                          t.entry!.hasContent &&
                          t.entry!.tiles.every((tile) => tile != null)
                      ? PointShadowTilePlan(
                          slot: t.slot,
                          component: t.component,
                          tileResolution: t.tileResolution,
                          cached: true,
                          entry: t.entry,
                          renderTile: false,
                        )
                      : PointShadowTilePlan.uncached(
                          slot: t.slot,
                          component: t.component,
                          tileResolution: t.tileResolution,
                        ),
              ],
              cache: pointPlan.cache,
            );
      effectiveCascades = groupShadows.effectiveCascades;
    } else {
      final useShadowCache =
          cascades.isNotEmpty &&
          light != null &&
          (onDemandShadows ||
              (hasStaticShadowCasters && light.cacheStaticShadows));
      if (useShadowCache) {
        // TODO(directional-shadow-cache-per-view): key the directional cache
        // per view or group and keep captures out of it, as the spot and point
        // caches do; interleaved views re-plan the shared tile and its aliased
        // matrices.
        shadowCachePlan = (_directionalShadowCache ??= DirectionalShadowCache())
            .plan(
              light: light,
              lightDirection: lightDirection ?? light.direction,
              idealCascades: cascades,
              staticSignature: staticShadowSignature,
              tileResolution: shadowAtlas?.cascadeResolution,
            );
        effectiveCascades = shadowCachePlan.cascades;
      } else if (sunShadow != DirectionalShadowState.paused ||
          light == null ||
          (!onDemandShadows &&
              (!hasStaticShadowCasters || !light.cacheStaticShadows))) {
        _directionalShadowCache?.dispose();
        _directionalShadowCache = null;
      }
      // Otherwise the sun is paused and keeps its static tiles to resume with.
      // Environment captures, reflection probes, irradiance bakes, and warmUp
      // render with temporary cameras/spot selections/extra nodes and must not
      // evict or pollute the main view's persistent spot shadow cache.
      if (!captureLinearColor && !_inWarmUp) {
        var anySpotCanCache = false;
        if (spotShadowFrame != null && shadowAtlas != null) {
          for (final caster in spotShadowFrame.casters) {
            final spotLight = caster.light;
            if (spotLight.shadowRefreshMode == ShadowRefreshMode.onDemand ||
                (hasStaticShadowCasters && spotLight.cacheStaticShadows)) {
              anySpotCanCache = true;
              break;
            }
          }
        }
        if (anySpotCanCache) {
          final plan = (_spotShadowCache ??= SpotShadowCache()).plan(
            spotShadows: spotShadowFrame!,
            items: renderScene.items,
            hasStaticShadowCasters: hasStaticShadowCasters,
            staticSignature: staticShadowSignature,
            tileResolutions: [
              for (final tile in shadowAtlas!.spotTiles) tile.size,
            ],
          );
          if (plan.hasCachedTiles) {
            spotShadowCachePlan = plan;
          }
        } else if (_spotShadowCache != null) {
          _spotShadowCache!.dispose();
          _spotShadowCache = null;
        }
        var anyPointCanCache = false;
        if (pointShadowFrame != null &&
            shadowAtlas != null &&
            hasStaticShadowCasters) {
          for (final caster in pointShadowFrame.casters) {
            if (caster.light.cacheStaticShadows) {
              anyPointCanCache = true;
              break;
            }
          }
        }
        if (anyPointCanCache) {
          final plan = (_pointShadowCache ??= PointShadowCache()).plan(
            pointShadows: pointShadowFrame!,
            items: renderScene.items,
            hasStaticShadowCasters: hasStaticShadowCasters,
            staticSignature: staticShadowSignature,
            tileResolutions: [
              for (
                var s = 0;
                s < shadowAtlas!.pointTiles.length;
                s += kPointShadowTilesPerLight
              )
                shadowAtlas.pointTiles[s].size,
            ],
          );
          if (plan.hasCachedTiles) {
            pointShadowCachePlan = plan;
          }
        } else if (_pointShadowCache != null) {
          _pointShadowCache!.dispose();
          _pointShadowCache = null;
        }
      }
      groupShadows
        ?..planned = true
        ..cachePlan = shadowCachePlan
        ..spotCachePlan = spotShadowCachePlan
        ..pointCachePlan = pointShadowCachePlan
        ..effectiveCascades = effectiveCascades;
    }

    // Baked shadow catchers refresh their footprint caches right after the
    // atlas renders, so the scene pass samples a current cache this frame.
    // Live catchers may widen their own shadow filter, which the receiver
    // culling margin must cover.
    List<RenderItem>? catcherBakes;
    var maxReceiverSoftness = light?.shadowSoftness ?? 0.0;
    for (final item in renderScene.items) {
      final material = item.material;
      if (!item.visible || material is! ShadowCatcherMaterial) continue;
      if (material.needsBakedShadowRefresh) {
        (catcherBakes ??= []).add(item);
      }
      maxReceiverSoftness = math.max(maxReceiverSoftness, material.softness);
    }

    // Cull cascade casters that cannot shadow anything this view shades. Only
    // when every atlas reader is bounded by this camera: catcher bakes,
    // planar captures, and custom passes can sample off-screen receivers.
    // TODO(shadow-receiver-culling): fold the reflected cameras' frustums
    // into the receiver volume instead of skipping frames with planar
    // captures, and cull spot and point shadow tiles the same way.
    var cascadeReceiverPlanes = const <List<Plane>>[];
    final sharedReceiverPlanes = groupShadows?.receiverPlanes;
    if (sharedReceiverPlanes != null) {
      cascadeReceiverPlanes = sharedReceiverPlanes;
    } else {
      // A shared atlas serves every view of its group, whichever of them
      // captures the planar reflections.
      final planarReaders = groupShadows != null
          ? renderScene.planarReflectorComponents.isNotEmpty
          : capturePlanarReflections &&
                !captureLinearColor &&
                renderScene.planarReflectorComponents.isNotEmpty;
      final receiverCullingAllowed =
          !debugDisableShadowReceiverCulling &&
          effectiveCascades.isNotEmpty &&
          catcherBakes == null &&
          !planarReaders &&
          !_passesWithInputs.any(
            (pass) => pass.inputs.contains(RenderInput.shadowMap),
          );
      if (receiverCullingAllowed) {
        // Receivers past the last cascade never sample the atlas, so an
        // infinite far plane can stop there. A group's receivers are bounded
        // by the camera containing all of its views.
        final receiverCamera = groupShadows?.receiverCamera ?? camera;
        final receiverSize = groupShadows?.receiverSize ?? pixelSize;
        final receiverFrustum = shadowReceiverFrustum(
          finiteViewTransformOf(
            receiverCamera,
            receiverSize,
            light!.shadowMaxDistance,
          ),
          receiverSize,
        );
        cascadeReceiverPlanes = [
          for (final cascade in effectiveCascades)
            shadowReceiverCullingPlanes(
                  receiverFrustum: receiverFrustum,
                  lightSpaceMatrix: cascade.lightSpaceMatrix,
                  margin: shadowReceiverMargin(
                    light,
                    cascade.boxSize,
                    maxReceiverSoftness,
                  ),
                ) ??
                const <Plane>[],
        ];
      }
      groupShadows?.receiverPlanes = cascadeReceiverPlanes;
    }

    final graph = RenderGraph();
    // Shaders several passes draw with are asked for once, here, where the
    // bundle is one a page fetches in parts.
    final gatesShaderChunks = chunkedBaseShaderLibrary != null;
    if (gatesShaderChunks && debugActive) {
      graph.addPass(ShaderChunkGate(const [ShaderChunk.debug]));
    }
    // The twins of the cutting shaders that test the clip planes.
    if (gatesShaderChunks && clipInUse) {
      graph.addPass(ShaderChunkGate(const [ShaderChunk.clip]));
    }
    if (gatesShaderChunks && skybox?.source is GroundedSkySource) {
      graph.addPass(ShaderChunkGate(const [ShaderChunk.staging]));
    }
    final postTime = _shaderTime;

    // Skip custom passes during linear environment/probe captures so screen
    // post-processing does not run on cubemap faces or allocate per-face
    // history stores.
    final hasUserPasses =
        !captureLinearColor && _renderPasses.any((p) => p.enabled);
    var hasHistoryEffects = false;
    if (!captureLinearColor) {
      for (final effect in postProcess.customEffects) {
        if (effect.enabled && effect.keepsHistory) hasHistoryEffects = true;
      }
    }
    final customHistoryStore = hasUserPasses || hasHistoryEffects
        ? _customHistoryStoreFor(view, viewIndex)
        : null;
    final viewPreviousVp = _previousViewProjFor(view, viewIndex);
    final viewPreviousCameraPosition = _previousCameraPositionFor(
      view,
      viewIndex,
    );
    final SubSceneRenderer? subSceneRenderer = hasUserPasses
        ? ({
            required RenderGraphContext graphContext,
            required gpu.Texture target,
            required Camera camera,
            required Size2D dimensions,
            required int layerMask,
            Set<Node>? excludeNodes,
            Vector4? clearColor,
            required SubSceneDepthMode depthMode,
            required bool includeSkybox,
            required bool enableMsaa,
          }) {
            final subBlackboard = Blackboard();
            final shadowMap = graphContext.blackboard.get<gpu.Texture>(
              kShadowMapBlackboardKey,
            );
            if (shadowMap != null) {
              subBlackboard.set(kShadowMapBlackboardKey, shadowMap);
              subBlackboard.set(
                kShadowAtlasLayoutBlackboardKey,
                graphContext.blackboard.get<ShadowAtlasLayout>(
                  kShadowAtlasLayoutBlackboardKey,
                ),
              );
            }
            // Submit any commands batched on the parent frame buffer (such as
            // compute dispatches or custom passes encoded before drawLitScene)
            // so the sub-scene observes their writes in submission order.
            graphContext.flushCommandBuffer();
            final subContext = RenderGraphContext(
              transientsBuffer: graphContext.transientsBuffer,
              texturePool: graphContext.texturePool,
              blackboard: subBlackboard,
            );
            final prepassDepth = depthMode == SubSceneDepthMode.loadSceneDepth
                ? graphContext.blackboard.get<gpu.Texture>(
                    kPrepassDepthStencilBlackboardKey,
                  )
                : null;
            final msaa = _resolveCaptureMsaa(
              enableMsaa,
              'RenderPassContext.drawLitScene',
            );
            // Prepass depth is single-sampled, so an MSAA pass cannot load it.
            if (msaa &&
                depthMode == SubSceneDepthMode.loadSceneDepth &&
                !_warnedMsaaLoadSceneDepth) {
              _warnedMsaaLoadSceneDepth = true;
              debugPrint(
                'RenderPassContext.drawLitScene: loadSceneDepth is ignored '
                'with enableMsaa; clearing depth instead.',
              );
            }
            final canLoadDepth =
                !msaa &&
                prepassDepth != null &&
                prepassDepth.width == target.width &&
                prepassDepth.height == target.height &&
                prepassDepth.sampleCount == 1;
            ScenePass(
              camera: camera,
              renderScene: renderScene,
              dimensions: dimensions,
              environmentMap: environmentMap,
              environmentMapB: _crossfadeEnvironment,
              environmentBlend: _crossfadeBlend,
              environmentIntensity: environmentIntensity,
              environmentTransform: environmentTransform,
              skybox: includeSkybox ? skybox : null,
              enableMsaa: msaa,
              directionalLight: light,
              directionalLightDirection: lightDirection,
              hemisphereSh: renderScene.activeHemisphereSh(
                environmentTransform: environmentTransform,
              ),
              punctualLighting: punctualLighting,
              cascades: effectiveCascades,
              hasColoredShadowTransmission: useColoredShadowTransmission,
              holdShadowVariant: sunShadow == DirectionalShadowState.paused,
              layerMask: layerMask,
              excludeNodes: excludeNodes,
              fog: fog,
              time: postTime,
              primaryView: viewIndex >= 0,
              outputTarget: target,
              clearColor: clearColor,
              externalDepth: canLoadDepth ? prepassDepth : null,
              loadExternalDepth: canLoadDepth,
              disableDepth: depthMode == SubSceneDepthMode.none,
              isSubScene: true,
            ).execute(subContext);
            subContext.flushCommandBuffer();
          }
        : null;

    // Custom passes whose output this frame's own draws read, before any of
    // them (shadows, depth prepass, scene). They have no color chain, so they
    // get no destination.
    var beforeSceneIndex = 0;
    for (final pass in _passesAt(RenderStage.beforeScene)) {
      graph.addPass(
        UserRenderGraphPass(
          pass: pass,
          camera: camera,
          dimensions: pixelSize,
          destination: null,
          renderScene: renderScene,
          viewLayerMask: view.layerMask,
          passIndex: beforeSceneIndex++,
          time: postTime,
          primaryView: viewIndex >= 0,
          previousViewProjection: viewPreviousVp,
          historyStore: customHistoryStore,
          subSceneRenderer: subSceneRenderer,
        ),
      );
    }

    if (shadowAtlas != null &&
        (cascades.isNotEmpty ||
            spotShadowFrame != null ||
            pointShadowFrame != null)) {
      graph.addPass(
        ShadowPass(
          renderScene: renderScene,
          cascades: effectiveCascades,
          cascadeReceiverPlanes: cascadeReceiverPlanes,
          layout: shadowAtlas,
          casterFaces: cascades.isNotEmpty
              ? light!.shadowCasterFaces
              : ShadowCasterFaces.front,
          casterChannelMask: cascades.isNotEmpty
              ? light!.shadowCasterChannelMask
              : 0xFF,
          cameraPosition: camera.position,
          lodProjection: projection,
          spotShadows: spotShadowFrame,
          pointShadows: pointShadowFrame,
          cachePlan: shadowCachePlan,
          spotCachePlan: spotShadowCachePlan,
          pointCachePlan: pointShadowCachePlan,
          directionalFilter:
              light?.effectiveShadowFilter ??
              DirectionalShadowFilter.rotatedPoisson,
          directionalSoftness: light?.shadowSoftness ?? 0.0,
          hasColoredShadowCasters: useColoredShadowTransmission,
          onDemandStaticOnly: onDemandShadows,
          canvasCamera: camera,
          shared:
              groupShadows?.atlas ??
              (cascades.isEmpty &&
                      (view.target != null ||
                          identical(view, _sharedShadowAnchor))
                  ? _sharedShadowAtlas
                  : null),
          // PostShadowInfo describes the directional cascades, so publish it
          // only when they exist (a spot-only atlas has no directional light).
          shadowUniform:
              cascades.isNotEmpty &&
                  customInputs.contains(RenderInput.shadowMap)
              ? packPostShadowInfo(
                  effectiveCascades,
                  lightDirection ?? light!.direction,
                  light!.color * light.intensity,
                  atlas: shadowAtlas,
                  shadowStrength: light.shadowStrength,
                )
              : null,
        ),
      );
    }
    if (catcherBakes != null) {
      graph.addPass(
        ShadowCatcherBakePass(
          items: catcherBakes,
          environmentMap: environmentMap,
          directionalLight: light,
          directionalLightDirection: lightDirection,
          punctualLighting: punctualLighting,
          cascades: effectiveCascades,
          holdShadowVariant: sunShadow == DirectionalShadowState.paused,
        ),
      );
    }

    // Planar reflection captures render right after the shadow atlas they
    // reuse and before the view's own scene work, so mirror surfaces sample
    // this frame's captures. A frame without reflectors adds nothing here.
    if (capturePlanarReflections && !captureLinearColor) {
      final capturePasses = _buildPlanarCapturePasses(
        view: view,
        camera: camera,
        pixelSize: pixelSize,
        environmentMap: environmentMap,
        lightComponent: lightComponent,
        sunShadow: sunShadow,
        punctualLighting: punctualLighting,
        cascades: effectiveCascades,
        time: _shaderTime,
      );
      for (final pass in capturePasses) {
        graph.addPass(pass);
      }
    }
    // Ambient occlusion, screen-space reflections, normals, and materials
    // that sample scene depth need the geometry prepass. Depth-only post
    // effects reuse the stored main-pass depth when it is single-sampled.
    final enableTaa =
        effectiveAa == AntiAliasingMode.taa &&
        projectionValid &&
        !captureLinearColor &&
        !debugActive;

    Vector2 currentJitterNdc = Vector2.zero();
    Vector2 currentJitterUv = Vector2.zero();
    Vector2 prevJitterNdc = Vector2.zero();
    TaaHistoryState? taaState;
    if (enableTaa) {
      taaState = _inWarmUp
          ? (_warmUpTaaState ??= TaaHistoryState())
          : _taaStateFor(view, viewIndex);
      final haltonPt = halton23(
        (taaState.frameIndex % temporalAntiAliasing.jitterSequenceLength) + 1,
      );
      taaState.frameIndex++;
      currentJitterNdc = Vector2(
        (2 * haltonPt.x - 1) /
            pixelSize.width *
            temporalAntiAliasing.jitterScale,
        (2 * haltonPt.y - 1) /
            pixelSize.height *
            temporalAntiAliasing.jitterScale,
      );
      currentJitterUv = Vector2(
        currentJitterNdc.x * 0.5,
        -currentJitterNdc.y * 0.5,
      );
      prevJitterNdc = taaState.previousJitterNdc;
      taaState.previousJitterNdc = currentJitterNdc;
      taaState.previousJitterUv = currentJitterUv;
    }

    // The jittered raster view-projection the depth prepass, scene pass, and
    // velocity pass all draw with, so their depths match exactly.
    final currentJitteredViewProjection = enableTaa
        ? camera.rasterViewTransform(jitter: currentJitterNdc)
        : null;

    // Reflections run after the scene is drawn (they sample the lit color),
    // so capture whether they apply here and add the pass below.
    final wantSsr =
        !captureLinearColor &&
        !debugActive &&
        projectionValid &&
        screenSpaceReflections.enabled;
    // A custom pass may request depth/normals/velocity; normals and velocity
    // imply depth.
    final wantCustomNormals = customInputs.contains(RenderInput.normals);
    final wantCustomVelocity = customInputs.contains(RenderInput.velocity);
    final wantCustomDepth =
        wantCustomNormals ||
        wantCustomVelocity ||
        customInputs.contains(RenderInput.depth);
    // The denoiser fills two targets in one pass.
    final canDenoise = gpu.gpuHost.capabilities.multipleColorAttachments;
    final wantAoSvgf =
        canDenoise &&
        !captureLinearColor &&
        !debugActive &&
        projectionValid &&
        ambientOcclusion.enabled &&
        ambientOcclusion.temporalDenoise;
    final wantSsrSvgf =
        canDenoise && wantSsr && screenSpaceReflections.temporalDenoise;
    if (gatesShaderChunks && (wantAoSvgf || wantSsrSvgf)) {
      graph.addPass(ShaderChunkGate(const [ShaderChunk.denoise]));
    }
    final wantVelocity =
        (enableTaa && temporalAntiAliasing.objectMotion) ||
        wantCustomVelocity ||
        wantAoSvgf ||
        wantSsrSvgf;
    // Flutter GPU does not expose whether a stored depth/stencil attachment is
    // shader-readable, so its readability cannot be assumed.
    // TODO(flutter-gpu): Reuse stored depth once that capability is exposed.
    final wantIndirectLight =
        !captureLinearColor &&
        ambientOcclusionCarriesIndirectLight(ambientOcclusion);
    final fieldEnabled =
        !captureLinearColor && projectionValid && globalIllumination.enabled;
    final tracedIrradiance =
        fieldEnabled && _irradianceTrace.availableFor(globalIllumination);
    // A traced field that cannot run yet, or at all, stays off rather than
    // switching to the screen-space feed, which reaches far less.
    final tracingBlocked =
        fieldEnabled && _wantsTracedIrradiance && !tracedIrradiance;
    if (tracingBlocked) {
      if (IrradianceFeed.rayTraced.isSupported) {
        _repaintWhenLoaded(EngineComputeShaders.pendingLoad);
      } else {
        _warnTracingUnsupported();
      }
    }
    final wantIrradianceField = fieldEnabled && !tracingBlocked;
    // The screen-space feed gathers from the depth prepass' normals and from
    // the previous frame's lit color, so it forces both on. The traced feed
    // reads neither.
    final wantScreenSpaceIrradiance = wantIrradianceField && !tracedIrradiance;
    final wantSceneColorHistory =
        wantIndirectLight || wantScreenSpaceIrradiance;
    // The occlusion texture's channels carry radiance while indirect light
    // is on, so the contact-shadow term has nowhere to ride.
    // TODO(sampler-budget): lift this exclusivity with a dedicated sampler
    // once flutter/flutter#189332 raises the practical fragment budget.
    final wantContactShadows =
        !wantIndirectLight &&
        light != null &&
        light.contactShadows &&
        (lightDirection ?? light.direction).length2 > 0.0;
    final wantDepthPrepass =
        outputDepth != null ||
        bindSceneDepth ||
        wantCustomNormals ||
        wantSsr ||
        wantScreenSpaceIrradiance ||
        enableTaa ||
        ambientOcclusion.enabled ||
        wantContactShadows ||
        wantCustomDepth;
    final aoSvgfState = wantAoSvgf
        ? (_aoSvgfStateFor(view, viewIndex)..prepareForFrame(_svgfRenderFrame))
        : null;
    final ssrSvgfState = wantSsrSvgf
        ? (_ssrSvgfStateFor(view, viewIndex)..prepareForFrame(_svgfRenderFrame))
        : null;
    Matrix4? svgfCurrentToPrev;
    if (wantAoSvgf || wantSsrSvgf) {
      final cf = camera.forward.normalized();
      final cr = cf.cross(camera.up)..normalize();
      final cu = cr.cross(cf)..normalize();
      final viewToWorld = Matrix4(
        cr.x,
        cr.y,
        cr.z,
        0.0, //
        cu.x,
        cu.y,
        cu.z,
        0.0, //
        cf.x,
        cf.y,
        cf.z,
        0.0, //
        camera.position.x,
        camera.position.y,
        camera.position.z,
        1.0,
      );
      final prevVp =
          taaState?.previousViewTransform ??
          viewPreviousVp ??
          camera.getViewTransform(pixelSize);
      svgfCurrentToPrev = prevVp * viewToWorld;
    }
    IrradianceFieldBinding? irradianceBinding;
    if (projectionValid) {
      // The occlusion chain also carries the sun contact-shadow term, so it
      // runs (with occlusion sampling zeroed) when only contact shadows ask
      // for it.
      final wantAo = ambientOcclusion.enabled || wantContactShadows;
      final cameraForward = camera.forward;
      final cameraRight = cameraForward.cross(camera.up)..normalize();
      final cameraUp = cameraRight.cross(cameraForward)..normalize();
      final prevViewProj = wantVelocity
          ? (taaState?.previousViewTransform ??
                viewPreviousVp ??
                (currentJitteredViewProjection ??
                    camera.getViewTransform(pixelSize)))
          : null;
      // What a material's vertex stage may have moved a still mesh by.
      final velocityPreviousCameraPosition =
          taaState?.previousCameraPosition ?? viewPreviousCameraPosition;
      if (wantDepthPrepass) {
        // Ambient occlusion evaluates its chain (depth prepass, occlusion,
        // blur) at one resolution so depth is sampled 1:1 (a half-resolution
        // occlusion pass reading a full-resolution depth would alias on fine
        // geometry). Size the prepass to occlusion's target whenever it is on
        // so its behavior is unchanged; reflections sample whatever resolution
        // is published. With only reflections on, use full resolution. The
        // depth-mip-chain path (SsaoPass builds the reduced levels) wants a
        // full-resolution base, so it also renders the prepass full size. A
        // material sampling scene depth reads it as an image, so it also gets
        // full resolution; a reduced prepass stair-steps every depth-driven
        // edge it draws.
        final depthDimensions =
            (wantAo &&
                !ambientOcclusion.depthMipChain &&
                !enableTaa &&
                !wantVelocity &&
                !wantSsr &&
                !wantCustomNormals &&
                !wantScreenSpaceIrradiance &&
                !bindSceneDepth &&
                outputDepth == null)
            ? ambientOcclusionTargetSize(pixelSize, ambientOcclusion)
            : pixelSize;
        // Reflections need the interpolated view-space normal, so the prepass
        // writes it alongside depth (it carries the camera basis to rotate
        // world normals into view space). Occlusion needs only depth.
        graph.addPass(
          DepthPrepass(
            camera: camera,
            renderScene: renderScene,
            dimensions: depthDimensions,
            viewDimensions: pixelSize,
            cameraForward: cameraForward,
            farDepth: projection.far,
            layerMask: view.layerMask,
            writeNormals:
                wantSsr ||
                wantIndirectLight ||
                wantCustomNormals ||
                wantScreenSpaceIrradiance,
            writeVelocity: wantVelocity,
            // The translucent depth patch depth-tests against this
            // attachment. Storing it (a non-transient attachment plus store
            // bandwidth) is paid whenever the patch is wanted, or when
            // DepthPrepass falls back to a separate VelocityPass.
            keepDepthStencil: patchTranslucentDepth,
            cameraRight: cameraRight,
            cameraUp: cameraUp,
            cullingPlanes: view.cullingPlanes,
            cullingFrustum: cullingFrustum,
            cameraTransform: currentJitteredViewProjection,
            previousViewProjection: prevViewProj,
            currentJitterNdc: currentJitterNdc,
            previousJitterNdc: prevJitterNdc,
            primaryView: viewIndex >= 0,
            frameSerial: _drawnFrameSerial,
            previousCameraPosition: velocityPreviousCameraPosition,
          ),
        );
      }
      if (wantVelocity) {
        graph.addPass(
          VelocityPass(
            camera: camera,
            cameraForward: cameraForward,
            renderScene: renderScene,
            dimensions: pixelSize,
            currentViewProjection:
                currentJitteredViewProjection ?? camera.rasterViewTransform(),
            previousViewProjection: prevViewProj!,
            currentJitterNdc: currentJitterNdc,
            previousJitterNdc: prevJitterNdc,
            layerMask: view.layerMask,
            cullingPlanes: view.cullingPlanes,
            cullingFrustum: cullingFrustum,
            // A pass that asked for velocity gets the whole buffer, on
            // every frame.
            skinnedMotion:
                temporalAntiAliasing.skinnedMotion || wantCustomVelocity,
            publishWhenStill: wantCustomVelocity,
            frameSerial: _drawnFrameSerial,
            previousCameraPosition: velocityPreviousCameraPosition,
          ),
        );
      }
      if (wantAo) {
        Vector3? contactDirectionView;
        if (wantContactShadows) {
          final toLight = -(lightDirection ?? light.direction).normalized();
          contactDirectionView = Vector3(
            toLight.dot(cameraRight),
            toLight.dot(cameraUp),
            toLight.dot(cameraForward),
          );
        }
        Matrix4? ssgiReprojection;
        if (wantIndirectLight) {
          // Maps the gather's view-space positions (the camera basis above,
          // forward along +z) to the history frame's clip space. On the
          // first frame the current view-projection stands in, which lands
          // every tap back on its own screen position.
          final position = camera.position;
          final viewToWorld = Matrix4(
            cameraRight.x,
            cameraRight.y,
            cameraRight.z,
            0.0, //
            cameraUp.x,
            cameraUp.y,
            cameraUp.z,
            0.0, //
            cameraForward.x,
            cameraForward.y,
            cameraForward.z,
            0.0, //
            position.x,
            position.y,
            position.z,
            1.0,
          );
          ssgiReprojection =
              (_ssgiHistoryViewProjection ??
                  camera.getViewTransform(pixelSize)) *
              viewToWorld;
        }
        graph.addPass(
          SsaoPass(
            dimensions: pixelSize,
            settings: ambientOcclusion,
            projection: projection,
            contactDirectionView: contactDirectionView,
            contactDistance: wantContactShadows
                ? light.contactShadowDistance
                : 0.0,
            sceneRadiance: wantIndirectLight ? _ssgiHistoryColor : null,
            ssgiReprojection: ssgiReprojection,
            temporalNoiseFrame:
                taaState?.frameIndex ?? aoSvgfState?.frameIndex ?? 0,
          ),
        );
        graph.addPass(
          SsaoBlurPass(
            dimensions: pixelSize,
            settings: ambientOcclusion,
            orthographic: projection.orthographic,
            svgfState: aoSvgfState,
            currentToPreviousViewProjection: svgfCurrentToPrev,
            projection: projection,
            currentJitterNdc: currentJitterNdc,
            previousJitterNdc: prevJitterNdc,
          ),
        );
      }
      if (wantIrradianceField) {
        irradianceBinding = _addIrradianceFieldPasses(
          graph: graph,
          camera: camera,
          pixelSize: pixelSize,
          cameraForward: cameraForward,
          cameraRight: cameraRight,
          cameraUp: cameraUp,
          projection: projection,
          environmentMap: environmentMap,
          traced: tracedIrradiance,
        );
      }
    }
    graph.addPass(
      ScenePass(
        camera: camera,
        primaryView: viewIndex >= 0,
        renderScene: renderScene,
        dimensions: pixelSize,
        environmentMap: environmentMap,
        environmentMapB: _crossfadeEnvironment,
        environmentBlend: _crossfadeBlend,
        environmentIntensity: environmentIntensity,
        environmentTransform: environmentTransform,
        skybox: view.includeSkybox ? skybox : null,
        clearColor: view.clearColor,
        enableMsaa: enableMsaa,
        directionalLight: light,
        directionalLightDirection: lightDirection,
        hemisphereSh: renderScene.activeHemisphereSh(
          environmentTransform: environmentTransform,
        ),
        excludeNodes: excludeNodes,
        punctualLighting: punctualLighting,
        cascades: effectiveCascades,
        // The cone mode needs the bent normal; fall back to the simple
        // estimate when the chain does not carry one.
        specularOcclusionMode:
            (ambientOcclusion.specularMode ==
                            SpecularAmbientOcclusionMode.bentCone &&
                        !ambientOcclusionCarriesBentNormals(ambientOcclusion)
                    ? SpecularAmbientOcclusionMode.simple
                    : ambientOcclusion.specularMode)
                .index
                .toDouble(),
        ssaoDirectLightAffect: ambientOcclusion.directLightAffect,
        ssaoMultiBounce: ambientOcclusion.multiBounce,
        ssaoBentNormals: ambientOcclusionCarriesBentNormals(ambientOcclusion),
        ssaoContactShadows: wantContactShadows && projectionValid,
        ssaoIndirectLight: wantIndirectLight && projectionValid,
        irradianceField: irradianceBinding,
        layerMask: view.layerMask,
        fog: fog,
        captureOpaqueColor: captureOpaqueColor,
        displayReferredLayer: displayReferredActive,
        displayReferredFormat: outputColor.format,
        orderIndependentLayer: orderIndependentActive,
        // TAA resolves the scene color only, and the layer composites after
        // that, so it draws unjittered or it would shake by the jitter every
        // frame. Its depth test still runs against the jittered scene depth,
        // which costs sub-pixel accuracy at the occlusion edge.
        displayReferredCameraTransform: enableTaa
            ? camera.rasterViewTransform()
            : null,
        maxCaptureBatches: effectiveSceneColorCaptureBatches,
        // Depth binding needs the prepass, which needs a valid projection.
        bindSceneDepth: bindSceneDepth && projectionValid,
        time: _shaderTime,
        cullingPlanes: view.cullingPlanes,
        cullingFrustum: cullingFrustum,
        includeOffscreen: _warmUpIncludeOffscreen,
        cameraTransform: currentJitteredViewProjection,
        debugView: debugFrame,
        hasColoredShadowTransmission: useColoredShadowTransmission,
        holdShadowVariant: sunShadow == DirectionalShadowState.paused,
      ),
    );
    if (wantSceneColorHistory) {
      graph.addPass(
        SceneColorHistoryPass(
          current: _inWarmUp ? _warmUpSsgiHistoryColor : _ssgiHistoryColor,
          targetSize: ambientOcclusionTargetSize(pixelSize, ambientOcclusion),
          store: (texture) {
            if (_inWarmUp) {
              if (_warmUpSsgiHistoryColor != null &&
                  !identical(_warmUpSsgiHistoryColor, texture)) {
                gpu.gpuHost.releaseTexture(_warmUpSsgiHistoryColor!);
              }
              _warmUpSsgiHistoryColor = texture;
            } else {
              _ssgiHistoryColor = texture;
            }
          },
        ),
      );
      if (!_inWarmUp) {
        _ssgiHistoryViewProjection = camera.getViewTransform(pixelSize);
      }
    }
    if (captureLinearColor) {
      if (outputDepth != null) {
        if (patchTranslucentDepth) {
          graph.addPass(
            TranslucentDepthPatchPass(
              camera: camera,
              renderScene: renderScene,
              cameraForward: camera.forward,
              layerMask: view.layerMask,
              cullingPlanes: view.cullingPlanes,
              cullingFrustum: cullingFrustum,
              primaryView: viewIndex >= 0,
            ),
          );
        }
        graph.addPass(
          _LinearDepthCapturePass(outputDepth, fallbackDepth: projection.far),
        );
      }
      graph.addPass(SceneColorBlitPass(output: outputColor));
      graph.execute(
        transientsBuffer: transientsBuffer,
        texturePool: pool,
        observer: capturer,
        stats: viewStats,
      );
      _finishViewStats(viewStats, viewWatch);
      return;
    }
    // Screen-space reflections refine the lit HDR color in place, before
    // bloom and tone mapping, so reflected highlights bloom and tone-map
    // with the rest of the image.
    if (wantSsr) {
      final ssrForward = camera.forward;
      final ssrRight = ssrForward.cross(camera.up)..normalize();
      final ssrUp = ssrRight.cross(ssrForward)..normalize();
      final ssrNoiseFrame =
          taaState?.frameIndex ??
          ssrSvgfState?.frameIndex ??
          (screenSpaceReflections.stochastic ? _nextNoiseFrame(view) : 0);
      graph.addPass(
        SsrPass(
          dimensions: pixelSize,
          settings: screenSpaceReflections,
          projection: projection,
          environmentMap: environmentMap,
          environmentIntensity: environmentIntensity,
          environmentTransform: environmentTransform,
          cameraPosition: camera.position,
          cameraRight: ssrRight,
          cameraUp: ssrUp,
          cameraForward: ssrForward,
          rectAreaLights: renderScene.rectAreaLights,
          sphereAreaLights: renderScene.sphereAreaLights,
          temporalNoiseFrame: ssrNoiseFrame,
          svgfState: ssrSvgfState,
          currentToPreviousViewProjection: svgfCurrentToPrev,
          currentJitterNdc: currentJitterNdc,
          previousJitterNdc: prevJitterNdc,
        ),
      );
    }
    // Split custom effects by where they run in the chain.
    final beforeTonemap = <PostEffect>[];
    final afterTonemap = <PostEffect>[];
    for (final effect in postProcess.customEffects) {
      if (!effect.enabled || debugActive) {
        continue;
      }
      // An effect whose shader is still loading sits out and repaints the
      // scene once it lands.
      if (!effect.prepare()) {
        _repaintWhenLoaded(effect.pendingLoad);
        continue;
      }
      if (effect.insertion == PostInsertion.beforeTonemap) {
        beforeTonemap.add(effect);
      } else {
        afterTonemap.add(effect);
      }
    }

    final width = pixelSize.width.toInt();
    final height = pixelSize.height.toInt();

    // Volumetric god rays, in HDR right after the scene (and reflections), so
    // the in-scattered light tone-maps with the rest of the frame. Built on the
    // custom-pass API: it reads the depth + shadow inputs it declared.
    if (wantGodRays) {
      graph.addPass(
        UserRenderGraphPass(
          pass: _godRaysPass,
          camera: camera,
          dimensions: pixelSize,
          destination: pool.acquire(
            TransientTextureDescriptor.color(
              width: width,
              height: height,
              format: gpu.PixelFormat.r16g16b16a16Float,
              debugName: 'god_rays',
            ),
          ),
          renderScene: renderScene,
          viewLayerMask: view.layerMask,
          passIndex: 0,
          time: postTime,
          primaryView: viewIndex >= 0,
        ),
      );
    }

    if (patchTranslucentDepth) {
      graph.addPass(
        TranslucentDepthPatchPass(
          camera: camera,
          renderScene: renderScene,
          cameraForward: camera.forward,
          layerMask: view.layerMask,
          cullingPlanes: view.cullingPlanes,
          cullingFrustum: cullingFrustum,
          primaryView: viewIndex >= 0,
        ),
      );
    }
    // Copy the visible linear depth into a RenderTexture's persistent ring
    // slot after any translucent depth patch, before scene-reading effects.
    if (outputDepth != null) {
      graph.addPass(
        _LinearDepthCapturePass(outputDepth, fallbackDepth: projection.far),
      );
    }

    // Custom HDR passes right after the scene is drawn.
    final customPrevVp = taaState?.previousViewTransform ?? viewPreviousVp;
    _addHdrCustomPasses(
      graph,
      RenderStage.afterScene,
      camera,
      pixelSize,
      pool,
      width,
      height,
      view.layerMask,
      postTime,
      primaryView: viewIndex >= 0,
      previousViewProjection: customPrevVp,
      currentJitterNdc: currentJitterNdc,
      previousJitterNdc: prevJitterNdc,
      historyStore: customHistoryStore,
      subSceneRenderer: subSceneRenderer,
    );

    // Depth of field on the linear HDR scene color, before the custom
    // effects and bloom so both act on the defocused image (bokeh highlights
    // still bloom). Needs the projection for the circle-of-confusion scale and
    // camera depth.
    if (wantDof && projectionValid) {
      final adaptedExposure =
          autoExposure.enabled &&
              !debugActive &&
              (_autoExposureState?.hasAdaptedFactor ?? false)
          ? _autoExposureState!.previous
          : null;
      graph.addPass(
        DofPass(
          settings: depthOfField,
          dimensions: pixelSize,
          projection: projection,
          exposure: exposure,
          autoExposureFactor: adaptedExposure,
        ),
      );
    }

    // Custom HDR passes right after depth of field, before TAA and bloom.
    _addHdrCustomPasses(
      graph,
      RenderStage.afterDepthOfField,
      camera,
      pixelSize,
      pool,
      width,
      height,
      view.layerMask,
      postTime,
      primaryView: viewIndex >= 0,
      previousViewProjection: customPrevVp,
      currentJitterNdc: currentJitterNdc,
      previousJitterNdc: prevJitterNdc,
      historyStore: customHistoryStore,
      subSceneRenderer: subSceneRenderer,
    );

    // Custom effects on the linear HDR scene color, ping-ponging through
    // HDR buffers and republishing the scene-color handle that bloom and
    // the resolve read.
    for (var i = 0; i < beforeTonemap.length; i++) {
      final effect = beforeTonemap[i];
      // An effect that keeps history draws into its own texture, which then
      // carries the scene color.
      final history = _postEffectHistory(
        effect,
        customHistoryStore,
        width,
        height,
        gpu.PixelFormat.r16g16b16a16Float,
      );
      graph.addPass(
        PostEffectPass(
          effect: effect,
          inputKey: kSceneColorBlackboardKey,
          outputKey: kSceneColorBlackboardKey,
          output: history != null
              ? null
              : pool.acquire(
                  TransientTextureDescriptor.color(
                    width: width,
                    height: height,
                    format: gpu.PixelFormat.r16g16b16a16Float,
                    debugName: i.isEven ? 'post_hdr_a' : 'post_hdr_b',
                  ),
                ),
          dimensions: pixelSize,
          time: postTime,
          farDepth: projection.far,
          nearDepth: projection.near,
          history: history,
        ),
      );
    }

    // Temporal anti-aliasing resolve on the linear HDR scene color, before
    // auto exposure and bloom so the resolved image is what blooms and tone-maps.
    if (enableTaa) {
      final unjitteredViewProj = camera.getViewTransform(pixelSize);
      final prevViewProj =
          taaState!.previousViewTransform ?? unjitteredViewProj;
      final cameraForward = camera.forward;
      final cameraRight = cameraForward.cross(camera.up)..normalize();
      final cameraUp = cameraRight.cross(cameraForward)..normalize();
      final viewToWorld = Matrix4.identity();
      viewToWorld.setColumns(
        Vector4(cameraRight.x, cameraRight.y, cameraRight.z, 0.0),
        Vector4(cameraUp.x, cameraUp.y, cameraUp.z, 0.0),
        Vector4(cameraForward.x, cameraForward.y, cameraForward.z, 0.0),
        Vector4(camera.position.x, camera.position.y, camera.position.z, 1.0),
      );
      final currentToPrev = prevViewProj * viewToWorld;

      graph.addPass(
        TaaPass(
          dimensions: pixelSize,
          settings: temporalAntiAliasing,
          state: taaState,
          currentToPreviousViewProjection: currentToPrev,
          cameraPosition: camera.position,
          projection: projection,
          currentJitterNdc: currentJitterNdc,
          previousJitterNdc: prevJitterNdc,
        ),
      );
      taaState.previousViewTransform = unjitteredViewProj;
      taaState.previousCameraPosition = camera.position.clone();
    }

    // Motion blur on the resolved HDR color, before bloom so highlights
    // streak and bloom along the blur.
    if (wantMotionBlur) {
      graph.addPass(ShaderChunkGate(const [ShaderChunk.motionBlur]));
      if (motionBlurFresh && customPrevVp != null) {
        graph.addPass(
          UserRenderGraphPass(
            pass: motionBlurPass,
            camera: camera,
            dimensions: pixelSize,
            destination: pool.acquire(
              TransientTextureDescriptor.color(
                width: width,
                height: height,
                format: gpu.PixelFormat.r16g16b16a16Float,
                debugName: 'motion_blur',
              ),
            ),
            renderScene: renderScene,
            viewLayerMask: view.layerMask,
            passIndex: 0,
            time: postTime,
            primaryView: true,
            previousViewProjection: customPrevVp,
            currentJitterNdc: currentJitterNdc,
            previousJitterNdc: prevJitterNdc,
          ),
        );
      }
    }

    // Auto exposure meters the HDR image the resolve will consume, after
    // depth of field and the custom effects republish the scene color and
    // before bloom (bloom feeds off the exposure-independent HDR color and
    // its own contribution should not drive the metering).
    if (autoExposure.enabled && !debugActive) {
      graph.addPass(
        AutoExposurePass(
          settings: autoExposure,
          state: _autoExposureStateFor(view)..sceneSeconds = _elapsedSeconds,
        ),
      );
    } else if (view.historyScope == null) {
      _autoExposureState = null;
    }

    // Bloom runs in HDR before the resolve, which composites it back in.
    if (postProcess.bloom.enabled && !debugActive) {
      graph.addPass(
        BloomPass(dimensions: pixelSize, settings: postProcess.bloom),
      );
    }

    // Custom HDR passes just before tone mapping.
    _addHdrCustomPasses(
      graph,
      RenderStage.beforeToneMapping,
      camera,
      pixelSize,
      pool,
      width,
      height,
      view.layerMask,
      postTime,
      primaryView: viewIndex >= 0,
      previousViewProjection: customPrevVp,
      currentJitterNdc: currentJitterNdc,
      previousJitterNdc: prevJitterNdc,
      historyStore: customHistoryStore,
      subSceneRenderer: subSceneRenderer,
    );

    // The display-referred chain is an ordered list of color-writing passes.
    // The last one writes [outputColor]; each earlier one writes a pooled
    // transient the next pass samples. The resolve produces the first
    // display image; FXAA, custom display passes, after-tone-mapping
    // effects, and the selection outline composite onto it in order.
    final outlineActive = sceneHasHighlights(renderScene);
    final displaySteps = <RenderGraphPass Function(gpu.Texture output)>[];

    displaySteps.add(
      (output) => ResolvePass(
        outputColor: output,
        exposure: exposure,
        toneMappingMode: toneMapping,
        agxWhite: agxWhite,
        agxContrast: agxContrast,
        postProcess: postProcess,
        time: _shaderTime,
        debugViewActive: debugFrame?.anyViewActive ?? false,
        // A wipe between two views is debug output on both sides.
        debugViewSplit: debugActive && debug.splitView?.isActive != true
            ? (debug.split ?? -1.0)
            : -1.0,
        debugSkipsPost: debugActive,
        hdrHeadroom: hdrHeadroom,
      ),
    );

    // Radial distortion pulses warp the composed image (including bloom)
    // right after tone mapping, so FXAA cleans up the resampled edges
    // afterward. Built on the custom-pass API, ahead of any user-added
    // afterToneMapping passes.
    if (wantScreenDistortion) {
      displaySteps.add(
        (output) => UserRenderGraphPass(
          pass: _screenDistortionPass,
          camera: camera,
          dimensions: pixelSize,
          destination: output,
          renderScene: renderScene,
          viewLayerMask: view.layerMask,
          passIndex: 0,
          time: postTime,
          primaryView: viewIndex >= 0,
        ),
      );
    }

    var userPassIndex = 0;
    for (final pass in _passesAt(RenderStage.afterToneMapping)) {
      final index = userPassIndex++;
      displaySteps.add(
        (output) => UserRenderGraphPass(
          pass: pass,
          camera: camera,
          dimensions: pixelSize,
          destination: output,
          renderScene: renderScene,
          viewLayerMask: view.layerMask,
          passIndex: index,
          time: postTime,
          primaryView: viewIndex >= 0,
          previousViewProjection: customPrevVp,
          currentJitterNdc: currentJitterNdc,
          previousJitterNdc: prevJitterNdc,
          historyStore: customHistoryStore,
          subSceneRenderer: subSceneRenderer,
        ),
      );
    }

    // No MSAA this frame, so the display-referred layer is single-sampled and
    // the display-chain anti-aliasing is the only thing that can smooth its
    // silhouette; composite it before that rather than after.
    if (displayReferredActive && !enableMsaa) {
      displaySteps.add(
        (output) => DisplayReferredCompositePass(output: output),
      );
    }

    // FXAA/SMAA run after the resolve so custom after-tone-mapping effects
    // receive the anti-aliased image. The resolve applies film grain and
    // vignette first, so heavy grain is softened slightly here.
    // TODO(antialiasing): if that softening bothers anyone, move grain
    // application after the anti-aliasing pass.
    if (enableFxaa) {
      displaySteps.add(
        (output) => FxaaPass(output: output, dimensions: pixelSize),
      );
    }
    if (enableSmaa) {
      displaySteps.add(
        (output) =>
            SmaaPass(output: output, dimensions: pixelSize, settings: smaa),
      );
    }

    for (final effect in afterTonemap) {
      displaySteps.add(
        (output) => PostEffectPass(
          effect: effect,
          inputKey: kDisplayColorBlackboardKey,
          outputKey: kDisplayColorBlackboardKey,
          output: output,
          dimensions: pixelSize,
          time: postTime,
          farDepth: projection.far,
          nearDepth: projection.near,
          history: _postEffectHistory(
            effect,
            customHistoryStore,
            output.width,
            output.height,
            output.format,
          ),
        ),
      );
    }

    // Under MSAA the layer's silhouette is already multisampled, so the
    // composite runs here, after anti-aliasing, and crisp UI is never
    // resampled. Without MSAA it composites ahead of FXAA/SMAA instead (see
    // above), since nothing else would smooth that silhouette.
    if (displayReferredActive && enableMsaa) {
      displaySteps.add(
        (output) => DisplayReferredCompositePass(output: output),
      );
    }

    // Overlay canvas layers draw over everything 3D, after anti-aliasing,
    // with colors blended as authored. World layers draw in the scene pass.
    if (renderScene.canvas.hasOverlayContent && canvasShadersReady()) {
      final logicalSize = viewportSize ?? pixelSize;
      displaySteps.add(
        (output) => CanvasOverlayPass(
          output: output,
          renderScene: renderScene,
          viewportSize: logicalSize,
          multisampled: canvasMultisampling,
        ),
      );
    }

    for (final pass in _passesAt(RenderStage.afterAntiAliasing)) {
      final index = userPassIndex++;
      displaySteps.add(
        (output) => UserRenderGraphPass(
          pass: pass,
          camera: camera,
          dimensions: pixelSize,
          destination: output,
          renderScene: renderScene,
          viewLayerMask: view.layerMask,
          passIndex: index,
          time: postTime,
          primaryView: viewIndex >= 0,
          previousViewProjection: customPrevVp,
          currentJitterNdc: currentJitterNdc,
          previousJitterNdc: prevJitterNdc,
          historyStore: customHistoryStore,
          subSceneRenderer: subSceneRenderer,
        ),
      );
    }

    // Selection outline runs last: draw the highlighted silhouettes into a
    // mask, then composite a uniform-width outline onto the display image.
    // The mask only needs the scene geometry, so it can run before the
    // display chain; the outline composite is the final display step.
    if (outlineActive) {
      graph.addPass(
        SelectionMaskPass(
          camera: camera,
          renderScene: renderScene,
          dimensions: pixelSize,
          colorFormat: outputColor.format,
          layerMask: view.layerMask,
          primaryView: viewIndex >= 0,
        ),
      );
      final reach = selectionOutlineReach(
        highlightStyle.thickness,
        pixelSize,
        viewportSize,
      );
      graph.addPass(SelectionSpreadPass(dimensions: pixelSize, reach: reach));
      displaySteps.add(
        (output) => SelectionOutlinePass(
          output: output,
          dimensions: pixelSize,
          reach: reach,
        ),
      );
    }

    for (var i = 0; i < displaySteps.length; i++) {
      final isLast = i == displaySteps.length - 1;
      final output = isLast
          ? outputColor
          : pool.acquire(
              TransientTextureDescriptor.color(
                width: width,
                height: height,
                format: outputColor.format,
                debugName: 'display_step_$i',
              ),
            );
      graph.addPass(displaySteps[i](output));
    }

    graph.execute(
      transientsBuffer: transientsBuffer,
      texturePool: pool,
      observer: capturer,
      stats: viewStats,
    );
    customHistoryStore?.advanceFrame();
    if (hasUserPasses ||
        wantCustomVelocity ||
        wantAoSvgf ||
        wantSsrSvgf ||
        wantMotionBlur) {
      _setPreviousViewProjFor(
        view,
        viewIndex,
        camera.getViewTransform(pixelSize),
      );
      _setPreviousCameraPositionFor(view, viewIndex, camera.position);
    }
    _finishViewStats(viewStats, viewWatch);
  }

  // Closes a view's stats scope: its CPU time and its counter totals summed
  // over the passes it ran.
  static void _finishViewStats(RenderViewStats? stats, Stopwatch? watch) {
    if (stats == null || watch == null) return;
    watch.stop();
    stats.cpuMicros = watch.elapsedMicroseconds;
    final total = stats.counters;
    for (final pass in stats.passes) {
      final c = pass.counters;
      total.draws += c.draws;
      total.instances += c.instances;
      total.vertices += c.vertices;
      total.submitted += c.submitted;
      total.culled += c.culled;
      total.layerMasked += c.layerMasked;
      total.pipelineRejected += c.pipelineRejected;
      total.pipelineBinds += c.pipelineBinds;
      total.pipelineBuilds += c.pipelineBuilds;
      total.batches += c.batches;
      total.batchedItems += c.batchedItems;
    }
  }

  // Places the irradiance volume for this frame, adds the feed, blend, and
  // filter passes, and returns what the lit draws bind. Returns null when the
  // field could not be built (no atlas yet, or no scene color to gather).
  IrradianceFieldBinding? _addIrradianceFieldPasses({
    required RenderGraph graph,
    required Camera camera,
    required Size2D pixelSize,
    required Vector3 cameraForward,
    required Vector3 cameraRight,
    required Vector3 cameraUp,
    required ProjectionParams projection,
    required EnvironmentMap environmentMap,
    required bool traced,
  }) {
    final settings = globalIllumination;
    final (center, extents, resolution) = _planIrradianceVolume(
      settings,
      camera,
    );
    if (!_irradianceField.update(
      settings: settings,
      center: center,
      extents: extents,
      resolution: resolution,
    )) {
      return null;
    }

    // An inspect-style viewer can hold the field static while the camera
    // moves and let it resume once the camera rests, which is near-lossless
    // there and takes the whole per-frame cost to zero.
    final cameraMoved =
        _irradianceCameraPosition == null ||
        (_irradianceCameraPosition! - camera.position).length2 > 1e-8 ||
        (_irradianceCameraForward! - cameraForward).length2 > 1e-10;
    _irradianceCameraPosition = camera.position.clone();
    _irradianceCameraForward = cameraForward.clone();
    final solve =
        !settings.bakeOnly && !(settings.updateWhenIdleOnly && cameraMoved);
    final quality = resolveIrradianceFieldQuality(
      settings: settings,
      automaticSh: automaticReceiverUsesSh(
        effectiveRenderQualityTier,
        platformDefault: renderQuality.tier == null,
      ),
      probeCount: _irradianceField.layout!.probeCount,
      solving: solve,
      adaptiveSteps: renderQuality.globalIlluminationSteps,
    );
    _irradianceAdaptiveSteps = quality.adaptiveSteps;
    _irradianceField.probeUpdateBudget = quality.probeUpdateBudget;
    _irradianceField.frameSeconds = _lastTickSeconds;

    if (solve) {
      final shStrip = _crossfadeEnvironment == null || _crossfadeBlend <= 0.0
          ? environmentMap.diffuseShTexture
          : null;
      // Traced where the device has compute and the feed asks for it, which
      // sees the whole scene rather than only what is on screen.
      graph.addPass(
        traced
            ? IrradianceTracePass(
                field: _irradianceField,
                trace: _irradianceTrace,
                settings: settings,
                renderScene: renderScene,
                environment: environmentMap,
                environmentTransform: environmentTransform,
                environmentIntensity: environmentIntensity,
              )
            : IrradianceInjectPass(
                state: _irradianceField,
                settings: settings,
                dimensions: pixelSize,
                cameraPosition: camera.position,
                cameraRight: cameraRight,
                cameraUp: cameraUp,
                cameraForward: cameraForward,
                projection: projection,
                sceneRadiance: _ssgiHistoryColor,
              ),
      );
      graph.addPass(
        IrradianceBlendPass(
          state: _irradianceField,
          settings: settings,
          // The blend's fallback content is the environment, so a cross-fade
          // needs the composited pair. The scene pass builds that composite,
          // which runs later, so a cross-fading frame falls back to the
          // primary until it settles.
          // TODO(gi-crossfade): hoist the coefficient composite ahead of the
          // field so a cross-fade feeds the fallback exactly.
          shStrip: shStrip ?? environmentMap.diffuseShTexture,
          environmentTransform: environmentTransform,
          environmentBlend: 0.0,
          environmentIntensity: environmentIntensity,
        ),
      );
      graph.addPass(
        IrradianceFilterPass(
          state: _irradianceField,
          settings: settings,
          shStrip: shStrip ?? environmentMap.diffuseShTexture,
        ),
      );
    }

    final atlas = _irradianceField.sampledAtlas;
    if (atlas == null) return null;
    final sh = quality.sphericalHarmonics;
    if (sh) graph.addPass(IrradianceShPass(state: _irradianceField));
    return IrradianceFieldBinding(
      atlas: atlas,
      shTexture: sh ? _irradianceField.ensureShTexture() : null,
      layout: _irradianceField.layout!,
      placement: _irradianceField.placement!,
      intensity: settings.intensity,
      shadowBias: settings.shadowBias,
      visibility: settings.visibility.clamp(0.0, 1.0),
      visibilityBias: settings.visibilityBias,
    );
  }

  Vector3? _irradianceCameraPosition;
  Vector3? _irradianceCameraForward;
  IrradianceVolumeComponent? _activeIrradianceVolume;

  // Where the irradiance volume sits this frame, as a center and a full size.
  (Vector3, Vector3, Vector3) _planIrradianceVolume(
    GlobalIlluminationSettings settings,
    Camera camera,
  ) {
    switch (settings.volumeMode) {
      case IrradianceVolumeMode.followCamera:
        return (
          camera.position.clone(),
          settings.extents.clone(),
          settings.resolution,
        );
      case IrradianceVolumeMode.component:
        // Exactly one volume is active per frame. Among those containing the
        // camera the highest priority wins; with none containing it the
        // highest-priority volume overall keeps the field somewhere sane
        // rather than snapping it to the camera.
        IrradianceVolumeComponent? chosen;
        var chosenContains = false;
        for (final volume in renderScene.irradianceVolumeComponents) {
          final contains = volume.contains(camera.position);
          if (chosen != null) {
            if (chosenContains && !contains) continue;
            if (contains == chosenContains &&
                volume.priority <= chosen.priority) {
              continue;
            }
          }
          chosen = volume;
          chosenContains = contains;
        }
        if (chosen != null) {
          if (!identical(chosen, _activeIrradianceVolume) ||
              chosen.consumeInvalidation()) {
            _activeIrradianceVolume = chosen;
            _irradianceField.invalidate();
          }
          return (chosen.worldCenter, chosen.extents * 2.0, chosen.resolution);
        }
        _activeIrradianceVolume = null;
        return (
          camera.position.clone(),
          settings.extents.clone(),
          settings.resolution,
        );
      case IrradianceVolumeMode.fitScene:
        Vector3? low;
        Vector3? high;
        for (final item in renderScene.items) {
          final bounds = item.worldBounds;
          if (bounds == null || !item.visible) continue;
          if (low == null) {
            low = bounds.min.clone();
            high = bounds.max.clone();
            continue;
          }
          Vector3.min(low, bounds.min, low);
          Vector3.max(high!, bounds.max, high);
        }
        if (low == null || high == null) {
          return (
            camera.position.clone(),
            settings.extents.clone(),
            settings.resolution,
          );
        }
        // Pad by a probe spacing so surfaces on the bounds are inside the
        // cage rather than on its outermost plane.
        final size = (high - low)
          ..add(
            Vector3(
              (high.x - low.x) / math.max(2.0, settings.resolution.x),
              (high.y - low.y) / math.max(2.0, settings.resolution.y),
              (high.z - low.z) / math.max(2.0, settings.resolution.z),
            ),
          );
        return ((low + high)..scale(0.5), size, settings.resolution);
    }
  }

  // The history pair [effect] draws into, or null for an effect that keeps
  // none.
  static RenderHistoryTarget? _postEffectHistory(
    PostEffect effect,
    CustomHistoryStore? store,
    int width,
    int height,
    gpu.PixelFormat format,
  ) {
    if (!effect.keepsHistory || store == null) return null;
    return store.acquire(
      'post_effect_${identityHashCode(effect)}',
      width: width,
      height: height,
      format: format,
    );
  }

  // Inserts the enabled custom HDR passes registered for [stage], each
  // writing its own pooled HDR transient and republishing the scene color
  // when it draws.
  void _addHdrCustomPasses(
    RenderGraph graph,
    RenderStage stage,
    Camera camera,
    Size2D pixelSize,
    TransientTexturePool pool,
    int width,
    int height,
    int viewLayerMask,
    double time, {
    required bool primaryView,
    Matrix4? previousViewProjection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
    CustomHistoryStore? historyStore,
    SubSceneRenderer? subSceneRenderer,
  }) {
    var i = 0;
    for (final pass in _passesAt(stage)) {
      final output = pool.acquire(
        TransientTextureDescriptor.color(
          width: width,
          height: height,
          format: gpu.PixelFormat.r16g16b16a16Float,
          debugName: 'custom_hdr_${stage.name}_$i',
        ),
      );
      graph.addPass(
        UserRenderGraphPass(
          pass: pass,
          camera: camera,
          dimensions: pixelSize,
          destination: output,
          renderScene: renderScene,
          viewLayerMask: viewLayerMask,
          passIndex: i,
          time: time,
          primaryView: primaryView,
          previousViewProjection: previousViewProjection,
          currentJitterNdc: currentJitterNdc,
          previousJitterNdc: previousJitterNdc,
          historyStore: historyStore,
          subSceneRenderer: subSceneRenderer,
        ),
      );
      i++;
    }
  }
}

// Copies the frame's published linear view-space depth into a RenderTexture's
// persistent depth-ring slot, so its consumers can sample it next frame.
class _LinearDepthCapturePass extends RenderGraphPass {
  _LinearDepthCapturePass(this._output, {required double fallbackDepth})
    : _fallbackDepth = fallbackDepth;

  final gpu.Texture _output;
  final double _fallbackDepth;

  @override
  String get name => 'LinearDepthCapturePass';

  @override
  void execute(RenderGraphContext context) {
    final source = context.blackboard.get<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );
    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(
          texture: _output,
          clearValue: Vector4(_fallbackDepth, 0.0, 0.0, 1.0),
        ),
      ),
    );
    if (source == null) {
      // No depth prepass ran (for example a degenerate camera): leave the far
      // depth so consumers see empty space instead of stale pixels.
      context.finishCommandBuffer(commandBuffer);
      return;
    }
    drawTextureCopy(renderPass, source);
    context.finishCommandBuffer(commandBuffer);
  }
}

// Cross-frame GPU resources for one planar reflection group: the persistent
// capture target mirror surfaces sample and the transient pool the capture
// renders through (its own, so capture attachments never collide with a
// view's same-sized transients).
class _PlanarCaptureResources {
  final TransientTexturePool pool = TransientTexturePool();
  gpu.Texture? _texture;
  int _width = 0;
  int _height = 0;
  int _mipCount = 1;

  // The group's capture target at the requested size and mip count,
  // reallocated when either changes.
  gpu.Texture acquire(int width, int height, {int mipCount = 1}) {
    var texture = _texture;
    if (texture == null ||
        _width != width ||
        _height != height ||
        _mipCount != mipCount) {
      texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        width,
        height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        mipLevelCount: mipCount,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      );
      _texture = texture;
      _width = width;
      _height = height;
      _mipCount = mipCount;
      pool.clear();
    }
    return texture;
  }
}

class _SceneMaterialListener implements MaterialMutationListener {
  _SceneMaterialListener(this._scene);
  final Scene _scene;

  @override
  void onMaterialMutated() => _scene._onSceneMutated();
}

class _RepaintRequest extends SceneNotifier {
  _RepaintRequest(this._onActiveChanged);

  final void Function(bool active) _onActiveChanged;

  @override
  void addListener(VoidCallback listener) {
    final wasActive = hasListeners;
    super.addListener(listener);
    if (!wasActive && hasListeners) {
      _onActiveChanged(true);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    final wasActive = hasListeners;
    super.removeListener(listener);
    if (wasActive && !hasListeners) {
      _onActiveChanged(false);
    }
  }

  // Whether the notification being delivered reports a scene change.
  bool isSceneChange = false;

  void notify({bool sceneChange = false}) {
    final outer = isSceneChange;
    isSceneChange = sceneChange;
    try {
      notifyListeners();
    } finally {
      isSceneChange = outer;
    }
  }
}

/// Fires [scene]'s [Scene.repaintRequested] signal in widget tests.
@visibleForTesting
void notifySceneRepaintForTesting(Scene scene) =>
    scene._repaintRequested.notify();

// One view's near-plane fit across frames: the plane it rasterized with (for
// hysteresis) and its last fit (for the advisory).
class _NearFitState {
  double? fitted;
  NearPlaneFit? last;
}

// The next stochastic noise frame of one history scope.
class _NoiseFrame {
  int next = 0;
}
