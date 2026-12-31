import 'dart:math' as math;

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/render/projection_params.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/fog.dart';
import 'package:scene3d/src/generated_assets/lighting_features.dart';
import 'package:scene3d/src/light_profile.dart';
import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/material/shader_features.dart';
import 'package:scene3d/src/render/irradiance_field.dart';
import 'package:scene3d/src/render/shadow_atlas_layout.dart';
import 'package:scene3d/src/shader_variants/exact_variants.dart';
import 'package:scene3d/src/shaders.dart' show compiledOutLightingFeatures;
import 'package:scene3d/src/render/punctual_lights.dart' show FroxelLighting;

/// Which faces of a shadow caster are rendered into the shadow map (the
/// others are culled). Trades the two shadow-map failure modes (self-shadow
/// acne vs peter-panning) against each other.
/// {@category Lighting and environment}
enum ShadowCasterFaces {
  /// Render the light-facing (front) faces; cull back faces. The
  /// general-purpose default. Self-shadow acne on lit surfaces is held off by
  /// the depth and normal bias, which is hard to tune at grazing light angles.
  front,

  /// Render the faces pointing away from the light (back faces); cull front
  /// faces ("second-depth" shadow mapping). For solid, watertight geometry
  /// this removes self-shadow acne on lit surfaces, since the recorded depth
  /// is the far side of the body. The tradeoff is peter-panning (a shadow can
  /// detach from a thin caster); on thick bodies the offset hides inside the
  /// solid, so this is a good fit for blocky/voxel worlds.
  back,

  /// Render both faces (no culling). Records the nearest face, like [front]
  /// for closed geometry, but also captures one-sided or open meshes.
  both,
}

/// How a node's meshes participate in shadow casting, set through
/// `Node.shadowCastingMode`.
///
/// Independent of whether the meshes are visible in the color image, except
/// for [shadowsOnly], which is defined as the combination of the two.
/// {@category Lighting and environment}
enum ShadowCastingMode {
  /// The meshes never render into any shadow map. They still draw normally,
  /// so they are lit but throw no shadow. Use for geometry whose shadow is
  /// noise (foliage cards, decals, effects) or already baked into the scene.
  off,

  /// The meshes cast shadows from the faces the light sees, respecting each
  /// material's own culling: a double-sided material casts from both faces.
  /// The default.
  on,

  /// The meshes cast from every face, ignoring material culling. Fixes light
  /// leaking through single-sided geometry (a wall or ground plane modelled
  /// as one-sided), at the cost of rendering both faces into the map.
  doubleSided,

  /// The meshes render into shadow maps but never into the color image, so
  /// they throw a shadow while staying invisible. Use for an off-screen or
  /// stand-in occluder: a cheap proxy casting in place of an expensive mesh,
  /// or geometry outside the frame that must still darken what is in it.
  shadowsOnly,
}

/// The sampling pattern used for directional shadow filtering.
/// {@category Lighting and environment}
enum DirectionalShadowFilter {
  /// A screen-space rotated Poisson disk that hides the regular texel grid.
  rotatedPoisson,

  /// A deterministic 17-tap grid with stable, visibly stepped texel edges.
  /// This avoids the per-fragment rotation used by [rotatedPoisson].
  fixedPcf,

  /// Percentage-closer soft shadows. A blocker search widens the penumbra
  /// with the caster's distance from the receiver, so shadows sharpen at
  /// contact and soften with reach, scaled by
  /// [DirectionalLight.angularRadius] and capped by
  /// [DirectionalLight.shadowSoftness]. Costs 9 extra shadow-map taps.
  pcss,

  /// A smooth, non-dithered 4-tap bilinear PCF grid. Reads 4 adjacent texels
  /// per tap and interpolates depth tests continuously, giving smooth analog
  /// penumbras without noise or stepping within a 16-sample texture budget.
  bilinearPcf,

  /// Variance Shadow Maps (Donnelly and Lauritzen 2006). Converts depth tiles
  /// to filtered `(mean, mean^2)` moment maps and evaluates Chebyshev's upper
  /// bound with light-bleeding reduction
  /// ([DirectionalLight.shadowLightBleedReduction]), producing smooth,
  /// prefilterable soft shadows with a single moment lookup per fragment.
  vsm,
}

/// Controls when a shadow-casting light re-renders its shadow map tiles.
/// {@category Lighting and environment}
enum ShadowRefreshMode {
  /// Re-render shadow tiles every frame (the default).
  everyFrame,

  /// Render once into cached tiles, then reuse them until the light's
  /// `invalidateShadow()` is called, the light moves or turns, or its shadow
  /// resolution or parameters change. Dynamic casters freeze with the tiles,
  /// and a directional light's cascade coverage stays put until a refresh.
  /// Ideal for static architectural lighting.
  onDemand,
}

/// Built-in procedural gobo/cookie pattern projected by a [SpotLight] or
/// [ProjectorLight] with zero extra texture samplers.
/// {@category Lighting and environment}
enum SpotCookiePattern {
  /// No cookie modulation (plain circular cone).
  none,

  /// Regular grid of square bars (window mullions or stage grate).
  grid,

  /// Parallel venetian-blind slats.
  blinds,

  /// Concentric radial light rings.
  radialRings,

  /// Four-pane architectural window frame.
  window,
}

/// A two-tone ambient light blending a sky color from above and a ground color
/// from below by surface normal cosine:
/// `(sky + ground) / 2 + (sky - ground) / 2 * dot(N, direction)`.
///
/// Folded into the scene's L0/L1 diffuse spherical harmonics on the CPU, so it
/// reproduces the exact Lambertian diffuse integral with no extra fragment
/// shader cost, no extra uniforms, and no extra samplers. Specular reflections
/// still come from `Scene.environment`.
/// {@category Lighting and environment}
class HemisphereLight {
  /// Creates a hemisphere light with linear [skyColor], [groundColor],
  /// [intensity], and skyward [direction] (default `+Y`).
  HemisphereLight({
    Vector3? skyColor,
    Vector3? groundColor,
    this.intensity = 1.0,
    Vector3? direction,
  }) : skyColor = skyColor ?? Vector3(1.0, 1.0, 1.0),
       groundColor = groundColor ?? Vector3(0.2, 0.2, 0.2),
       direction = direction ?? Vector3(0.0, 1.0, 0.0);

  /// Linear RGB radiance from the sky hemisphere (`+direction`). Flutter
  /// colors are sRGB; set one with [setSkyColor].
  Vector3 skyColor;

  /// Linear RGB radiance from the ground hemisphere (`-direction`). Flutter
  /// colors are sRGB; set one with [setGroundColor].
  Vector3 groundColor;

  /// Scalar multiplier applied to both [skyColor] and [groundColor].
  double intensity;

  /// Skyward axis in world space (need not be unit length; defaults to `+Y`).
  Vector3 direction;

  /// Sets [skyColor] from an sRGB Flutter [Rgba].
  void setSkyColor(Rgba value) => skyColor = value.toLinearRgb();

  /// Sets [groundColor] from an sRGB Flutter [Rgba].
  void setGroundColor(Rgba value) => groundColor = value.toLinearRgb();

  /// Evaluates the exact linear Lambertian diffuse radiance `E(N) / pi` for
  /// surface normal [normal].
  Vector3 evaluate(Vector3 normal, {Vector3? directionOverride}) {
    if (intensity <= 0.0) return Vector3.zero();
    final n = normal.normalized();
    final rawDir = directionOverride ?? direction;
    final up = rawDir.length2 > 1e-12
        ? rawDir.normalized()
        : Vector3(0.0, 1.0, 0.0);
    final t = (n.dot(up) * 0.5 + 0.5).clamp(0.0, 1.0);
    return (groundColor * (1.0 - t) + skyColor * t) * intensity;
  }

  /// Exact L0 and L1 diffuse spherical-harmonic coefficients `[c0, c1, c2, c3]`
  /// matching `EvaluateDiffuseSH` (`c0` constant, `c1` Y, `c2` Z, `c3` X).
  ///
  /// When [environmentTransform] is supplied, the sky axis is rotated into the
  /// environment frame so `EvaluateDiffuseSH(envTransform * normal)` produces
  /// the exact world-space cosine blend.
  List<Vector3> toSphericalHarmonics({
    Vector3? directionOverride,
    Matrix3? environmentTransform,
  }) {
    if (intensity <= 0.0) {
      return <Vector3>[
        Vector3.zero(),
        Vector3.zero(),
        Vector3.zero(),
        Vector3.zero(),
      ];
    }
    const sh0 = 0.28209479177387814;
    const sh1 = 0.4886025119029199;
    final rawDir = directionOverride ?? direction;
    var up = rawDir.length2 > 1e-12
        ? rawDir.normalized()
        : Vector3(0.0, 1.0, 0.0);
    if (environmentTransform != null) {
      up = (environmentTransform * up) as Vector3;
      if (up.length2 > 1e-12) up.normalize();
    }
    final avg = (skyColor + groundColor) * (0.5 * intensity);
    final diff = (skyColor - groundColor) * (0.5 * intensity);
    return <Vector3>[
      avg / sh0,
      diff * (up.y / sh1),
      diff * (up.z / sh1),
      diff * (up.x / sh1),
    ];
  }
}

/// An infinitely-distant light source (e.g. the sun) that illuminates
/// the whole scene from a single direction.
///
/// Attach one to a [Scene] via [Scene.directionalLight]; leaving it null
/// gives image-based lighting only (the historical behavior). The
/// analytic contribution is layered on top of the IBL ambient term. The
/// shader normalizes [direction], so it need not be unit length.
///
/// When [castsShadow] is true the renderer adds a depth-only shadow
/// pass. Shadows are cascaded: the camera view is split into
/// [shadowCascadeCount] depth ranges out to [shadowMaxDistance], each
/// fit with its own shadow map so near geometry stays crisp over a long
/// view distance. [firstCascadeFarBound] pins where the first of them
/// ends and [cascadeOverlap] cross-fades the hand-off between them. The
/// penumbra is a soft Poisson-disk PCF kernel of
/// radius [shadowSoftness], and shadowing fades back to lit at the far
/// edge over [shadowFadeRange]. Cascaded shadows require the scene to
/// render with a perspective projection.
/// {@category Lighting and environment}
class DirectionalLight {
  /// Default world-space travel direction for scene-level lights.
  static Vector3 get defaultDirection => Vector3(-0.3, -1.0, -0.2);

  /// Creates a [DirectionalLight].
  ///
  /// [direction] is the direction the light travels in world space (from
  /// the light toward the scene). [color] is the light's linear RGB;
  /// [intensity] scales it.
  DirectionalLight({
    Vector3? direction,
    Vector3? color,
    this.intensity = 3.0,
    this.priority = 0,
    this.castsShadow = false,
    this.shadowStrength = 1.0,
    this.cacheStaticShadows = true,
    this.shadowFadeRange = 2.0,
    this.shadowSoftness = 0.08,
    this.shadowCascadeCount = 4,
    this.shadowMaxDistance = 150.0,
    this.shadowCascadeSplitLambda = 0.6,
    this.firstCascadeFarBound,
    this.cascadeOverlap = 0.0,
    this.shadowMapResolution = 1024,
    this.shadowDepthBias = 0.02,
    this.shadowNormalBias = 0.02,
    this.shadowAmbientStrength = 0.0,
    this.shadowFilter = DirectionalShadowFilter.rotatedPoisson,
    this.shadowRefreshMode = ShadowRefreshMode.everyFrame,
    this.shadowLightBleedReduction = 0.2,
    this.shadowCasterFaces = ShadowCasterFaces.front,
    this.contactShadows = false,
    this.contactShadowDistance = 0.3,
    this.angularRadius = 0.005,
    this.cloudShadowStrength = 0.0,
    this.cloudShadowScale = 0.05,
    Vector2? cloudShadowOffset,
    this.cloudShadowCoverage = 0.5,
    this.cloudShadowSharpness = 0.35,
    this.channelMask = 0xFF,
    this.shadowCasterChannelMask = 0xFF,
  }) : direction = direction ?? defaultDirection,
       color = color ?? Vector3(1.0, 1.0, 1.0),
       cloudShadowOffset = cloudShadowOffset ?? Vector2.zero();

  /// The direction the light travels, in world space (from the light
  /// toward the scene). Need not be unit length.
  ///
  /// This aims the scene-level [Scene.directionalLight] convenience. The
  /// default [DirectionalLightComponent] ignores it and uses its node's local
  /// -Z axis. Use [DirectionalLightComponent.aimed] for another local axis.
  Vector3 direction;

  /// Linear RGB color of the light. Flutter colors are sRGB; set one with
  /// [setColor].
  Vector3 color;

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB. The color
  /// sets hue only; brightness comes from [intensity].
  void setColor(Rgba value) => color = value.toLinearRgb();

  /// Scalar multiplier applied to [color].
  double intensity;

  /// Selects the primary directional light when a render feature supports
  /// only one, such as cascaded shadows. Higher values win. Equal priorities
  /// fall back to the strongest light.
  ///
  /// Additional directional lights still contribute direct lighting.
  int priority;

  /// Whether this light casts shadows (adds a shadow-map pass).
  ///
  /// [intensity] never pauses them, so a zero-intensity sun still renders its
  /// cascades. Set [shadowStrength] to `0` to pause them while keeping the
  /// static shadow cache, or this to false to drop the cache too.
  bool castsShadow;

  /// How strongly the cast shadow darkens receivers, from `0.0` to `1.0`
  /// (clamped). Fades every reader of the sun's shadow toward lit together:
  /// lit surfaces, [shadowAmbientStrength], shadow catchers, and god rays.
  ///
  /// At `0` the cascades are not rendered and custom passes see no
  /// directional shadow, as with [castsShadow] false, but the static shadow
  /// cache and the shadowed shader variants are kept, so fading back in costs
  /// no rebuild or compile. Ease this, not [intensity], to fade shadows out.
  /// {@category Lighting and environment}
  double shadowStrength;

  /// Whether nodes marked `shadowStatic` are cached across frames.
  ///
  /// Disable this for a light whose direction changes every frame. Rebuilding
  /// and replaying cached tiles would add work compared with rendering all
  /// casters directly into the frame atlas. A light that turns in small,
  /// occasional steps (a stepped sun) can keep it on; each step refreshes the
  /// cached cascades one per frame, so far cascades lag the turn briefly.
  bool cacheStaticShadows;

  /// World-space width over which shadowing fades back to lit before the
  /// shadow distance, so its limit is soft rather than a hard cutoff. The
  /// fade is at least a tenth of [shadowMaxDistance] deep, and the far
  /// cascade's tile edge fades over this width too.
  double shadowFadeRange;

  /// World-space radius of the shadow penumbra. Larger values give a
  /// softer shadow edge; `0` gives a hard edge. Sampled by a rotated
  /// Poisson-disk PCF kernel.
  double shadowSoftness;

  /// Number of shadow cascades, clamped to 1 through 4. More cascades
  /// keep shadows crisp over a longer view distance, each at the cost
  /// of one more depth pass. Used by [computeCascades].
  int shadowCascadeCount;

  /// View distance, in world units, out to which [computeCascades]
  /// spreads the shadow cascades. Shadows fade out approaching it (see
  /// [shadowFadeRange]) and surfaces beyond it are unshadowed.
  double shadowMaxDistance;

  /// Blends the cascade split spacing between logarithmic (`1.0`) and
  /// uniform (`0.0`). Higher values give the near cascades
  /// proportionally more resolution. Used by [computeCascades].
  double shadowCascadeSplitLambda;

  // TODO(fscene): expose these two through DirectionalLightCodec; the pinned
  // bound needs a nullable number field, which the codecs have no shape for.
  /// View distance, in world units, at which the first cascade ends. `null`
  /// (the default) lets [shadowCascadeSplitLambda] place it.
  ///
  /// Pin it to hold a known resolution over the near field, for example the
  /// reach of a third-person camera, and let the rest of the range spread
  /// across the remaining cascades under the usual split scheme. A pin below
  /// the camera near plane is lifted just above it so cascade 0 keeps
  /// thickness; a pin at or past [shadowMaxDistance] is ignored and the
  /// automatic scheme runs, since it would collapse every later cascade onto
  /// the far bound. Also ignored when there is only one cascade (it already
  /// ends at [shadowMaxDistance]). Automatic bounding-sphere fitting and
  /// texel snapping still apply.
  /// {@category Lighting and environment}
  double? firstCascadeFarBound;

  /// Fraction of each cascade's shadow tile, measured inward from its edge,
  /// over which it cross-fades into the next cascade, from `0.0` to `1.0`.
  ///
  /// `0.0` (the default) hands off hard, so a fragment takes the first cascade
  /// whose tile contains it and the resolution change can read as a seam.
  /// Larger values soften that seam; each cascade also widens past its split by
  /// the same fraction of its span, so the blend band is genuinely covered by
  /// both. `1.0` blends from the tile center outward. Fragments inside the band
  /// cost a second cascade lookup.
  /// {@category Lighting and environment}
  double cascadeOverlap;

  /// Pixel resolution of the (square) shadow map. With cascades this is
  /// the resolution of each cascade's tile.
  int shadowMapResolution;

  /// World-space depth bias subtracted from the receiver before the
  /// shadow test. Converted into each cascade's clip-space depth range,
  /// so a caster's shadow appears at the same world-height threshold in
  /// every cascade rather than fading out in the coarser far ones.
  double shadowDepthBias;

  /// World-space offset along the surface normal applied to the receiver
  /// before the shadow lookup ("normal-offset shadows"). Flutter GPU has
  /// no slope-scaled depth-bias rasterizer state, so this carries the
  /// load of acne removal on grazing surfaces.
  double shadowNormalBias;

  /// How much the cast shadow also darkens the image-based-lighting ambient,
  /// from `0.0` to `1.0`.
  ///
  /// Physically the analytic light is additive over the IBL ambient, so a
  /// shadow only removes the direct sun and leaves the ambient (sky) fully
  /// lighting the shadowed area. That is correct when the IBL excludes the
  /// sun, but a sky-baked environment already contains the sun's energy, so
  /// the ambient alone reads as fully lit. This control multiplies the ambient
  /// by `mix(1.0, shadow, shadowAmbientStrength)`, so `0.0` leaves the ambient
  /// untouched (the physical default) and `1.0` lets the shadow darken the
  /// ambient as much as the direct light. A non-physical artistic control for
  /// sky-lit scenes that want shadows to read as shadows.
  double shadowAmbientStrength;

  /// The percentage-closer filtering pattern used to sample the shadow map.
  DirectionalShadowFilter shadowFilter;

  /// The filter the cascades draw with: [shadowFilter], unless this build
  /// compiled its sampling out of the lit shaders (see
  /// [effectiveDirectionalShadowFilter]).
  @internal
  DirectionalShadowFilter get effectiveShadowFilter =>
      effectiveDirectionalShadowFilter(
        shadowFilter,
        compiledOutLightingFeatures,
      );

  /// Controls whether cascade tiles refresh every frame or only on demand.
  ShadowRefreshMode shadowRefreshMode;

  int _shadowRevision = 0;

  /// Monotonic revision bumped by [invalidateShadow].
  @internal
  int get shadowRevision => _shadowRevision;

  /// Marks this light's cached shadow tiles stale so they re-render on the
  /// next frame when [shadowRefreshMode] is [ShadowRefreshMode.onDemand].
  void invalidateShadow() {
    _shadowRevision++;
  }

  /// Light-bleeding reduction cutoff (`0.0..0.95`) for
  /// [DirectionalShadowFilter.vsm]. Higher values suppress penumbra light
  /// leaks across overlapping casters at the cost of slightly darker edges.
  double shadowLightBleedReduction;

  // TODO(light-cookie-texture): expose a custom cloud shadow texture once a
  // sampler slot is budgeted under the 15-sampler cap.

  /// Strength of world-projected directional cloud shadows (`0.0` off, `1.0`
  /// full cloud darkening). Zero by default (zero shader cost when off).
  double cloudShadowStrength;

  /// World-space frequency scale of the projected cloud shadow pattern.
  double cloudShadowScale;

  /// Noise-space XZ scroll offset applied after [cloudShadowScale] for
  /// animating drifting cloud shadows.
  Vector2 cloudShadowOffset;

  /// Cloud cover density (`0.0` clear sky, `1.0` overcast) for the procedural
  /// cloud shadow mask.
  double cloudShadowCoverage;

  /// Edge softness (`0.05..0.95`) of the procedural cloud shadow transition.
  double cloudShadowSharpness;

  /// Marches the camera depth buffer toward the light for small-scale
  /// contact shadowing that shadow-map resolution and bias miss. Runs on the
  /// screen-space occlusion chain (enabling this adds those passes even with
  /// ambient occlusion off) and needs a perspective camera. Applies whether
  /// or not [castsShadow] is set.
  bool contactShadows;

  /// How far the contact-shadow march reaches, in world units. Short
  /// distances keep the effect to tight contacts; long ones read as a cheap
  /// shadow substitute but show screen-space artifacts sooner.
  double contactShadowDistance;

  /// The light's angular radius in radians, driving how quickly
  /// [DirectionalShadowFilter.pcss] penumbras widen with caster distance.
  /// The default is close to the physical sun; larger values read as an
  /// overcast or stylized key light.
  double angularRadius;

  /// Which faces are rendered into the shadow map. Defaults to
  /// [ShadowCasterFaces.front]; use [ShadowCasterFaces.back] for solid,
  /// watertight geometry (e.g. voxel terrain) to remove grazing-angle
  /// self-shadow acne.
  ShadowCasterFaces shadowCasterFaces;

  // TODO(fscene): expose the channel masks through the light codecs, so an
  // authored scene can carry them.
  /// The light channels this light illuminates, an 8-bit mask (default
  /// `0xFF`, every channel). A node receives this light only when
  /// `channelMask & node.lightChannelMask` is nonzero, so a zero mask on
  /// either side never intersects and the light is skipped. Channels do not
  /// affect image-based (environment) lighting, which every node receives.
  ///
  /// Deliberately independent of [shadowCasterChannelMask], which selects what
  /// renders into the shadow map. A node can be lit without casting, or cast
  /// without being lit.
  /// {@category Lighting and environment}
  int channelMask;

  /// The light channels whose nodes render into this light's shadow map, an
  /// 8-bit mask (default `0xFF`, every channel). A node casts only when
  /// `shadowCasterChannelMask & node.lightChannelMask` is nonzero. Narrow it
  /// to keep bulky scenery out of the cascades without changing what the light
  /// illuminates.
  ///
  /// Deliberately independent of [channelMask], which selects what this light
  /// illuminates.
  /// {@category Lighting and environment}
  int shadowCasterChannelMask;

  /// Builds the [shadowCascadeCount] shadow cascades that cover
  /// [camera]'s view out to [shadowMaxDistance], for a render target of
  /// the given [aspectRatio]. Returned near-to-far.
  ///
  /// Each cascade fits a bounding sphere to its slice of the camera
  /// frustum, so the cascade's projection size stays constant as the
  /// camera rotates; the projection is then texel-snapped so shadow
  /// edges do not shimmer.
  ///
  /// An orthographic camera's slices are boxes of constant cross-section, so
  /// its splits are uniform from the near plane (the logarithmic blend exists
  /// to follow perspective's shrinking texel footprint).
  ///
  /// [worldDirection] is the light's world-space travel direction. When
  /// omitted it falls back to [direction] (the light's own field), which
  /// is correct for a light placed without a node transform.
  List<ShadowCascade> computeCascades(
    Camera camera,
    double aspectRatio, [
    Vector3? worldDirection,
  ]) {
    // The unit-height view carries the aspect ratio; a projection the renderer
    // bound to its view ignores it.
    final projection = ProjectionParams.of(
      camera.projection,
      Size2D(aspectRatio, 1.0),
    );
    final orthographic = projection.orthographic;
    final count = shadowCascadeCount.clamp(1, 4);
    final near = projection.near;
    final far = orthographic
        ? math.min(shadowMaxDistance, projection.far)
        : shadowMaxDistance;
    final lambda = orthographic ? 0.0 : shadowCascadeSplitLambda;

    // Practical split scheme: a blend of logarithmic and uniform
    // spacing, so the near cascades get proportionally more resolution. A
    // pinned first bound takes the first split and the same scheme spreads the
    // rest from there; a single cascade has no rest, so it keeps far.
    // A pin at or past shadowMaxDistance leaves no range for the remaining
    // cascades (every later split collapses onto far), so it falls back to
    // the automatic scheme; the lower clamp stays strictly above the near
    // plane so cascade 0 keeps thickness.
    final bound = firstCascadeFarBound;
    final pinned = bound != null && count > 1 && bound < far && far > near
        ? math.max(bound, near + (far - near) * 1e-3)
        : null;
    final splits = <double>[near];
    if (pinned != null) splits.add(pinned);
    final splitNear = pinned ?? near;
    final splitCount = pinned != null ? count - 1 : count;
    for (var i = 1; i <= splitCount; i++) {
      final ratio = i / splitCount;
      final uniformSplit = splitNear + (far - splitNear) * ratio;
      if (lambda == 0.0) {
        splits.add(uniformSplit);
        continue;
      }
      final logSplit = splitNear * math.pow(far / splitNear, ratio);
      splits.add(lambda * logSplit + (1.0 - lambda) * uniformSplit);
    }

    // Camera basis and the projection's lateral extents (half-fov tangents,
    // or half sizes when orthographic).
    final forward = camera.forward;
    final right = forward.cross(camera.up)..normalize();
    final up = right.cross(forward)..normalize();
    final tanRadius2 =
        projection.scaleX * projection.scaleX +
        projection.scaleY * projection.scaleY;
    // Where the orthographic volume's axis sits off the eye (an offset
    // projection shifts it across the view plane).
    final lateralCenter =
        right * (-projection.offsetX * projection.scaleX) +
        up * (-projection.offsetY * projection.scaleY);

    final effectiveDirection = worldDirection ?? direction;
    final lightLength = effectiveDirection.length;
    final lightDir = lightLength == 0.0
        ? Vector3(0.0, -1.0, 0.0)
        : effectiveDirection * (1.0 / lightLength);

    final overlap = cascadeOverlap.clamp(0.0, 1.0);

    final cascades = <ShadowCascade>[];
    for (var c = 0; c < count; c++) {
      // The smallest stable sphere enclosing both rectangular end planes has
      // its center on the view axis. Equalize the near/far corner distances,
      // unless that point lies beyond the far plane, where the far rectangle's
      // own circumcircle is the minimum. This keeps the rotation-invariant
      // cascade fit while wasting less shadow-map area than a midpoint sphere.
      final sliceNear = splits[c];
      // Overlap fits a cascade past its split so it and its successor both
      // cover the band the shader cross-fades over. The last cascade has no
      // successor, so it keeps its bound.
      final sliceFar = overlap > 0.0 && c < count - 1
          ? splits[c + 1] + (splits[c + 1] - sliceNear) * overlap
          : splits[c + 1];
      final position = camera.position;
      final Vector3 center;
      final double radius;
      if (orthographic) {
        // A box slice: its bounding sphere sits at the box center.
        final centerDepth = (sliceNear + sliceFar) * 0.5;
        final halfLength = (sliceFar - sliceNear) * 0.5;
        center = position + forward * centerDepth + lateralCenter;
        radius = math.sqrt(tanRadius2 + halfLength * halfLength);
      } else {
        final centerDepth = math.min(
          sliceFar,
          (sliceNear + sliceFar) * (1.0 + tanRadius2) * 0.5,
        );
        center = Vector3(
          position.x + forward.x * centerDepth,
          position.y + forward.y * centerDepth,
          position.z + forward.z * centerDepth,
        );
        final nearRadius2 =
            (centerDepth - sliceNear) * (centerDepth - sliceNear) +
            sliceNear * sliceNear * tanRadius2;
        final farRadius2 =
            (sliceFar - centerDepth) * (sliceFar - centerDepth) +
            sliceFar * sliceFar * tanRadius2;
        radius = math.sqrt(math.max(nearRadius2, farRadius2));
      }

      cascades.add(
        ShadowCascade(
          lightSpaceMatrix: _cascadeLightSpaceMatrix(lightDir, center, radius),
          splitDistance: splits[c + 1],
          boxSize: radius * 2.0,
          center: center,
          radius: radius,
        ),
      );
    }
    return cascades;
  }

  // How far toward the sun (in sphere radii) a cascade's light-space box
  // reaches, plus a small forward margin past the slice. The reach must be
  // generous because at grazing sun angles the occluder that shadows a receiver
  // can be far toward the sun (long shadows); too short a reach drops those
  // occluders from the map and the shadow goes missing (lit bands, one per
  // cascade). The depth range is decoupled from the perpendicular box, so reach
  // costs no shadow-map resolution; the fp32 atlas keeps depth precise over the
  // wide range. Their sum over 2 is the depthRange / boxSize ratio that
  // material_lighting.glsl's depth-bias normalization (`... / (7.0 * box)`)
  // must match: (12 + 2) / 2 = 7.
  static const double _casterReachRadii = 12.0;
  static const double _forwardMarginRadii = 2.0;

  /// The world -> light-clip matrix for a cascade covering the sphere
  /// ([center], [radius]); see [_cascadeLightSpaceMatrix]. The shadow cache
  /// uses this to rebuild a cascade's matrix with a slack-enlarged radius.
  @internal
  Matrix4 cascadeLightSpaceMatrix(
    Vector3 lightDir,
    Vector3 center,
    double radius,
  ) => _cascadeLightSpaceMatrix(lightDir, center, radius);

  // The world -> light-clip matrix for a cascade whose frustum slice is
  // bounded by a sphere ([sphereCenter], [sphereRadius]). The orthographic box
  // is the sphere's bounding square in the perpendicular plane, with a depth
  // range extended far toward the sun (see [_casterReachRadii]), and
  // texel-snapped against the world origin.
  Matrix4 _cascadeLightSpaceMatrix(
    Vector3 lightDir,
    Vector3 sphereCenter,
    double sphereRadius,
  ) {
    final fx = lightDir.x;
    final fy = lightDir.y;
    final fz = lightDir.z;
    final useZUp = fy.abs() > 0.99;
    final rx0 = useZUp ? fy : -fz;
    final ry0 = useZUp ? -fx : 0.0;
    final rz0 = useZUp ? 0.0 : fx;
    final inverseRightLength =
        1.0 / math.sqrt(rx0 * rx0 + ry0 * ry0 + rz0 * rz0);
    final rx = rx0 * inverseRightLength;
    final ry = ry0 * inverseRightLength;
    final rz = rz0 * inverseRightLength;
    final ux = ry * fz - rz * fy;
    final uy = rz * fx - rx * fz;
    final uz = rx * fy - ry * fx;

    final inverseRadius = 1.0 / sphereRadius;
    final inverseDepth =
        inverseRadius / (_casterReachRadii + _forwardMarginRadii);
    var tx =
        -(rx * sphereCenter.x + ry * sphereCenter.y + rz * sphereCenter.z) *
        inverseRadius;
    var ty =
        -(ux * sphereCenter.x + uy * sphereCenter.y + uz * sphereCenter.z) *
        inverseRadius;
    final tz =
        (-(fx * sphereCenter.x + fy * sphereCenter.y + fz * sphereCenter.z) +
            sphereRadius * _casterReachRadii) *
        inverseDepth;

    // Texel-snap against the world origin so the cascade's texel grid
    // is stable as the camera (and so the cascade) moves.
    final resolution = shadowMapResolution.toDouble();
    final texelX = (tx * 0.5 + 0.5) * resolution;
    final texelY = (ty * 0.5 + 0.5) * resolution;
    final offsetX = (texelX.roundToDouble() - texelX) / resolution * 2.0;
    final offsetY = (texelY.roundToDouble() - texelY) / resolution * 2.0;
    tx += offsetX;
    ty += offsetY;
    return Matrix4(
      rx * inverseRadius,
      ux * inverseRadius,
      fx * inverseDepth,
      0.0, //
      ry * inverseRadius,
      uy * inverseRadius,
      fy * inverseDepth,
      0.0, //
      rz * inverseRadius,
      uz * inverseRadius,
      fz * inverseDepth,
      0.0, //
      tx,
      ty,
      tz,
      1.0, //
    );
  }

  static Matrix4 _lookAt(Vector3 position, Vector3 target, Vector3 up) {
    final forward = (target - position).normalized();
    final right = forward.cross(up).normalized();
    final newUp = right.cross(forward).normalized();
    return Matrix4(
      right.x,
      newUp.x,
      forward.x,
      0.0, //
      right.y,
      newUp.y,
      forward.y,
      0.0, //
      right.z,
      newUp.z,
      forward.z,
      0.0, //
      -right.dot(position),
      -newUp.dot(position),
      -forward.dot(position),
      1.0, //
    );
  }
}

/// A light that radiates from a single world-space point equally in every
/// direction, its influence falling off with distance.
///
/// Attach one to the scene by adding a `PointLightComponent` to a node; the
/// light's world position is the node's world-space translation, so moving
/// the node moves the light. The analytic contribution is layered on top of
/// the image-based-lighting ambient term, the same as [DirectionalLight].
///
/// When [castsShadow] is true and the scene's point-shadow budget has room,
/// the renderer renders six perspective depth faces around the light into the
/// shared shadow atlas and the light is occluded by geometry between it and
/// the surface.
/// {@category Lighting and environment}
class PointLight {
  /// Creates a [PointLight].
  ///
  /// [color] is the light's linear RGB; [intensity] scales it and is the
  /// radiance at unit distance (point lights fall off with the inverse
  /// square of distance, so useful values are often larger than a
  /// [DirectionalLight]'s). [range] is the world-space distance at which the
  /// influence reaches zero; `0` (the default) means infinite range (pure
  /// inverse-square falloff).
  PointLight({
    Vector3? color,
    this.intensity = 1.0,
    this.range = 0.0,
    this.falloffExponent = 2.0,
    this.radius = 0.0,
    this.castsShadow = false,
    this.cacheStaticShadows = true,
    this.shadowMapResolution = 512,
    this.shadowNear = 0.1,
    this.shadowDepthBias = 0.0,
    this.shadowNormalBias = 0.1,
    this.shadowSoftness = 1.0,
    this.shadowCasterFaces = ShadowCasterFaces.front,
    this.volumetricScattering = 0.0,
    this.channelMask = 0xFF,
    this.shadowCasterChannelMask = 0xFF,
    this.profile,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0);

  /// Linear RGB color of the light. Flutter colors are sRGB; set one with
  /// [setColor].
  Vector3 color;

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB. The color
  /// sets hue only; brightness comes from [intensity].
  void setColor(Rgba value) => color = value.toLinearRgb();

  /// Scalar multiplier applied to [color]; the radiance at unit distance.
  double intensity;

  /// How bright the light is in each direction, such as an IES file's. Null
  /// is a uniform point light.
  ///
  /// It is measured from the owning node's -Y, straight down for an unturned
  /// node, so turn the node to aim it. [intensity] scales it.
  LightProfile? profile;

  /// World-space distance at which the light's influence smoothly reaches
  /// zero. `0` means infinite range (pure inverse-square falloff, clamped
  /// near the source).
  double range;

  /// The distance-falloff exponent. `2` (the default) is the physical
  /// inverse square; lower values are an artistic control that lets the
  /// light reach further without blowing out its near field (a hero light
  /// touching distant scenery). `0` disables the distance falloff, leaving
  /// only the [range] window; negative values are clamped to `0`.
  double falloffExponent;

  /// World-space radius of the emitter (a bulb's size). Glossy reflections
  /// widen to the light's apparent size, so a near-mirror shows a small disc
  /// of bounded brightness instead of a point of unbounded radiance, and the
  /// inverse-square falloff stops growing inside it. `0` is a point source.
  double radius;

  /// How strongly this light glows in the air when `Scene.godRays` is on, a
  /// halo around the light worked out exactly with no ray march. `0` (the
  /// default) leaves it out. The glow passes through whatever stands between
  /// the light and the air, and a view draws the four such lights nearest
  /// its camera.
  // TODO(god-rays-point-shadows): cut the glow by the light's shadow.
  double volumetricScattering;

  /// Whether this light casts a shadow. When true, the renderer renders six
  /// perspective depth faces around the light if the scene's point-shadow
  /// budget has room (shadow-casting point lights are limited; the rest
  /// shade unshadowed). Six faces cost six depth passes, so this is the most
  /// expensive shadow type per light.
  bool castsShadow;

  /// Whether nodes marked `shadowStatic` are cached across frames.
  ///
  /// A moving light renders uncached and starts caching once it holds still
  /// for two frames. A scene or [range] with no `shadowStatic` casters
  /// allocates no tile.
  bool cacheStaticShadows;

  /// Pixel resolution of each (square) cube face. The faces render at this
  /// size unless the frame's shadows overflow the shared atlas, which halves
  /// every spot and point shadow until they fit.
  int shadowMapResolution;

  /// Near clip distance of each face's shadow frustum. Geometry closer to
  /// the light than this does not occlude.
  double shadowNear;

  /// Window-space depth bias subtracted from the receiver before the shadow
  /// test. Defaults to `0` for the same reason as [SpotLight.shadowDepthBias]
  /// (a constant bias misbehaves across a perspective depth range); the
  /// normal-offset bias below does the work instead.
  double shadowDepthBias;

  /// World-space offset along the surface normal applied to the receiver
  /// before the shadow lookup ("normal-offset shadows"). The main
  /// acne/peter-panning control; world-space, so very small scenes may want
  /// a smaller value.
  double shadowNormalBias;

  /// Radius of the soft-shadow PCF kernel, in shadow-map texels. `0` gives a
  /// hard edge.
  double shadowSoftness;

  /// Which faces are rendered into the shadow map. [ShadowCasterFaces.back]
  /// (second-depth) suits solid geometry; [ShadowCasterFaces.front] is the
  /// general default.
  ShadowCasterFaces shadowCasterFaces;

  // TODO(punctual-shadow-cache): expose shadowRefreshMode/invalidateShadow on
  // PointLight once punctual shadow tiles support cached on-demand reuse.

  /// The light channels this light illuminates, an 8-bit mask (default
  /// `0xFF`, every channel). A node receives this light only when
  /// `channelMask & node.lightChannelMask` is nonzero, so a zero mask on
  /// either side never intersects. Channels do not affect image-based
  /// (environment) lighting, which every node receives.
  ///
  /// Gates the lighting only; [shadowCasterChannelMask] selects what renders
  /// into this light's shadow faces.
  /// {@category Lighting and environment}
  int channelMask;

  /// The light channels whose nodes render into this light's shadow faces, an
  /// 8-bit mask (default `0xFF`, every channel). A node casts only when
  /// `shadowCasterChannelMask & node.lightChannelMask` is nonzero.
  ///
  /// Deliberately independent of [channelMask], the same way a spot's is.
  /// {@category Lighting and environment}
  int shadowCasterChannelMask;

  /// The far plane of the shadow faces: the light's [range], or a default
  /// reach when the range is infinite (mirrors [SpotLight]).
  double get shadowFar => range > 0.0 ? range : 100.0;

  /// The world -> clip matrix that renders face [face] (0..5, the +X, -X,
  /// +Y, -Y, +Z, -Z axes) of this light's shadow cube for a light at
  /// [worldPosition]. A 90 degree square frustum from [shadowNear] to
  /// [shadowFar]. The per-face basis must stay in lockstep with the
  /// dominant-axis face selection in material_shadow_sampling.glsl
  /// (SamplePointShadow), which reconstructs the same mapping analytically.
  Matrix4 pointShadowFaceViewProjection(Vector3 worldPosition, int face) {
    final right = _pointFaceRight[face];
    final up = _pointFaceUp[face];
    final forward = _pointFaceForward[face];
    final view = Matrix4(
      right.x,
      up.x,
      forward.x,
      0.0, //
      right.y,
      up.y,
      forward.y,
      0.0, //
      right.z,
      up.z,
      forward.z,
      0.0, //
      -right.dot(worldPosition),
      -up.dot(worldPosition),
      -forward.dot(worldPosition),
      1.0, //
    );
    final projection = PerspectiveProjection(
      fovRadiansY: math.pi / 2.0,
      near: shadowNear,
      far: shadowFar,
    ).getProjectionMatrix(1.0);
    return projection * view;
  }

  static final List<Vector3> _pointFaceForward = [
    Vector3(1, 0, 0), Vector3(-1, 0, 0), //
    Vector3(0, 1, 0), Vector3(0, -1, 0), //
    Vector3(0, 0, 1), Vector3(0, 0, -1), //
  ];
  static final List<Vector3> _pointFaceRight = [
    Vector3(0, 0, 1), Vector3(0, 0, -1), //
    Vector3(1, 0, 0), Vector3(-1, 0, 0), //
    Vector3(-1, 0, 0), Vector3(1, 0, 0), //
  ];
  static final List<Vector3> _pointFaceUp = [
    Vector3(0, 1, 0), Vector3(0, 1, 0), //
    Vector3(0, 0, 1), Vector3(0, 0, 1), //
    Vector3(0, 1, 0), Vector3(0, 1, 0), //
  ];
}

/// A rectangle that emits light from its face, shaded with linearly
/// transformed cosines so the highlight stretches and the falloff follows
/// the panel's true shape and area.
///
/// Attach one by adding a `RectAreaLightComponent` to a node. The rectangle
/// lies in the node's local XY plane, [width] along local X and [height]
/// along local Y, emitting along local -Z (matching the directional-light
/// aim convention). One-sided; the back face emits nothing. Area lights cast
/// no shadows.
/// {@category Lighting and environment}
class RectAreaLight {
  /// Creates a [RectAreaLight].
  RectAreaLight({
    Vector3? color,
    this.intensity = 1.0,
    this.width = 1.0,
    this.height = 1.0,
    this.range = 0.0,
    this.channelMask = 0xFF,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0);

  /// Linear RGB color of the light. Flutter colors are sRGB; set one with
  /// [setColor].
  Vector3 color;

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB. The color
  /// sets hue only; brightness comes from [intensity].
  void setColor(Rgba value) => color = value.toLinearRgb();

  /// Scalar multiplier applied to [color]; the emitted radiance of the
  /// panel's surface. The received light also grows with the panel's area.
  double intensity;

  /// The rectangle's world-space width along the node's local X axis
  /// (before node scale).
  double width;

  /// The rectangle's world-space height along the node's local Y axis
  /// (before node scale).
  double height;

  /// World-space distance from the panel's center at which its influence
  /// windows to zero. `0` means infinite range (the form factor's own
  /// inverse-square falloff still applies).
  double range;

  /// The light channels this panel illuminates, an 8-bit mask (default
  /// `0xFF`, every channel). A node receives this light only when
  /// `channelMask & node.lightChannelMask` is nonzero, so a zero mask on
  /// either side never intersects. Channels do not affect image-based
  /// (environment) lighting, which every node receives.
  /// {@category Lighting and environment}
  int channelMask;
}

/// A spherical area light emitting uniformly from a sphere of radius [radius].
///
/// Shaded analytically with Lagarde (2014) horizon-clipped solid-angle diffuse
/// and 12-segment spherical-cap linearly transformed cosine specular
/// integration, riding the shared punctual-light table and LTC LUT with no
/// extra texture samplers. Attach one through `SphereAreaLightComponent`.
/// {@category Lighting and environment}
class SphereAreaLight {
  /// Creates a [SphereAreaLight].
  SphereAreaLight({
    Vector3? color,
    this.intensity = 1.0,
    this.radius = 0.5,
    this.range = 0.0,
    this.channelMask = 0xFF,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0);

  /// Linear RGB color of the light. Flutter colors are sRGB; set one with
  /// [setColor].
  Vector3 color;

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB.
  void setColor(Rgba value) => color = value.toLinearRgb();

  /// Scalar multiplier applied to [color].
  double intensity;

  /// World-space radius of the glowing sphere (clamped positive in shading).
  double radius;

  /// World-space distance from the sphere center at which influence smoothly
  /// reaches zero (`0` for infinite range).
  double range;

  /// Light channel mask (default `0xFF`, every channel).
  int channelMask;
}

/// A linear cylindrical tube area light extending along the owning node's local
/// X axis with total segment length [length] and tube cross-section [radius].
///
/// Shaded analytically with linearly transformed cosines (Heitz et al. 2016)
/// cylindrical line integration for both diffuse and specular lobes, riding the
/// shared punctual-light table and LTC LUT with no extra texture samplers.
/// Attach one through `TubeAreaLightComponent`.
/// {@category Lighting and environment}
class TubeAreaLight {
  /// Creates a [TubeAreaLight].
  TubeAreaLight({
    Vector3? color,
    this.intensity = 1.0,
    this.length = 2.0,
    this.radius = 0.1,
    this.range = 0.0,
    this.channelMask = 0xFF,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0);

  /// Linear RGB color of the light. Flutter colors are sRGB; set one with
  /// [setColor].
  Vector3 color;

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB.
  void setColor(Rgba value) => color = value.toLinearRgb();

  /// Scalar multiplier applied to [color].
  double intensity;

  /// Total world-space length of the luminous segment along local X.
  double length;

  /// World-space tube radius around the segment.
  double radius;

  /// World-space distance from the tube midpoint at which influence smoothly
  /// reaches zero (`0` for infinite range).
  double range;

  /// Light channel mask (default `0xFF`, every channel).
  int channelMask;
}

/// A light that radiates from a world-space point within a cone, combining a
/// [PointLight]'s distance falloff with an angular falloff between an inner
/// and outer cone.
///
/// Attach one by adding a `SpotLightComponent` to a node; the light's world
/// position is the node's world translation and its aim is the node's
/// world-space rotation applied to [direction]. The analytic contribution is
/// layered on top of the image-based-lighting ambient term.
///
/// When [castsShadow] is true and the scene's spot-shadow budget has room, the
/// renderer renders the spot's cone into a perspective shadow map and the light
/// is occluded by geometry between it and the surface.
/// {@category Lighting and environment}
class SpotLight {
  /// Creates a [SpotLight].
  ///
  /// [direction] is the cone's aim in the owning node's local space (rotated
  /// to world by the node's transform). [innerConeAngle] and [outerConeAngle]
  /// are half-angles in radians: the cone is full brightness within
  /// [innerConeAngle] of the axis and falls to zero at [outerConeAngle].
  /// Both must satisfy `0 <= inner < outer < pi/2`.
  SpotLight({
    Vector3? color,
    this.intensity = 1.0,
    this.range = 0.0,
    this.falloffExponent = 2.0,
    this.radius = 0.0,
    Vector3? direction,
    this.innerConeAngle = 0.0,
    this.outerConeAngle = math.pi / 4.0,
    this.castsShadow = false,
    this.cacheStaticShadows = true,
    this.shadowMapResolution = 1024,
    this.shadowNear = 0.1,
    this.shadowDepthBias = 0.0,
    this.shadowNormalBias = 0.1,
    this.shadowSoftness = 1.0,
    this.shadowFieldOfView,
    this.shadowCasterFaces = ShadowCasterFaces.front,
    this.shadowRefreshMode = ShadowRefreshMode.everyFrame,
    this.cookiePattern = SpotCookiePattern.none,
    this.cookieScale = 1.0,
    this.cookieRotation = 0.0,
    this.cookieStrength = 1.0,
    this.volumetricScattering = 0.0,
    this.channelMask = 0xFF,
    this.shadowCasterChannelMask = 0xFF,
    this.profile,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0),
       direction = direction ?? Vector3(0.0, -1.0, 0.0);

  /// How bright the light is in each direction around [direction], such as an
  /// IES file's.
  ///
  /// Inside the outer cone the profile is the whole falloff, in place of the
  /// ramp from [innerConeAngle] to [outerConeAngle]. Nothing is lit outside
  /// the outer cone whatever the profile holds there, since the shadow map
  /// and the cookie reach no further. Set [outerConeAngle] to cover the part
  /// of the profile that should show.
  LightProfile? profile;

  /// Linear RGB color of the light. Flutter colors are sRGB; set one with
  /// [setColor].
  Vector3 color;

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB. The color
  /// sets hue only; brightness comes from [intensity].
  void setColor(Rgba value) => color = value.toLinearRgb();

  /// Scalar multiplier applied to [color]; the radiance at unit distance.
  double intensity;

  /// World-space distance at which the light's influence smoothly reaches
  /// zero. `0` means infinite range (pure inverse-square falloff).
  double range;

  /// The distance-falloff exponent (see [PointLight.falloffExponent]).
  double falloffExponent;

  /// World-space radius of the emitter (see [PointLight.radius]).
  double radius;

  /// The cone's aim, in the owning node's local space. Need not be unit
  /// length. Rotated to world by the node's transform.
  Vector3 direction;

  /// Half-angle of the inner cone, in radians. Within this angle of the
  /// axis the light is at full brightness.
  double innerConeAngle;

  /// Half-angle of the outer cone, in radians. Between [innerConeAngle] and
  /// this the light falls off to zero; past it the light contributes nothing.
  double outerConeAngle;

  /// Whether this spot casts a shadow. When true, the renderer renders the
  /// cone into a perspective shadow map if the scene's spot-shadow budget has
  /// room (shadow-casting spots are limited; the rest shade unshadowed).
  bool castsShadow;

  /// Whether nodes marked `shadowStatic` are cached across frames.
  ///
  /// A moving spot renders uncached and starts caching once it holds still
  /// for two frames. A scene or cone with no `shadowStatic` casters allocates
  /// no tile.
  bool cacheStaticShadows;

  /// Pixel resolution of this spot's (square) shadow map. It renders at this
  /// size unless the frame's shadows overflow the shared atlas, which halves
  /// every spot and point shadow until they fit.
  int shadowMapResolution;

  /// Near clip distance of the shadow frustum. Geometry closer to the light
  /// than this does not occlude.
  double shadowNear;

  /// Clip-space depth bias subtracted from the receiver before the shadow
  /// test. Defaults to `0`: a constant clip-space bias is badly behaved in a
  /// perspective shadow (tiny near the light, large far away, which detaches
  /// the shadow from a caster's base), so the normal-offset bias below does
  /// the work instead. Raise it only to fight grazing-angle self-shadow acne.
  double shadowDepthBias;

  /// World-space offset along the surface normal applied to the receiver
  /// before the shadow lookup ("normal-offset shadows"). This is the main
  /// acne/peter-panning control for a spot; being world-space it scales with
  /// the scene, so very small scenes may want a smaller value.
  double shadowNormalBias;

  /// Radius, in shadow-map texels, of the soft-shadow PCF kernel. `0` gives a
  /// hard edge.
  double shadowSoftness;

  /// Vertical field of view of the shadow frustum, in radians, or null to
  /// cover the cone ([outerConeAngle] with a small margin). A narrower frustum
  /// spends the tile's texels on the core of a wide, soft-edged cone.
  double? shadowFieldOfView;

  /// Which faces are rendered into the shadow map. [ShadowCasterFaces.back]
  /// (second-depth) removes the shadow detaching from a solid caster's base
  /// (peter-panning) by recording the far side; [ShadowCasterFaces.front] is
  /// the general default.
  ShadowCasterFaces shadowCasterFaces;

  /// Controls whether this spot's shadow tile refreshes every frame or only on
  /// demand. [ShadowRefreshMode.onDemand] freezes dynamic casters too.
  ShadowRefreshMode shadowRefreshMode;

  int _shadowRevision = 0;

  /// Monotonic revision bumped by [invalidateShadow].
  @internal
  int get shadowRevision => _shadowRevision;

  /// Marks this light's cached shadow tile stale so it re-renders on the next
  /// frame when [shadowRefreshMode] is [ShadowRefreshMode.onDemand].
  void invalidateShadow() {
    _shadowRevision++;
  }

  // TODO(light-cookie-texture): expose cookieTexture on SpotLight once a
  // sampler slot is budgeted under the 15-sampler cap.

  /// Procedural gobo/cookie pattern projected across the spot frustum with
  /// zero extra texture samplers. Ignored when [SpotCookiePattern.none].
  SpotCookiePattern cookiePattern;

  /// UV tiling/scale of the projected cookie pattern (`1.0` fills the cone).
  double cookieScale;

  /// In-plane rotation of the projected cookie in radians.
  double cookieRotation;

  /// Blend strength (`0.0..1.0`) of the projected cookie mask.
  double cookieStrength;

  /// How strongly this spot lights the air when `Scene.godRays` is on, so
  /// its cone shows as a beam shaped by its shadow, cookie and [profile].
  /// `0` (the default) leaves it out. A view draws the four such spots
  /// nearest its camera.
  double volumetricScattering;

  /// The light channels this spot illuminates, an 8-bit mask (default `0xFF`,
  /// every channel). A node receives this light only when
  /// `channelMask & node.lightChannelMask` is nonzero, so a zero mask on
  /// either side never intersects. Channels do not affect image-based
  /// (environment) lighting, which every node receives.
  ///
  /// Gates the lighting only; [shadowCasterChannelMask] selects what renders
  /// into this spot's shadow map.
  /// {@category Lighting and environment}
  int channelMask;

  /// The light channels whose nodes render into this spot's shadow map, an
  /// 8-bit mask (default `0xFF`, every channel). A node casts only when
  /// `shadowCasterChannelMask & node.lightChannelMask` is nonzero.
  ///
  /// Deliberately independent of [channelMask]: a node excluded from the
  /// lighting still casts unless this mask drops it too, so hiding geometry
  /// from a spot takes clearing it here as well.
  /// {@category Lighting and environment}
  int shadowCasterChannelMask;

  /// The world -> clip matrix that renders and samples this spot's perspective
  /// shadow map, for a light at [worldPosition] aimed along [worldDirection]
  /// (both from the owning node's transform). The frustum is the cone, a
  /// vertical field of view of twice [outerConeAngle] (with a small margin) and
  /// a square aspect, out to [range] (or a default when the range is infinite).
  Matrix4 shadowViewProjection(Vector3 worldPosition, Vector3 worldDirection) {
    final length = worldDirection.length;
    final dir = length == 0.0
        ? Vector3(0.0, -1.0, 0.0)
        : worldDirection / length;
    final up = dir.y.abs() > 0.99
        ? Vector3(0.0, 0.0, 1.0)
        : Vector3(0.0, 1.0, 0.0);
    final view = DirectionalLight._lookAt(
      worldPosition,
      worldPosition + dir,
      up,
    );
    final far = range > 0.0 ? range : 100.0;
    // A small margin past the outer cone so its lit edge sits inside the
    // frustum rather than on its clipped border.
    final fovY =
        shadowFieldOfView ??
        math.min(2.0 * outerConeAngle * 1.05, math.pi * 0.98);
    final projection = PerspectiveProjection(
      fovRadiansY: fovY,
      near: shadowNear,
      far: far,
    ).getProjectionMatrix(1.0);
    return projection * view;
  }
}

/// A spotlight preconfigured as a cookie/gobo projector with optional
/// [aspectRatio] frustum control. Attach through `SpotLightComponent`.
/// {@category Lighting and environment}
class ProjectorLight extends SpotLight {
  /// Creates a [ProjectorLight].
  ProjectorLight({
    super.color,
    super.intensity = 2.0,
    super.range = 20.0,
    super.falloffExponent = 2.0,
    super.direction,
    super.innerConeAngle = 0.0,
    super.outerConeAngle = math.pi / 4.0,
    super.castsShadow = false,
    super.cacheStaticShadows = true,
    super.shadowMapResolution = 1024,
    super.shadowNear = 0.1,
    super.shadowDepthBias = 0.0,
    super.shadowNormalBias = 0.1,
    super.shadowSoftness = 1.0,
    super.shadowFieldOfView,
    super.shadowCasterFaces = ShadowCasterFaces.front,
    super.shadowRefreshMode = ShadowRefreshMode.everyFrame,
    super.cookiePattern = SpotCookiePattern.window,
    super.cookieScale = 1.0,
    super.cookieRotation = 0.0,
    super.cookieStrength = 1.0,
    super.volumetricScattering = 0.0,
    this.aspectRatio = 1.0,
    super.channelMask = 0xFF,
    super.shadowCasterChannelMask = 0xFF,
  });

  /// Horizontal-to-vertical aspect ratio of the projected frustum.
  double aspectRatio;

  @override
  Matrix4 shadowViewProjection(Vector3 worldPosition, Vector3 worldDirection) {
    final length = worldDirection.length;
    final dir = length == 0.0
        ? Vector3(0.0, -1.0, 0.0)
        : worldDirection / length;
    final up = dir.y.abs() > 0.99
        ? Vector3(0.0, 0.0, 1.0)
        : Vector3(0.0, 1.0, 0.0);
    final view = DirectionalLight._lookAt(
      worldPosition,
      worldPosition + dir,
      up,
    );
    final far = range > 0.0 ? range : 100.0;
    final fovY =
        shadowFieldOfView ??
        math.min(2.0 * outerConeAngle * 1.05, math.pi * 0.98);
    final projection = PerspectiveProjection(
      fovRadiansY: fovY,
      near: shadowNear,
      far: far,
    ).getProjectionMatrix(aspectRatio.clamp(0.1, 10.0));
    return projection * view;
  }
}

/// One cascade of a cascaded shadow map, produced by
/// [DirectionalLight.computeCascades].
///
/// A cascade owns the world -> light-clip-space matrix that renders and
/// samples its shadow map tile, plus the camera view distance at which
/// its coverage ends.
/// {@category Lighting and environment}
class ShadowCascade {
  /// Creates a cascade from its [lightSpaceMatrix], [splitDistance], and
  /// [boxSize].
  ShadowCascade({
    required this.lightSpaceMatrix,
    required this.splitDistance,
    required this.boxSize,
    this.center,
    this.radius = 0.0,
  });

  /// World -> light-clip-space matrix that renders and samples this
  /// cascade's shadow map tile.
  final Matrix4 lightSpaceMatrix;

  /// Camera view-space distance, in world units, at which this
  /// cascade's coverage ends.
  final double splitDistance;

  /// World-space side length of this cascade's orthographic box, used
  /// to convert world-space softness and fade widths into the
  /// cascade's UV space.
  final double boxSize;

  /// World-space center of the frustum-slice bounding sphere this cascade
  /// was fit to, or null when the cascade was built directly from a matrix.
  /// The shadow cache uses it to decide when a cached tile still covers the
  /// current view.
  final Vector3? center;

  /// Radius of the bounding sphere behind [center] (0 when unknown).
  final double radius;
}

/// The filter the sun's cascades draw with for a light asking for [filter]:
/// a filter whose sampling the lit shaders were built without (see
/// [LightingFeature.pcssShadows], [LightingFeature.bilinearShadows], and
/// [LightingFeature.varianceShadows]) falls back to
/// [DirectionalShadowFilter.rotatedPoisson], the default.
@internal
DirectionalShadowFilter effectiveDirectionalShadowFilter(
  DirectionalShadowFilter filter,
  Set<LightingFeature> compiledOut,
) {
  final feature = switch (filter) {
    DirectionalShadowFilter.pcss => LightingFeature.pcssShadows,
    DirectionalShadowFilter.bilinearPcf => LightingFeature.bilinearShadows,
    DirectionalShadowFilter.vsm => LightingFeature.varianceShadows,
    _ => null,
  };
  if (feature == null || !compiledOut.contains(feature)) return filter;
  debugWarnCompiledOutLightingFeatures({feature}, compiledOut);
  return DirectionalShadowFilter.rotatedPoisson;
}

/// Whether the sun's shadow carries the tint of colored translucent casters
/// this frame: there are some ([hasColoredCasters]), the effective [filter]
/// is not VSM (whose moments leave no room for the tint), and the lit shaders
/// were built with [LightingFeature.shadowTransmission].
@internal
bool usesColoredShadowTransmission({
  required bool hasColoredCasters,
  required DirectionalShadowFilter filter,
  Set<LightingFeature> compiledOut = const {},
}) {
  if (!hasColoredCasters) return false;
  if (compiledOut.contains(LightingFeature.shadowTransmission)) {
    debugWarnCompiledOutLightingFeatures({
      LightingFeature.shadowTransmission,
    }, compiledOut);
    return false;
  }
  return effectiveDirectionalShadowFilter(filter, compiledOut) !=
      DirectionalShadowFilter.vsm;
}

/// The feature bits the scene being drawn declared (`Scene.features`), or
/// null when it declared none.
@internal
int? declaredSceneFeatureBits;

final Set<int> _warnedUndeclared = {};

// Says once, in a debug build, when a frame uses a lighting feature its
// scene's declaration leaves out. Always true.
bool _debugCheckDeclared(int used) {
  final declared = declaredSceneFeatureBits;
  if (declared == null) return true;
  final outside = used & ~declared;
  if (outside == 0 || !_warnedUndeclared.add(outside)) return true;
  debugPrint(
    'flutter_scene: a frame uses '
    '${shaderFeatures3D.describe(ShaderKey.lanes(outside, 0))}, which its '
    'Scene.features does not list, so its lit draws use broader shader '
    'variants than the ones built for it. Add it to the SceneFeatures.define '
    'the scene is given.',
  );
  return true;
}

/// Forces the full lit entries everywhere, so parity tests can render the
/// same frame with and without the lean tier.
bool debugDisableLeanLighting = false;

/// The first-lane [ShaderFeature3D] bits of the lighting features a frame
/// uses, out of the ones `FLUTTER_SCENE_LEAN_LIGHTING` compiles out together.
/// A feature the build compiled out ([compiledOut]) is never needed, since no
/// variant has it.
///
/// [spotShadowCount], [sunFilter] (the sun's effective filter, null with no
/// sun) and [coloredShadowTransmission] add the parts of shadow sampling the
/// frame uses, which the lean variants keep and a variant built for an app
/// may leave out.
@internal
int frameLightingShaderFeatureBits({
  required bool irradianceField,
  required int rectAreaLightCount,
  required bool environmentBlending,
  required bool ambientOcclusion,
  required int pointShadowTileCount,
  int spotShadowCount = 0,
  DirectionalShadowFilter? sunFilter,
  bool coloredShadowTransmission = false,
  int punctualLightCount = 0,
  Set<LightingFeature> compiledOut = const {},
}) {
  var bits = 0;
  if (punctualLightCount > 0) bits |= ShaderFeature3D.punctualLights.bit;
  if (irradianceField) bits |= ShaderFeature3D.irradianceField.bit;
  if (rectAreaLightCount > 0) bits |= ShaderFeature3D.rectAreaLights.bit;
  if (environmentBlending) bits |= ShaderFeature3D.environmentBlending.bit;
  if (ambientOcclusion) bits |= ShaderFeature3D.ambientOcclusion.bit;
  if (pointShadowTileCount > 0) bits |= ShaderFeature3D.pointShadows.bit;
  if (spotShadowCount > 0) bits |= ShaderFeature3D.spotShadows.bit;
  if (sunFilter == DirectionalShadowFilter.pcss) {
    bits |= ShaderFeature3D.pcssShadows.bit;
  }
  if (sunFilter == DirectionalShadowFilter.vsm) {
    bits |= ShaderFeature3D.varianceShadows.bit;
  }
  if (coloredShadowTransmission) {
    bits |= ShaderFeature3D.shadowTransmission.bit;
  }
  if (bits == 0 || compiledOut.isEmpty) return bits;
  for (final feature in compiledOut) {
    bits &= ~(ShaderFeature3D.of(feature)?.bit ?? 0);
  }
  return bits;
}

/// The lighting feature bits one draw needs: the [frame]'s, plus box-corrected
/// reflections when the draw's environment has a [parallaxBox].
///
/// [lightingFeatureBitsOverride] replaces the answer, and
/// [debugDisableLeanLighting] replaces it with all of them, which picks the
/// full variants.
@internal
int lightingShaderFeatureBits({
  required int frame,
  required bool parallaxBox,
  Set<LightingFeature> compiledOut = const {},
}) {
  // A warm-up frame stands in for the six a lean variant leaves out. What
  // else the frame uses is as the frame has it.
  final override = lightingFeatureBitsOverride;
  if (override != null) return override | (frame & ~leanLightingFeatureBits);
  if (debugDisableLeanLighting) return lightingFeatureBitsMask;
  return parallaxBox &&
          !compiledOut.contains(LightingFeature.parallaxReflection)
      ? frame | ShaderFeature3D.parallaxReflection.bit
      : frame;
}

/// Whether a frame with these features may draw with the lean lit entries:
/// every feature `FLUTTER_SCENE_LEAN_LIGHTING` compiles out must be off, or
/// compiled out of the full entries too ([compiledOut]), in which case both
/// tiers draw the same thing.
@internal
bool leanLightingAllowed({
  required bool irradianceField,
  required int rectAreaLightCount,
  required bool environmentBlending,
  required bool ambientOcclusion,
  required int pointShadowTileCount,
  Set<LightingFeature> compiledOut = const {},
}) =>
    lightingShaderFeatureBits(
      frame: frameLightingShaderFeatureBits(
        irradianceField: irradianceField,
        rectAreaLightCount: rectAreaLightCount,
        environmentBlending: environmentBlending,
        ambientOcclusion: ambientOcclusion,
        pointShadowTileCount: pointShadowTileCount,
        compiledOut: compiledOut,
      ),
      parallaxBox: false,
      compiledOut: compiledOut,
    ) ==
    0;

final Set<LightingFeature> _warnedCompiledOut = {};

/// Prints once per feature, in debug builds, when [enabled] uses a feature
/// in [compiledOut], which the scene then draws without.
@internal
void debugWarnCompiledOutLightingFeatures(
  Set<LightingFeature> enabled,
  Set<LightingFeature> compiledOut,
) {
  if (!kDebugMode) return;
  for (final feature in enabled) {
    if (!compiledOut.contains(feature) || !_warnedCompiledOut.add(feature)) {
      continue;
    }
    debugPrint(
      'flutter_scene: the scene uses ${feature.key}, which this build '
      'compiled out of the lit shaders, so it draws without it. Remove '
      '${feature.key}: false from lighting_features in the pubspec to '
      'compile it back in.',
    );
  }
}

/// Forces every eligible draw onto the lit variant for these lighting
/// feature bits (none of them is the lean one) regardless of the frame's
/// features, or null to decide per frame. Set only around a warm-up frame
/// whose image is discarded, to compile a variant's pipelines before the
/// scene needs them.
@internal
int? lightingFeatureBitsOverride;

/// The lighting feature combinations this build has lit variants for, as
/// first-lane bits: the lean one, then the app's own when it built any
/// (`shader_variants: exact`), otherwise the full one.
@internal
// The parts of shadow sampling are left out of these. A warm-up frame's
// bits stand in for the frame's, and with or without a part needed a draw
// picks the same variant among those that have it.
List<int> builtLightingFeatureBitSets() => lightingFeatureBitSetsOf(
  loadedExactShaderVariants?.featureBitSets(leanLightingFeatureBits),
);

/// [builtLightingFeatureBitSets] for an app whose own variants hold the
/// lighting feature combinations [exact], or null when it built none.
@internal
List<int> lightingFeatureBitSetsOf(Iterable<int>? exact) {
  final own = {...?exact}..remove(0);
  return [0, if (own.isEmpty) leanLightingFeatureBits else ...own];
}

/// What the primary directional light's shadow does this frame.
@internal
enum DirectionalShadowState {
  /// No sun shadow, or [DirectionalLight.castsShadow] is false.
  none,

  /// [DirectionalLight.shadowStrength] is zero: no cascades render, but the
  /// static shadow cache and the shadowed shader variants are kept.
  paused,

  /// The cascades render.
  active,
}

/// The [DirectionalShadowState] of [light]. A frame decides it once and
/// passes it to every view and capture, so their atlas plans agree.
@internal
DirectionalShadowState directionalShadowStateOf(DirectionalLight? light) {
  if (light == null || !light.castsShadow) return DirectionalShadowState.none;
  return light.shadowStrength > 0.0
      ? DirectionalShadowState.active
      : DirectionalShadowState.paused;
}

/// The lighting state handed to a [Material] when it binds for a draw.
///
/// Bundles the image-based-lighting [EnvironmentMap] (and the scene's
/// `environmentIntensity` multiplier) with the analytic lights and shadow
/// resources, so material code has everything it needs in one place.
///
/// One [Lighting] describes one view of one frame; build a new one after
/// changing its lights.
/// {@category Lighting and environment}
class Lighting {
  Lighting({
    required this.environmentMap,
    this.environmentMapB,
    this.environmentBlend = 0.0,
    this.environmentIntensity = 1.0,
    Matrix3? environmentTransform,
    this.diffuseShTexture,
    this.irradianceField,
    this.directionalLight,
    this.directionalLightDirection,
    this.punctualParamsTexture,
    this.punctualIndexTexture,
    this.punctualParamsCount = 0,
    this.punctualIndexWidth = 0,
    this.punctualIndexHeight = 0,
    this.froxels,
    this.spotShadowCount = 0,
    this.pointShadowTileCount = 0,
    this.rectAreaLightCount = 0,
    @Deprecated('Each spot carries its own shadow parameters.')
    this.spotShadowDepthBias = 0.0,
    @Deprecated('Each spot carries its own shadow parameters.')
    this.spotShadowNormalBias = 0.0,
    @Deprecated('Each spot carries its own shadow parameters.')
    this.spotShadowSoftness = 0.0,
    this.shadowMap,
    this.shadowAtlas,
    this.cascades = const [],
    this.hasColoredShadowTransmission = false,
    this.ssaoMap,
    this.specularOcclusionMode = 0.0,
    this.ssaoDirectLightAffect = 0.0,
    this.ssaoMultiBounce = 0.0,
    this.ssaoBentNormals = false,
    this.ssaoContactShadows = false,
    this.ssaoIndirectLight = false,
    this.viewportSize = Size2D.zero,
    this.fog,
    this.sceneDepthLinear,
    this.filteredSceneColor,
    this.transmissionFilterBandCount = 0,
    this.cameraPosition,
    this.cameraForward,
    this.cameraRight,
    this.cameraUp,
    this.projectionScaleX = 0.0,
    this.projectionScaleY = 0.0,
    this.projectionOffsetX = 0.0,
    this.projectionOffsetY = 0.0,
    this.orthographic = false,
    this.time = 0.0,
    this.planarReflectionsSuppressed = false,
    this.surfaceDebugViews = false,
  }) : environmentTransform = environmentTransform ?? Matrix3.identity();

  /// The image-based-lighting environment in effect for this draw.
  final EnvironmentMap environmentMap;

  /// The scene's distance fog, or null when fog is off for this frame. Applied
  /// per-fragment by every material in linear HDR before tone mapping.
  final Fog? fog;

  /// The rect area lights packed into the punctual light data this frame.
  @internal
  final int rectAreaLightCount;

  /// The first-lane [ShaderFeature3D] bits of the lighting features this
  /// frame uses (see [frameLightingShaderFeatureBits]), which decides whether
  /// a draw may use the lean lit variants. A parallax box is the draw's to
  /// add, since a material can override the environment.
  @internal
  late final int lightingShaderFeatureBits = () {
    final bits = frameLightingShaderFeatureBits(
      irradianceField: irradianceField != null,
      rectAreaLightCount: rectAreaLightCount,
      environmentBlending: environmentMapB != null && environmentBlend > 0.0,
      ambientOcclusion: ssaoMap != null || ssaoIndirectLight,
      pointShadowTileCount: pointShadowTileCount,
      spotShadowCount: spotShadowCount,
      sunFilter: directionalLight?.effectiveShadowFilter,
      coloredShadowTransmission: hasColoredShadowTransmission,
      punctualLightCount: punctualParamsCount,
      compiledOut: compiledOutLightingFeatures,
    );
    assert(
      _debugCheckDeclared(
        shadowMap == null
            ? bits & ~shadowPathFeatureBits
            : bits | ShaderFeature3D.shadows.bit,
      ),
    );
    return bits;
  }();

  /// The [LightingFeature]s this frame uses. A parallax box on a material's
  /// own environment override is not counted. Spot and point shadows are not
  /// listed, since a build without them grants no shadow slots and warns
  /// while collecting them (`collectSpotShadows`, `collectPointShadows`).
  @internal
  Set<LightingFeature> get usedLightingFeatures => {
    if (irradianceField != null) LightingFeature.irradianceField,
    if (rectAreaLightCount > 0) LightingFeature.rectAreaLights,
    if (environmentMapB != null && environmentBlend > 0.0)
      LightingFeature.environmentBlending,
    if (ssaoMap != null || ssaoIndirectLight) LightingFeature.ambientOcclusion,
    if (ssaoBentNormals || ssaoIndirectLight || specularOcclusionMode > 1.5)
      LightingFeature.advancedAmbientOcclusion,
    if (environmentMap.parallaxBoxCenter != null &&
        environmentMap.parallaxBoxHalfExtents != null)
      LightingFeature.parallaxReflection,
  };

  /// A secondary environment cross-faded with [environmentMap] by
  /// [environmentBlend], or null when a single environment is in effect.
  final EnvironmentMap? environmentMapB;

  /// The factor blending [environmentMap] toward [environmentMapB] (`0` uses
  /// only [environmentMap], `1` only [environmentMapB]). Ignored when
  /// [environmentMapB] is null.
  final double environmentBlend;

  /// Scalar multiplier applied to [environmentMap]'s contribution
  /// (the scene's `environmentIntensity`).
  final double environmentIntensity;

  /// Rotation applied to the image-based-lighting environment (the
  /// scene's `environmentTransform`). Identity leaves it unrotated.
  final Matrix3 environmentTransform;

  /// The diffuse-SH coefficient texture to bind for this draw. During an
  /// environment cross-fade this is a 9x2 composite (row 0 primary, row 1
  /// [environmentMapB]); otherwise null, and [environmentMap]'s own 9x1
  /// texture is bound.
  final gpu.Texture? diffuseShTexture;

  /// The world-space irradiance field in effect for this draw, or null when
  /// it is off. Its atlas carries the diffuse-SH strip in its first two rows,
  /// so it is bound in place of [diffuseShTexture] when present and the field
  /// costs no additional sampler.
  final IrradianceFieldBinding? irradianceField;

  /// The scene's directional light, or null when there isn't one.
  final DirectionalLight? directionalLight;

  /// The world-space travel direction of [directionalLight], derived from
  /// the light node's transform. Null when there is no directional light;
  /// consumers fall back to [DirectionalLight.direction] in that case.
  final Vector3? directionalLightDirection;

  /// The per-frame parameters texture holding every additional analytic light
  /// (point and spot lights, plus any directional lights past the first
  /// shadowed one), one per RGBA32F row, or null when there are none. Built by
  /// `PunctualLightBuffer` and shared across every lit draw this frame; a draw
  /// reads only the rows its per-object index slice selects.
  final gpu.Texture? punctualParamsTexture;

  /// The per-frame light-index texture: each item's
  /// `[lightListOffset, +lightListCount)` slice indexes into
  /// [punctualParamsTexture]. Null when no item is reached by any light.
  /// In froxel mode ([froxels] non-null) callers set this to the froxel data
  /// texture instead, which the shader reads through the same sampler.
  final gpu.Texture? punctualIndexTexture;

  /// This view's froxel clustering, or null when the view shades through the
  /// per-object light lists (a degenerate projection, channel masks outside
  /// the clustered range, or clustering disabled). When set,
  /// [punctualIndexTexture] and its dimensions describe the froxel data
  /// texture.
  final FroxelLighting? froxels;

  /// Number of light rows in [punctualParamsTexture]. Zero leaves punctual
  /// lighting off (only [directionalLight] and the ambient term contribute).
  final int punctualParamsCount;

  /// Dimensions of [punctualIndexTexture], for the shader's fetch-coordinate
  /// normalization.
  final int punctualIndexWidth;
  final int punctualIndexHeight;

  /// Number of shadow-casting spots this frame; their tiles are in
  /// [shadowMap], and their matrices, tiles, and shadow parameters ride in
  /// [punctualParamsTexture]. Zero disables spot shadow sampling.
  final int spotShadowCount;

  /// Number of atlas tiles claimed by shadow-casting point lights this frame
  /// (two per caster, each packing four quarter-tile cube faces) in
  /// [shadowMap]. Zero disables point shadow sampling.
  final int pointShadowTileCount;

  /// Unused; each spot carries its own shadow parameters.
  @Deprecated('Each spot carries its own shadow parameters.')
  final double spotShadowDepthBias;

  /// Unused; each spot carries its own shadow parameters.
  @Deprecated('Each spot carries its own shadow parameters.')
  final double spotShadowNormalBias;

  /// Unused; each spot carries its own shadow parameters.
  @Deprecated('Each spot carries its own shadow parameters.')
  final double spotShadowSoftness;

  /// The shared shadow atlas (a depth-in-`.r` texture holding the cascade,
  /// spot, and point light tiles) for [directionalLight] and the punctual
  /// lights, or null when shadows are off for this frame. Sampled with
  /// [cascades].
  final gpu.Texture? shadowMap;

  /// Where the tiles of [shadowMap] are.
  @internal
  final ShadowAtlasLayout? shadowAtlas;

  /// The shadow cascades matching [shadowMap], near-to-far, or empty
  /// when there is no shadow map this frame.
  final List<ShadowCascade> cascades;

  /// Whether [shadowMap]'s companion cascade tiles hold accumulated RGB
  /// transmittance and nearest translucent depth from colored translucent
  /// shadow casters this frame.
  final bool hasColoredShadowTransmission;

  /// The screen-space ambient-occlusion texture for this frame (occlusion
  /// factor in `.r`), or null when occlusion is off. When set, it modulates
  /// indirect lighting in the shader.
  final gpu.Texture? ssaoMap;

  /// How indirect specular is occluded: `0` leaves it on the diffuse
  /// occlusion factor, `1` derives a dedicated specular occlusion. Mirrors
  /// `SpecularAmbientOcclusionMode.index`.
  final double specularOcclusionMode;

  /// Fraction of screen-space occlusion applied to analytic direct lights.
  final double ssaoDirectLightAffect;

  /// How much occluded indirect diffuse converges toward the surface albedo
  /// instead of black (the multi-bounce approximation).
  final double ssaoMultiBounce;

  /// Whether [ssaoMap]'s gba channels carry a packed view-space bent normal.
  final bool ssaoBentNormals;

  /// Whether [ssaoMap]'s g channel carries the sun contact-shadow term.
  final bool ssaoContactShadows;

  /// Whether [ssaoMap] carries gathered indirect radiance in rgb with the
  /// visibility in a (instead of visibility in r).
  final bool ssaoIndirectLight;

  /// The color-pass render-target size, which maps `gl_FragCoord` into the
  /// occlusion texture's UV and into the screen UV a material samples its
  /// scene inputs at. Always the pass dimensions, independent of whether
  /// occlusion is on.
  final Size2D viewportSize;

  /// The opaque geometry's linear (planar view-space) depth texture for
  /// materials that declare `RenderInput.depth` in `Material.sceneInputs`
  /// (depth-fade, absorption, shoreline foam), or null when no visible
  /// material asked for it. Same texture the SSAO/SSR passes consume.
  final gpu.Texture? sceneDepthLinear;

  /// Accumulated scene color behind materials that declare
  /// `RenderInput.opaqueSceneColor` (refraction). Null when unrequested.
  gpu.Texture? opaqueSceneColor;

  /// Compact roughness-filtered atlas of [opaqueSceneColor]. Null unless the
  /// current material requests [RenderInput.filteredSceneColor].
  gpu.Texture? filteredSceneColor;

  /// Number of valid roughness bands in [filteredSceneColor].
  int transmissionFilterBandCount;

  /// Camera world position and normalized basis directions for this view,
  /// letting a material compute its fragment's planar view depth
  /// (`dot(worldPos - cameraPosition, cameraForward)`) to compare against
  /// [sceneDepthLinear]. Null when no material requests scene inputs.
  final Vector3? cameraPosition;
  final Vector3? cameraForward;

  /// Normalized world-space right/up axes used to project refracted volume
  /// exits back into the scene-color image.
  final Vector3? cameraRight;
  final Vector3? cameraUp;

  /// The view-space width per unit of NDC, letting a material project world
  /// positions to screen UV (screen-space marches): the half-fov tangent for a
  /// perspective camera (at unit depth), the half width for an orthographic
  /// one. Zero when unavailable.
  final double projectionScaleX;

  /// The view-space height per unit of NDC, as [projectionScaleX].
  final double projectionScaleY;

  /// The NDC x position of the view axis, nonzero only for an off-center
  /// projection.
  final double projectionOffsetX;

  /// The NDC y position of the view axis, as [projectionOffsetX].
  final double projectionOffsetY;

  /// Whether the camera projection is orthographic (parallel view rays), so
  /// view-space x and y do not scale with depth.
  final bool orthographic;

  /// The perspective half-fov tangent along x, zero for an orthographic
  /// camera.
  @Deprecated('Use projectionScaleX, which also covers orthographic cameras.')
  double get tanHalfFovX => orthographic ? 0.0 : projectionScaleX;

  /// The perspective half-fov tangent along y, zero for an orthographic
  /// camera.
  @Deprecated('Use projectionScaleY, which also covers orthographic cameras.')
  double get tanHalfFovY => orthographic ? 0.0 : projectionScaleY;

  /// Seconds since the scene started rendering, for engine-driven material
  /// animation (the same clock custom post passes receive).
  final double time;

  /// Whether this draw is inside a planar reflection capture, where mirror
  /// materials bind no capture and fall back to their base look so captures
  /// never recurse.
  final bool planarReflectionsSuppressed;

  /// Whether a surface debug view may show on this draw, so a material draws
  /// with its shader built with the views (see [Material.fragmentShaderForLighting]).
  @internal
  final bool surfaceDebugViews;

  /// Whether the draw being selected or bound is glyph quads, so a material
  /// picks the text variant of its shaders (see
  /// [Material.supportsTextGlyphs]). Set only around those calls.
  @internal
  bool drawsTextGlyphs = false;
}
