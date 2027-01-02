// Writes the small mesh corpus the tests read, under
// examples/assets_src/formats at the repository root. Output is
// deterministic, so a rerun leaves the files unchanged.
//
// Run from the package directory with `dart run tool/generate_corpus.dart`.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_3d/scene.dart' show MeshData;
import 'package:scene_formats/stl.dart';

// A unit cube centered on the origin.
const List<double> _corners = [
  -0.5, -0.5, -0.5, //
  0.5, -0.5, -0.5,
  0.5, 0.5, -0.5,
  -0.5, 0.5, -0.5,
  -0.5, -0.5, 0.5,
  0.5, -0.5, 0.5,
  0.5, 0.5, 0.5,
  -0.5, 0.5, 0.5,
];

// Quads, counter-clockwise seen from outside, with their normals.
const List<List<int>> _quads = [
  [4, 5, 6, 7],
  [1, 0, 3, 2],
  [5, 1, 2, 6],
  [0, 4, 7, 3],
  [7, 6, 2, 3],
  [0, 1, 5, 4],
];

const List<List<int>> _normals = [
  [0, 0, 1],
  [0, 0, -1],
  [1, 0, 0],
  [-1, 0, 0],
  [0, 1, 0],
  [0, -1, 0],
];

// A color per corner, from which side of each axis it sits on.
List<int> _color(int corner) => [
  for (var axis = 0; axis < 3; axis++)
    _corners[corner * 3 + axis] > 0 ? 255 : 51,
];

String _number(double value) =>
    value == value.roundToDouble() ? '${value.round()}' : '$value';

String _obj() {
  final out = StringBuffer(
    '# A unit cube in two materials.\nmtllib cube.mtl\n',
  );
  out.writeln('o Cube');
  for (var v = 0; v < 8; v++) {
    out.writeln(
      'v ${[for (var i = 0; i < 3; i++) _number(_corners[v * 3 + i])].join(' ')}',
    );
  }
  out.write('vt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\n');
  for (final normal in _normals) {
    out.writeln('vn ${normal.join(' ')}');
  }
  for (var face = 0; face < 6; face++) {
    if (face == 0) out.writeln('usemtl red');
    if (face == 3) out.writeln('usemtl blue');
    final quad = _quads[face];
    out.writeln(
      'f ${[for (var i = 0; i < 4; i++) '${quad[i] + 1}/${i + 1}/${face + 1}'].join(' ')}',
    );
  }
  return out.toString();
}

const String _mtl = '''
# Materials for cube.obj.
newmtl red
Kd 0.8 0.1 0.1
Ks 0.5 0.5 0.5
Ns 32
d 1

newmtl blue
Kd 0.1 0.2 0.8
Ke 0 0 0.5
Pr 0.4
Pm 0
Tr 0.25
''';

MeshData _cubeMesh() => MeshData(
  positions: Float32List.fromList(_corners),
  vertexCount: 8,
  indices: Uint32List.fromList([
    for (final quad in _quads) ...[
      quad[0],
      quad[1],
      quad[2],
      quad[0],
      quad[2],
      quad[3],
    ],
  ]),
);

String _plyHeader(String format, {required int vertices, int? faces}) => [
  'ply',
  'format $format 1.0',
  'comment scene_formats test corpus',
  'element vertex $vertices',
  'property float x',
  'property float y',
  'property float z',
  'property uchar red',
  'property uchar green',
  'property uchar blue',
  if (faces != null) ...[
    'element face $faces',
    'property list uchar int vertex_indices',
  ],
  'end_header',
  '',
].join('\n');

String _asciiPly() {
  final out = StringBuffer(_plyHeader('ascii', vertices: 8, faces: 6));
  for (var v = 0; v < 8; v++) {
    out.writeln(
      [
        for (var i = 0; i < 3; i++) _number(_corners[v * 3 + i]),
        ..._color(v),
      ].join(' '),
    );
  }
  for (final quad in _quads) {
    out.writeln('4 ${quad.join(' ')}');
  }
  return out.toString();
}

Uint8List _binaryPly(Endian endian) {
  final header = ascii.encode(
    _plyHeader(
      endian == Endian.little ? 'binary_little_endian' : 'binary_big_endian',
      vertices: 8,
      faces: 6,
    ),
  );
  final body = ByteData(8 * 15 + 6 * 17);
  var at = 0;
  for (var v = 0; v < 8; v++) {
    for (var i = 0; i < 3; i++) {
      body.setFloat32(at, _corners[v * 3 + i], endian);
      at += 4;
    }
    for (final channel in _color(v)) {
      body.setUint8(at++, channel);
    }
  }
  for (final quad in _quads) {
    body.setUint8(at++, 4);
    for (final index in quad) {
      body.setInt32(at, index, endian);
      at += 4;
    }
  }
  return Uint8List.fromList([...header, ...body.buffer.asUint8List()]);
}

// A four by four by four grid of points filling the unit cube, colored by
// position.
Uint8List _pointsPly() {
  final header = ascii.encode(_plyHeader('binary_little_endian', vertices: 64));
  final body = ByteData(64 * 15);
  var at = 0;
  for (var point = 0; point < 64; point++) {
    final cell = [point % 4, (point ~/ 4) % 4, point ~/ 16];
    for (final step in cell) {
      body.setFloat32(at, step / 3 - 0.5, Endian.little);
      at += 4;
    }
    for (final step in cell) {
      body.setUint8(at++, step * 85);
    }
  }
  return Uint8List.fromList([...header, ...body.buffer.asUint8List()]);
}

void main() {
  final directory = Directory.fromUri(
    Platform.script.resolve('../../../examples/assets_src/formats/'),
  )..createSync(recursive: true);

  void write(String name, List<int> bytes) {
    File.fromUri(directory.uri.resolve(name)).writeAsBytesSync(bytes);
    stdout.writeln('${bytes.length.toString().padLeft(5)} bytes  $name');
  }

  final cube = _cubeMesh();
  write('cube.obj', utf8.encode(_obj()));
  write('cube.mtl', utf8.encode(_mtl));
  write('cube_ascii.stl', utf8.encode(writeStlAscii(cube, name: 'cube')));
  write('cube_binary.stl', writeStlBinary(cube, header: 'unit cube'));
  write('cube_ascii.ply', utf8.encode(_asciiPly()));
  write('cube_binary_le.ply', _binaryPly(Endian.little));
  write('cube_binary_be.ply', _binaryPly(Endian.big));
  write('points.ply', _pointsPly());
}
