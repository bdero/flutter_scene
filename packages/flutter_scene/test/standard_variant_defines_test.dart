// Pins the standard lit entries the build writes from the shader feature
// registry: which bundle holds each, and the defines its source is compiled
// with. These are the entries that were source files of their own, and each
// was checked to compile to the same SPIR-V this way before those went.

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/standard_entries.dart';

const _lean = [
  'NO_IRRADIANCE_FIELD',
  'NO_RECT_AREA_LIGHTS',
  'NO_ENVIRONMENT_BLEND',
  'NO_PARALLAX_REFLECTION',
  'NO_SCREEN_SPACE_OCCLUSION',
  'NO_POINT_SHADOWS',
];

// A family's eight entries, each after the family's own [first] defines.
Map<String, List<String>> _family(String prefix, List<String> first) => {
  '${prefix}Fragment': [...first],
  '${prefix}CubeFragment': [...first, 'RADIANCE_CUBE'],
  '${prefix}NoShadowFragment': [...first, 'SKIP_SHADOWS'],
  '${prefix}NoShadowCubeFragment': [...first, 'RADIANCE_CUBE', 'SKIP_SHADOWS'],
  // A lean entry that samples shadows blends no cascades either.
  '${prefix}LeanFragment': [...first, ..._lean, 'NO_CASCADE_BLENDING'],
  '${prefix}LeanCubeFragment': [
    ...first,
    'RADIANCE_CUBE',
    ..._lean,
    'NO_CASCADE_BLENDING',
  ],
  '${prefix}LeanNoShadowFragment': [...first, 'SKIP_SHADOWS', ..._lean],
  '${prefix}LeanNoShadowCubeFragment': [
    ...first,
    'RADIANCE_CUBE',
    'SKIP_SHADOWS',
    ..._lean,
  ],
};

final _expected = <String, Map<String, List<String>>>{
  'base': {
    ..._family('Standard', const []),
    ..._family('StandardLightmap', const ['LIGHTMAP']),
  },
  'parallax': _family('StandardParallax', const ['PARALLAX_OCCLUSION']),
  'canvas': {
    'StandardTextFragment': ['TEXT', 'SKIP_SSAO'],
    'StandardTextCubeFragment': ['TEXT', 'RADIANCE_CUBE', 'SKIP_SSAO'],
    'StandardTextNoShadowFragment': ['TEXT', 'SKIP_SHADOWS', 'SKIP_SSAO'],
    'StandardTextNoShadowCubeFragment': [
      'TEXT',
      'RADIANCE_CUBE',
      'SKIP_SHADOWS',
      'SKIP_SSAO',
    ],
  },
};

void main() {
  for (final MapEntry(key: bundle, value: expected) in _expected.entries) {
    test('the $bundle bundle\'s standard entries and their defines', () {
      final entries = standardManifestEntries(bundle);
      expect(entries.keys.toSet(), expected.keys.toSet());
      for (final MapEntry(key: name, value: defines) in expected.entries) {
        final entry = entries[name]! as Map;
        expect(entry['type'], 'fragment', reason: name);
        expect(entry['file'], standardSourceFile, reason: name);
        expect(
          entry[manifestDefinesKey],
          unorderedEquals([for (final d in defines) 'FLUTTER_SCENE_$d']),
          reason: name,
        );
      }
    });
  }

  test('no other bundle has standard entries', () {
    expect(standardManifestEntries('compute'), isEmpty);
    expect(standardManifestEntries('physical'), isEmpty);
  });

  test('a manifest keeps its own entries beside the standard ones', () {
    final manifest = withStandardEntries(const {
      'UnskinnedVertex': {'type': 'vertex', 'file': 'shaders/x.vert'},
    }, 'parallax');
    expect(manifest, hasLength(9));
    expect(manifest, contains('UnskinnedVertex'));
  });
}
