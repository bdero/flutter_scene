import 'package:scene_core/src/generated_assets/generated_assets.dart';

import '../fmat/material_registry.dart';
import '../texture/texture2d.dart';
import 'preprocessed_material.dart';

/// Loads the built-in two-sided hair card material with alpha-to-coverage.
///
/// [atlas] has sRGB pigment in RGB and linear coverage in alpha. The mesh's
/// U axis runs across a card and V runs along it. Optionally supply [flow] as
/// a linear data texture in the same UV layout. Its RG channels encode a
/// signed tangent-plane direction remapped to [0, 1].
///
/// Use MSAA on the scene for multisampled coverage.
Future<PreprocessedMaterial> loadHairCardMaterial({
  required Texture2D atlas,
  Texture2D? flow,
  double roughness = .70,
  double anisotropy = .56,
  double coverageScale = 1,
  double diffuseTransmission = .10,
}) async {
  if (!roughness.isFinite ||
      roughness < 0 ||
      roughness > 1 ||
      !anisotropy.isFinite ||
      anisotropy < 0 ||
      anisotropy > 1 ||
      !coverageScale.isFinite ||
      coverageScale < 0 ||
      !diffuseTransmission.isFinite ||
      diffuseTransmission < 0 ||
      diffuseTransmission > 1) {
    throw ArgumentError('Invalid hair card material settings.');
  }
  final material = await loadFmatMaterial(
    'assets/materials/hair_card.fmat',
    package: engineAssetPackage,
    bundleName: 'physical',
  );
  material.parameters
    ..setTexture('atlas', atlas.gpuTexture, sampler: atlas.sampledSampler)
    ..setFloat('roughness', roughness)
    ..setFloat('anisotropy', anisotropy)
    ..setFloat('coverage_scale', coverageScale)
    ..setFloat('diffuse_transmission', diffuseTransmission);
  if (flow != null) {
    material.parameters
      ..setTexture('flow', flow.gpuTexture, sampler: flow.sampledSampler)
      ..setFloat('use_flow', 1);
  }
  return material;
}
