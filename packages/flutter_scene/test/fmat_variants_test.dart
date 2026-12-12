// The rule naming a `.fmat` surface material's fragment entries, the features
// each carries, and the defines that make an entry from its key.

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_key.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/fmat_variants.dart';

FmatDocument _material(String block) => compileFmat('''
material {
  name: "M",
  $block
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
  }
}
''').material;

// An entry that samples the shadow atlas holds every part of doing so.
final int _shadows = ShaderFeature3D.shadows.bit | shadowPathFeatureBits;
final int _cube = ShaderFeature3D.radianceCube.bit;

// What a lit generic entry carries beside its layout and shadows: the six a
// lean variant leaves out, and the loop over the punctual lights.
final int _lit = leanLightingFeatureBits | baseLightingFeatureBits;
final int _occlusion = ShaderFeature3D.ambientOcclusion.bit;
final int _text = ShaderFeature3D.text.bit;

Map<String, int> _entries(
  FmatDocument material, {
  bool shadowTwins = false,
  bool lightmapTwin = false,
  bool parallaxTwin = false,
  bool textTwin = false,
}) => {
  for (final variant in fmatFragmentVariants(
    material,
    shadowTwins: shadowTwins,
    lightmapTwin: lightmapTwin,
    parallaxTwin: parallaxTwin,
    textTwin: textTwin,
  ))
    variant.name: variant.features.lane0,
};

void main() {
  test('a lit material built without shadow twins samples the atlas in '
      'every entry', () {
    final entries = _entries(_material('shading_model: lit,'));
    expect(entries, {'M': _lit | _shadows, 'MCube': _lit | _shadows | _cube});
  });

  test('shadow twins split each entry, and each family has its own', () {
    final entries = _entries(
      _material('shading_model: lit, text: true,'),
      shadowTwins: true,
      lightmapTwin: true,
      parallaxTwin: true,
      textTwin: true,
    );
    final full = _lit;
    final lightmap = ShaderFeature3D.lightmap.bit;
    final parallax = ShaderFeature3D.parallaxOcclusion.bit;
    // Glyph quads take no screen-space occlusion.
    final text = _text | (full ^ _occlusion);
    expect(entries, {
      'M': full,
      'MCube': full | _cube,
      'MShadow': full | _shadows,
      'MShadowCube': full | _shadows | _cube,
      'MLightmap': full | lightmap,
      'MLightmapCube': full | lightmap | _cube,
      'MLightmapShadow': full | lightmap | _shadows,
      'MLightmapShadowCube': full | lightmap | _shadows | _cube,
      'MParallax': full | parallax,
      'MParallaxCube': full | parallax | _cube,
      'MParallaxShadow': full | parallax | _shadows,
      'MParallaxShadowCube': full | parallax | _shadows | _cube,
      'MText': text,
      'MTextCube': text | _cube,
      'MTextShadow': text | _shadows,
      'MTextShadowCube': text | _shadows | _cube,
    });
  });

  test('an unlit material carries no lighting and has no twins', () {
    expect(
      _entries(
        _material('shading_model: unlit,'),
        shadowTwins: true,
        lightmapTwin: true,
        parallaxTwin: true,
      ),
      {'M': 0},
    );
  });

  test('a material that never samples occlusion does not carry it', () {
    final custom = _material(
      'shading_model: lit, environment_lighting: false,',
    );
    expect(fmatSkipsOcclusion(custom), isTrue);
    expect(_entries(custom), {'M': (_lit ^ _occlusion) | _shadows});
    expect(
      sidecarSkipsOcclusion(const {'environment_lighting': false}),
      isTrue,
    );
    expect(
      sidecarSkipsOcclusion(const {
        'engine_inputs': ['scene_color', 'filtered_scene_color'],
      }),
      isTrue,
    );
    expect(sidecarSkipsOcclusion(const {'engine_inputs': []}), isFalse);
  });

  test('a generic entry needs only the defines of its layout and shadow '
      'twin', () {
    final material = _material('shading_model: lit, text: true,');
    final defines = {
      for (final variant in fmatFragmentVariants(
        material,
        shadowTwins: true,
        lightmapTwin: true,
        textTwin: true,
      ))
        variant.name: fmatVariantDefines(material, variant.features),
    };
    expect(defines['M'], ['FLUTTER_SCENE_SKIP_SHADOWS']);
    expect(defines['MShadow'], isEmpty);
    expect(defines['MShadowCube'], ['FLUTTER_SCENE_RADIANCE_CUBE']);
    expect(defines['MLightmapCube'], [
      'FLUTTER_SCENE_LIGHTMAP',
      'FLUTTER_SCENE_RADIANCE_CUBE',
      'FLUTTER_SCENE_SKIP_SHADOWS',
    ]);
    // The text define is the emitter's own argument, and a text entry takes
    // no define for the occlusion it never samples.
    expect(defines['MTextShadow'], isEmpty);
    expect(defines['MText'], ['FLUTTER_SCENE_SKIP_SHADOWS']);
  });

  test('the generic entries of a physical material carry every extension and '
      'define none out, and its text entries carry none', () {
    final material = _material('shading_model: physical, text: true,');
    final variants = fmatFragmentVariants(
      material,
      shadowTwins: true,
      lightmapTwin: true,
      parallaxTwin: true,
      textTwin: true,
    );
    for (final variant in variants) {
      final extensions = variant.features.lane0 & physicalExtensionFeatureBits;
      final text = variant.features.has(ShaderFeature3D.text);
      expect(extensions, text ? 0 : physicalExtensionFeatureBits);
      expect(
        fmatVariantDefines(material, variant.features),
        everyElement(isNot(startsWith('FLUTTER_SCENE_NO_PHYSICAL'))),
      );
    }
    // A lit material carries none.
    expect([
      for (final variant in fmatFragmentVariants(_material('')))
        variant.features.lane0 & physicalExtensionFeatureBits,
    ], everyElement(0));
    // A key that leaves extensions out defines each of them out.
    expect(
      fmatVariantDefines(
        material,
        ShaderKey.lanes(_lit | _shadows | ShaderFeature3D.clearcoat.bit, 0),
      ),
      [
        'FLUTTER_SCENE_NO_PHYSICAL_SPECULAR_MAP',
        'FLUTTER_SCENE_NO_PHYSICAL_SHEEN',
        'FLUTTER_SCENE_NO_PHYSICAL_DIFFUSE_TRANSMISSION',
        'FLUTTER_SCENE_NO_PHYSICAL_IRIDESCENCE',
        'FLUTTER_SCENE_NO_PHYSICAL_ANISOTROPY',
      ],
    );
    expect(
      physicalExtensionBitsOf(const ['normal_map', 'clearcoat', 'sheen']),
      ShaderFeature3D.clearcoat.bit | ShaderFeature3D.sheen.bit,
    );
  });

  test('a key without a lighting feature defines it out', () {
    final material = _material('shading_model: lit,');
    expect(
      fmatVariantDefines(
        material,
        ShaderKey.lanes(
          _occlusion |
              ShaderFeature3D.pointShadows.bit |
              ShaderFeature3D.punctualLights.bit,
          0,
        ),
      ),
      [
        'FLUTTER_SCENE_SKIP_SHADOWS',
        'FLUTTER_SCENE_NO_IRRADIANCE_FIELD',
        'FLUTTER_SCENE_NO_RECT_AREA_LIGHTS',
        'FLUTTER_SCENE_NO_ENVIRONMENT_BLEND',
        'FLUTTER_SCENE_NO_PARALLAX_REFLECTION',
      ],
    );
    // Without the loop over the punctual lights.
    expect(
      fmatVariantDefines(material, ShaderKey.lanes(_occlusion, 0)),
      containsAll([
        'FLUTTER_SCENE_NO_PUNCTUAL_LIGHTS',
        'FLUTTER_SCENE_NO_POINT_SHADOWS',
      ]),
    );
    // Nothing to define out of a shader that lights nothing.
    expect(
      fmatVariantDefines(_material('shading_model: unlit,'), ShaderKey.empty),
      isEmpty,
    );
  });

  test('the emitted variant holds its defines', () {
    final material = _material('shading_model: lit,');
    final key = ShaderKey.lanes(_occlusion | _shadows, 0);
    final glsl = emitFragmentGlsl(
      material,
      defines: fmatVariantDefines(material, key),
    );
    expect(glsl, contains('#define FLUTTER_SCENE_NO_IRRADIANCE_FIELD\n'));
    expect(glsl, isNot(contains('FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION')));
    expect(glsl, isNot(contains('#define FLUTTER_SCENE_SKIP_SHADOWS')));
  });
}
