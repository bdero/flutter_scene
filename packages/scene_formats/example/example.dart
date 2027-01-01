// Reads a small OBJ file, writes it as binary STL, and reads that back.
//
// Run it with `dart run example/example.dart` from the package directory.

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_formats/obj.dart';
import 'package:scene_formats/stl.dart';

/// A square of two triangles, one material for each.
const _obj = '''
mtllib square.mtl
o square
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
usemtl red
f 1/1 2/2 3/3
usemtl blue
f 1/1 3/3 4/4
''';

const _mtl = '''
newmtl red
Kd 1 0 0
newmtl blue
Kd 0 0 1
''';

void main() {
  // Every reader takes the bytes of a file.
  final model = readObj(Uint8List.fromList(utf8.encode(_obj)));
  final materials = readMtl(Uint8List.fromList(utf8.encode(_mtl)));

  // One mesh for each material within an object.
  for (final mesh in model.meshes) {
    final color = materials[mesh.materialName]?.diffuseColor;
    print(
      '${mesh.name} (${mesh.materialName}) has '
      '${mesh.data.vertexCount} vertices, color $color',
    );
  }

  // STL has no materials, so the pieces are joined into one mesh first.
  final stl = writeStlBinary(model.merged(), header: 'square');
  print('Wrote ${stl.length} bytes of STL');

  // STL stores each triangle's corners apart. Welding shares them again.
  final mesh = readStl(stl, options: const StlReadOptions(weld: true));
  print(
    'Read back ${mesh.vertexCount} vertices and '
    '${mesh.indices!.length ~/ 3} triangles',
  );
}
