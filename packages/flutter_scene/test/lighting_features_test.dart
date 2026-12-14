// Covers the `lighting_features` hook user-define: parsing it, and the defines
// and marker entries it adds to the engine and material bundles.

@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_world_3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
import 'package:scene_world_3d/src/fmat/fmat.dart';
import 'package:scene_world_3d/src/generated_assets/build_engine_assets.dart'
    show wrapEngineManifest;
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
import 'package:flutter_test/flutter_test.dart';

const _litFmat = '''
material {
  name: "Probe",
  shading_model: lit,
}

fragment {
  void Surface(inout MaterialInputs material) {
    PrepareMaterial(material);
  }
}
''';

void main() {
  group('parseCompiledOutLightingFeatures', () {
    test('only false compiles a feature out', () {
      expect(parseCompiledOutLightingFeatures(null), isEmpty);
      expect(
        parseCompiledOutLightingFeatures({
          'irradiance_field': false,
          'rect_area_lights': true,
          'point_shadows': false,
        }),
        {LightingFeature.irradianceField, LightingFeature.pointShadows},
      );
    });

    test('rejects unknown names and non-boolean values', () {
      expect(
        () => parseCompiledOutLightingFeatures({'irradiance': false}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('irradiance_field'),
          ),
        ),
      );
      expect(
        () => parseCompiledOutLightingFeatures({'irradiance_field': 'no'}),
        throwsFormatException,
      );
      expect(
        () => parseCompiledOutLightingFeatures(['irradiance_field']),
        throwsFormatException,
      );
    });

    test('advanced occlusion can be omitted independently of basic AO', () {
      expect(
        parseCompiledOutLightingFeatures({
          'ambient_occlusion': true,
          'advanced_ambient_occlusion': false,
        }),
        {LightingFeature.advancedAmbientOcclusion},
      );
    });

    test('parses the shadow sampling features', () {
      expect(
        parseCompiledOutLightingFeatures({
          'spot_shadows': false,
          'pcss_shadows': false,
          'bilinear_shadows': false,
          'variance_shadows': false,
          'shadow_transmission': false,
        }),
        {
          LightingFeature.spotShadows,
          LightingFeature.pcssShadows,
          LightingFeature.bilinearShadows,
          LightingFeature.varianceShadows,
          LightingFeature.shadowTransmission,
        },
      );
    });

    test('describes a set the same way whatever its order', () {
      expect(describeCompiledOutLightingFeatures({}), '');
      expect(
        describeCompiledOutLightingFeatures({
          LightingFeature.pointShadows,
          LightingFeature.ambientOcclusion,
        }),
        'ambient_occlusion,point_shadows',
      );
      expect(lightingFeaturesVariantSuffix({}), '');
    });
  });

  test('a chosen generic shader variant set is marked in the engine bundle, '
      'which changes nothing else', () {
    final root = Directory.systemTemp.createTempSync('generic_variants_');
    addTearDown(() => root.deleteSync(recursive: true));
    final shaders = Directory('${root.path}/shaders')..createSync();
    final wrappers = Directory('${root.path}/wrappers')..createSync();
    File('${shaders.path}/lit.frag').writeAsStringSync('void main() {}\n');
    const manifest = {
      'StandardFragment': {'type': 'fragment', 'file': 'shaders/lit.frag'},
    };

    final marked = wrapEngineManifest(
      manifest,
      wrappers.uri,
      shaders.uri,
      genericVariantsMarker: true,
    );
    expect(marked.keys, {'StandardFragment', genericShaderVariantsMarkerEntry});
    expect(
      File.fromUri(
        wrappers.uri.resolve(
          (marked['StandardFragment']! as Map)['file'] as String,
        ),
      ).readAsStringSync(),
      '#include <lit.frag>\n',
    );
    expect(wrapEngineManifest(manifest, wrappers.uri, shaders.uri).keys, {
      'StandardFragment',
    });
  });

  test('the engine bundle defines the features out and marks each', () {
    final root = Directory.systemTemp.createTempSync('lighting_features_');
    addTearDown(() => root.deleteSync(recursive: true));
    final shaders = Directory('${root.path}/shaders')..createSync();
    final wrappers = Directory('${root.path}/wrappers')..createSync();
    File('${shaders.path}/lit.frag').writeAsStringSync('void main() {}\n');
    File('${shaders.path}/mesh.vert').writeAsStringSync('void main() {}\n');

    final wrapped = wrapEngineManifest(
      {
        'StandardFragment': {'type': 'fragment', 'file': 'shaders/lit.frag'},
        'UnskinnedVertex': {'type': 'vertex', 'file': 'shaders/mesh.vert'},
      },
      wrappers.uri,
      shaders.uri,
      lightingOff: {
        LightingFeature.pointShadows,
        LightingFeature.irradianceField,
      },
    );
    String wrapper(String key) => File.fromUri(
      wrappers.uri.resolve((wrapped[key] as Map)['file'] as String),
    ).readAsStringSync();

    expect(wrapped.keys, {
      'StandardFragment',
      'UnskinnedVertex',
      'LightingFeatureOffIrradianceField',
      'LightingFeatureOffPointShadows',
    });
    // In enum order, so the wrapper is stable whatever the set's order.
    expect(
      wrapper('StandardFragment'),
      '#define FLUTTER_SCENE_NO_IRRADIANCE_FIELD\n'
      '#define FLUTTER_SCENE_NO_POINT_SHADOWS\n'
      '#include <lit.frag>\n',
    );
    expect(wrapper('LightingFeatureOffPointShadows'), contains('void main()'));
  });

  test('entries with defines of their own get a wrapper each over one '
      'source', () {
    final root = Directory.systemTemp.createTempSync('entry_defines_');
    addTearDown(() => root.deleteSync(recursive: true));
    final shaders = Directory('${root.path}/shaders')..createSync();
    final wrappers = Directory('${root.path}/wrappers')..createSync();
    File(
      '${shaders.path}/lit.frag',
    ).writeAsStringSync('#include <material_debug.glsl>\nvoid main() {}\n');
    File('${shaders.path}/material_debug.glsl').writeAsStringSync('');
    final manifest = {
      'LitFragment': {
        'type': 'fragment',
        'file': 'shaders/lit.frag',
        'defines': <String>[],
      },
      'LitCubeFragment': {
        'type': 'fragment',
        'file': 'shaders/lit.frag',
        'defines': ['CUBE', 'OTHER'],
      },
    };

    final wrapped = wrapEngineManifest(
      manifest,
      wrappers.uri,
      shaders.uri,
      debugViews: true,
      lightingOff: {LightingFeature.pointShadows},
      lightingMarkers: false,
    );
    String wrapper(String key) => File.fromUri(
      wrappers.uri.resolve((wrapped[key] as Map)['file'] as String),
    ).readAsStringSync();

    expect(wrapped.keys, {
      'LitFragment',
      'LitFragmentDebugViews',
      'LitCubeFragment',
      'LitCubeFragmentDebugViews',
    });
    // Named after the entry, since the two share a source file.
    expect((wrapped['LitFragment'] as Map)['file'], 'LitFragment_entry.frag');
    expect(
      (wrapped['LitCubeFragment'] as Map)['file'],
      'LitCubeFragment_entry.frag',
    );
    // The compiler never sees the defines key.
    for (final entry in wrapped.values) {
      expect(entry as Map, isNot(contains('defines')));
    }
    expect(
      wrapper('LitFragment'),
      '#define FLUTTER_SCENE_NO_POINT_SHADOWS\n#include <lit.frag>\n',
    );
    expect(
      wrapper('LitCubeFragment'),
      '#define FLUTTER_SCENE_NO_POINT_SHADOWS\n'
      '#define CUBE\n'
      '#define OTHER\n'
      '#include <lit.frag>\n',
    );
    expect(
      wrapper('LitCubeFragmentDebugViews'),
      '#define FLUTTER_SCENE_NO_POINT_SHADOWS\n'
      '#define CUBE\n'
      '#define OTHER\n'
      '#define FLUTTER_SCENE_DEBUG_VIEWS\n'
      '#include <lit.frag>\n',
    );
    // The caller's manifest is left as it was.
    expect(manifest['LitCubeFragment'], contains('defines'));
  });

  test('every feature define is honored by the lit shaders', () {
    final source = [
      for (final file in Directory('../scene_world_3d/shaders').listSync())
        if (file is File &&
            (file.path.endsWith('.glsl') || file.path.endsWith('.frag')))
          file.readAsStringSync(),
    ].join('\n');
    for (final feature in LightingFeature.values) {
      expect(
        RegExp('(defined\\(|#ifn?def )${feature.define}\\b').hasMatch(source),
        isTrue,
        reason: '${feature.define} compiles nothing out',
      );
    }
  });

  test('materials define the features out of their shaded entries only', () {
    final compiled = compileFmat(_litFmat, fileName: 'probe.fmat');
    final variants = emitFragmentShaderVariants(
      compiled,
      generateShadowVariant: true,
      compiledOutLightingFeatures: {LightingFeature.rectAreaLights},
    );
    for (final MapEntry(:key, :value) in variants.entries) {
      expect(
        value.contains('#define FLUTTER_SCENE_NO_RECT_AREA_LIGHTS'),
        !key.contains('Depth'),
        reason: key,
      );
    }
  });
}
