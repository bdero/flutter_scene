// A blended material casts no shadow unless it asks to.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/render/shadow_encoder.dart'
    show materialCastsDepthShadow;

void main() {
  test('a blended material casts a shadow only when asked to', () {
    final material = PhysicallyBasedMaterial()..alphaMode = AlphaMode.blend;
    expect(material.castsShadowWhenTranslucent, isFalse);
    expect(materialCastsDepthShadow(material), isFalse);

    material.castsShadowWhenTranslucent = true;
    expect(materialCastsDepthShadow(material), isTrue);

    material.alphaMode = AlphaMode.opaque;
    expect(materialCastsDepthShadow(material), isTrue);
  });
}
