/// Which features a physically based material's values need.
///
/// Pure, and shared by the material itself, the importers and the build, so
/// the definition the build plans for a file is the one the file's materials
/// get when it loads.
library;

/// The names of `PhysicallyBasedFeature`'s constants.
abstract final class PhysicallyBasedFeatureName {
  static const normalMap = 'normal_map';
  static const specularMap = 'specular_map';
  static const clearcoat = 'clearcoat';
  static const sheen = 'sheen';
  static const transmission = 'transmission';
  static const diffuseTransmission = 'diffuse_transmission';
  static const iridescence = 'iridescence';
  static const anisotropy = 'anisotropy';
  static const lightmap = 'lightmap';
  static const parallaxOcclusion = 'parallax_occlusion';
  static const triplanar = 'triplanar';

  /// The features one opaque physical shader carries together.
  static const Set<String> extensions = {
    specularMap,
    clearcoat,
    sheen,
    diffuseTransmission,
    iridescence,
    anisotropy,
  };
}

/// The features a material read from a file is defined with: the standard
/// definition's, plus each one its values use.
///
/// A file never carries a lightmap.
List<String> importedPhysicallyBasedFeatures({
  bool specularTextures = false,
  double clearcoat = 0.0,
  bool sheen = false,
  double transmission = 0.0,
  double diffuseTransmission = 0.0,
  double iridescence = 0.0,
  double anisotropy = 0.0,
  double parallaxScale = 0.0,
  double triplanarScale = 0.0,
}) => [
  PhysicallyBasedFeatureName.normalMap,
  if (specularTextures) PhysicallyBasedFeatureName.specularMap,
  if (clearcoat > 0.0) PhysicallyBasedFeatureName.clearcoat,
  if (sheen) PhysicallyBasedFeatureName.sheen,
  if (transmission > 0.0) PhysicallyBasedFeatureName.transmission,
  if (diffuseTransmission > 0.0) PhysicallyBasedFeatureName.diffuseTransmission,
  if (iridescence > 0.0) PhysicallyBasedFeatureName.iridescence,
  if (anisotropy != 0.0) PhysicallyBasedFeatureName.anisotropy,
  if (parallaxScale > 0.0) PhysicallyBasedFeatureName.parallaxOcclusion,
  if (triplanarScale > 0.0) PhysicallyBasedFeatureName.triplanar,
];
