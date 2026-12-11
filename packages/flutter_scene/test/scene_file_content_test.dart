import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/engine_sources.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/scene_file_content.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/shader_plan.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

final _gltf = _bytes(
  jsonEncode({
    'asset': {'version': '2.0'},
    'extensions': {
      'KHR_lights_punctual': {
        'lights': [
          {'type': 'point'},
          {'type': 'spot'},
        ],
      },
    },
    'materials': [
      <String, Object?>{},
      {
        'extensions': {
          'KHR_materials_clearcoat': {'clearcoatFactor': 0.5},
          'KHR_materials_sheen': {
            'sheenColorFactor': [0.2, 0.0, 0.0],
          },
          // Present and unused.
          'KHR_materials_transmission': {'transmissionFactor': 0.0},
        },
      },
      {
        'extensions': {'KHR_materials_unlit': <String, Object?>{}},
      },
    ],
  }),
);

void main() {
  test('a glTF file gives its materials features and its lights', () {
    final content = readSceneFileContent('models/car.gltf', _gltf)!;
    expect(content.physicallyBasedFeatures, [
      ['normal_map'],
      ['normal_map', 'clearcoat', 'sheen'],
    ]);
    expect(content.entryPoints, {
      SceneEntryPoint.pointLight,
      SceneEntryPoint.spotLight,
    });
  });

  test('a scene document gives its materials features and its components', () {
    final document = SceneDocument();
    document.addResource(
      MaterialResource(document.newId(), type: 'physicallyBased'),
    );
    document.addResource(
      MaterialResource(
        document.newId(),
        type: 'physical',
        properties: {
          'iridescence': const DoubleValue(0.4),
          'parallaxScale': const DoubleValue(0.05),
          'features': const StringValue('lightmap'),
        },
      ),
    );
    document.addResource(MaterialResource(document.newId(), type: 'unlit'));
    document.createNode(root: true).components.addAll([
      ComponentSpec('rectAreaLight'),
      ComponentSpec('reflectionProbe'),
      ComponentSpec('mesh'),
    ]);
    for (final (path, bytes) in [
      ('level.fscene', _bytes(writeFscene(document))),
      ('level.fsceneb', writeFsceneb(document)),
    ]) {
      final content = readSceneFileContent(path, bytes)!;
      expect(content.physicallyBasedFeatures, [
        ['normal_map'],
        ['normal_map', 'iridescence', 'parallax_occlusion', 'lightmap'],
      ], reason: path);
      expect(content.entryPoints, {
        SceneEntryPoint.areaLight,
        SceneEntryPoint.reflectionProbe,
      }, reason: path);
    }
  });

  test('what it cannot read is null, never an error', () {
    expect(readSceneFileContent('a.png', Uint8List(4)), isNull);
    expect(readSceneFileContent('a.glb', Uint8List(4)), isNull);
    expect(readSceneFileContent('a.fscene', _bytes('{')), isNull);
  });

  test('a load the build reads adds only what the file holds', () {
    RecordedCall load(String path, {Object? applyStageTo, Object? package}) =>
        RecordedCall(
          library: 'package:scene_world_3d/src/importer/scene_registry.dart',
          scope: null,
          name: 'loadScene',
          positional: [path],
          named: {'applyStageTo': applyStageTo, 'package': package},
        );
    final standard = RecordedCall(
      library: 'package:scene_world_3d/src/material/fmat_material.dart',
      scope: 'FmatMaterial',
      name: 'define',
      positional: const [physicallyBasedSourcePath],
      named: const {
        'features': ['normal_map'],
      },
    );
    SceneFileContent? read(String path) =>
        path == 'models/car.gltf' ? readSceneFileContent(path, _gltf) : null;

    final plan = planShaders3D([
      standard,
      load('models/car.gltf'),
    ], readFile: read);
    // The file's clearcoat material draws with the physical shader, whose
    // source this plan was given no way to read.
    expect(plan.notes.single, contains(physicalOpaqueSourcePath));
    expect(plan.loads.single.read, isTrue);
    expect(plan.entryPoints, [
      SceneEntryPoint.pointLight,
      SceneEntryPoint.spotLight,
    ]);
    expect(plan.sceneFeatures, {
      ShaderFeature3D.punctualLights,
      ShaderFeature3D.shadows,
      ShaderFeature3D.pointShadows,
      ShaderFeature3D.spotShadows,
    });
    // Point shadows alone out of the six, with and without the atlas.
    expect(plan.variants, hasLength(4));
    expect({for (final v in plan.variants) v.family}, {'Standard'});

    // A stage can switch any effect on.
    final staged = planShaders3D([
      standard,
      load('models/car.gltf', applyStageTo: notConstant),
    ], readFile: read);
    expect(staged.entryPoints, contains(SceneEntryPoint.environmentSettings));

    // A file the build cannot find, and one in another package.
    for (final call in [
      load('models/missing.gltf'),
      load('models/car.gltf', package: 'other'),
    ]) {
      final unread = planShaders3D([standard, call], readFile: read);
      expect(unread.loads.single.read, isFalse);
      // The unread file, and the physical sources it may draw with.
      expect(unread.notes, hasLength(2));
      expect(unread.entryPoints, SceneEntryPoint.values.toList()..sort());
    }
  });
}
