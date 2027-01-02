import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_3d/export.dart';
import 'package:scene_3d/scene.dart' show MeshData;
import 'package:scene_formats/usdz.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

/// The files of a stored zip archive, with where each one's data starts.
List<({String name, int offset, Uint8List data, int crc})> _entries(
  Uint8List zip,
) {
  final data = ByteData.sublistView(zip);
  final out = <({String name, int offset, Uint8List data, int crc})>[];
  var cursor = 0;
  while (data.getUint32(cursor, Endian.little) == 0x04034b50) {
    expect(data.getUint16(cursor + 8, Endian.little), 0, reason: 'stored');
    final crc = data.getUint32(cursor + 14, Endian.little);
    final size = data.getUint32(cursor + 18, Endian.little);
    expect(data.getUint32(cursor + 22, Endian.little), size);
    final nameLength = data.getUint16(cursor + 26, Endian.little);
    final extraLength = data.getUint16(cursor + 28, Endian.little);
    final name = utf8.decode(
      zip.sublist(cursor + 30, cursor + 30 + nameLength),
    );
    final offset = cursor + 30 + nameLength + extraLength;
    out.add((
      name: name,
      offset: offset,
      data: Uint8List.sublistView(zip, offset, offset + size),
      crc: crc,
    ));
    cursor = offset + size;
  }
  expect(data.getUint32(cursor, Endian.little), 0x02014b50);
  final end = zip.length - 22;
  expect(data.getUint32(end, Endian.little), 0x06054b50);
  expect(data.getUint16(end + 10, Endian.little), out.length);
  expect(data.getUint32(end + 16, Endian.little), cursor);
  return out;
}

// Bitwise CRC-32, written apart from the writer's table.
int _crc(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}

FlatSceneTexture _texture(int value) => FlatSceneTexture(
  rgba: Uint8List.fromList(List.filled(2 * 2 * 4, value)),
  width: 2,
  height: 2,
);

MeshData _triangle() => MeshData(
  positions: Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 2, 0.5]),
  vertexCount: 3,
  normals: Float32List.fromList([0, 0, 1, 0, 0, 1, 0, 0, 1]),
  texCoords: Float32List.fromList([0, 0, 1, 0.25, 0, 1]),
  indices: Uint32List.fromList([0, 1, 2]),
);

void main() {
  final color = _texture(200);
  final surface = _texture(100);
  final painted = FlatSceneMaterial(
    name: 'painted',
    baseColor: Vector4(0.5, 0.25, 1, 0.75),
    metallic: 0.5,
    roughness: 0.25,
    emissive: Vector3(1, 2, 3),
    alphaMode: 'mask',
    alphaCutoff: 0.25,
    doubleSided: true,
    clearcoat: 0.5,
    baseColorTexture: color,
    metallicRoughnessTexture: surface,
    normalTexture: surface,
  );
  final primitives = [
    FlatScenePrimitive(
      nodeName: 'a',
      transform: Matrix4.translationValues(1, 2, 3),
      mesh: _triangle(),
      material: painted,
    ),
    FlatScenePrimitive(
      nodeName: 'b',
      transform: Matrix4.identity(),
      mesh: _triangle(),
      material: painted,
    ),
    FlatScenePrimitive(
      nodeName: 'c',
      transform: Matrix4.identity(),
      mesh: _triangle(),
      material: FlatSceneMaterial(),
    ),
  ];

  late Uint8List usdz;
  late List<({String name, int offset, Uint8List data, int crc})> files;
  late String layer;
  final warnings = <String>[];

  setUpAll(() {
    usdz = writeUsdzPrimitives(primitives, onWarning: warnings.add);
    files = _entries(usdz);
    layer = utf8.decode(files.first.data);
  });

  test('the package is a stored zip aligned to 64 bytes', () {
    expect(files.map((f) => f.name), [
      'model.usda',
      'textures/texture_0.png',
      'textures/texture_1.png',
    ]);
    for (final file in files) {
      expect(file.offset % 64, 0, reason: file.name);
      expect(file.crc, _crc(file.data), reason: file.name);
    }
    expect(files[1].data.sublist(1, 4), ascii.encode('PNG'));
    expect(warnings, isEmpty);
  });

  test('the layer is the root and names a default prim', () {
    expect(layer, startsWith('#usda 1.0\n'));
    expect(layer, contains('defaultPrim = "Root"'));
    expect(layer, contains('upAxis = "Y"'));
    expect(layer, contains('metersPerUnit = 1'));
  });

  test('meshes carry points, flipped coordinates and a transform', () {
    expect('def Mesh "Mesh"'.allMatches(layer), hasLength(3));
    expect(layer, contains('prepend apiSchemas = ["MaterialBindingAPI"]'));
    expect(
      layer,
      contains('point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 2, 0.5)]'),
    );
    expect(layer, contains('int[] faceVertexCounts = [3]'));
    expect(layer, contains('int[] faceVertexIndices = [0, 1, 2]'));
    // v flips to a bottom-left origin.
    expect(
      layer,
      contains('texCoord2f[] primvars:st = [(0, 1), (1, 0.75), (0, 0)]'),
    );
    expect(layer, contains('float3[] extent = [(0, 0, 0), (1, 2, 0.5)]'));
    // Translation sits in the last row.
    expect(
      layer,
      contains(
        'matrix4d xformOp:transform = ( (1, 0, 0, 0), (0, 1, 0, 0), '
        '(0, 0, 1, 0), (1, 2, 3, 1) )',
      ),
    );
    expect(layer, contains('uniform bool doubleSided = 1'));
  });

  test('a shared material is written once and bound twice', () {
    expect('def Material "'.allMatches(layer), hasLength(2));
    expect(
      'rel material:binding = </Root/Materials/Material_0>'.allMatches(layer),
      hasLength(2),
    );
    expect(layer, contains('uniform token info:id = "UsdPreviewSurface"'));
    expect(
      layer,
      contains(
        'color3f inputs:diffuseColor.connect = '
        '</Root/Materials/Material_0/Texture_diffuse.outputs:rgb>',
      ),
    );
    expect(layer, contains('float4 inputs:scale = (0.5, 0.25, 1, 0.75)'));
    expect(layer, contains('float inputs:opacityThreshold = 0.25'));
    expect(layer, contains('float inputs:roughness.connect'));
    expect(layer, contains('float4 inputs:scale = (1, 0.25, 0.5, 1)'));
    expect(layer, contains('color3f inputs:emissiveColor = (1, 2, 3)'));
    expect(layer, contains('float4 inputs:bias = (-1, -1, -1, 0)'));
    expect(layer, contains('float inputs:clearcoat = 0.5'));
    // One file per texture, however many slots read it.
    expect(layer, contains('asset inputs:file = @textures/texture_1.png@'));
    expect(layer, isNot(contains('texture_2.png')));
    // The plain material has factors and no readers.
    expect(layer, contains('color3f inputs:diffuseColor = (1, 1, 1)'));
  });

  test('content with no USD form is reported', () {
    final notes = <String>[];
    final mesh = _triangle();
    writeUsdzPrimitives([
      FlatScenePrimitive(
        nodeName: 'tinted',
        transform: Matrix4.identity(),
        mesh: MeshData(
          positions: mesh.positions,
          vertexCount: 3,
          colors: Float32List(12),
          texCoords1: Float32List(6),
        ),
        material: FlatSceneMaterial(unlit: true),
      ),
    ], onWarning: notes.add);
    expect(notes, hasLength(3));
    expect(notes.join(), contains('vertex colors'));
    expect(notes.join(), contains('second texture coordinate'));
    expect(notes.join(), contains('unlit'));
  });

  test('floats are written at their shortest 32-bit spelling', () {
    final out = writeUsdzPrimitives([
      FlatScenePrimitive(
        nodeName: 'n',
        transform: Matrix4.identity(),
        mesh: MeshData(
          positions: Float32List.fromList([
            0.1,
            -2.5e-7,
            16777216,
            0,
            0,
            0,
            0,
            0,
            0,
          ]),
          vertexCount: 3,
        ),
        material: FlatSceneMaterial(),
      ),
    ], onWarning: fail);
    final text = utf8.decode(_entries(out).first.data);
    expect(text, contains('point3f[] points = [(0.1, -2.5e-7, 16777216), '));
  });
}
