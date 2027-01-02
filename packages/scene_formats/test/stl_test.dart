import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_3d/scene.dart' show MeshData;
import 'package:scene_formats/stl.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart' show Matrix4;

import 'support/helpers.dart';

/// A binary STL holding [corners] (nine floats per triangle) with [normals]
/// (three floats per triangle, zero when omitted).
Uint8List binaryStl(
  List<double> corners, {
  List<double>? normals,
  String header = '',
  int? declaredCount,
}) {
  final count = corners.length ~/ 9;
  final bytes = Uint8List(84 + count * 50);
  bytes.setRange(0, header.length, ascii.encode(header));
  final data = ByteData.sublistView(bytes);
  data.setUint32(80, declaredCount ?? count, Endian.little);
  for (var t = 0; t < count; t++) {
    final offset = 84 + t * 50;
    for (var i = 0; i < 3; i++) {
      data.setFloat32(offset + i * 4, normals?[t * 3 + i] ?? 0, Endian.little);
    }
    for (var i = 0; i < 9; i++) {
      data.setFloat32(offset + 12 + i * 4, corners[t * 9 + i], Endian.little);
    }
    data.setUint16(offset + 48, 0xBEEF, Endian.little);
  }
  return bytes;
}

/// An indexed unit cube.
MeshData cubeMesh() => MeshData.build(
  positions: Float32List.fromList(cubeCorners),
  indices: cubeTriangleIndices(),
);

/// Checks every facet normal of an unindexed [mesh] points away from the
/// origin, as an outward wound solid around it does.
void expectOutwardNormals(MeshData mesh) {
  for (var t = 0; t < mesh.triangleCount; t++) {
    final at = t * 9;
    var dot = 0.0;
    for (var axis = 0; axis < 3; axis++) {
      final centroid =
          mesh.positions[at + axis] +
          mesh.positions[at + 3 + axis] +
          mesh.positions[at + 6 + axis];
      dot += centroid * mesh.normals![at + axis];
    }
    expect(dot, greaterThan(0), reason: 'triangle $t');
  }
}

const List<double> _oneTriangle = [0, 0, 0, 1, 0, 0, 0, 1, 0];

void main() {
  group('readStl binary', () {
    test('reads positions and stored normals', () {
      final mesh = readStl(
        binaryStl(
          [..._oneTriangle, 0, 0, 1, 1, 0, 1, 0, 1, 1],
          normals: [0, 0, 1, 0, 0, 2],
        ),
      );
      expect(mesh.primitiveType, PrimitiveType.triangle);
      expect(mesh.indices, isNull);
      expect(mesh.vertexCount, 6);
      expect(mesh.triangleCount, 2);
      expect(mesh.positions.sublist(0, 9), _oneTriangle);
      // The second stored normal is not unit length and comes back unit.
      expect(mesh.normals, [
        0, 0, 1, 0, 0, 1, 0, 0, 1, //
        0, 0, 1, 0, 0, 1, 0, 0, 1,
      ]);
    });

    test('keeps a stored normal that disagrees with the winding', () {
      final mesh = readStl(binaryStl(_oneTriangle, normals: [0, 0, -1]));
      expect(mesh.normals!.sublist(0, 3), [0, 0, -1]);
    });

    test('recomputes zero and non-finite normals from the corners', () {
      final mesh = readStl(
        binaryStl(
          [..._oneTriangle, ..._oneTriangle],
          normals: [0, 0, 0, double.nan, 0, 0],
        ),
      );
      expect(mesh.normals, [
        0, 0, 1, 0, 0, 1, 0, 0, 1, //
        0, 0, 1, 0, 0, 1, 0, 0, 1,
      ]);
    });

    test('reads a binary file whose header starts with solid', () {
      final bytes = binaryStl(
        _oneTriangle,
        normals: [0, 0, 1],
        header: 'solid exported facet data',
      );
      final mesh = readStl(bytes);
      expect(mesh.triangleCount, 1);
      expect(mesh.positions, _oneTriangle);
    });

    test('reads an empty binary file', () {
      final mesh = readStl(binaryStl(const []));
      expect(mesh.vertexCount, 0);
      expect(mesh.triangleCount, 0);
    });

    test('rejects a truncated file naming both sizes', () {
      final bytes = binaryStl([..._oneTriangle, ..._oneTriangle]);
      final truncated = Uint8List.sublistView(bytes, 0, 150);
      expect(
        () => readStl(truncated),
        throwsFormat(['STL', 'truncated', '2 triangles', '184', '150']),
      );
    });

    test('rejects a file too short to be either encoding', () {
      expect(
        () => readStl(Uint8List.fromList([1, 2, 3, 4])),
        throwsFormat(['STL', '4 bytes']),
      );
      expect(() => readStl(Uint8List(0)), throwsFormat(['STL', '0 bytes']));
    });

    test('ignores bytes after the declared triangles', () {
      final bytes = Uint8List(84 + 50 + 7)
        ..setRange(0, 134, binaryStl(_oneTriangle));
      expect(readStl(bytes).triangleCount, 1);
    });
  });

  group('readStl ASCII', () {
    test('reads facets with their normals', () {
      final mesh = readStl(
        textBytes('''
solid part
  facet normal 0 0 1
    outer loop
      vertex 0 0 0
      vertex 1 0 0
      vertex 0 1 0
    endloop
  endfacet
  facet normal 0 0 0
    outer loop
      vertex 0 0 2
      vertex 1e0 0 2
      vertex 0 1.0 2
    endloop
  endfacet
endsolid part
'''),
      );
      expect(mesh.indices, isNull);
      expect(mesh.vertexCount, 6);
      expect(mesh.positions.sublist(0, 9), _oneTriangle);
      expect(mesh.positions.sublist(9, 18), [0, 0, 2, 1, 0, 2, 0, 1, 2]);
      expect(mesh.normals!.sublist(9, 12), [0, 0, 1]);
    });

    test('tolerates CRLF, uppercase, tabs and odd spacing', () {
      final mesh = readStl(
        textBytes(
          '\r\n  SOLID My Part v2\r\n'
          'FACET NORMAL 0 0 1\r\n\tOUTER LOOP\r\n'
          'VERTEX 0 0 0 VERTEX 1 0 0\r\n\r\n   VERTEX\t0\r\n1\r\n0\r\n'
          'ENDLOOP ENDFACET\r\n'
          'ENDSOLID My Part v2\r\n',
        ),
      );
      expect(mesh.triangleCount, 1);
      expect(mesh.positions, _oneTriangle);
      expect(mesh.normals!.sublist(0, 3), [0, 0, 1]);
    });

    test('reads a file written on one line', () {
      final mesh = readStl(
        textBytes(
          'solid a facet normal 0 0 1 outer loop vertex 0 0 0 vertex 1 0 0 '
          'vertex 0 1 0 endloop endfacet endsolid a',
        ),
      );
      expect(mesh.positions, _oneTriangle);
    });

    test('concatenates several solids', () {
      String solid(String name, double z) =>
          'solid $name\n'
          'facet normal 0 0 1\nouter loop\n'
          'vertex 0 0 $z\nvertex 1 0 $z\nvertex 0 1 $z\n'
          'endloop\nendfacet\n'
          'endsolid $name\n';
      final mesh = readStl(
        textBytes('${solid('one', 0)}${solid('two', 1)}${solid('three', 2)}'),
      );
      expect(mesh.triangleCount, 3);
      expect(
        [mesh.positions[2], mesh.positions[11], mesh.positions[20]],
        [0, 1, 2],
      );
    });

    test('reads a solid with no facets', () {
      final mesh = readStl(textBytes('solid empty\nendsolid empty\n'));
      expect(mesh.vertexCount, 0);
    });

    test('rejects malformed facets', () {
      expect(
        () => readStl(
          textBytes(
            'solid a\nfacet normal 0 0 1\nouter loop\n'
            'vertex 0 0 0\nvertex 1 0 0\nendloop\nendfacet\nendsolid a\n',
          ),
        ),
        throwsFormat(['STL', 'line 2', '2 vertices']),
      );
      expect(
        () => readStl(
          textBytes(
            'solid a\nfacet normal 0 0 1\nouter loop\n'
            'vertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\n',
          ),
        ),
        throwsFormat(['STL', 'endfacet']),
      );
      expect(
        () => readStl(
          textBytes(
            'solid a\nfacet normal 0 0 1\nouter loop\n'
            'vertex 0 zero 0\n',
          ),
        ),
        throwsFormat(['STL', 'line 4', 'number']),
      );
      expect(
        () => readStl(
          textBytes(
            'solid a\nfacet normal 0 0 1\nfacet normal 0 0 1\nendfacet\n',
          ),
        ),
        throwsFormat(['STL', 'unexpected "facet"']),
      );
    });
  });

  group('readStl options', () {
    test('welds identical positions into a smooth indexed mesh', () {
      final soup = readStl(writeStlBinary(cubeMesh()));
      expect(soup.vertexCount, 36);
      expect(soup.indices, isNull);

      final welded = readStl(
        writeStlBinary(cubeMesh()),
        options: const StlReadOptions(weld: true),
      );
      expect(welded.vertexCount, 8);
      expect(welded.indices, isA<Uint32List>());
      expect(welded.indices, hasLength(36));
      expect(welded.triangleCount, 12);
      expect(welded.normals, hasLength(24));
      final box = bounds(welded.positions);
      expect(box.min, [-0.5, -0.5, -0.5]);
      expect(box.max, [0.5, 0.5, 0.5]);
      // Each corner's smooth normal leans along its own diagonal.
      for (var v = 0; v < 8; v++) {
        for (var axis = 0; axis < 3; axis++) {
          final at = v * 3 + axis;
          expect(welded.normals![at] * welded.positions[at], greaterThan(0));
        }
      }
      // Every welded triangle keeps the corners it had in the soup.
      for (var corner = 0; corner < 36; corner++) {
        final index = welded.indices![corner];
        expect(
          welded.positions.sublist(index * 3, index * 3 + 3),
          soup.positions.sublist(corner * 3, corner * 3 + 3),
        );
      }
    });

    test('welds positive and negative zero together', () {
      final welded = readStl(
        binaryStl([0, 0, 0, 1, 0, 0, 0, 1, 0, -0.0, 0, -0.0, 0, 1, 0, 1, 0, 0]),
        options: const StlReadOptions(weld: true),
      );
      expect(welded.vertexCount, 3);
      expect(welded.indices, [0, 1, 2, 0, 2, 1]);
    });

    test('rotates a Z-up file to Y-up', () {
      final mesh = readStl(
        binaryStl([1, 2, 3, 2, 2, 3, 1, 3, 3], normals: [0, 0, 1]),
        options: const StlReadOptions(sourceUpAxis: UpAxis.z),
      );
      expect(mesh.positions, [1, 3, -2, 2, 3, -2, 1, 3, -3]);
      expect(mesh.normals!.sublist(0, 3), [0, 1, 0]);
    });
  });

  group('writeStl', () {
    test('writes the binary layout', () {
      final bytes = writeStlBinary(cubeMesh(), header: 'unit cube');
      expect(bytes.length, 84 + 12 * 50);
      expect(ascii.decode(bytes.sublist(0, 9)), 'unit cube');
      expect(bytes.sublist(9, 80), everyElement(0));
      final data = ByteData.sublistView(bytes);
      expect(data.getUint32(80, Endian.little), 12);
      // The first facet is the +Z face.
      expect(data.getFloat32(84, Endian.little), 0);
      expect(data.getFloat32(88, Endian.little), 0);
      expect(data.getFloat32(92, Endian.little), 1);
      expect(data.getUint16(84 + 48, Endian.little), 0);
    });

    test('cuts a long header at 80 bytes', () {
      final bytes = writeStlBinary(cubeMesh(), header: 'x' * 200);
      expect(bytes.length, 84 + 12 * 50);
      expect(ByteData.sublistView(bytes).getUint32(80, Endian.little), 12);
    });

    test('writes the ASCII layout', () {
      final text = writeStlAscii(
        MeshData.build(positions: Float32List.fromList(_oneTriangle)),
        name: 'tri\nangle',
      );
      final lines = text.trimRight().split('\n');
      expect(lines.first, 'solid tri angle');
      expect(lines.last, 'endsolid tri angle');
      expect(lines, hasLength(9));
      expect(lines[1].trim().split(' ').sublist(0, 2), ['facet', 'normal']);
      expect(lines[3].trim().split(' ').first, 'vertex');
    });

    test('round trips through binary', () {
      final source = cubeMesh().unweld();
      final mesh = readStl(writeStlBinary(cubeMesh()));
      expect(mesh.positions, source.positions);
      expectClose(mesh.normals!, source.normals!);
      expectOutwardNormals(mesh);
    });

    test('round trips through ASCII', () {
      final source = cubeMesh().unweld();
      final text = writeStlAscii(cubeMesh(), name: 'cube');
      final mesh = readStl(textBytes(text));
      expect(mesh.positions, source.positions);
      expectClose(mesh.normals!, source.normals!);
    });

    test('round trips awkward floats through ASCII exactly', () {
      final positions = Float32List.fromList([
        0.1, 1 / 3, -2.7182817, //
        1.5e10, 3.4e-12, 123456.79,
        -0.0, 16777216, 0.30000001,
      ]);
      final text = writeStlAscii(MeshData.build(positions: positions));
      final mesh = readStl(textBytes(text));
      expect(mesh.positions, positions);
    });

    test('writes an unindexed mesh the same as an indexed one', () {
      expect(writeStlBinary(cubeMesh().unweld()), writeStlBinary(cubeMesh()));
    });

    test('writes several transformed parts as one solid', () {
      final parts = [
        StlPart(cubeMesh()),
        StlPart(cubeMesh(), Matrix4.translationValues(10, 0, 0)),
        StlPart(
          cubeMesh().unweld(),
          Matrix4.translationValues(0, 20, 0)..scaleByDouble(2, 2, 2, 1),
        ),
      ];
      for (final mesh in [
        readStl(writeStlBinaryParts(parts, header: 'three cubes')),
        readStl(textBytes(writeStlAsciiParts(parts, name: 'three cubes'))),
      ]) {
        expect(mesh.triangleCount, 36);
        final first = bounds(mesh.positions.sublist(0, 108));
        expect(first.min, [-0.5, -0.5, -0.5]);
        expect(first.max, [0.5, 0.5, 0.5]);
        final second = bounds(mesh.positions.sublist(108, 216));
        expect(second.min, [9.5, -0.5, -0.5]);
        expect(second.max, [10.5, 0.5, 0.5]);
        final third = bounds(mesh.positions.sublist(216, 324));
        expect(third.min, [-1, 19, -1]);
        expect(third.max, [1, 21, 1]);
      }
    });

    test('keeps facets outward under a mirroring transform', () {
      final mirrored = Matrix4.identity()..scaleByDouble(-1, 1, 1, 1);
      for (final source in [cubeMesh(), cubeMesh().unweld()]) {
        final mesh = readStl(writeStlBinaryParts([StlPart(source, mirrored)]));
        expect(mesh.triangleCount, 12);
        expectOutwardNormals(mesh);
        // The stored normals agree with the winding the reader would derive.
        final recomputed = MeshData.build(positions: mesh.positions).normals!;
        expectClose(mesh.normals!, recomputed);
      }
    });

    test('rotates to a Z-up file and back', () {
      final source = MeshData.build(
        positions: Float32List.fromList([1, 2, 3, 2, 2, 3, 1, 2, 2]),
      );
      final bytes = writeStlBinary(source, targetUpAxis: UpAxis.z);
      expect(readStl(bytes).positions, [1, -3, 2, 2, -3, 2, 1, -2, 2]);
      // The facet faces +Y in memory, which is +Z in the file.
      expect(readStl(bytes).normals!.sublist(0, 3), [0, 0, 1]);

      final back = readStl(
        bytes,
        options: const StlReadOptions(sourceUpAxis: UpAxis.z),
      );
      expect(back.positions, source.positions);
      expectClose(back.normals!, source.normals!);

      final text = writeStlAscii(source, targetUpAxis: UpAxis.z);
      expect(readStl(textBytes(text)).positions, readStl(bytes).positions);
    });

    test('writes a zero normal for a degenerate triangle', () {
      final bytes = writeStlBinary(
        MeshData(
          positions: Float32List.fromList([0, 0, 0, 1, 1, 1, 2, 2, 2]),
          vertexCount: 3,
        ),
      );
      final data = ByteData.sublistView(bytes);
      expect(
        [
          for (var i = 0; i < 3; i++)
            data.getFloat32(84 + i * 4, Endian.little),
        ],
        [0, 0, 0],
      );
    });

    test('writes an empty mesh', () {
      final empty = MeshData(positions: Float32List(0), vertexCount: 0);
      final bytes = writeStlBinary(empty);
      expect(bytes.length, 84);
      expect(readStl(bytes).vertexCount, 0);
      expect(readStl(textBytes(writeStlAscii(empty))).vertexCount, 0);
    });

    test('rejects meshes that are not whole triangle lists', () {
      final points = MeshData(
        positions: Float32List.fromList(_oneTriangle),
        vertexCount: 3,
        primitiveType: PrimitiveType.point,
      );
      expect(() => writeStlBinary(points), throwsArgumentError);
      expect(() => writeStlAscii(points), throwsArgumentError);

      final partial = MeshData(
        positions: Float32List.fromList(_oneTriangle),
        vertexCount: 3,
        indices: Uint32List.fromList([0, 1]),
      );
      expect(() => writeStlBinary(partial), throwsArgumentError);

      final outOfRange = MeshData(
        positions: Float32List.fromList(_oneTriangle),
        vertexCount: 3,
        indices: Uint32List.fromList([0, 1, 3]),
      );
      expect(() => writeStlBinary(outOfRange), throwsArgumentError);
      expect(() => writeStlAscii(outOfRange), throwsArgumentError);
    });
  });
}
