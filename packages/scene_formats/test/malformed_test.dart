import 'dart:typed_data';

import 'package:scene_3d/scene.dart' show MeshData;
import 'package:scene_formats/obj.dart';
import 'package:scene_formats/ply.dart';
import 'package:scene_formats/stl.dart';
import 'package:test/test.dart';

import 'support/helpers.dart';
import 'support/ply_builder.dart';

const List<int> _replacements = [0x00, 0x0A, 0x20, 0x2D, 0x2F, 0x39, 0xFF];

/// Runs [read] over every prefix of [bytes] and over [bytes] with each byte
/// swapped for a few others. A reader may reject the damage with a
/// [FormatException] and nothing else.
void expectOnlyFormatExceptions(
  Uint8List bytes,
  void Function(Uint8List bytes) read,
) {
  void attempt(Uint8List damaged, String what) {
    try {
      read(damaged);
    } on FormatException {
      // The expected rejection.
    } catch (error) {
      fail('$what threw $error');
    }
  }

  for (var length = 0; length < bytes.length; length++) {
    attempt(Uint8List.sublistView(bytes, 0, length), 'prefix of $length');
  }
  final damaged = Uint8List.fromList(bytes);
  for (var at = 0; at < bytes.length; at++) {
    for (final replacement in _replacements) {
      damaged[at] = replacement;
      attempt(damaged, 'byte $at set to $replacement');
    }
    damaged[at] = bytes[at];
  }
}

List<PlyTable> _plyTables() => [
  PlyTable(
    'vertex',
    const [
      PlyColumn('x', 'float'),
      PlyColumn('y', 'float'),
      PlyColumn('z', 'float'),
      PlyColumn('red', 'uchar'),
      PlyColumn('green', 'uchar'),
      PlyColumn('blue', 'uchar'),
    ],
    [
      for (var v = 0; v < 8; v++)
        [
          cubeCorners[v * 3],
          cubeCorners[v * 3 + 1],
          cubeCorners[v * 3 + 2],
          v * 30,
          255 - v * 30,
          128,
        ],
    ],
  ),
  PlyTable(
    'face',
    const [PlyColumn('vertex_indices', 'int', countType: 'uchar')],
    [
      for (final quad in cubeQuads) [quad],
    ],
  ),
];

void main() {
  final cube = MeshData.build(
    positions: Float32List.fromList(cubeCorners),
    indices: cubeTriangleIndices(),
  );

  test('reads from a view at an odd offset into a larger buffer', () {
    Uint8List embedded(Uint8List bytes) {
      final buffer = Uint8List(bytes.length + 10)
        ..fillRange(0, bytes.length + 10, 0x7F)
        ..setRange(3, 3 + bytes.length, bytes);
      return Uint8List.sublistView(buffer, 3, 3 + bytes.length);
    }

    final stl = readStl(embedded(writeStlBinary(cube)));
    expect(stl.triangleCount, 12);
    expect(bounds(stl.positions).max, [0.5, 0.5, 0.5]);
    final text = readStl(embedded(textBytes(writeStlAscii(cube))));
    expect(text.positions, stl.positions);
    for (final format in const [
      'ascii',
      'binary_little_endian',
      'binary_big_endian',
    ]) {
      final ply = readPlyMesh(embedded(buildPly(format, _plyTables())));
      expect(ply.positions, cubeCorners, reason: format);
      expect(ply.indices, cubeTriangleIndices(), reason: format);
    }
    final obj = readObj(
      embedded(textBytes('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3')),
    );
    expect(obj.meshes.single.data.positions, [0, 0, 0, 1, 0, 0, 0, 1, 0]);
  });

  test('damaged OBJ input only ever throws a FormatException', () {
    final text = StringBuffer('mtllib cube.mtl\no Cube\n');
    for (var v = 0; v < 8; v++) {
      text.writeln(
        'v ${cubeCorners[v * 3]} ${cubeCorners[v * 3 + 1]} '
        '${cubeCorners[v * 3 + 2]} 1 0.5 0',
      );
    }
    text.write('vt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\nvn 0 0 1\nusemtl a\n');
    for (final quad in cubeQuads) {
      text.writeln(
        'f ${quad[0] + 1}/1/1 ${quad[1] + 1}/2/-1 '
        '${quad[2] + 1}//1 -${8 - quad[3]}/4',
      );
    }
    expectOnlyFormatExceptions(
      textBytes(text.toString()),
      (bytes) => readObj(bytes).merged(),
    );
  });

  test('damaged STL input only ever throws a FormatException', () {
    for (final options in const [
      StlReadOptions(),
      StlReadOptions(weld: true, sourceUpAxis: UpAxis.z),
    ]) {
      expectOnlyFormatExceptions(
        writeStlBinary(cube, header: 'solid cube'),
        (bytes) => readStl(bytes, options: options),
      );
      expectOnlyFormatExceptions(
        textBytes(writeStlAscii(cube, name: 'cube')),
        (bytes) => readStl(bytes, options: options),
      );
    }
  });

  test('damaged PLY input only ever throws a FormatException', () {
    for (final format in const [
      'ascii',
      'binary_little_endian',
      'binary_big_endian',
    ]) {
      expectOnlyFormatExceptions(
        buildPly(format, _plyTables()),
        (bytes) => readPlyMesh(bytes),
      );
    }
  });
}
