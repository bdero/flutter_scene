import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/generated_assets/generated_assets.dart'
    show debugViewsEntrySuffix;
import 'package:scene_core/src/shader_variants/shader_feature.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene3d/src/generated_assets/lighting_features.dart';
import 'package:scene3d/src/shader_variants/material_feature_rules.dart';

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
  ),

  // The four below are parts of shadow sampling, so only a variant that
  // carries [shadows] carries any of them (see [shadowPathFeatureBits]).

  /// Spot-light shadows.
  spotShadows(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_SPOT_SHADOWS',
    defineWhenOff: true,
  ),

  /// The sun's percentage-closer soft shadow filter.
  pcssShadows(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PCSS_SHADOWS',
    defineWhenOff: true,
  ),

  /// The sun's variance shadow map filter.
  varianceShadows(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_VARIANCE_SHADOWS',
    defineWhenOff: true,
  ),

  /// The tint of colored translucent casters in the sun's shadow.
  shadowTransmission(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_SHADOW_TRANSMISSION',
    defineWhenOff: true,
  ),

  /// The loop over point, spot and area lights and directional lights past
  /// the first, which rect area lights and spot and point shadows run in.
  punctualLights(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PUNCTUAL_LIGHTS',
    defineWhenOff: true,
  ),

  // The physical extensions below exist only in physical shaders, so only a
  // physical key carries any (see [physicalExtensionFeatureBits]).

  /// Specular and specular color textures.
  specularMap(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PHYSICAL_SPECULAR_MAP',
    defineWhenOff: true,
  ),

  /// A clearcoat layer.
  clearcoat(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PHYSICAL_CLEARCOAT',
    defineWhenOff: true,
  ),

  /// A sheen lobe.
  sheen(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PHYSICAL_SHEEN',
    defineWhenOff: true,
  ),

  /// Light transmitted diffusely through the surface.
  diffuseTransmission(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PHYSICAL_DIFFUSE_TRANSMISSION',
    defineWhenOff: true,
  ),

  /// A thin-film interference layer.
  iridescence(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PHYSICAL_IRIDESCENCE',
    defineWhenOff: true,
  ),

  /// An anisotropic specular lobe.
  anisotropy(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_PHYSICAL_ANISOTROPY',
    defineWhenOff: true,
  ),

  /// Reads every texture slot by triplanar projection in place of the
  /// mesh's UVs.
  triplanar(
    ShaderFeatureGroup.material,
    ShaderFeatureKind.layout,
    define: 'FLUTTER_SCENE_TRIPLANAR',
  ),

  /// The cross-fade between the sun's shadow cascades. It samples in a loop
  /// over the cascades, where a shader without it samples one. A part of
  /// shadow sampling like the four kinds above, and the one the lean variants
  /// leave out. Last, so the bits of the features above stay where they were.
  cascadeBlending(
    ShaderFeatureGroup.scene,
    ShaderFeatureKind.optional,
    define: 'FLUTTER_SCENE_NO_CASCADE_BLENDING',
    defineWhenOff: true,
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

  // Glyph quads carry no lightmap coordinates, march no parallax and are
  // read by their own UVs.
  @override
  List<ShaderFeature> get excludes => switch (this) {
    text => const [lightmap, parallaxOcclusion, triplanar],
    _ => const [],
  };

  /// This feature's bit in a key's first lane. Every feature here is below
  /// 32, which [shaderFeatures3D] is built to check.
  int get bit => 1 << index;

  /// The feature a build can compile out with the same effect, or null for
  /// one a build compiles out of every variant and no key names.
  // TODO(shader-variants-filter-features): key the bilinear shadow filter, the
  // advanced occlusion layouts and light profiles too, so a variant can leave
  // them out.
  static ShaderFeature3D? of(LightingFeature feature) => switch (feature) {
    LightingFeature.irradianceField => irradianceField,
    LightingFeature.rectAreaLights => rectAreaLights,
    LightingFeature.environmentBlending => environmentBlending,
    LightingFeature.parallaxReflection => parallaxReflection,
    LightingFeature.ambientOcclusion => ambientOcclusion,
    LightingFeature.pointShadows => pointShadows,
    LightingFeature.cascadeBlending => cascadeBlending,
    LightingFeature.spotShadows => spotShadows,
    LightingFeature.pcssShadows => pcssShadows,
    LightingFeature.varianceShadows => varianceShadows,
    LightingFeature.shadowTransmission => shadowTransmission,
    LightingFeature.bilinearShadows ||
    LightingFeature.advancedAmbientOcclusion ||
    LightingFeature.lightProfiles => null,
  };

  /// The physical extension the `PhysicallyBasedFeature` named [name] turns
  /// on, or null for one that is not an extension.
  static ShaderFeature3D? ofPhysicallyBasedFeature(String name) =>
      switch (name) {
        PhysicallyBasedFeatureName.specularMap => specularMap,
        PhysicallyBasedFeatureName.clearcoat => clearcoat,
        PhysicallyBasedFeatureName.sheen => sheen,
        PhysicallyBasedFeatureName.diffuseTransmission => diffuseTransmission,
        PhysicallyBasedFeatureName.iridescence => iridescence,
        PhysicallyBasedFeatureName.anisotropy => anisotropy,
        _ => null,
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

/// The parts of shadow sampling a variant can be built without, as
/// first-lane bits. A shader that samples no shadow atlas holds none of
/// them, so only a key with [ShaderFeature3D.shadows] carries any, and a
/// draw needs one only while it samples the atlas.
@internal
final int shadowPathFeatureBits =
    ShaderFeature3D.spotShadows.bit |
    ShaderFeature3D.pcssShadows.bit |
    ShaderFeature3D.varianceShadows.bit |
    ShaderFeature3D.shadowTransmission.bit |
    ShaderFeature3D.cascadeBlending.bit;

/// The lighting every lit generic variant has, lean ones included, that a
/// variant built for an app can leave out, as first-lane bits.
@internal
final int baseLightingFeatureBits = ShaderFeature3D.punctualLights.bit;

/// Every lighting feature a build or a variant can leave out, as first-lane
/// bits.
@internal
final int lightingFeatureBitsMask =
    leanLightingFeatureBits | shadowPathFeatureBits | baseLightingFeatureBits;

/// The physical extensions, as first-lane bits. Every generic physical
/// shader carries all of them, and a variant built for one definition the
/// ones it lists.
@internal
final int physicalExtensionFeatureBits =
    ShaderFeature3D.specularMap.bit |
    ShaderFeature3D.clearcoat.bit |
    ShaderFeature3D.sheen.bit |
    ShaderFeature3D.diffuseTransmission.bit |
    ShaderFeature3D.iridescence.bit |
    ShaderFeature3D.anisotropy.bit;

/// The physical extension bits of the `PhysicallyBasedFeature`s [names].
@internal
int physicalExtensionBitsOf(Iterable<String> names) {
  var bits = 0;
  for (final name in names) {
    bits |= ShaderFeature3D.ofPhysicallyBasedFeature(name)?.bit ?? 0;
  }
  return bits;
}

ShaderKey _key(int bits) => ShaderKey.lanes(bits, 0);

/// The first-lane feature bits a draw needs.
///
/// [material] is what the material itself needs and [lighting] what
/// `lightingShaderFeatureBits` gives for the draw. A [text] draw shades glyph
/// quads, which take none of the material's own features. [shadows] is
/// whether the frame has a shadow atlas, and the draw samples it only when
/// its node also [receivesShadows].
@internal
int neededShaderFeatureBits({
  required int material,
  required bool shadows,
  bool receivesShadows = true,
  required bool radianceCube,
  required bool debugViews,
  required bool text,
  required int lighting,
}) {
  var bits = lighting;
  if (shadows && receivesShadows) {
    bits |= ShaderFeature3D.shadows.bit;
  } else {
    // With no atlas to sample, no part of its sampling runs.
    bits &= ~shadowPathFeatureBits;
  }
  if (radianceCube) bits |= ShaderFeature3D.radianceCube.bit;
  if (debugViews) bits |= ShaderFeature3D.debugViews.bit;
  return bits | (text ? ShaderFeature3D.text.bit : material);
}

/// The defines the standard lit source (`flutter_scene_standard.frag`) is
/// compiled with to make the variant that carries exactly [key].
@internal
List<String> standardVariantDefines(ShaderKey key) {
  // A variant that samples no shadow atlas has none of its parts to leave
  // out.
  // The standard source has no physical extensions to leave out.
  var relevant = ShaderKey.of(
    ShaderFeature3D.values,
  ).without(ShaderKey.lanes(physicalExtensionFeatureBits, 0));
  if (!key.has(ShaderFeature3D.shadows)) {
    relevant = relevant.without(ShaderKey.lanes(shadowPathFeatureBits, 0));
  }
  final defines = shaderFeatures3D.definesFor(key, relevant: relevant);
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
  // An entry that samples the shadow atlas holds every part of doing so, but
  // for a lean one, which blends no cascades.
  final shadows = ShaderFeature3D.shadows.bit | shadowPathFeatureBits;
  final leanShadows = shadows & ~ShaderFeature3D.cascadeBlending.bit;
  final cube = ShaderFeature3D.radianceCube.bit;
  final full = leanLightingFeatureBits;
  // Every entry, lean or not, loops over the punctual lights.
  material |= baseLightingFeatureBits;
  // Text skips screen-space occlusion (FLUTTER_SCENE_SKIP_SSAO).
  final text =
      ShaderFeature3D.text.bit |
      baseLightingFeatureBits |
      (full ^ ShaderFeature3D.ambientOcclusion.bit);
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
    ShaderVariant('${prefix}LeanFragment', _key(material | leanShadows)),
    ShaderVariant(
      '${prefix}LeanCubeFragment',
      _key(material | leanShadows | cube),
    ),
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
