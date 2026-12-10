// The standard lit entries of the engine's shader bundles, which the build
// writes from the shader feature registry in place of a source file each.

import 'package:scene_world_3d/src/material/shader_features.dart';

/// The source every standard lit entry includes, relative to the package.
const String standardSourceFile = 'shaders/flutter_scene_standard.frag';

/// The manifest key that holds the defines an entry's source is compiled
/// with. The build writes them ahead of an include of the entry's `file`,
/// since the compiler takes no defines per entry.
const String manifestDefinesKey = 'defines';

/// The standard lit entries of the engine bundle [bundle] (`base`,
/// `parallax` or `canvas`), by entry name, each the standard source under
/// the defines of its shader key. Empty for any other bundle.
///
/// The base bundle holds the plain and lightmapped families, the parallax
/// bundle the parallax occlusion one, and the canvas bundle the entries
/// that shade glyph quads, which every family shares.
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
