/// Which fragment entries a `.fmat` surface material is built into, the
/// features each carries, and the defines that make an entry from its key.
///
/// Pure, and shared by the build, the link hook's plan and the runtime, so a
/// variant's key always says what its shader holds.
library;

import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart';
import 'package:scene_3d/src/fmat/fmat_emitter.dart';
import 'package:scene_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_3d/src/material/shader_features.dart';

/// Whether [material]'s shaders leave screen-space occlusion out whatever
/// the frame does, as its text variants always do.
bool fmatSkipsOcclusion(FmatDocument material) =>
    material.engineInputs.contains('filtered_scene_color') ||
    !material.environmentLighting;

/// [fmatSkipsOcclusion] for a material's sidecar [metadata].
bool sidecarSkipsOcclusion(Map<String, Object?> metadata) =>
    (metadata['engine_inputs'] is List &&
        (metadata['engine_inputs']! as List).contains(
          'filtered_scene_color',
        )) ||
    metadata['environment_lighting'] == false;

/// The defines every shaded entry of one material bundle is built under,
/// whatever its key: the surface debug views when the build has them, and
/// each lighting feature it compiles out.
List<String> fmatBundleDefines({
  required bool debugViews,
  required Set<LightingFeature> compiledOutLighting,
}) => [
  if (debugViews) kDebugViewsDefine,
  for (final feature in LightingFeature.values)
    if (compiledOutLighting.contains(feature)) feature.define,
];

/// The first-lane lighting feature bits a generic entry of a material
/// carries: every one a build can leave out for a [lit] material, less
/// screen-space occlusion when the entry skips it.
///
/// A feature the build compiled out stays in the key, as it does in the
/// engine's own entries. No draw needs it, so it never decides a choice.
int fmatLightingFeatureBits({required bool lit, required bool skipsOcclusion}) {
  if (!lit) return 0;
  final lean = skipsOcclusion
      ? leanLightingFeatureBits ^ ShaderFeature3D.ambientOcclusion.bit
      : leanLightingFeatureBits;
  return lean | baseLightingFeatureBits;
}

/// The physical extension bits a generic entry of [material] carries, every
/// one for a physical material and none otherwise. A glyph quad's entry takes
/// none of them, since text draws need none.
int fmatExtensionFeatureBits(FmatDocument material) =>
    material.shadingModel == FmatShadingModel.physical
    ? physicalExtensionFeatureBits
    : 0;

/// The generic fragment entries [material] is built into, each with the
/// features its shader carries.
///
/// A lit material with [shadowTwins] has a no-shadow entry and a `Shadow`
/// one, and without them one entry that samples the shadow atlas.
/// [lightmapTwin], [parallaxTwin], [triplanarTwin] and [textTwin] each add a
/// family of
/// entries, and a material that samples the environment has a `Cube` twin of
/// every entry.
List<ShaderVariant> fmatFragmentVariants(
  FmatDocument material, {
  bool shadowTwins = false,
  bool lightmapTwin = false,
  bool parallaxTwin = false,
  bool triplanarTwin = false,
  bool textTwin = false,
}) {
  final lit = material.shadingModel != FmatShadingModel.unlit;
  final cube = materialSamplesEnvironment(material);
  final lighting =
      fmatLightingFeatureBits(
        lit: lit,
        skipsOcclusion: fmatSkipsOcclusion(material),
      ) |
      fmatExtensionFeatureBits(material);
  // An entry that samples the shadow atlas holds every part of doing so.
  final shadows = ShaderFeature3D.shadows.bit | shadowPathFeatureBits;
  final name = material.name;
  final variants = <ShaderVariant>[];
  void add(String entry, int bits) {
    variants.add(ShaderVariant(entry, ShaderKey.lanes(bits, 0)));
    if (cube) {
      variants.add(
        ShaderVariant(
          radianceCubeEntryName(entry),
          ShaderKey.lanes(bits | ShaderFeature3D.radianceCube.bit, 0),
        ),
      );
    }
  }

  for (final (entry, bits) in [
    (name, lighting),
    if (lit && lightmapTwin)
      (lightmapEntryName(name), lighting | ShaderFeature3D.lightmap.bit),
    if (lit && parallaxTwin)
      (
        parallaxEntryName(name),
        lighting | ShaderFeature3D.parallaxOcclusion.bit,
      ),
    if (lit && triplanarTwin)
      (triplanarEntryName(name), lighting | ShaderFeature3D.triplanar.bit),
    if (textTwin)
      (
        textEntryName(name),
        fmatLightingFeatureBits(lit: lit, skipsOcclusion: true) |
            ShaderFeature3D.text.bit,
      ),
  ]) {
    if (lit && shadowTwins) {
      add(entry, bits);
      add('${entry}Shadow', bits | shadows);
    } else {
      add(entry, lit ? bits | shadows : bits);
    }
  }
  return variants;
}

/// The defines [material]'s fragment source is compiled with to make the
/// variant that carries exactly [key], apart from the text one, which
/// `emitFragmentGlsl` takes as its own argument.
///
/// A feature the entry cannot carry (a lighting feature of an unlit material,
/// occlusion where the entry skips it) gives no define either way.
List<String> fmatVariantDefines(FmatDocument material, ShaderKey key) {
  final lit = material.shadingModel != FmatShadingModel.unlit;
  var relevant =
      ShaderFeature3D.lightmap.bit |
      ShaderFeature3D.parallaxOcclusion.bit |
      ShaderFeature3D.triplanar.bit |
      ShaderFeature3D.radianceCube.bit;
  if (lit) {
    relevant |=
        ShaderFeature3D.shadows.bit |
        fmatLightingFeatureBits(
          lit: true,
          skipsOcclusion:
              key.has(ShaderFeature3D.text) || fmatSkipsOcclusion(material),
        );
    // The parts of shadow sampling exist only where the atlas is sampled.
    if (key.has(ShaderFeature3D.shadows)) relevant |= shadowPathFeatureBits;
  }
  if (!key.has(ShaderFeature3D.text)) {
    relevant |= fmatExtensionFeatureBits(material);
  }
  return shaderFeatures3D.definesFor(
    key,
    relevant: ShaderKey.lanes(relevant, 0),
  );
}

/// The uniform block and samplers the runtime binds by name for each of
/// [material]'s shaded fragment entries.
List<String> fmatBoundResources(FmatDocument material) => [
  if (material.uniformParameters.isNotEmpty) kMaterialParamsBlock,
  for (final parameter in material.fragmentSamplerParameters) parameter.name,
];

/// The family the variants built for one definition of an app's or a
/// package's `.fmat` belong to: the [package] that owns the material, its
/// [source] path in that package, and the definition's [features].
///
/// The build names the variants by it and a loaded material asks for it, so
/// a material only ever joins variants compiled for its own features.
String fmatVariantFamily(
  String package,
  String source,
  Iterable<String> features,
) {
  final id = source.endsWith('.fmat')
      ? source.substring(0, source.length - '.fmat'.length)
      : source;
  return '$package/$id[${(features.toList()..sort()).join(',')}]';
}
