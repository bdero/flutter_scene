import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_formats/obj.dart';
import 'package:test/test.dart';

import 'support/helpers.dart';

ObjModel read(String text, {ObjReadOptions options = const ObjReadOptions()}) =>
    readObj(textBytes(text), options: options);

void main() {
  group('readObj geometry', () {
    test('reads a position-only triangle and generates its normal', () {
      final model = read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n');
      expect(model.meshes, hasLength(1));
      final data = model.meshes.single.data;
      expect(data.primitiveType, PrimitiveType.triangle);
      expect(data.vertexCount, 3);
      expect(data.positions, [0, 0, 0, 1, 0, 0, 0, 1, 0]);
      expect(data.indices, isA<Uint32List>());
      expect(data.indices, [0, 1, 2]);
      expect(data.texCoords, isNull);
      expect(data.colors, isNull);
      expectClose(data.normals!, [0, 0, 1, 0, 0, 1, 0, 0, 1]);
    });

    test('reads all four face index forms', () {
      final model = read('''
v 0 0 0
v 1 0 0
v 0 1 0
vt 0 0
vt 1 0
vt 0 1
vn 0 0 -1
f 1 2 3
f 1/1 2/2 3/3
f 1//1 2//1 3//1
f 1/1/1 2/2/1 3/3/1
''');
      final data = model.meshes.single.data;
      // Each form makes its own three (v, vt, vn) triples.
      expect(data.vertexCount, 12);
      expect(data.triangleCount, 4);
      expect(data.indices, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]);

      // Corners with no vt get a zero texture coordinate.
      expect(data.texCoords!.sublist(0, 6), [0, 0, 0, 0, 0, 0]);
      expect(data.texCoords!.sublist(6, 12), [0, 1, 1, 1, 0, 0]);
      expect(data.texCoords!.sublist(12, 18), [0, 0, 0, 0, 0, 0]);
      expect(data.texCoords!.sublist(18, 24), [0, 1, 1, 1, 0, 0]);

      // Corners with no vn get the generated normal, the rest the file's.
      expectClose(data.normals!.sublist(0, 3), [0, 0, 1]);
      expectClose(data.normals!.sublist(9, 12), [0, 0, 1]);
      expect(data.normals!.sublist(18, 21), [0, 0, -1]);
      expect(data.normals!.sublist(27, 30), [0, 0, -1]);
    });

    test('resolves negative indices against the elements read so far', () {
      final model = read('''
v 0 0 0
v 1 0 0
v 0 1 0
vt 0 0
vn 0 0 1
f -3/-1/-1 -2/-1/-1 -1/-1/-1
v 5 0 0
v 6 0 0
v 5 1 0
f -3 -2 -1
''');
      final data = model.meshes.single.data;
      expect(data.vertexCount, 6);
      expect(data.positions.sublist(0, 9), [0, 0, 0, 1, 0, 0, 0, 1, 0]);
      expect(data.positions.sublist(9, 18), [5, 0, 0, 6, 0, 0, 5, 1, 0]);
    });

    test('fan triangulates polygons', () {
      final model = read('''
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
v -1 0.5 0
f 1 2 3 4
f 1 2 3 4 5
''');
      final data = model.meshes.single.data;
      expect(data.vertexCount, 5);
      expect(data.indices, [0, 1, 2, 0, 2, 3, 0, 1, 2, 0, 2, 3, 0, 3, 4]);
    });

    test('shares vertices whose index triples match', () {
      final model = read('''
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
f 1/1/1 2/2/1 3/3/1
f 1/1/1 3/3/1 4/4/1
f 1/2/1 3/3/1 4/4/1
''');
      final data = model.meshes.single.data;
      // The last face reuses two corners and adds one with a new vt.
      expect(data.vertexCount, 5);
      expect(data.indices, [0, 1, 2, 0, 2, 3, 4, 2, 3]);
    });

    test('skips faces with fewer than three corners', () {
      final model = read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2\nf 1\nf 1 2 3\n');
      expect(model.meshes.single.data.triangleCount, 1);
    });

    test('returns no meshes for a file with no faces', () {
      final model = read('# nothing here\nv 0 0 0\n');
      expect(model.meshes, isEmpty);
      final merged = model.merged();
      expect(merged.vertexCount, 0);
      expect(merged.positions, isEmpty);
    });
  });

  group('readObj attributes', () {
    test('flips texture v by default and keeps it on request', () {
      const text = 'v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0.25 0.75\nf 1/1 2/1 3/1\n';
      expect(read(text).meshes.single.data.texCoords, [
        0.25,
        0.25,
        0.25,
        0.25,
        0.25,
        0.25,
      ]);
      final kept = read(
        text,
        options: const ObjReadOptions(flipTexCoordV: false),
      );
      expect(kept.meshes.single.data.texCoords, [
        0.25,
        0.75,
        0.25,
        0.75,
        0.25,
        0.75,
      ]);
    });

    test('reads per-vertex colors and defaults the rest to white', () {
      final model = read('''
v 0 0 0
v 1 0 0 1 0 0
v 0 1 0 0 0.5 0.25
v 0 0 1 2
f 1 2 3
f 1 2 4
''');
      final data = model.meshes.single.data;
      expect(data.vertexCount, 4);
      expect(data.colors, [
        1, 1, 1, 1, //
        1, 0, 0, 1,
        0, 0.5, 0.25, 1,
        1, 1, 1, 1,
      ]);
    });

    test('rotates a Z-up file to Y-up', () {
      final model = read(
        'v 1 2 3\nv 2 2 3\nv 1 3 3\nvn 0 0 1\nf 1//1 2//1 3//1\n',
        options: const ObjReadOptions(sourceUpAxis: UpAxis.z),
      );
      final data = model.meshes.single.data;
      expect(data.positions, [1, 3, -2, 2, 3, -2, 1, 3, -3]);
      expect(data.normals!.sublist(0, 3), [0, 1, 0]);
    });

    test('parses the number spellings a float can take', () {
      final model = read('''
v +1.5 -.5 1.
v 1e2 -2.5E-1 1.25e+1
v 0.12345678901234567890 123456789012345678 1e-30
f 1 2 3
''');
      final positions = model.meshes.single.data.positions;
      expect(positions.sublist(0, 6), [1.5, -0.5, 1, 100, -0.25, 12.5]);
      expect(positions[6], closeTo(0.123456789, 1e-7));
      expect(positions[7], closeTo(1.23456789e17, 1e11));
      expect(positions[8], closeTo(1e-30, 1e-36));
    });
  });

  group('readObj structure', () {
    test('splits meshes by object, group and material', () {
      final model = read('''
mtllib scene.mtl
v 0 0 0
v 1 0 0
v 0 1 0
f 1 2 3
o First
usemtl red
f 1 2 3
usemtl blue
f 1 2 3
usemtl red
f 1 2 3
g Second part
f 1 2 3
usemtl
f 1 2 3
''');
      expect(model.materialLibraries, ['scene.mtl']);
      expect(
        [for (final mesh in model.meshes) (mesh.name, mesh.materialName)],
        [
          ('', null),
          ('First', 'red'),
          ('First', 'blue'),
          ('Second part', 'red'),
          ('Second part', null),
        ],
      );
      // Both red runs of the object land in one mesh.
      expect(model.meshes[1].data.triangleCount, 2);
      expect(model.meshes[1].data.vertexCount, 3);
      expect(model.meshes[2].data.triangleCount, 1);
    });

    test('lists several material libraries and names with spaces', () {
      final model = read('mtllib a.mtl b.MTL\nmtllib my scene file.mtl\n');
      expect(model.materialLibraries, ['a.mtl', 'b.MTL', 'my scene file.mtl']);
    });

    test('handles CRLF, tabs, comments, continuations and unknowns', () {
      final model = read(
        '# a comment\r\n'
        '\r\n'
        'o\tPart\r\n'
        'v\t0 0 0\r\n'
        '  v 1 0 0 # trailing\r\n'
        'v 0 1 \\\r\n'
        '  0\r\n'
        'vp 0.5 0.5\r\n'
        's off\r\n'
        'l 1 2\r\n'
        'p 1\r\n'
        'curv 0 1 1 2\r\n'
        'usemtl\tshiny metal\r\n'
        'f 1 2 \\\n'
        ' 3 # done\r\n',
      );
      final mesh = model.meshes.single;
      expect(mesh.name, 'Part');
      expect(mesh.materialName, 'shiny metal');
      expect(mesh.data.positions, [0, 0, 0, 1, 0, 0, 0, 1, 0]);
      expect(mesh.data.indices, [0, 1, 2]);
    });

    test('skips a byte order mark', () {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...textBytes('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n'),
      ]);
      expect(readObj(bytes).meshes.single.data.vertexCount, 3);
    });

    test('merges meshes with differing attributes', () {
      final model = read('''
v 0 0 0
v 1 0 0
v 0 1 0
vt 0.5 0.5
o Plain
f 1 2 3
o Textured
f 1/1 2/1 3/1
''');
      expect(model.meshes, hasLength(2));
      expect(model.meshes[0].data.texCoords, isNull);
      final merged = model.merged();
      expect(merged.vertexCount, 6);
      expect(merged.triangleCount, 2);
      expect(merged.indices, isA<Uint32List>());
      expect(merged.indices, [0, 1, 2, 3, 4, 5]);
      expect(merged.texCoords, [
        0, 0, 0, 0, 0, 0, //
        0.5, 0.5, 0.5, 0.5, 0.5, 0.5,
      ]);
      expect(merged.normals, hasLength(18));
    });
  });

  group('readObj errors', () {
    test('rejects a face index past the defined vertices', () {
      expect(
        () => read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 4\n'),
        throwsFormat(['OBJ', 'line 4', 'vertex 4', '3 are defined']),
      );
    });

    test('rejects a negative index that reaches before the first', () {
      expect(
        () => read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf -4 -2 -1\n'),
        throwsFormat(['OBJ', 'vertex -4']),
      );
    });

    test('rejects index zero and out of range vt and vn', () {
      expect(
        () => read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 0 1 2\n'),
        throwsFormat(['OBJ', 'vertex 0']),
      );
      expect(
        () => read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1/1 2/1 3/1\n'),
        throwsFormat(['OBJ', 'vt 1', '0 are defined']),
      );
      expect(
        () => read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1//2 2//2 3//2\n'),
        throwsFormat(['OBJ', 'vn 2']),
      );
    });

    test('rejects malformed numbers', () {
      expect(
        () => read('v 0 0 0\nv 1 x 0\n'),
        throwsFormat(['OBJ', 'line 2', 'number']),
      );
      expect(() => read('v 0 0\n'), throwsFormat(['OBJ', 'line 1']));
      expect(
        () => read('v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 two 3\n'),
        throwsFormat(['OBJ', 'line 4', 'integer']),
      );
    });
  });

  group('readMtl', () {
    test('reads every supported field', () {
      final materials = readMtl(
        textBytes(
          '# materials\r\n'
          'newmtl painted metal\r\n'
          'Ka 0.1 0.1 0.1\r\n'
          'Kd 0.8 0.4 0.2\r\n'
          'Ke 1 2 3\r\n'
          'Ks 0.5\r\n'
          'Ns 96.5\r\n'
          'd 0.75\r\n'
          'Pr 0.3\r\n'
          'Pm\t0.9\r\n'
          'illum 2\r\n'
          'map_Kd -s 1 1 1 -o 0.5 0 wood grain.png\r\n'
          'map_Bump -bm 0.2 bump.png\r\n'
          'map_Ke glow.png\r\n'
          'map_Pr -clamp on rough.png\r\n'
          'map_Pm metal.png\r\n'
          '\r\n'
          'newmtl glass\r\n'
          'Kd spectral file.rfl 1\r\n'
          'Tr 0.9\r\n'
          'norm normal map.png\r\n',
        ),
      );
      expect(materials.keys, ['painted metal', 'glass']);

      final metal = materials['painted metal']!;
      expect(metal.name, 'painted metal');
      expectClose(metal.diffuseColor!.storage, [0.8, 0.4, 0.2]);
      expect(metal.emissiveColor!.storage, [1, 2, 3]);
      expect(metal.specularColor!.storage, [0.5, 0.5, 0.5]);
      expect(metal.shininess, 96.5);
      expect(metal.opacity, 0.75);
      expect(metal.roughness, closeTo(0.3, 1e-12));
      expect(metal.metallic, closeTo(0.9, 1e-12));
      expect(metal.diffuseTexture, 'wood grain.png');
      expect(metal.normalTexture, 'bump.png');
      expect(metal.emissiveTexture, 'glow.png');
      expect(metal.roughnessTexture, 'rough.png');
      expect(metal.metallicTexture, 'metal.png');

      final glass = materials['glass']!;
      expect(glass.diffuseColor, isNull);
      expect(glass.opacity, closeTo(0.1, 1e-12));
      expect(glass.normalTexture, 'normal map.png');
      expect(glass.shininess, isNull);
      expect(glass.diffuseTexture, isNull);
    });

    test('reads bump, a halo dissolve and statements before any material', () {
      final materials = readMtl(
        textBytes(
          'Kd 1 1 1\nnewmtl m\nd -halo 0.25\nbump -mm 0 1 height.png\n',
        ),
      );
      expect(materials.keys, ['m']);
      expect(materials['m']!.opacity, 0.25);
      expect(materials['m']!.normalTexture, 'height.png');
      expect(materials['m']!.diffuseColor, isNull);
    });

    test('returns nothing for an empty library', () {
      expect(readMtl(Uint8List(0)), isEmpty);
    });
  });
}
