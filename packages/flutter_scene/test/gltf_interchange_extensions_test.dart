import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene/scene.dart' as scene_doc;
import 'package:scene_3d/src/importer/gltf.dart';
import 'package:scene_3d/src/importer/src/fscene_emitter/fscene_emitter.dart';
import 'package:scene_3d/src/runtime_importer/material_builder.dart';
import 'package:vector_math/vector_math.dart';

/// Appends byte ranges to one buffer and hands back glTF buffer views.
class _Buffer {
  final BytesBuilder _bytes = BytesBuilder();
  final List<Map<String, Object?>> views = [];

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

  int addFloats(List<double> values) =>
      add(Float32List.fromList(values).buffer.asUint8List());

  Uint8List get bytes => _bytes.toBytes();
}

Map<String, Object?> _floatAccessor(int view, int count, String type) => {
  'bufferView': view,
  'componentType': 5126,
  'count': count,
  'type': type,
};

void main() {
  group('EXT_mesh_gpu_instancing', () {
    late _Buffer buffer;
    late Map<String, Object?> json;

    setUp(() {
      buffer = _Buffer();
      final positions = buffer.addFloats([0, 0, 0, 1, 0, 0, 0, 1, 0]);
      final translations = buffer.addFloats([1, 2, 3, 4, 5, 6]);
      final scales = buffer.addFloats([2, 2, 2, 1, 1, 1]);
      json = {
        'extensionsUsed': ['EXT_mesh_gpu_instancing'],
        'extensionsRequired': ['EXT_mesh_gpu_instancing'],
        'scene': 0,
        'scenes': [
          {
            'nodes': [0],
          },
        ],
        'nodes': [
          {
            'name': 'grove',
            'mesh': 0,
            'extensions': {
              'EXT_mesh_gpu_instancing': {
                'attributes': {'TRANSLATION': 1, 'SCALE': 2},
              },
            },
          },
        ],
        'meshes': [
          {
            'primitives': [
              {
                'attributes': {'POSITION': 0},
              },
            ],
          },
        ],
        'accessors': [
          {
            ..._floatAccessor(positions, 3, 'VEC3'),
            'min': [0, 0, 0],
            'max': [1, 1, 0],
          },
          _floatAccessor(translations, 2, 'VEC3'),
          _floatAccessor(scales, 2, 'VEC3'),
        ],
        'bufferViews': buffer.views,
        'buffers': [
          {'byteLength': 0},
        ],
      };
    });

    test('is accepted when required and warns about nothing', () {
      final doc = parseGltfJson(json);
      expect(doc.warnings, isEmpty);
      expect(doc.nodes.single.instancing?.translation, 1);
      expect(doc.nodes.single.instancing?.rotation, isNull);
      expect(doc.nodes.single.instancing?.scale, 2);
    });

    test('composes one matrix per instance', () {
      final doc = parseGltfJson(json);
      final matrices = readGltfInstanceMatrices(
        doc.nodes.single.instancing!,
        doc.accessors,
        doc.bufferViews,
        buffer.bytes,
      );
      expect(matrices, hasLength(32));
      final first = Matrix4.fromFloat32List(
        Float32List.fromList(matrices.sublist(0, 16)),
      );
      expect(first.getTranslation(), Vector3(1, 2, 3));
      expect(first.entry(0, 0), 2);
      final second = Matrix4.fromFloat32List(
        Float32List.fromList(matrices.sublist(16)),
      );
      expect(second.getTranslation(), Vector3(4, 5, 6));
      expect(second.entry(1, 1), 1);
    });

    test('offline import emits an instancedMesh component', () {
      final document = buildSceneDocument(parseGltfJson(json), buffer.bytes);
      final components = document.nodes.values.single.components;
      expect(components.map((c) => c.type), ['instancedMesh']);
      final spec = components.single;
      expect(spec.properties['geometry'], isA<scene_doc.ResourceRefValue>());
      expect(spec.properties['material'], isA<scene_doc.ResourceRefValue>());
      final token = spec.properties['instances'] as scene_doc.StringValue;
      final payload = document.payload(scene_doc.LocalId.parse(token.value))!;
      expect(payload.encoding, scene_doc.PayloadEncoding.matrices);
      expect(payload.bytes, hasLength(2 * 16 * 4));
      final floats = ByteData.sublistView(payload.bytes!);
      expect(floats.getFloat32(12 * 4, Endian.little), 1);
      expect(floats.getFloat32((16 + 14) * 4, Endian.little), 6);
    });

    test('survives the binary container', () {
      final document = buildSceneDocument(parseGltfJson(json), buffer.bytes);
      final reread = scene_doc.readFsceneb(scene_doc.writeFsceneb(document));
      expect(
        reread.nodes.values.single.components.single.type,
        'instancedMesh',
      );
    });
  });

  group('EXT_texture_avif', () {
    test('is preferred over WebP and the core source', () {
      final doc = parseGltfJson({
        'extensionsUsed': ['EXT_texture_avif'],
        'textures': [
          {
            'source': 0,
            'extensions': {
              'EXT_texture_webp': {'source': 1},
              'EXT_texture_avif': {'source': 2},
            },
          },
        ],
        'images': [
          {'uri': 'a.png'},
          {'uri': 'a.webp'},
          {'uri': 'a.avif'},
        ],
      });
      expect(doc.warnings, isEmpty);
      expect(doc.textures.single.avifSource, 2);
      expect(doc.textures.single.imageSource, 2);
      expect(doc.textures.single.imageSources, [2, 1, 0]);
    });

    test('offline import falls back to the image it can decode', () {
      final buffer = _Buffer();
      final avif = buffer.add(Uint8List.fromList(List.filled(32, 7)));
      final png = buffer.add(
        img.encodePng(
          img.Image(width: 2, height: 2, numChannels: 4)
            ..clear(img.ColorRgba8(10, 20, 30, 255)),
        ),
      );
      final doc = parseGltfJson({
        'extensionsUsed': ['EXT_texture_avif'],
        'materials': [
          {
            'pbrMetallicRoughness': {
              'baseColorTexture': {'index': 0},
            },
          },
        ],
        'textures': [
          {
            'source': 1,
            'extensions': {
              'EXT_texture_avif': {'source': 0},
            },
          },
        ],
        'images': [
          {'bufferView': avif, 'mimeType': 'image/avif'},
          {'bufferView': png, 'mimeType': 'image/png'},
        ],
        'bufferViews': buffer.views,
        'buffers': [
          {'byteLength': 0},
        ],
      });
      final document = buildSceneDocument(doc, buffer.bytes);
      final texture = document.resources.values
          .whereType<scene_doc.TextureResource>()
          .single;
      final payload = document.payload(texture.payload!)!;
      expect(payload.width, 2);
      expect(payload.bytes!.sublist(0, 4), [10, 20, 30, 255]);
    });
  });

  group('KHR_materials_pbrSpecularGlossiness', () {
    Map<String, Object?> material(Map<String, Object?> extension) => {
      'extensionsUsed': ['KHR_materials_pbrSpecularGlossiness'],
      'materials': [
        {
          'name': 'legacy',
          'pbrMetallicRoughness': {'metallicFactor': 1.0},
          'extensions': {'KHR_materials_pbrSpecularGlossiness': extension},
        },
      ],
    };

    test('factors become a dielectric with a specular layer', () {
      final doc = parseGltfJson(
        material({
          'diffuseFactor': [0.5, 0.25, 1.0, 0.75],
          'specularFactor': [0.2, 0.1, 0.04],
          'glossinessFactor': 0.7,
        }),
      );
      expect(doc.warnings, isEmpty);
      final parsed = doc.materials.single;
      final pbr = parsed.pbrMetallicRoughness!;
      expect(pbr.metallicFactor, 0.0);
      expect(pbr.roughnessFactor, closeTo(0.3, 1e-9));
      // Diffuse dims by the strongest specular channel.
      expect(pbr.baseColorFactor[0], closeTo(0.5 * 0.8, 1e-9));
      expect(pbr.baseColorFactor[3], 0.75);
      expect(parsed.specular!.colorFactor[0], closeTo(5.0, 1e-9));
      expect(parsed.specular!.colorFactor[2], closeTo(1.0, 1e-9));
      expect(parsed.glossiness, isNull);
      expect(parsed.requiresPhysicalMaterial, isTrue);

      final descriptor = physicalMaterialDescriptor(parsed, const []);
      expect(descriptor.metallic, 0.0);
      expect(descriptor.roughness, closeTo(0.3, 1e-9));
      expect(descriptor.specularColor.x, closeTo(5.0, 1e-9));
    });

    test('a glossiness texture becomes a derived roughness texture', () {
      final buffer = _Buffer();
      final image = img.Image(width: 2, height: 1, numChannels: 4)
        ..setPixelRgba(0, 0, 200, 100, 50, 255)
        ..setPixelRgba(1, 0, 200, 100, 50, 51);
      final png = buffer.add(img.encodePng(image));
      final json = material({
        'glossinessFactor': 0.5,
        'specularGlossinessTexture': {'index': 0, 'texCoord': 1},
      });
      json['textures'] = [
        {'source': 0},
      ];
      json['images'] = [
        {'bufferView': png, 'mimeType': 'image/png'},
      ];
      json['bufferViews'] = buffer.views;
      json['buffers'] = [
        {'byteLength': 0},
      ];
      final doc = parseGltfJson(json);
      final parsed = doc.materials.single;
      expect(parsed.glossiness!.factor, 0.5);
      expect(parsed.pbrMetallicRoughness!.roughnessFactor, 1.0);
      expect(parsed.specular!.colorTexture!.index, 0);

      final document = buildSceneDocument(doc, buffer.bytes);
      final resource = document.resources.values
          .whereType<scene_doc.MaterialResource>()
          .single;
      final roughness =
          resource.properties['metallicRoughnessTexture']
              as scene_doc.ResourceRefValue;
      final texture =
          document.resources[roughness.id]! as scene_doc.TextureResource;
      expect(texture.content, 'data');
      final pixels = document.payload(texture.payload!)!.bytes!;
      // Glossiness 1.0 * 0.5 and 0.2 * 0.5, as roughness in green.
      expect(pixels.sublist(0, 4), [255, 128, 0, 255]);
      expect(pixels.sublist(4, 8), [255, 230, 0, 255]);
      final transform =
          resource.properties['metallicRoughnessTextureTransform']
              as scene_doc.MapValue;
      expect((transform.values['texCoord'] as scene_doc.IntValue).value, 1);
    });

    test('glossiness pixels invert into roughness', () {
      final out = glossinessToRoughnessPixels(
        Uint8List.fromList([1, 2, 3, 0, 4, 5, 6, 255]),
        1.0,
      );
      expect(out, [255, 255, 0, 255, 255, 0, 0, 255]);
    });
  });
}
