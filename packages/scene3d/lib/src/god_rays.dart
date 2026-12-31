import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/render/custom_render_pass.dart';
import 'package:scene3d/src/render/punctual_lights.dart';
import 'package:scene3d/src/shaders.dart';

/// Volumetric god rays (crepuscular rays / light shafts).
///
/// A full-screen post-process that marches the view ray against the scene's
/// directional light shadow map, accumulating single-scattering so sunlight
/// streaming through gaps in geometry is visible as shafts. Off by default; set
/// [enabled]. The sun's shafts need a shadow-casting [DirectionalLight]. They
/// take the tint of casters with a `Material.shadowTransmissionColor`, fade
/// with the light's `DirectionalLight.shadowStrength`, and are gone at `0`.
///
/// A [SpotLight] with a `volumetricScattering` shows its cone as a beam,
/// cut by its shadow and patterned by its cookie.
///
/// The march is per-pixel and samples the shadow map at every step, so it is a
/// desktop-leaning effect on mobile/web: keep [stepCount] low and [maxDistance]
/// bounded. See `Scene.godRays`.
/// {@category Lighting and environment}
class GodRaysSettings {
  /// Whether god rays are drawn. Off by default.
  bool enabled = false;

  /// Overall brightness of the in-scattered light.
  double intensity = 1.0;

  /// Scattering strength along the ray: how thick and bright the shafts read.
  /// For a spot's beam it is the fraction of the light scattered per world
  /// unit.
  double density = 0.5;

  /// Henyey-Greenstein phase asymmetry (`-1` to `1`). Positive concentrates the
  /// glow toward the sun (forward scattering); `0` is uniform.
  double anisotropy = 0.7;

  /// Ray-march steps per pixel. More steps reduce banding at a linear cost;
  /// clamped to `1..64`. Pair a low count with [jitter]. Each spot's beam
  /// takes up to half as many, spent only where the ray is inside its cone.
  int stepCount = 24;

  /// Maximum distance the ray marches, in world units. Bounds the cost and
  /// keeps far pixels from marching the whole depth range.
  double maxDistance = 200.0;

  /// The size the rays are marched at, as a fraction of the view's width and
  /// height, clamped to `0.25..1`. They are then fitted to the full-size
  /// depth, so geometry in front of a beam keeps its edges. Half size (the
  /// default) costs a quarter of the full-size march.
  // TODO(fscene-god-rays-resolution-scale): save this with a scene's stage.
  double resolutionScale = 0.5;

  /// Dither applied to the ray start (in steps) to trade banding for fine
  /// noise. `0` disables it.
  double jitter = 1.0;

  /// The shaft color. This is used directly (not the light's direct radiance),
  /// so shafts show even for a shadow-only sun whose direct intensity is zero;
  /// tint it to match the sun. White by default.
  Vector3 color = Vector3(1.0, 1.0, 1.0);
}

/// The engine-inserted [CustomRenderPass] that renders [GodRaysSettings]. It
/// declares the depth and shadow inputs it needs and, when they are available,
/// marches the god-rays shader into a scaled target and adds that to the HDR
/// scene color. Not user-facing; `Scene` adds it when `scene.godRays.enabled`.
class GodRaysPass extends CustomRenderPass {
  GodRaysPass(this.settings);

  final GodRaysSettings settings;

  // Depth and shadow textures are non-filtering single-channel targets.
  @visibleForTesting
  static final gpu.SamplerOptions depthAndShadowSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  gpu.Shader? _shaderCache;
  gpu.Shader get _shader =>
      _shaderCache ??= baseShaderLibrary['GodRaysFragment']!;

  gpu.Shader? _compositeCache;
  gpu.Shader get _composite =>
      _compositeCache ??= baseShaderLibrary['GodRaysCompositeFragment']!;

  @override
  String get name => 'god_rays';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  Set<RenderInput> get inputs => const {
    RenderInput.depth,
    RenderInput.shadowMap,
  };

  /// The frame's light table, set by the scene before the pass runs.
  PunctualLighting punctualLighting = const PunctualLighting.empty();

  // A sun that casts nothing, so its shafts add nothing.
  static final ByteData _noSun = ByteData(320);

  @override
  void execute(RenderPassContext context) {
    final depth = context.sceneDepthLinear;
    // No depth this frame: leave the scene color untouched (writing nothing
    // keeps the chain intact).
    if (depth == null) return;
    final shadowInfo = context.shadowInfo;
    final lights = punctualLighting.paramsTexture;
    final spots = lights == null
        ? const <VolumetricSpot>[]
        : punctualLighting.volumetricSpots;
    if (shadowInfo == null && spots.isEmpty) return;
    final white = Material.getWhitePlaceholderTexture();

    final scatter = context.createTransientTarget(
      'god_rays_scatter',
      scale: settings.resolutionScale.clamp(0.25, 1.0),
    );
    context.applyShader(
      _shader,
      target: scatter,
      textures: {
        'input_depth': depth,
        // Without an atlas nothing is shadowed.
        'input_shadow': context.shadowMap ?? white,
        'punctual_lights': lights ?? white,
      },
      samplers: {
        'input_depth': depthAndShadowSampler,
        'input_shadow': depthAndShadowSampler,
        'punctual_lights': depthAndShadowSampler,
      },
      uniforms: {
        'PostCameraInfo': context.cameraInfo,
        'PostShadowInfo': shadowInfo ?? _noSun,
        'GodRaysInfo': _packSettings(),
        'GodRaysSpotInfo': packSpots(spots, settings.stepCount),
      },
      frameInfo: true,
    );

    final size = Float32List(4)
      ..[0] = scatter.width.toDouble()
      ..[1] = scatter.height.toDouble()
      ..[2] = 1.0 / scatter.width
      ..[3] = 1.0 / scatter.height;
    context.applyShader(
      _composite,
      textures: {'input_depth': depth, 'input_scatter': scatter},
      samplers: {
        'input_depth': depthAndShadowSampler,
        // The composite does its own filtering.
        'input_scatter': depthAndShadowSampler,
      },
      uniforms: {'GodRaysCompositeInfo': ByteData.sublistView(size)},
    );
  }

  /// Packs the `GodRaysSpotInfo` block: each spot's light table row, its
  /// scattering, then the spot count and the steps each takes.
  @visibleForTesting
  static ByteData packSpots(List<VolumetricSpot> spots, int stepCount) {
    final f = Float32List(12);
    final count = spots.length < kMaxVolumetricSpots
        ? spots.length
        : kMaxVolumetricSpots;
    for (var i = 0; i < count; i++) {
      f[i] = spots[i].row.toDouble();
      f[4 + i] = spots[i].scattering;
    }
    f[8] = count.toDouble();
    f[9] = (stepCount ~/ 2).clamp(1, 32).toDouble();
    return ByteData.sublistView(f);
  }

  ByteData _packSettings() {
    final steps = settings.stepCount.clamp(1, 64).toDouble();
    final g = settings.anisotropy.clamp(-0.95, 0.95);
    final f = Float32List(12)
      ..[0] = settings.intensity
      ..[1] = settings.density
      ..[2] = g
      ..[3] = steps
      ..[4] = settings.maxDistance
      ..[5] = settings.jitter
      ..[8] = settings.color.x
      ..[9] = settings.color.y
      ..[10] = settings.color.z;
    return ByteData.sublistView(f);
  }
}
