import 'package:scene_core/src/base/foundation.dart' show internal;

import 'shader_features.dart';

/// The family of lit entries a built-in material draws with.
///
/// Each family past [plain] is the same shaders built with one layout
/// feature, under a name that carries its [suffix]. A material draws with
/// exactly one, since no family combines two features.
// TODO(surface-layout-pairs): build families for pairs (a lightmap with
// parallax, say), which multiplies the entries by the pairs wanted.
@internal
enum SurfaceLayout {
  /// No layout feature.
  plain('', null),

  /// Diffuse ambient from a baked lightmap.
  lightmap('Lightmap', ShaderFeature3D.lightmap),

  /// Parallax occlusion.
  parallax('Parallax', ShaderFeature3D.parallaxOcclusion),

  /// Every slot read by triplanar projection.
  triplanar('Triplanar', ShaderFeature3D.triplanar);

  const SurfaceLayout(this.suffix, this.feature);

  /// What an entry's name gains in this family.
  final String suffix;

  /// The feature the family's entries are built with.
  final ShaderFeature3D? feature;

  /// [feature]'s bit in a shader key, zero for [plain].
  int get bit => feature?.bit ?? 0;

  /// The name of the standard lit family's entries, ahead of their variant.
  String get standardPrefix => 'Standard$suffix';

  /// The entry of [material]'s shaded bundle entry in this family.
  String entryName(String material) => '$material$suffix';
}
