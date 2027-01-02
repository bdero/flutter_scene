@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_3d/scene.dart' show MeshData;
import 'package:scene_formats/obj.dart';
import 'package:scene_formats/ply.dart';
import 'package:scene_formats/stl.dart';
import 'package:test/test.dart';

import 'support/helpers.dart';

Uint8List corpus(String name) =>
    File('../../examples/assets_src/formats/$name').readAsBytesSync();

void expectUnitCube(MeshData mesh, {required int vertices}) {
  expect(mesh.primitiveType, PrimitiveType.triangle);
  expect(mesh.vertexCount, vertices);
  expect(mesh.triangleCount, 12);
  expect(mesh.normals, hasLength(vertices * 3));
  final box = bounds(mesh.positions);
  expect(box.min, [-0.5, -0.5, -0.5]);
  expect(box.max, [0.5, 0.5, 0.5]);
  expect(mesh.findWindingIssues(), isEmpty);
}

void main() {
  test('every corpus file stays small', () {
    final files = Directory('../../examples/assets_src/formats').listSync();
    // The folder also holds the FBX and USD conversion corpus, which has a
    // binary FBX in it.
    expect(files.length, greaterThanOrEqualTo(8));
    for (final file in files.cast<File>()) {
      expect(file.lengthSync(), lessThan(32768), reason: file.path);
    }
  });

  test('cube.obj and cube.mtl', () {
    final model = readObj(corpus('cube.obj'));
    expect(model.materialLibraries, ['cube.mtl']);
    expect(
      [for (final mesh in model.meshes) (mesh.name, mesh.materialName)],
      [('Cube', 'red'), ('Cube', 'blue')],
    );
    for (final mesh in model.meshes) {
      expect(mesh.data.vertexCount, 12);
      expect(mesh.data.triangleCount, 6);
      expect(mesh.data.texCoords, hasLength(24));
    }
    expectUnitCube(model.merged(), vertices: 24);

    final materials = readMtl(corpus('cube.mtl'));
    expect(materials.keys, ['red', 'blue']);
    expectClose(materials['red']!.diffuseColor!.storage, [0.8, 0.1, 0.1]);
    expect(materials['red']!.shininess, 32);
    expect(materials['blue']!.opacity, 0.75);
    expect(materials['blue']!.metallic, 0);
    for (final mesh in model.meshes) {
      expect(materials, contains(mesh.materialName));
    }
  });

  test('cube_ascii.stl and cube_binary.stl', () {
    final ascii = readStl(corpus('cube_ascii.stl'));
    final binary = readStl(corpus('cube_binary.stl'));
    expectUnitCube(ascii, vertices: 36);
    expectUnitCube(binary, vertices: 36);
    expect(ascii.positions, binary.positions);
    expect(ascii.normals, binary.normals);

    final welded = readStl(
      corpus('cube_binary.stl'),
      options: const StlReadOptions(weld: true),
    );
    expectUnitCube(welded, vertices: 8);
  });

  test('cube PLY files in all three encodings', () {
    final ascii = readPlyMesh(corpus('cube_ascii.ply'));
    expectUnitCube(ascii, vertices: 8);
    expect(ascii.colors, hasLength(32));
    expectClose(ascii.colors!.sublist(0, 8), [
      0.2, 0.2, 0.2, 1, //
      1, 0.2, 0.2, 1,
    ]);
    for (final name in ['cube_binary_le.ply', 'cube_binary_be.ply']) {
      final mesh = readPlyMesh(corpus(name));
      expectUnitCube(mesh, vertices: 8);
      expect(mesh.positions, ascii.positions, reason: name);
      expect(mesh.indices, ascii.indices, reason: name);
      expect(mesh.colors, ascii.colors, reason: name);
    }
    expect(readPly(corpus('cube_ascii.ply')).format, PlyFormat.ascii);
    expect(
      readPly(corpus('cube_binary_le.ply')).format,
      PlyFormat.binaryLittleEndian,
    );
    expect(
      readPly(corpus('cube_binary_be.ply')).format,
      PlyFormat.binaryBigEndian,
    );
  });

  test('points.ply', () {
    final file = readPly(corpus('points.ply'));
    expect(file.format, PlyFormat.binaryLittleEndian);
    expect(file.element('face'), isNull);
    expect(file.element('vertex')!.count, 64);

    final mesh = plyToMeshData(file);
    expect(mesh.primitiveType, PrimitiveType.point);
    expect(mesh.vertexCount, 64);
    expect(mesh.triangleCount, 0);
    expect(mesh.indices, isNull);
    expect(mesh.normals, isNull);
    expect(mesh.colors, hasLength(256));
    final box = bounds(mesh.positions);
    expectClose(box.min, [-0.5, -0.5, -0.5]);
    expectClose(box.max, [0.5, 0.5, 0.5]);
  });
}
