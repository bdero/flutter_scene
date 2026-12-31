import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_formats/obj.dart';
import 'package:scene_formats/ply.dart';
import 'package:scene_formats/stl.dart';

const _obj = '''
v 0 0 0
v 1 0 0
v 0 1 0
f 1 2 3
''';

const _stl = '''
solid triangle
facet normal 0 0 1
outer loop
vertex 0 0 0
vertex 1 0 0
vertex 0 1 0
endloop
endfacet
endsolid triangle
''';

const _ply = '''
ply
format ascii 1.0
element vertex 3
property float x
property float y
property float z
end_header
0 0 0
1 0 0
0 1 0
''';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  final model = readObj(_bytes(_obj));
  print(
    'OBJ, ${model.meshes.length} mesh, '
    '${model.merged().vertexCount} vertices',
  );

  final solid = readStl(_bytes(_stl));
  print('STL, ${solid.vertexCount} vertices');

  final cloud = readPly(_bytes(_ply));
  final x = cloud.element('vertex')!.property('x')!.values;
  print('PLY, ${cloud.element('vertex')!.count} points, x = $x');
}
