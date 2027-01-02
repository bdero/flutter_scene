/// How the engine's shader bundles are split into chunks for a target that
/// fetches them, so a page downloads the shaders it draws with and no others.
///
/// The build and the runtime both read this, so it imports neither.
library;

import 'package:scene_core/src/generated_assets/generated_assets.dart'
    show debugViewsEntrySuffix, generatedChunkId;

/// The chunks of the engine's base bundle that hold the shaders of one
/// screen-space effect each.
abstract final class ShaderChunk {
  /// Screen-space ambient occlusion and its blur.
  static const ambientOcclusion = 'ao';

  /// Screen-space reflections.
  static const reflections = 'ssr';

  /// The irradiance field's screen-space passes.
  static const irradiance = 'irradiance';

  /// Depth of field.
  static const depthOfField = 'dof';

  static const fxaa = 'fxaa';
  static const smaa = 'smaa';
  static const taa = 'taa';

  /// Bloom and its lens flare.
  static const bloom = 'bloom';

  /// The temporal and spatial denoiser ambient occlusion and reflections
  /// share.
  static const denoise = 'denoise';

  /// The final resolve with its effects (grading, LUT, vignette, grain,
  /// chromatic aberration, dither, bloom). A frame with none on resolves with
  /// the plain shader every app loads.
  static const resolveEffects = 'resolve';

  /// The surface debug views and the depth conflict overlay.
  static const debug = 'debug';

  /// The stylized post effects.
  static const stylized = 'stylized';

  static const motionBlur = 'motion_blur';

  /// The spatial upscaler.
  static const upscale = 'upscale';

  /// The composite of order-independent surfaces.
  static const transparency = 'transparency';

  /// The twins of the cutting shaders that also test the user clip planes.
  static const clip = 'clip';

  /// The ground-projected sky and the light formers of a sky bake.
  static const staging = 'staging';

  /// Every effect chunk, the ones `Scene.preload` loads up front unless told
  /// not to.
  static const List<String> effects = [
    ambientOcclusion,
    reflections,
    irradiance,
    depthOfField,
    fxaa,
    smaa,
    taa,
    bloom,
    denoise,
    resolveEffects,
    debug,
    stylized,
    motionBlur,
    upscale,
    transparency,
    clip,
    staging,
  ];
}

const Map<String, String> _baseEffectEntries = {
  'SsaoFragment': ShaderChunk.ambientOcclusion,
  'GtaoFragment': ShaderChunk.ambientOcclusion,
  'SsaoBlurFragment': ShaderChunk.ambientOcclusion,
  'SsrFragment': ShaderChunk.reflections,
  'SsrCompositeFragment': ShaderChunk.reflections,
  'SsrCompositeCubeFragment': ShaderChunk.reflections,
  'IrradianceSampleFragment': ShaderChunk.irradiance,
  'IrradianceGatherFragment': ShaderChunk.irradiance,
  'IrradianceShFragment': ShaderChunk.irradiance,
  'IrradianceBlendFragment': ShaderChunk.irradiance,
  'IrradianceBlendDepthFragment': ShaderChunk.irradiance,
  'IrradianceFilterFragment': ShaderChunk.irradiance,
  'IrradianceStripFragment': ShaderChunk.irradiance,
  'DofCocFragment': ShaderChunk.depthOfField,
  'DofDilateFragment': ShaderChunk.depthOfField,
  'DofGatherFragment': ShaderChunk.depthOfField,
  'DofPostFilterFragment': ShaderChunk.depthOfField,
  'DofCompositeFragment': ShaderChunk.depthOfField,
  'FxaaFragment': ShaderChunk.fxaa,
  'SmaaEdgesFragment': ShaderChunk.smaa,
  'SmaaWeightsFragment': ShaderChunk.smaa,
  'SmaaBlendFragment': ShaderChunk.smaa,
  'TaaFragment': ShaderChunk.taa,
  'BloomThresholdFragment': ShaderChunk.bloom,
  'BloomUpsampleFragment': ShaderChunk.bloom,
  'LensFlareFragment': ShaderChunk.bloom,
  'SvgfTemporalFragment': ShaderChunk.denoise,
  'SvgfAtrousFragment': ShaderChunk.denoise,
  'ResolveFragment': ShaderChunk.resolveEffects,
  'DebugSurfaceFragment': ShaderChunk.debug,
  'DepthConflictOverlayFragment': ShaderChunk.debug,
  'MotionBlurFragment': ShaderChunk.motionBlur,
  'UpscaleFragment': ShaderChunk.upscale,
  'OitCompositeFragment': ShaderChunk.transparency,
  'EffectPixelateFragment': ShaderChunk.stylized,
  'EffectHalftoneFragment': ShaderChunk.stylized,
  'EffectDotScreenFragment': ShaderChunk.stylized,
  'EffectGlitchFragment': ShaderChunk.stylized,
  'EffectEdgeDetectFragment': ShaderChunk.stylized,
  'EffectAfterimageFragment': ShaderChunk.stylized,
  'EffectScanlinesFragment': ShaderChunk.stylized,
  'EffectTransitionFragment': ShaderChunk.stylized,
  'CoverageClipFragment': ShaderChunk.clip,
  'DepthOnlyMaskedClipFragment': ShaderChunk.clip,
  'LinearDepthMaskedClipFragment': ShaderChunk.clip,
  'LinearDepthNormalMaskedClipFragment': ShaderChunk.clip,
  'MaskMaskedClipFragment': ShaderChunk.clip,
  'SkyboxGroundedFragment': ShaderChunk.staging,
  'SkyboxGroundedCubeFragment': ShaderChunk.staging,
  'LightFormerFragment': ShaderChunk.staging,
};

/// Whether the engine splits the bundle [bundle] into chunks.
bool isChunkedEngineBundle(String bundle) =>
    bundle == 'base' || bundle == 'physical';

/// The chunk of the engine bundle [bundle] that holds [entry], or null for
/// the part every app loads with the bundle.
///
/// A lit fragment of the base bundle is a chunk of its own, named after it,
/// since a scene draws with one or two of a family's many. The physical
/// bundle's go by [physicalShaderChunkOf]. The shaders of one screen-space
/// effect share a chunk ([ShaderChunk]).
String? engineShaderChunkOf(String bundle, String entry) {
  switch (bundle) {
    case 'base':
      final effect = _baseEffectEntries[entry];
      if (effect != null) return effect;
      return _isStandardLitFragment(entry) ? entry : null;
    case 'physical':
      return entry.startsWith('Physical') ? physicalShaderChunkOf(entry) : null;
  }
  return null;
}

// A lit fragment of the base bundle, or its twin with the debug views.
bool _isStandardLitFragment(String entry) =>
    entry.startsWith('Standard') &&
    (entry.endsWith('Fragment') ||
        entry.endsWith('Fragment$debugViewsEntrySuffix'));

/// The chunk of the physical bundle holding the lit fragment [entry]: the
/// entry a material's variant is named after, which its shadow, cube
/// radiance and debug view twins share, since a variant is prepared from all
/// of them at once.
String physicalShaderChunkOf(String entry) {
  var name = entry;
  for (final suffix in [debugViewsEntrySuffix, 'Cube', 'Shadow']) {
    if (name.endsWith(suffix)) {
      name = name.substring(0, name.length - suffix.length);
    }
  }
  return name;
}

/// Whether [chunk] of the bundle [bundle] holds lit fragments, as opposed to
/// an effect's shaders.
bool isLitShaderChunk(String bundle, String chunk) =>
    bundle == 'physical' || !ShaderChunk.effects.contains(chunk);

/// The id a chunk of the bundle [bundle] is recorded under in the generated
/// tree. The bundle's own id holds the part every app loads.
String shaderChunkId(String bundle, String chunk) =>
    generatedChunkId(bundle, chunk);
