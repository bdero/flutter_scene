import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/components/beam_component.dart';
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
/// cut by its shadow and shaped by its cookie and light profile, and a
/// [PointLight] with one glows. A [BeamComponent] shows
/// as a thin line of light with a glow, drawn exactly with no march.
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
  double resolutionScale = 0.5;

  /// Dither applied to the ray start (in steps) to trade banding for fine
  /// noise. `0` disables it.
  double jitter = 1.0;

  /// The shaft color. This is used directly (not the light's direct radiance),
  /// so shafts show even for a shadow-only sun whose direct intensity is zero;
  /// tint it to match the sun. White by default.
  Vector3 color = Vector3(1.0, 1.0, 1.0);
}

/// How many straight stretches of beam the god rays draw in one frame, over
/// every [BeamComponent] in the scene.
// TODO(beam-tiles): bin the stretches by screen tile, or draw each as its
// own quad, so a pixel only pays for the beams near it.
const int kMaxBeamSegments = 64;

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

  /// The scene's beams, set by the scene before the pass runs.
  List<BeamComponent> beams = const [];

  // One texture for each frame that may still be in flight, so a frame the
  // GPU has not drawn yet never has its stretches overwritten.
  final List<gpu.Texture?> _segmentRing = List.filled(3, null);
  int _segmentCursor = 0;
  final Float32List _segmentData = Float32List(kMaxBeamSegments * 12);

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
        ? const <VolumetricLight>[]
        : punctualLighting.volumetricSpots;
    final points = lights == null
        ? const <VolumetricLight>[]
        : punctualLighting.volumetricPoints;
    final segmentCount = packBeamSegments(beams, _segmentData);
    if (shadowInfo == null &&
        spots.isEmpty &&
        points.isEmpty &&
        segmentCount == 0) {
      return;
    }
    final white = Material.getWhitePlaceholderTexture();
    // Beams alone need nothing marched, so the march takes a single step.
    final marched = shadowInfo != null || spots.isNotEmpty;
    // The camera's place in PostCameraInfo, after its projection and basis.
    final cameraInfo = context.cameraInfo;
    final eye = Vector3(
      cameraInfo.getFloat32(64, Endian.host),
      cameraInfo.getFloat32(68, Endian.host),
      cameraInfo.getFloat32(72, Endian.host),
    );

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
        'PostCameraInfo': cameraInfo,
        'PostShadowInfo': shadowInfo ?? _noSun,
        'GodRaysInfo': _packSettings(stepCount: marched ? null : 1),
        'GodRaysLightInfo': packLights(spots, points, settings.stepCount, eye),
      },
      frameInfo: true,
    );

    final info = Float32List(8)
      ..[0] = scatter.width.toDouble()
      ..[1] = scatter.height.toDouble()
      ..[2] = 1.0 / scatter.width
      ..[3] = 1.0 / scatter.height
      ..[4] = segmentCount.toDouble()
      ..[5] = settings.density
      ..[6] = settings.anisotropy.clamp(-0.95, 0.95)
      ..[7] = settings.intensity;
    context.applyShader(
      _composite,
      textures: {
        'input_depth': depth,
        'input_scatter': scatter,
        'beam_segments': segmentCount == 0 ? white : _uploadSegments(),
      },
      samplers: {
        'input_depth': depthAndShadowSampler,
        // The composite does its own filtering.
        'input_scatter': depthAndShadowSampler,
        'beam_segments': depthAndShadowSampler,
      },
      uniforms: {
        'PostCameraInfo': cameraInfo,
        'GodRaysCompositeInfo': ByteData.sublistView(info),
      },
      frameInfo: true,
    );
  }

  gpu.Texture _uploadSegments() {
    _segmentCursor = (_segmentCursor + 1) % _segmentRing.length;
    final texture = _segmentRing[_segmentCursor] ??= gpu.gpuContext
        .createTexture(
          gpu.StorageMode.hostVisible,
          3,
          kMaxBeamSegments,
          format: gpu.PixelFormat.r32g32b32a32Float,
        );
    texture.overwrite(ByteData.sublistView(_segmentData));
    return texture;
  }

  /// Packs the stretches of every enabled beam in [beams] into [into], three
  /// texels a row: the start with the core radius, the end with the glow
  /// radius, and the power with the glow strength. Returns how many it
  /// packed, at most [kMaxBeamSegments].
  @visibleForTesting
  static int packBeamSegments(List<BeamComponent> beams, Float32List into) {
    var count = 0;
    for (final beam in beams) {
      if (!beam.enabled || beam.intensity <= 0.0) continue;
      for (final segment in beam.segments) {
        if (count == kMaxBeamSegments) return count;
        final at = count * 12;
        into
          ..[at] = segment.start.x
          ..[at + 1] = segment.start.y
          ..[at + 2] = segment.start.z
          ..[at + 3] = beam.radius > 1e-5 ? beam.radius : 1e-5
          ..[at + 4] = segment.end.x
          ..[at + 5] = segment.end.y
          ..[at + 6] = segment.end.z
          ..[at + 7] = beam.glow > 0.0 ? beam.glowRadius : 0.0
          ..[at + 8] = segment.power.x
          ..[at + 9] = segment.power.y
          ..[at + 10] = segment.power.z
          ..[at + 11] = beam.glow;
        count++;
      }
    }
    return count;
  }

  /// Packs the `GodRaysLightInfo` block: the light table rows and scattering
  /// of the [kMaxVolumetricLights] spots nearest [eye], the same for the
  /// point lights, then the spot count, the steps each spot takes, and the
  /// point count.
  @visibleForTesting
  static ByteData packLights(
    List<VolumetricLight> spots,
    List<VolumetricLight> points,
    int stepCount,
    Vector3 eye,
  ) {
    final f = Float32List(20);
    final nearSpots = _nearest(spots, eye);
    final nearPoints = _nearest(points, eye);
    for (var i = 0; i < nearSpots.length; i++) {
      f[i] = nearSpots[i].row.toDouble();
      f[4 + i] = nearSpots[i].scattering;
    }
    for (var i = 0; i < nearPoints.length; i++) {
      f[8 + i] = nearPoints[i].row.toDouble();
      f[12 + i] = nearPoints[i].scattering;
    }
    f[16] = nearSpots.length.toDouble();
    f[17] = (stepCount ~/ 2).clamp(1, 32).toDouble();
    f[18] = nearPoints.length.toDouble();
    return ByteData.sublistView(f);
  }

  // The [kMaxVolumetricLights] of [lights] whose lit volume comes nearest
  // [eye], in their scene order when all of them fit.
  static List<VolumetricLight> _nearest(
    List<VolumetricLight> lights,
    Vector3 eye,
  ) {
    if (lights.length <= kMaxVolumetricLights) return lights;
    double gap(VolumetricLight light) =>
        light.position.distanceTo(eye) - light.range;
    return (lights.toList()..sort((a, b) => gap(a).compareTo(gap(b)))).sublist(
      0,
      kMaxVolumetricLights,
    );
  }

  ByteData _packSettings({int? stepCount}) {
    final steps = (stepCount ?? settings.stepCount).clamp(1, 64).toDouble();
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
