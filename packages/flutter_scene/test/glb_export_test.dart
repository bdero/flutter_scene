import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene/export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene/scene.dart';
import 'package:scene_3d/src/importer/gltf.dart';
import 'package:scene_3d/src/importer/src/fscene_emitter/fscene_emitter.dart';
import 'package:vector_math/vector_math.dart';

/// Appends byte ranges to one buffer and hands back glTF buffer views.
class _Buffer {
  final BytesBuilder _bytes = BytesBuilder();
  final List<Map<String, Object?>> views = [];
  final List<Map<String, Object?>> accessors = [];

  int add(Uint8List data) {
    while (_bytes.length % 4 != 0) {
      _bytes.addByte(0);
    }
    views.add({
      'buffer': 0,
      'byteOffset': _bytes.length,
      'byteLength': data.length,
    });
    _bytes.add(data);
    return views.length - 1;
  }

  int floats(List<double> values, String type, {bool bounds = false}) {
    final components = switch (type) {
      'SCALAR' => 1,
      'VEC2' => 2,
      'VEC3' => 3,
      _ => 4,
    };
    final accessor = <String, Object?>{
      'bufferView': add(Float32List.fromList(values).buffer.asUint8List()),
      'componentType': 5126,
      'count': values.length ~/ components,
      'type': type,
    };
    if (bounds) {
      final list = Float32List.fromList(values);
      accessor['min'] = [
        for (var c = 0; c < components; c++)
          [
            for (var i = c; i < list.length; i += components) list[i],
          ].reduce((a, b) => a < b ? a : b),
      ];
      accessor['max'] = [
        for (var c = 0; c < components; c++)
          [
            for (var i = c; i < list.length; i += components) list[i],
          ].reduce((a, b) => a > b ? a : b),
      ];
    }
    accessors.add(accessor);
    return accessors.length - 1;
  }

  Uint8List get bytes => _bytes.toBytes();
}

/// Everything a document holds but its id.
Uint8List _fingerprint(SceneDocument document) {
  final lines = writeFscene(
    document,
  ).split('\n').where((line) => !line.contains('"documentId"'));
  final out = BytesBuilder()..add(lines.join('\n').codeUnits);
  for (final payload in document.payloads.values) {
    out.add(payload.bytes!);
  }
  return out.toBytes();
}

SceneDocument _import(Uint8List glb) {
  final container = parseGlb(glb);
  return buildSceneDocument(
    parseGltfJson(container.json),
    container.binaryChunk,
  );
}

/// A scene that touches every extension the importer reads and the
/// exporter writes.
({Map<String, Object?> json, Uint8List buffer}) _everything() {
  final buffer = _Buffer();
  final positions = buffer.floats(
    [
      0, 0, 0, 1, 0, 0, 0, 1, 0, //
    ],
    'VEC3',
    bounds: true,
  );
  final normals = buffer.floats([0, 0, 1, 0, 0, 1, 0, 0, 1], 'VEC3');
  final uvs = buffer.floats([0, 0, 1, 0, 0, 1], 'VEC2');
  final morphPositions = buffer.floats(
    [
      0, 0, 0.5, 0, 0, 0.5, 0, 0, 0.5, //
    ],
    'VEC3',
    bounds: true,
  );
  final translations = buffer.floats([1, 0, 0, 2, 0, 0], 'VEC3');
  final rotations = buffer.floats([0, 0, 0, 1, 0, 0, 0, 1], 'VEC4');
  final scales = buffer.floats([1, 1, 1, 2, 2, 2], 'VEC3');
  final times = buffer.floats([0, 1], 'SCALAR', bounds: true);
  final moves = buffer.floats([0, 0, 0, 0, 2, 0], 'VEC3');
  final cubicTimes = buffer.floats([0, 2], 'SCALAR', bounds: true);
  final cubicScales = buffer.floats([
    0, 0, 0, 1, 1, 1, 0.5, 0.5, 0.5, //
    0.25, 0.25, 0.25, 3, 3, 3, 0, 0, 0,
  ], 'VEC3');
  final morphWeights = buffer.floats([0, 1], 'SCALAR');
  final intensities = buffer.floats([100, 400], 'SCALAR');
  final colors = buffer.floats([1, 0, 0, 1, 0, 1, 0, 1], 'VEC4');
  final offsets = buffer.floats([0, 0, 0.5, 0.25], 'VEC2');
  final visibility = buffer.add(Uint8List.fromList([1, 0]));
  buffer.accessors.add({
    'bufferView': visibility,
    'componentType': 5121,
    'count': 2,
    'type': 'SCALAR',
  });
  final visibilityAccessor = buffer.accessors.length - 1;
  final png = buffer.add(
    img.encodePng(
      img.Image(width: 2, height: 2, numChannels: 4)
        ..clear(img.ColorRgba8(40, 80, 120, 255)),
    ),
  );

  Map<String, Object?> primitive(int? material, {bool morph = false}) => {
    'attributes': {'POSITION': positions, 'NORMAL': normals, 'TEXCOORD_0': uvs},
    'material': ?material,
    if (morph)
      'targets': [
        {'POSITION': morphPositions},
      ],
  };

  final json = <String, Object?>{
    'asset': {'version': '2.0'},
    'extensionsUsed': [
      'KHR_lights_punctual',
      'KHR_node_visibility',
      'KHR_materials_variants',
      'EXT_mesh_gpu_instancing',
      'KHR_animation_pointer',
      'KHR_texture_transform',
      'KHR_materials_unlit',
      'KHR_materials_clearcoat',
      'KHR_materials_emissive_strength',
      'KHR_materials_ior',
      'KHR_materials_transmission',
      'KHR_materials_volume',
      'KHR_materials_sheen',
      'KHR_materials_specular',
      'KHR_materials_iridescence',
      'KHR_materials_anisotropy',
      'KHR_materials_dispersion',
      'KHR_materials_diffuse_transmission',
    ],
    'extensions': {
      'KHR_lights_punctual': {
        'lights': [
          {'type': 'directional', 'intensity': 3.0},
          {
            'type': 'point',
            'color': [1.0, 0.5, 0.25],
            'intensity': 200.0,
            'range': 12.0,
          },
          {
            'type': 'spot',
            'intensity': 50.0,
            'spot': {'innerConeAngle': 0.25, 'outerConeAngle': 0.5},
          },
        ],
      },
      'KHR_materials_variants': {
        'variants': [
          {'name': 'day'},
          {'name': 'night'},
        ],
      },
    },
    'scene': 0,
    'scenes': [
      {
        'nodes': [0],
      },
    ],
    'nodes': [
      {
        'name': 'root',
        'children': [1, 2, 3, 4, 5, 6, 7],
      },
      {
        'name': 'painted',
        'mesh': 0,
        'translation': [1.0, 2.0, 3.0],
        'rotation': [0.0, 0.7071067690849304, 0.0, 0.7071067690849304],
        'scale': [2.0, 2.0, 2.0],
      },
      {
        'name': 'morphed',
        'mesh': 1,
        'weights': [0.25],
        'matrix': [
          1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, //
          0.0, 0.0, 1.0, 0.0, 4.0, 5.0, 6.0, 1.0,
        ],
      },
      {
        'name': 'grove',
        'mesh': 2,
        'extensions': {
          'EXT_mesh_gpu_instancing': {
            'attributes': {
              'TRANSLATION': translations,
              'ROTATION': rotations,
              'SCALE': scales,
            },
          },
        },
      },
      {
        'name': 'sun',
        'extensions': {
          'KHR_lights_punctual': {'light': 0},
        },
      },
      {
        'name': 'lamp',
        'extensions': {
          'KHR_lights_punctual': {'light': 1},
        },
      },
      {
        'name': 'torch',
        'extensions': {
          'KHR_lights_punctual': {'light': 2},
          'KHR_node_visibility': {'visible': false},
        },
      },
      {'name': 'bare', 'mesh': 3},
    ],
    'meshes': [
      {
        'primitives': [
          {
            ...primitive(0),
            'extensions': {
              'KHR_materials_variants': {
                'mappings': [
                  {
                    'material': 1,
                    'variants': [1],
                  },
                ],
              },
            },
          },
          primitive(1),
        ],
      },
      {
        'primitives': [primitive(0, morph: true)],
        'weights': [0.5],
        'extras': {
          'targetNames': ['smile'],
        },
      },
      {
        'primitives': [primitive(2)],
      },
      {
        'primitives': [primitive(null)],
      },
    ],
    'materials': [
      {
        'name': 'layered',
        'pbrMetallicRoughness': {
          'baseColorFactor': [0.5, 0.25, 1.0, 0.75],
          'metallicFactor': 0.25,
          'roughnessFactor': 0.75,
          'baseColorTexture': {
            'index': 0,
            'extensions': {
              'KHR_texture_transform': {
                'offset': [0.25, 0.5],
                'rotation': 0.5,
                'scale': [2.0, 3.0],
              },
            },
          },
        },
        'normalTexture': {'index': 0, 'scale': 0.5},
        'occlusionTexture': {'index': 0, 'strength': 0.5},
        'emissiveTexture': {'index': 0},
        'emissiveFactor': [1.0, 0.5, 0.25],
        'alphaMode': 'MASK',
        'alphaCutoff': 0.25,
        'doubleSided': true,
        'extensions': {
          'KHR_materials_clearcoat': {
            'clearcoatFactor': 0.5,
            'clearcoatRoughnessFactor': 0.25,
            'clearcoatNormalTexture': {'index': 0, 'scale': 0.75},
          },
          'KHR_materials_emissive_strength': {'emissiveStrength': 4.0},
          'KHR_materials_ior': {'ior': 1.25},
          'KHR_materials_transmission': {'transmissionFactor': 0.5},
          'KHR_materials_volume': {
            'thicknessFactor': 0.5,
            'attenuationDistance': 2.0,
            'attenuationColor': [0.5, 1.0, 0.5],
          },
          'KHR_materials_sheen': {
            'sheenColorFactor': [0.25, 0.5, 0.75],
            'sheenRoughnessFactor': 0.5,
          },
          'KHR_materials_specular': {
            'specularFactor': 0.5,
            'specularColorFactor': [1.0, 0.5, 0.5],
          },
          'KHR_materials_iridescence': {
            'iridescenceFactor': 0.5,
            'iridescenceIor': 1.5,
            'iridescenceThicknessMinimum': 50.0,
            'iridescenceThicknessMaximum': 800.0,
          },
          'KHR_materials_anisotropy': {
            'anisotropyStrength': 0.5,
            'anisotropyRotation': 0.25,
          },
          'KHR_materials_dispersion': {'dispersion': 0.5},
          'KHR_materials_diffuse_transmission': {
            'diffuseTransmissionFactor': 0.25,
            'diffuseTransmissionColorFactor': [0.5, 0.5, 1.0],
          },
        },
      },
      {
        'name': 'flat',
        'pbrMetallicRoughness': {
          'baseColorFactor': [1.0, 0.0, 0.0, 1.0],
        },
        'alphaMode': 'BLEND',
        'extensions': {'KHR_materials_unlit': <String, Object?>{}},
      },
      {'name': 'plain', 'pbrMetallicRoughness': <String, Object?>{}},
    ],
    'textures': [
      {'source': 0},
    ],
    'images': [
      {'bufferView': png, 'mimeType': 'image/png'},
    ],
    'animations': [
      {
        'name': 'everything',
        'samplers': [
          {'input': times, 'output': moves},
          {
            'input': cubicTimes,
            'output': cubicScales,
            'interpolation': 'CUBICSPLINE',
          },
          {'input': times, 'output': morphWeights, 'interpolation': 'STEP'},
          {'input': times, 'output': intensities},
          {'input': times, 'output': colors},
          {'input': times, 'output': offsets},
          {
            'input': times,
            'output': visibilityAccessor,
            'interpolation': 'STEP',
          },
        ],
        'channels': [
          {
            'sampler': 0,
            'target': {'node': 1, 'path': 'translation'},
          },
          {
            'sampler': 1,
            'target': {'node': 1, 'path': 'scale'},
          },
          {
            'sampler': 2,
            'target': {'node': 2, 'path': 'weights'},
          },
          for (final (sampler, pointer) in [
            (3, '/extensions/KHR_lights_punctual/lights/1/intensity'),
            (4, '/materials/1/pbrMetallicRoughness/baseColorFactor'),
            (
              5,
              '/materials/0/pbrMetallicRoughness/baseColorTexture'
                  '/extensions/KHR_texture_transform/offset',
            ),
            (6, '/nodes/6/extensions/KHR_node_visibility/visible'),
          ])
            {
              'sampler': sampler,
              'target': {
                'path': 'pointer',
                'extensions': {
                  'KHR_animation_pointer': {'pointer': pointer},
                },
              },
            },
        ],
      },
    ],
    'accessors': buffer.accessors,
    'bufferViews': buffer.views,
    'buffers': [
      {'byteLength': 0},
    ],
  };
  return (json: json, buffer: buffer.bytes);
}

void main() {
  late SceneDocument source;
  late Uint8List exported;
  late Map<String, Object?> json;
  final warnings = <String>[];

  setUpAll(() {
    final everything = _everything();
    final parsed = parseGltfJson(everything.json);
    expect(parsed.warnings, isEmpty);
    source = buildSceneDocument(parsed, everything.buffer);
    exported = exportGlb(source, onWarning: warnings.add);
    json = parseGlb(exported).json;
  });

  test('writes a well-formed container', () {
    final data = ByteData.sublistView(exported);
    expect(data.getUint32(0, Endian.little), 0x46546C67);
    expect(data.getUint32(4, Endian.little), 2);
    expect(data.getUint32(8, Endian.little), exported.length);
    final jsonLength = data.getUint32(12, Endian.little);
    expect(jsonLength % 4, 0);
    expect(data.getUint32(16, Endian.little), 0x4E4F534A);
    final binaryLength = data.getUint32(20 + jsonLength, Endian.little);
    expect(binaryLength % 4, 0);
    expect(data.getUint32(24 + jsonLength, Endian.little), 0x004E4942);
    expect(28 + jsonLength + binaryLength, exported.length);
    expect((json['asset'] as Map)['version'], '2.0');
    expect(warnings, isEmpty);
  });

  test('every extension written is declared', () {
    final used = (json['extensionsUsed'] as List).cast<String>().toSet();
    final found = <String>{};
    void walk(Object? value) {
      if (value is Map) {
        final extensions = value['extensions'];
        if (extensions is Map) found.addAll(extensions.keys.cast<String>());
        value.values.forEach(walk);
      } else if (value is List) {
        value.forEach(walk);
      }
    }

    walk(json);
    expect(found.difference(used), isEmpty);
    expect(used.difference(found), isEmpty);
    expect(used, contains('EXT_mesh_gpu_instancing'));
    expect(used, contains('KHR_animation_pointer'));
    expect(used, contains('KHR_materials_variants'));
  });

  test('accessors stay inside their views and the buffer', () {
    final views = (json['bufferViews'] as List).cast<Map>();
    final length = ((json['buffers'] as List).single as Map)['byteLength'];
    for (final view in views) {
      expect((view['byteOffset'] as int) % 4, 0);
      expect(
        (view['byteOffset'] as int) + (view['byteLength'] as int),
        lessThanOrEqualTo(length as int),
      );
    }
    for (final accessor in (json['accessors'] as List).cast<Map>()) {
      final view = views[accessor['bufferView'] as int];
      final width = switch (accessor['componentType']) {
        5121 => 1,
        5123 => 2,
        _ => 4,
      };
      final components = switch (accessor['type']) {
        'SCALAR' => 1,
        'VEC2' => 2,
        'VEC3' => 3,
        'VEC4' => 4,
        _ => 16,
      };
      expect(
        (accessor['count'] as int) * width * components,
        lessThanOrEqualTo(view['byteLength'] as int),
      );
    }
  });

  test('positions and animation inputs carry bounds', () {
    final accessors = (json['accessors'] as List).cast<Map>();
    for (final mesh in (json['meshes'] as List).cast<Map>()) {
      for (final primitive in (mesh['primitives'] as List).cast<Map>()) {
        final position =
            accessors[(primitive['attributes'] as Map)['POSITION']];
        expect(position['min'], [0, 0, 0]);
        expect(position['max'], [1, 1, 0]);
      }
    }
    for (final animation in (json['animations'] as List).cast<Map>()) {
      for (final sampler in (animation['samplers'] as List).cast<Map>()) {
        expect(accessors[sampler['input'] as int]['min'], isNotNull);
      }
    }
  });

  test('no accessor is both an animation input and an output', () {
    // The weights curve here holds the same bytes as its timeline.
    final inputs = <int>{};
    final outputs = <int>{};
    for (final animation in (json['animations'] as List).cast<Map>()) {
      for (final sampler in (animation['samplers'] as List).cast<Map>()) {
        inputs.add(sampler['input'] as int);
        outputs.add(sampler['output'] as int);
      }
    }
    expect(inputs.intersection(outputs), isEmpty);
    // Channels on one timeline still share it.
    expect(inputs, hasLength(2));
  });

  test('lights return to photometric units', () {
    final lights =
        ((json['extensions'] as Map)['KHR_lights_punctual'] as Map)['lights']
            as List;
    expect(lights, hasLength(3));
    expect((lights[0] as Map)['type'], 'directional');
    expect((lights[0] as Map)['intensity'], closeTo(3.0, 1e-9));
    expect((lights[1] as Map)['intensity'], closeTo(200.0, 1e-9));
    expect((lights[1] as Map)['range'], 12.0);
    expect(((lights[2] as Map)['spot'] as Map)['outerConeAngle'], 0.5);
  });

  test('a primitive with no material names none', () {
    final primitives = [
      for (final mesh in (json['meshes'] as List).cast<Map>())
        ...(mesh['primitives'] as List).cast<Map>(),
    ];
    expect(primitives.where((p) => p['material'] == null), hasLength(1));
    expect(json['materials'], hasLength(3));
  });

  test('importing the export gives the source document back', () {
    final reimported = _import(exported);
    // Latin-1, since the payloads after the text are binary.
    expect(
      latin1.decode(_fingerprint(reimported)),
      latin1.decode(_fingerprint(source)),
    );
    expect(exportGlb(reimported, onWarning: fail), exported);
  });

  test('content with no glTF form is reported, not dropped in silence', () {
    final document = _import(exported);
    final node = document.nodes.values.first;
    node.components.add(ComponentSpec('camera'));
    document.addResource(
      MaterialResource(
        document.newId(),
        type: 'fmat',
        name: 'custom',
        asset: const AssetRef('materials/custom.fmat'),
      ),
    );
    final notes = <String>[];
    exportGlb(document, onWarning: notes.add);
    expect(notes, hasLength(2));
    expect(notes.join('\n'), contains('camera'));
    expect(notes.join('\n'), contains('custom shader'));
  });

  test('a legacy geometry is refused with the fix named', () {
    final document = _import(exported)..formatVersion = 5;
    expect(
      () => exportGlb(document, onWarning: (_) {}),
      throwsA(
        isA<SceneExportException>().having(
          (e) => e.message,
          'message',
          contains('Import its source again'),
        ),
      ),
    );
  });

  group('flattenSceneMeshes', () {
    test('places each primitive in the world', () {
      final flat = flattenSceneMeshes(source, onWarning: fail);
      // Two painted primitives, one morphed, two instances, one bare.
      expect(flat, hasLength(6));
      final painted = flat.first;
      expect(painted.nodeName, 'painted');
      expect(painted.transform.getTranslation(), Vector3(1, 2, 3));
      expect(painted.mesh.vertexCount, 3);
      expect(painted.mesh.triangleCount, 1);
      expect(painted.material.name, 'layered');
      expect(painted.material.baseColor.w, 0.75);
      expect(painted.material.alphaMode, 'mask');
      expect(painted.material.doubleSided, isTrue);
      expect(painted.material.emissive.x, 4.0);
      expect(painted.material.baseColorTexture!.width, 2);
      expect(painted.material.baseColorTexture!.toPng().sublist(1, 4), [
        0x50,
        0x4E,
        0x47,
      ]);
      // One texture resource, one shared instance.
      expect(
        identical(
          painted.material.baseColorTexture,
          painted.material.normalTexture,
        ),
        isTrue,
      );

      final instances = flat.where((p) => p.nodeName == 'grove').toList();
      expect(instances, hasLength(2));
      expect(instances[1].transform.getTranslation(), Vector3(2, 0, 0));
      expect(instances[1].transform.entry(0, 0), 2);
      expect(flat.last.material.unlit, isFalse);
    });

    test('leaves hidden subtrees out unless asked', () {
      final document = _import(exported);
      document.nodes.values.firstWhere((n) => n.name == 'grove').visible =
          false;
      expect(flattenSceneMeshes(document), hasLength(4));
      expect(flattenSceneMeshes(document, includeHidden: true), hasLength(6));
    });
  });
}
