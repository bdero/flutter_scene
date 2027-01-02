// The entries of the engine's shader bundles that the build writes from the
// shader feature registry in place of a source file each: the standard lit
// entries, and the depth passes of a surface feature.

import 'package:scene_3d/src/material/shader_features.dart';

/// The source every standard lit entry includes, relative to the package.
const String standardSourceFile = 'shaders/flutter_scene_standard.frag';

/// The manifest key that holds the defines an entry's source is compiled
/// with. The build writes them ahead of an include of the entry's `file`,
/// since the compiler takes no defines per entry.
const String manifestDefinesKey = 'defines';

/// A pass of the built-in material that writes depth or coverage from its
/// surface, which a surface feature has its own entry of.
enum SurfacePass {
  /// The coverage pre-draw ahead of the lit draw.
  coverage('Coverage', 'shaders/flutter_scene_coverage.frag'),

  /// Shadow maps.
  depthOnly('DepthOnly', 'shaders/flutter_scene_depth_only_masked.frag'),

  /// The camera depth prepass.
  linearDepth('LinearDepth', 'shaders/flutter_scene_linear_depth_masked.frag'),

  /// The camera depth and normal prepass.
  linearDepthNormal(
    'LinearDepthNormal',
    'shaders/flutter_scene_linear_depth_normal_masked.frag',
  );

  const SurfacePass(this.stem, this.sourceFile);

  /// The pass's part of an entry name.
  final String stem;

  /// The source every entry of the pass includes, relative to the package.
  final String sourceFile;

  /// The entry of this pass in the surface feature family named [family], or
  /// with [clip] its twin that also tests the user clip planes.
  String entryName(String family, {bool clip = false}) =>
      '$family$stem${clip ? 'Clip' : ''}Fragment';
}

/// The define that adds the user clip plane test to a cutting fragment.
const String clipPlanesDefine = 'FLUTTER_SCENE_CLIP_PLANES';

/// The define that cuts a parallax silhouette into the surface passes.
const String parallaxSilhouetteDefine = 'FLUTTER_SCENE_PARALLAX_SILHOUETTE';

/// The define that reads the surface passes' slots by triplanar projection.
const String triplanarDefine = 'FLUTTER_SCENE_TRIPLANAR';

/// The define under which a vertex stage writes the rest pose into the UV and
/// tangent varyings, for a surface mapped in the mesh's own space.
const String restPoseVaryingsDefine = 'FLUTTER_SCENE_REST_POSE_VARYINGS';

/// A kind of mesh the engine has a vertex stage for, which a surface feature
/// that reads the rest pose has its own entry of.
enum RestPoseVertex {
  unskinned('Unskinned', 'shaders/flutter_scene_unskinned.vert'),
  skinned('Skinned', 'shaders/flutter_scene_skinned.vert'),
  morphedUnskinned(
    'MorphedUnskinned',
    'shaders/flutter_scene_morphed_unskinned.vert',
  ),
  morphedSkinned(
    'MorphedSkinned',
    'shaders/flutter_scene_morphed_skinned.vert',
  );

  const RestPoseVertex(this.stem, this.sourceFile);

  /// The mesh kind's part of an entry name.
  final String stem;

  /// The vertex stage every entry of the kind includes, relative to the
  /// package.
  final String sourceFile;

  /// The entry of this kind in the surface feature family named [family].
  String entryName(String family) => '$family${stem}Vertex';
}

/// The rest pose vertex entries of the feature family named [family], by
/// entry name.
Map<String, Object?> restPoseVertexManifestEntries(String family) => {
  for (final vertex in RestPoseVertex.values)
    vertex.entryName(family): <String, Object?>{
      'type': 'vertex',
      'file': vertex.sourceFile,
      manifestDefinesKey: const [restPoseVaryingsDefine],
    },
};

/// The surface pass entries of the feature family named [family], by entry
/// name, each the pass's source under [defines], and each one's twin that
/// also tests the user clip planes.
Map<String, Object?> surfacePassManifestEntries(
  String family,
  List<String> defines,
) => {
  for (final pass in SurfacePass.values) ...{
    pass.entryName(family): <String, Object?>{
      'type': 'fragment',
      'file': pass.sourceFile,
      manifestDefinesKey: defines,
    },
    pass.entryName(family, clip: true): <String, Object?>{
      'type': 'fragment',
      'file': pass.sourceFile,
      manifestDefinesKey: [...defines, clipPlanesDefine],
    },
  },
};

/// The surface pass entries of the engine bundle [bundle], by entry name. The
/// parallax bundle holds the silhouette's, and the triplanar bundle its own
/// with the vertex stages that pass the rest pose. Empty for any other bundle.
Map<String, Object?> surfaceManifestEntries(String bundle) => switch (bundle) {
  'parallax' => surfacePassManifestEntries('Parallax', const [
    parallaxSilhouetteDefine,
  ]),
  'triplanar' => {
    ...surfacePassManifestEntries('Triplanar', const [triplanarDefine]),
    ...restPoseVertexManifestEntries('Triplanar'),
  },
  _ => const {},
};

/// Every entry of the engine bundle [bundle] that the build writes from the
/// registry, the standard lit entries and the surface passes.
Map<String, Object?> generatedManifestEntries(String bundle) => {
  ...standardManifestEntries(bundle),
  ...surfaceManifestEntries(bundle),
};

/// The standard lit entries of the engine bundle [bundle] (`base`,
/// `parallax`, `triplanar` or `canvas`), by entry name, each the standard
/// source under the defines of its shader key. Empty for any other bundle.
///
/// The base bundle holds the plain and lightmapped families, the parallax
/// and triplanar bundles their own, and the canvas bundle the entries that
/// shade glyph quads, which every family shares.
Map<String, Object?> standardManifestEntries(String bundle) {
  bool text(String name) => name.startsWith('StandardText');
  final variants = switch (bundle) {
    'base' => [
      ...standardFragmentVariants('Standard', 0),
      ...standardFragmentVariants(
        'StandardLightmap',
        ShaderFeature3D.lightmap.bit,
      ),
    ].where((variant) => !text(variant.name)),
    'parallax' => standardFragmentVariants(
      'StandardParallax',
      ShaderFeature3D.parallaxOcclusion.bit,
    ).where((variant) => !text(variant.name)),
    'triplanar' => standardFragmentVariants(
      'StandardTriplanar',
      ShaderFeature3D.triplanar.bit,
    ).where((variant) => !text(variant.name)),
    'canvas' => standardFragmentVariants(
      'Standard',
      0,
    ).where((variant) => text(variant.name)),
    _ => const <Never>[],
  };
  return {
    for (final variant in variants)
      variant.name: <String, Object?>{
        'type': 'fragment',
        'file': standardSourceFile,
        manifestDefinesKey: standardVariantDefines(variant.features),
      },
  };
}

/// [manifest], the entries a bundle's `.shaderbundle.json` lists, with the
/// standard lit entries of [bundle] added.
Map<String, Object?> withStandardEntries(
  Map<String, Object?> manifest,
  String bundle,
) => {...manifest, ...standardManifestEntries(bundle)};

/// [manifest] with every entry the registry writes for [bundle] added.
Map<String, Object?> withGeneratedEntries(
  Map<String, Object?> manifest,
  String bundle,
) => {...manifest, ...generatedManifestEntries(bundle)};
