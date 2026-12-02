// Bent normals are only computed when ambient occlusion is enabled in the
// ground-truth horizon mode. A contact-shadow-only chain (enabled == false)
// runs the obscurance shader and packs no bent normals into the texture.

import 'package:scene_world_3d/src/ambient_occlusion.dart';
import 'package:scene_world_3d/src/render/ssao_pass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
