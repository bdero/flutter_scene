// Bent normals are only computed when ambient occlusion is enabled in the
// ground-truth horizon mode. A contact-shadow-only chain (enabled == false)
// runs the obscurance shader and packs no bent normals into the texture.

import 'package:scene_world_3d/src/ambient_occlusion.dart';
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_world_3d/src/render/ssao_pass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The lit shaders pick their occlusion read from ssao_lighting.z (bent
  // normals) and camera_up.w (indirect light), never from the compiled-out
  // set, so a material built without advanced AO reads any engine's texture
  // correctly as long as both flags are 0 exactly when the blur packs depth.
  test('the lit layout flags match the texture the blur writes', () {
    var advancedLayouts = 0;
    for (final compiledOut in [
      const <LightingFeature>{},
      const {LightingFeature.advancedAmbientOcclusion},
    ]) {
      for (final method in AmbientOcclusionMethod.values) {
        for (final bitmask in [false, true]) {
          for (final bent in [false, true]) {
            for (final indirect in [0.0, 0.5]) {
              final settings = AmbientOcclusionSettings()
                ..enabled = true
                ..method = method
                ..visibilityBitmask = bitmask
                ..bentNormals = bent
                ..indirectLight = indirect;
              final bentFlag = ambientOcclusionCarriesBentNormals(
                settings,
                compiledOut: compiledOut,
              );
              final indirectFlag = ambientOcclusionCarriesIndirectLight(
                settings,
                compiledOut: compiledOut,
              );
              final packsDepth = ambientOcclusionPacksDepth(
                settings,
                compiledOut: compiledOut,
              );
              final reason = '$compiledOut $method $bitmask $bent $indirect';
              expect(packsDepth, !bentFlag && !indirectFlag, reason: reason);
              expect(bentFlag && indirectFlag, isFalse, reason: reason);
              if (compiledOut.isNotEmpty) {
                expect(packsDepth, isTrue, reason: reason);
              } else if (!packsDepth) {
                advancedLayouts++;
              }
            }
          }
        }
      }
    }
    // Two bent normal and two indirect light combinations.
    expect(advancedLayouts, 4);
  });

  test('ambientOcclusionCarriesBentNormals is false when AO is disabled', () {
    final settings = AmbientOcclusionSettings()
      ..enabled = false
      ..method = AmbientOcclusionMethod.groundTruth
      ..visibilityBitmask = false
      ..bentNormals = true;

    expect(ambientOcclusionCarriesBentNormals(settings), isFalse);
  });

  test(
    'ambientOcclusionCarriesBentNormals requires enabled ground-truth horizon mode',
    () {
      final horizon = AmbientOcclusionSettings()
        ..enabled = true
        ..method = AmbientOcclusionMethod.groundTruth
        ..visibilityBitmask = false
        ..bentNormals = true;
      expect(ambientOcclusionCarriesBentNormals(horizon), isTrue);

      final bitmask = AmbientOcclusionSettings()
        ..enabled = true
        ..method = AmbientOcclusionMethod.groundTruth
        ..visibilityBitmask = true
        ..bentNormals = true;
      expect(ambientOcclusionCarriesBentNormals(bitmask), isFalse);

      final obscurance = AmbientOcclusionSettings()
        ..enabled = true
        ..method = AmbientOcclusionMethod.obscurance
        ..bentNormals = true;
      expect(ambientOcclusionCarriesBentNormals(obscurance), isFalse);

      final disabledBentNormals = AmbientOcclusionSettings()
        ..enabled = true
        ..method = AmbientOcclusionMethod.groundTruth
        ..visibilityBitmask = false
        ..bentNormals = false;
      expect(ambientOcclusionCarriesBentNormals(disabledBentNormals), isFalse);
    },
  );
}
