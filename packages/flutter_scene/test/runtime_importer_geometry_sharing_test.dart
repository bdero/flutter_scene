// Nodes that reference one glTF mesh must share its geometry, so repeated
// parts upload once and batch into instanced draws.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  late Node root;
  Node node(String name) => root.children.firstWhere((n) => n.name == name);
  Geometry geometryOf(String name) =>
      node(name).mesh!.primitives.single.geometry;

  setUpAll(() async {
    if (noGpu != null) return;
    root = await Node.fromGlbBytes(_sharingGlb());
  });

  test('nodes referencing one mesh share its geometry', () {
    expect(geometryOf('plainA'), isA<UnskinnedGeometry>());
    expect(identical(geometryOf('plainA'), geometryOf('plainB')), isTrue);
  }, skip: noGpu);

  test('skinned and unskinned users get their own variants', () {
    final skinnedA = geometryOf('skinnedA');
    expect(skinnedA, isA<SkinnedGeometry>());
    expect(identical(skinnedA, geometryOf('skinnedB')), isTrue);
    expect(geometryOf('unskinned'), isA<UnskinnedGeometry>());
    expect(identical(skinnedA, geometryOf('unskinned')), isFalse);
  }, skip: noGpu);

  // Each skinned user poses the mesh under its own skeleton, so the shared
  // bounds must cover every user.
  test("shared skinned geometry covers every user's pose bounds", () {
    final bounds = geometryOf('skinnedA').localBounds!;
    expect(bounds.min.y, 0);
    expect(bounds.max.y, 6);
  }, skip: noGpu);

  // Morphed geometry is not shared, and each node keeps its own weights.
  test('morphed users keep their own geometry and weights', () {
    expect(
      identical(geometryOf('morphRest'), geometryOf('morphFull')),
      isFalse,
    );
    expect(node('morphRest').morphWeights, [0]);
    expect(node('morphFull').morphWeights, [1]);
  }, skip: noGpu);
}

// Mesh 0 is a plain triangle, mesh 1 a triangle with one morph target, and
// mesh 2 a triangle skinned to one joint. The two skins pose it at y 0 and
// y 5.
Uint8List _sharingGlb() {
  final bin = BytesBuilder();
  final bufferViews = <Map<String, Object>>[];
  final accessors = <Map<String, Object>>[];
  int accessor(List<int> bytes, Map<String, Object> fields) {
    bufferViews.add({
      'buffer': 0,
      'byteOffset': bin.length,
      'byteLength': bytes.length,
    });
    bin.add(bytes);
    accessors.add({'bufferView': bufferViews.length - 1, ...fields});
    return accessors.length - 1;
  }

  List<int> floats(List<double> values) =>
      Float32List.fromList(values).buffer.asUint8List();
  final position = accessor(floats([0, 0, 0, 1, 0, 0, 0, 1, 0]), {
    'componentType': 5126,
    'count': 3,
    'type': 'VEC3',
    'min': [0, 0, 0],
    'max': [1, 1, 0],
  });
  final normal = accessor(floats([0, 0, 1, 0, 0, 1, 0, 0, 1]), {
    'componentType': 5126,
    'count': 3,
    'type': 'VEC3',
  });
  final joints = accessor(List.filled(12, 0), {
    'componentType': 5121,
    'count': 3,
    'type': 'VEC4',
  });
  final weights = accessor(floats([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]), {
    'componentType': 5126,
    'count': 3,
    'type': 'VEC4',
  });
  final delta = accessor(floats([0, 0, 1, 0, 0, 1, 0, 0, 1]), {
    'componentType': 5126,
    'count': 3,
    'type': 'VEC3',
    'min': [0, 0, 1],
    'max': [0, 0, 1],
  });

  final json = {
    'asset': {'version': '2.0'},
    'scene': 0,
    'scenes': [
      {
        'nodes': [0, 1, 2, 3, 4, 5, 6, 7, 8],
      },
    ],
    'nodes': [
      {'name': 'plainA', 'mesh': 0},
      {
        'name': 'plainB',
        'mesh': 0,
        'translation': [3, 0, 0],
      },
      {'name': 'morphRest', 'mesh': 1},
      {
        'name': 'morphFull',
        'mesh': 1,
        'weights': [1],
      },
      {'name': 'skinnedA', 'mesh': 2, 'skin': 0},
      {'name': 'skinnedB', 'mesh': 2, 'skin': 1},
      {'name': 'unskinned', 'mesh': 2},
      {'name': 'jointLow'},
      {
        'name': 'jointHigh',
        'translation': [0, 5, 0],
      },
    ],
    'skins': [
      {
        'joints': [7],
      },
      {
        'joints': [8],
      },
    ],
    'meshes': [
      {
        'primitives': [
          {
            'attributes': {'POSITION': position, 'NORMAL': normal},
          },
        ],
      },
      {
        'primitives': [
          {
            'attributes': {'POSITION': position, 'NORMAL': normal},
            'targets': [
              {'POSITION': delta},
            ],
          },
        ],
        'weights': [0],
      },
      {
        'primitives': [
          {
            'attributes': {
              'POSITION': position,
              'NORMAL': normal,
              'JOINTS_0': joints,
              'WEIGHTS_0': weights,
            },
          },
        ],
      },
    ],
    'accessors': accessors,
    'bufferViews': bufferViews,
    'buffers': [
      {'byteLength': bin.length},
    ],
  };
  return _glb(utf8.encode(jsonEncode(json)), bin.takeBytes());
}

Uint8List _glb(List<int> json, List<int> bin) {
  List<int> padded(List<int> bytes, int fill) => [
    ...bytes,
    for (var at = bytes.length; at % 4 != 0; at++) fill,
  ];
  final jsonChunk = padded(json, 0x20);
  final binChunk = padded(bin, 0);
  final out = ByteData(28 + jsonChunk.length + binChunk.length);
  out
    ..setUint32(0, 0x46546C67, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, out.lengthInBytes, Endian.little)
    ..setUint32(12, jsonChunk.length, Endian.little)
    ..setUint32(16, 0x4E4F534A, Endian.little);
  final bytes = out.buffer.asUint8List()..setAll(20, jsonChunk);
  out
    ..setUint32(20 + jsonChunk.length, binChunk.length, Endian.little)
    ..setUint32(24 + jsonChunk.length, 0x004E4942, Endian.little);
  bytes.setAll(28 + jsonChunk.length, binChunk);
  return bytes;
}
