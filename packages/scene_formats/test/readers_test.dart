import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_formats/obj.dart';
import 'package:scene_formats/ply.dart';
import 'package:scene_formats/stl.dart';
import 'package:test/test.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  test('readObj reads a quad as two triangles with its material', () {
    final model = readObj(
      _bytes('''
mtllib scene.mtl
o plane
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
usemtl paint
f 1/1 2/2 3/3 4/4
'''),
    );
    expect(model.materialLibraries, ['scene.mtl']);
    expect(model.meshes, hasLength(1));
    final mesh = model.meshes.single;
    expect(mesh.materialName, 'paint');
    expect(mesh.data.vertexCount, 4);
    expect(mesh.data.indices, hasLength(6));
    expect(mesh.data.texCoords, isNotNull);
  });

  test('readMtl reads colors and texture names', () {
    final materials = readMtl(
      _bytes('''
newmtl paint
Kd 1 0.5 0.25
d 0.5
map_Kd paint.png
'''),
    );
    final paint = materials['paint']!;
    expect(paint.diffuseColor!.x, 1);
    expect(paint.diffuseColor!.y, 0.5);
    expect(paint.opacity, 0.5);
    expect(paint.diffuseTexture, 'paint.png');
  });

  test('readObj rejects a face index with no vertex', () {
    expect(() => readObj(_bytes('v 0 0 0\nf 1 2 3\n')), throwsFormatException);
  });

  test('readStl reads an ASCII facet', () {
    final mesh = readStl(
      _bytes('''
solid triangle
facet normal 0 0 1
outer loop
vertex 0 0 0
vertex 1 0 0
vertex 0 1 0
endloop
endfacet
endsolid triangle
'''),
    );
    expect(mesh.vertexCount, 3);
    expect(mesh.positions.sublist(3, 6), [1, 0, 0]);
  });

  test('readStl reads a binary facet and converts a Z-up file', () {
    final data = ByteData(84 + 50);
    data.setUint32(80, 1, Endian.little);
    final floats = <double>[0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 1];
    for (var i = 0; i < floats.length; i++) {
      data.setFloat32(84 + i * 4, floats[i], Endian.little);
    }
    final bytes = data.buffer.asUint8List();
    final yUp = readStl(bytes);
    expect(yUp.vertexCount, 3);
    expect(yUp.positions.sublist(6, 9), [0, 0, 1]);
    final converted = readStl(
      bytes,
      options: const StlReadOptions(sourceUpAxis: UpAxis.z),
    );
    // A point one unit up a Z-up file's axis lands one unit up Y.
    expect(converted.positions[7], 1);
  });

  test('readPly reads ASCII columns and a face list', () {
    final file = readPly(
      _bytes('''
ply
format ascii 1.0
comment made by hand
element vertex 3
property float x
property float y
property float z
property uchar red
element face 1
property list uchar int vertex_indices
end_header
0 0 0 255
1 0 0 0
0 1 0 0
3 0 1 2
'''),
    );
    expect(file.format, PlyFormat.ascii);
    expect(file.comments, ['made by hand']);
    final vertex = file.element('vertex')!;
    expect(vertex.count, 3);
    expect(vertex.property('x')!.values, [0, 1, 0]);
    expect(vertex.property('red')!.type, PlyScalarType.uint8);
    final faces = file.element('face')!.property('vertex_indices')!;
    expect(faces.isList, isTrue);
    expect(faces.values, [0, 1, 2]);
  });

  test('readPly reads little-endian binary points', () {
    final header = ascii.encode(
      'ply\nformat binary_little_endian 1.0\n'
      'element vertex 2\nproperty float x\nproperty double w\nend_header\n',
    );
    final body = ByteData(24)
      ..setFloat32(0, 1.5, Endian.little)
      ..setFloat64(4, 2.5, Endian.little)
      ..setFloat32(12, -3, Endian.little)
      ..setFloat64(16, 4, Endian.little);
    final file = readPly(
      Uint8List.fromList([...header, ...body.buffer.asUint8List()]),
    );
    final vertex = file.element('vertex')!;
    expect(vertex.property('x')!.values, [1.5, -3]);
    expect(vertex.property('w')!.values, [2.5, 4]);
  });

  test('readPly rejects a file with no header', () {
    expect(() => readPly(_bytes('not a ply file')), throwsFormatException);
  });
}
