import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/generated_assets/generated_assets.dart'
    show debugViewsEntrySuffix;
import 'package:scene_core/src/shader_variants/shader_feature.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';

/// The switches the 3D renderer's material shaders are built with or without.
///
/// A draw's needs and a built shader's contents are both a [ShaderKey] of
/// these, and a [ShaderVariantSet] picks the shader for a draw.
@internal
enum ShaderFeature3D implements ShaderFeature {
  /// Shades glyph quads by coverage.
  text(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.layout,
    define: 'FLUTTER_SCENE_TEXT',
  ),

  /// Reads diffuse ambient from a baked lightmap, in place of the
  /// environment's SH coefficients.
  lightmap(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.layout,
    define: 'FLUTTER_SCENE_LIGHTMAP',
  ),

  /// Marches parallax occlusion.
  parallaxOcclusion(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.layout,
    define: 'FLUTTER_SCENE_PARALLAX_OCCLUSION',
  ),

  /// Refracts the captured scene color. Its own material source, with no
  /// define.
  transmission(ShaderFeatureGroup.material, ShaderFeatureKind.layout),

  /// Samples prefiltered radiance from a cubemap, not the 2D atlas.
  radianceCube(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.layout,
    define: 'FLUTTER_SCENE_RADIANCE_CUBE',
    samplers: 0,
  ),

  /// Samples the shadow atlas.
  // TODO(shader-variants-shadow-define): the engine's entries spell this
  // FLUTTER_SCENE_SKIP_SHADOWS and a .fmat's as a Shadow entry suffix. One
  // generator gives both the same define.
  shadows(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_SKIP_SHADOWS',
    defineWhenOff: true,
    samplers: 1,
  ),

  /// The world-space irradiance field.
  irradianceField(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_IRRADIANCE_FIELD',
    defineWhenOff: true,
  ),

  /// Rect and tube area lights.
  rectAreaLights(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_RECT_AREA_LIGHTS',
    defineWhenOff: true,
  ),

  /// A second environment cross-faded with the first.
  environmentBlending(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_ENVIRONMENT_BLEND',
    defineWhenOff: true,
  ),

  /// Box-corrected environment reflections.
  parallaxReflection(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PARALLAX_REFLECTION',
    defineWhenOff: true,
  ),

  /// Screen-space occlusion and bounce light.
  ambientOcclusion(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION',
    defineWhenOff: true,
  ),

  /// Point-light shadows.
  pointShadows(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_POINT_SHADOWS',
    defineWhenOff: true,
  ),

  /// The surface debug views.
  debugViews(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_DEBUG_VIEWS',
  );

  const ShaderFeature3D(
    this.group,
    this.kind, {
    this.define,
    this.defineWhenOff = false,
    this.samplers = 0,
  });

  @override
  final ShaderFeatureGroup group;

  @override
  final ShaderFeatureKind kind;

  @override
  final String? define;

  @override
  final bool defineWhenOff;

  @override
  final int samplers;

  @override
  String get name => EnumName(this).name;

  @override
  ShaderFeatureStage get stage => ShaderFeatureStage.fragment;

  @override
  List<ShaderFeature> get implies => const [];

  // Glyph quads carry no lightmap coordinates and march no parallax.
  @override
  List<ShaderFeature> get excludes => switch (this) {
    text => const [lightmap, parallaxOcclusion],
    _ => const [],
  };

  /// This feature's bit in a key's first lane. Every feature here is below
  /// 32, which [shaderFeatures3D] is built to check.
  int get bit => 1 << index;

  /// The feature a build can compile out with the same effect, or null for
  /// one a build compiles out of every variant and no key names.
  // TODO(shader-variants-shadow-features): key the spot shadow, PCSS, VSM
  // and shadow transmission paths too, so a variant can leave them out.
  static ShaderFeature3D? of(LightingFeature feature) => switch (feature) {
    LightingFeature.irradianceField => irradianceField,
    LightingFeature.rectAreaLights => rectAreaLights,
    LightingFeature.environmentBlending => environmentBlending,
    LightingFeature.parallaxReflection => parallaxReflection,
    LightingFeature.ambientOcclusion => ambientOcclusion,
    LightingFeature.pointShadows => pointShadows,
    LightingFeature.spotShadows ||
    LightingFeature.pcssShadows ||
    LightingFeature.varianceShadows ||
    LightingFeature.shadowTransmission ||
    LightingFeature.bilinearShadows ||
    LightingFeature.advancedAmbientOcclusion => null,
  };
}

/// The 3D renderer's shader features.
@internal
final ShaderFeatureRegistry<ShaderFeature3D> shaderFeatures3D = () {
  assert(ShaderFeature3D.values.length <= 32);
  return ShaderFeatureRegistry(ShaderFeature3D.values);
}();

/// The lighting features `FLUTTER_SCENE_LEAN_LIGHTING` compiles out together,
/// as first-lane bits.
@internal
final int leanLightingFeatureBits =
    ShaderFeature3D.irradianceField.bit |
    ShaderFeature3D.rectAreaLights.bit |
    ShaderFeature3D.environmentBlending.bit |
    ShaderFeature3D.parallaxReflection.bit |
    ShaderFeature3D.ambientOcclusion.bit |
    ShaderFeature3D.pointShadows.bit;

ShaderKey _key(int bits) => ShaderKey.lanes(bits, 0);

/// The first-lane feature bits a draw needs.
///
/// [material] is what the material itself needs and [lighting] what
/// `lightingShaderFeatureBits` gives for the draw. A [text] draw shades glyph
/// quads, which take none of the material's own features.
@internal
int neededShaderFeatureBits({
  required int material,
  required bool shadows,
  required bool radianceCube,
  required bool debugViews,
  required bool text,
  required int lighting,
}) {
  var bits = lighting;
  if (shadows) bits |= ShaderFeature3D.shadows.bit;
  if (radianceCube) bits |= ShaderFeature3D.radianceCube.bit;
  if (debugViews) bits |= ShaderFeature3D.debugViews.bit;
  return bits | (text ? ShaderFeature3D.text.bit : material);
}

/// The defines the standard lit source (`flutter_scene_standard.frag`) is
/// compiled with to make the variant that carries exactly [key].
@internal
List<String> standardVariantDefines(ShaderKey key) {
  final defines = shaderFeatures3D.definesFor(
    key,
    relevant: ShaderKey.of(ShaderFeature3D.values),
  );
  if (!key.has(ShaderFeature3D.text)) return defines;
  // A glyph quad's shader does not declare the occlusion sampler at all,
  // where the define that compiles occlusion out keeps it declared.
  return [
    for (final define in defines)
      if (define != ShaderFeature3D.ambientOcclusion.define) define,
    'FLUTTER_SCENE_SKIP_SSAO',
  ];
}

/// The variants of a lit engine entry family named [prefix] (`Standard`,
/// `StandardLightmap` or `StandardParallax`), which carry [material], plus
/// the text variants every family shares.
///
/// Each family is the full and lean lighting tiers, with and without shadows,
/// for both radiance layouts.
@internal
List<ShaderVariant> standardFragmentVariants(String prefix, int material) {
  final shadows = ShaderFeature3D.shadows.bit;
  final cube = ShaderFeature3D.radianceCube.bit;
  final full = leanLightingFeatureBits;
  // Text skips screen-space occlusion (FLUTTER_SCENE_SKIP_SSAO).
  final text =
      ShaderFeature3D.text.bit | (full ^ ShaderFeature3D.ambientOcclusion.bit);
  return [
    ShaderVariant('${prefix}Fragment', _key(material | full | shadows)),
    ShaderVariant(
      '${prefix}CubeFragment',
      _key(material | full | shadows | cube),
    ),
    ShaderVariant('${prefix}NoShadowFragment', _key(material | full)),
    ShaderVariant(
      '${prefix}NoShadowCubeFragment',
      _key(material | full | cube),
    ),
    ShaderVariant('${prefix}LeanFragment', _key(material | shadows)),
    ShaderVariant('${prefix}LeanCubeFragment', _key(material | shadows | cube)),
    ShaderVariant('${prefix}LeanNoShadowFragment', _key(material)),
    ShaderVariant('${prefix}LeanNoShadowCubeFragment', _key(material | cube)),
    // Text draws take no material features, so every family shares one set.
    ShaderVariant('StandardTextFragment', _key(text | shadows)),
    ShaderVariant('StandardTextCubeFragment', _key(text | shadows | cube)),
    ShaderVariant('StandardTextNoShadowFragment', _key(text)),
    ShaderVariant('StandardTextNoShadowCubeFragment', _key(text | cube)),
  ];
}

/// [variants] and a twin of each built with the surface debug views.
@internal
List<ShaderVariant> withDebugViewTwins(List<ShaderVariant> variants) => [
  ...variants,
  for (final variant in variants)
    ShaderVariant(
      '${variant.name}$debugViewsEntrySuffix',
      variant.features.withFeature(ShaderFeature3D.debugViews),
    ),
];
