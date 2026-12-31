// Times the readers and writers on inputs synthesized in memory, among them
// a one million vertex binary PLY and a 500 thousand triangle OBJ.
//
// Run from the package directory with `dart run tool/bench.dart`.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_formats/obj.dart';
import 'package:scene_formats/ply.dart';
import 'package:scene_formats/stl.dart';

// A grid of side by side quads, each split in two.
const int _gridSide = 500;

/// A point cloud of [count] vertices, each a float position, a float normal
/// and a byte color.
Uint8List _pointCloudPly(int count) {
  final header = ascii.encode(
    'ply\nformat binary_little_endian 1.0\n'
    'element vertex $count\n'
    'property float x\nproperty float y\nproperty float z\n'
    'property float nx\nproperty float ny\nproperty float nz\n'
    'property uchar red\nproperty uchar green\nproperty uchar blue\n'
    'end_header\n',
  );
  const stride = 27;
  final bytes = Uint8List(header.length + count * stride)
    ..setRange(0, header.length, header);
  final data = ByteData.sublistView(bytes, header.length);
  for (var i = 0; i < count; i++) {
    final at = i * stride;
    data.setFloat32(at, (i % 1000) * 0.001, Endian.little);
    data.setFloat32(at + 4, (i ~/ 1000) * 0.001, Endian.little);
    data.setFloat32(at + 8, (i % 7) * 0.1, Endian.little);
    data.setFloat32(at + 20, 1, Endian.little);
    data.setUint8(at + 24, i & 0xFF);
    data.setUint8(at + 25, (i >> 8) & 0xFF);
    data.setUint8(at + 26, (i >> 16) & 0xFF);
  }
  return bytes;
}

/// A table of [count] rows of [columns] floats, the shape of a splat file.
Uint8List _wideTablePly(int count, int columns) {
  final header = ascii.encode(
    'ply\nformat binary_little_endian 1.0\n'
    'element vertex $count\n'
    '${[for (var i = 0; i < columns; i++) 'property float f_$i\n'].join()}'
    'end_header\n',
  );
  final bytes = Uint8List(header.length + count * columns * 4)
    ..setRange(0, header.length, header);
  final data = ByteData.sublistView(bytes, header.length);
  for (var i = 0; i < count * columns; i += 5) {
    data.setFloat32(i * 4, i * 0.5, Endian.little);
  }
  return bytes;
}

/// The same grid as [_gridObj] as a binary PLY with triangle faces.
Uint8List _gridPly() {
  const side = _gridSide + 1;
  const triangles = _gridSide * _gridSide * 2;
  final header = ascii.encode(
    'ply\nformat binary_little_endian 1.0\n'
    'element vertex ${side * side}\n'
    'property float x\nproperty float y\nproperty float z\n'
    'element face $triangles\n'
    'property list uchar int vertex_indices\n'
    'end_header\n',
  );
  final bytes = Uint8List(header.length + side * side * 12 + triangles * 13)
    ..setRange(0, header.length, header);
  final data = ByteData.sublistView(bytes, header.length);
  var at = 0;
  for (var row = 0; row < side; row++) {
    for (var column = 0; column < side; column++) {
      data.setFloat32(at, column * 0.01, Endian.little);
      data.setFloat32(at + 4, (row * column % 17) * 0.001, Endian.little);
      data.setFloat32(at + 8, row * 0.01, Endian.little);
      at += 12;
    }
  }
  void triangle(int a, int b, int c) {
    data.setUint8(at, 3);
    data.setInt32(at + 1, a, Endian.little);
    data.setInt32(at + 5, b, Endian.little);
    data.setInt32(at + 9, c, Endian.little);
    at += 13;
  }

  for (var row = 0; row < _gridSide; row++) {
    for (var column = 0; column < _gridSide; column++) {
      final a = row * side + column;
      triangle(a, a + side, a + 1);
      triangle(a + 1, a + side, a + side + 1);
    }
  }
  return bytes;
}

/// A grid of 500 thousand triangles with positions, texture coordinates and
/// normals, about one million lines.
Uint8List _gridObj() {
  const side = _gridSide + 1;
  final out = StringBuffer('o Grid\n');
  for (var row = 0; row < side; row++) {
    for (var column = 0; column < side; column++) {
      final height = (row * column % 17) * 0.001;
      out.writeln(
        'v ${column * 0.01} ${height.toStringAsFixed(6)} ${row * 0.01}',
      );
      out.writeln('vt ${column / _gridSide} ${row / _gridSide}');
    }
  }
  out.writeln('vn 0 1 0');
  for (var row = 0; row < _gridSide; row++) {
    for (var column = 0; column < _gridSide; column++) {
      final a = row * side + column + 1;
      final b = a + 1;
      final c = a + side;
      final d = c + 1;
      out.writeln('f $a/$a/1 $c/$c/1 $b/$b/1');
      out.writeln('f $b/$b/1 $c/$c/1 $d/$d/1');
    }
  }
  return utf8.encode(out.toString());
}

// The best of several runs, after one to warm up.
double _time(void Function() body, {int runs = 5}) {
  body();
  var best = double.infinity;
  for (var i = 0; i < runs; i++) {
    final watch = Stopwatch()..start();
    body();
    final elapsed = watch.elapsedMicroseconds / 1000;
    if (elapsed < best) best = elapsed;
  }
  return best;
}

void _report(String label, int bytes, double milliseconds) {
  final megabytes = (bytes / (1024 * 1024)).toStringAsFixed(1);
  stdout.writeln(
    '${label.padRight(44)} ${megabytes.padLeft(6)} MB '
    '${milliseconds.toStringAsFixed(1).padLeft(8)} ms',
  );
}

void main() {
  final cloud = _pointCloudPly(1000000);
  final cloudFile = readPly(cloud);
  _report(
    'readPly, 1M vertex binary point cloud',
    cloud.length,
    _time(() => readPly(cloud)),
  );
  _report(
    'plyToMeshData on that file',
    cloud.length,
    _time(() => plyToMeshData(cloudFile)),
  );

  final wide = _wideTablePly(500000, 62);
  _report(
    'readPly, 500k rows of 62 float columns',
    wide.length,
    _time(() => readPly(wide), runs: 3),
  );

  final gridPly = _gridPly();
  _report(
    'readPlyMesh, 500k triangle binary mesh',
    gridPly.length,
    _time(() => readPlyMesh(gridPly)),
  );

  final obj = _gridObj();
  final lines = obj.where((byte) => byte == 0x0A).length;
  late ObjModel model;
  _report(
    'readObj, 500k triangles in $lines lines',
    obj.length,
    _time(() => model = readObj(obj)),
  );

  final mesh = model.meshes.single.data;
  late Uint8List binaryStl;
  _report(
    'writeStlBinary, 500k triangles',
    84 + 50 * mesh.triangleCount,
    _time(() => binaryStl = writeStlBinary(mesh)),
  );
  _report(
    'readStl binary, 500k triangles',
    binaryStl.length,
    _time(() => readStl(binaryStl)),
  );
  _report(
    'readStl binary welded, 500k triangles',
    binaryStl.length,
    _time(() => readStl(binaryStl, options: const StlReadOptions(weld: true))),
  );
  late Uint8List asciiStl;
  final asciiWriteTime = _time(() {
    asciiStl = utf8.encode(writeStlAscii(mesh));
  }, runs: 2);
  _report('writeStlAscii, 500k triangles', asciiStl.length, asciiWriteTime);
  _report(
    'readStl ASCII, 500k triangles',
    asciiStl.length,
    _time(() => readStl(asciiStl), runs: 3),
  );
}
