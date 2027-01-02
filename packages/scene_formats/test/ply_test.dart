import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_formats/ply.dart';
import 'package:test/test.dart';

import 'support/helpers.dart';
import 'support/ply_builder.dart';

const List<String> formats = [
  'ascii',
  'binary_little_endian',
  'binary_big_endian',
];

const List<String> binaryFormats = [
  'binary_little_endian',
  'binary_big_endian',
];

const List<PlyColumn> xyz = [
  PlyColumn('x', 'float'),
  PlyColumn('y', 'float'),
  PlyColumn('z', 'float'),
];

const List<List<Object>> triangleRows = [
  [0, 0, 0],
  [1, 0, 0],
  [0, 1, 0],
];

/// A colored cube with quad faces.
List<PlyTable> cubeTables() => [
  PlyTable(
    'vertex',
    const [
      ...xyz,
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
          cubeCorners[v * 3] > 0 ? 255 : 0,
          cubeCorners[v * 3 + 1] > 0 ? 255 : 51,
          cubeCorners[v * 3 + 2] > 0 ? 255 : 102,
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
  group('readPly', () {
    test('exposes the header and typed columns in every encoding', () {
      const expectedFormats = [
        PlyFormat.ascii,
        PlyFormat.binaryLittleEndian,
        PlyFormat.binaryBigEndian,
      ];
      for (var i = 0; i < formats.length; i++) {
        final file = readPly(
          buildPly(
            formats[i],
            cubeTables(),
            extraLines: [
              'comment made by a test',
              'comment',
              'obj_info  units meters ',
            ],
          ),
        );
        expect(file.format, expectedFormats[i]);
        expect(file.version, '1.0');
        expect(file.comments, ['made by a test', '']);
        expect(file.objInfo, ['units meters']);
        expect(file.elements.map((e) => e.name), ['vertex', 'face']);
        expect(file.element('edge'), isNull);

        final vertex = file.element('vertex')!;
        expect(vertex.count, 8);
        expect(vertex.properties.map((p) => p.name), [
          'x',
          'y',
          'z',
          'red',
          'green',
          'blue',
        ]);
        expect(vertex.property('nx'), isNull);
        final x = vertex.property('x')!;
        expect(x.isList, isFalse);
        expect(x.type, PlyScalarType.float32);
        expect(x.listCountType, isNull);
        expect(x.offsets, isNull);
        expect(x.values, isA<Float32List>());
        expect(x.values, [-0.5, 0.5, 0.5, -0.5, -0.5, 0.5, 0.5, -0.5]);
        final green = vertex.property('green')!;
        expect(green.type, PlyScalarType.uint8);
        expect(green.values, isA<Uint8List>());
        expect(green.values, [51, 51, 255, 255, 51, 51, 255, 255]);

        final indices = file.element('face')!.property('vertex_indices')!;
        expect(indices.isList, isTrue);
        expect(indices.type, PlyScalarType.int32);
        expect(indices.listCountType, PlyScalarType.uint8);
        expect(indices.values, isA<Int32List>());
        expect(indices.offsets, isA<Uint32List>());
        expect(indices.offsets, [0, 4, 8, 12, 16, 20, 24]);
        expect(indices.values, [for (final quad in cubeQuads) ...quad]);
      }
    });

    test('reads every scalar type under both spellings', () {
      const names = [
        ['char', 'int8'],
        ['uchar', 'uint8'],
        ['short', 'int16'],
        ['ushort', 'uint16'],
        ['int', 'int32'],
        ['uint', 'uint32'],
        ['float', 'float32'],
        ['double', 'float64'],
      ];
      const rows = <List<Object>>[
        [-128, 255, -32768, 65535, -2147483648, 4294967295, -1.5, 1e300],
        [127, 0, 32767, 1, 2147483647, 7, 0.25, -2.5],
      ];
      for (final format in formats) {
        for (var spelling = 0; spelling < 2; spelling++) {
          final file = readPly(
            buildPly(format, [
              PlyTable('sample', [
                for (var t = 0; t < names.length; t++)
                  PlyColumn('p$t', names[t][spelling]),
              ], rows),
            ]),
          );
          final sample = file.element('sample')!;
          expect([
            for (final p in sample.properties) p.type,
          ], PlyScalarType.values);
          expect(sample.property('p0')!.values, isA<Int8List>());
          expect(sample.property('p1')!.values, isA<Uint8List>());
          expect(sample.property('p2')!.values, isA<Int16List>());
          expect(sample.property('p3')!.values, isA<Uint16List>());
          expect(sample.property('p4')!.values, isA<Int32List>());
          expect(sample.property('p5')!.values, isA<Uint32List>());
          expect(sample.property('p6')!.values, isA<Float32List>());
          expect(sample.property('p7')!.values, isA<Float64List>());
          for (var t = 0; t < names.length; t++) {
            expect(sample.property('p$t')!.values, [
              rows[0][t],
              rows[1][t],
            ], reason: '$format ${names[t][spelling]}');
          }
        }
      }
    });

    test('reads a CRLF header and finds the body right after it', () {
      for (final format in formats) {
        final file = readPly(buildPly(format, cubeTables(), newline: '\r\n'));
        expect(file.element('vertex')!.property('z')!.values, [
          -0.5,
          -0.5,
          -0.5,
          -0.5,
          0.5,
          0.5,
          0.5,
          0.5,
        ], reason: format);
        expect(file.element('face')!.property('vertex_indices')!.values, [
          for (final quad in cubeQuads) ...quad,
        ], reason: format);
      }
    });

    test('reads list properties of mixed count and value types', () {
      const tables = [
        PlyTable(
          'shape',
          [
            PlyColumn('a', 'int', countType: 'uchar'),
            PlyColumn('b', 'uint', countType: 'uchar'),
            PlyColumn('c', 'ushort', countType: 'ushort'),
            PlyColumn('d', 'float', countType: 'int'),
            PlyColumn('e', 'double', countType: 'uint'),
            PlyColumn('f', 'uchar', countType: 'short'),
          ],
          [
            [
              [1, -2, 3],
              [4000000000],
              <int>[],
              [0.5, 1.5],
              [1e-200],
              [7, 8, 9, 10],
            ],
            [
              <int>[],
              [5, 6],
              [65535, 1, 2],
              <double>[],
              [2.5, -2.5],
              [255],
            ],
          ],
        ),
      ];
      for (final format in formats) {
        final shape = readPly(buildPly(format, tables)).element('shape')!;
        final a = shape.property('a')!;
        expect(a.values, isA<Int32List>(), reason: format);
        expect(a.values, [1, -2, 3]);
        expect(a.offsets, [0, 3, 3]);
        expect(a.listCountType, PlyScalarType.uint8);
        final b = shape.property('b')!;
        expect(b.values, isA<Uint32List>());
        expect(b.values, [4000000000, 5, 6]);
        expect(b.offsets, [0, 1, 3]);
        final c = shape.property('c')!;
        expect(c.values, isA<Uint16List>());
        expect(c.values, [65535, 1, 2]);
        expect(c.offsets, [0, 0, 3]);
        expect(c.listCountType, PlyScalarType.uint16);
        final d = shape.property('d')!;
        expect(d.values, isA<Float32List>());
        expect(d.values, [0.5, 1.5]);
        expect(d.offsets, [0, 2, 2]);
        final e = shape.property('e')!;
        expect(e.values, isA<Float64List>());
        expect(e.values, [1e-200, 2.5, -2.5]);
        expect(e.offsets, [0, 1, 3]);
        final f = shape.property('f')!;
        expect(f.values, isA<Uint8List>());
        expect(f.values, [7, 8, 9, 10, 255]);
        expect(f.offsets, [0, 4, 5]);
        expect(f.listCountType, PlyScalarType.int16);
      }
    });

    test('walks an unknown element with lists placed before vertex', () {
      final tables = [
        const PlyTable(
          'material_group',
          [
            PlyColumn('id', 'ushort'),
            PlyColumn('members', 'int', countType: 'uchar'),
            PlyColumn('weight', 'double'),
            PlyColumn('tags', 'uchar', countType: 'uint'),
          ],
          [
            [
              7,
              [1, 2, 3, 4, 5],
              0.5,
              [9],
            ],
            [8, <int>[], 0.25, <int>[]],
            [
              9,
              [6],
              0.125,
              [1, 2, 3],
            ],
          ],
        ),
        ...cubeTables(),
      ];
      for (final format in formats) {
        final file = readPly(buildPly(format, tables));
        final group = file.element('material_group')!;
        expect(group.property('id')!.values, [7, 8, 9], reason: format);
        expect(group.property('members')!.values, [1, 2, 3, 4, 5, 6]);
        expect(group.property('members')!.offsets, [0, 5, 5, 6]);
        expect(group.property('weight')!.values, [0.5, 0.25, 0.125]);
        expect(group.property('tags')!.values, [9, 1, 2, 3]);

        final mesh = plyToMeshData(file);
        expect(mesh.vertexCount, 8, reason: format);
        expect(mesh.positions, cubeCorners);
        expect(mesh.indices, cubeTriangleIndices());
      }
    });

    test('reads dozens of extra float properties by name', () {
      final columns = [
        ...xyz,
        const PlyColumn('opacity', 'float'),
        for (var i = 0; i < 45; i++) PlyColumn('f_rest_$i', 'float'),
        const PlyColumn('scale_0', 'float'),
      ];
      final rows = [
        for (var row = 0; row < 5; row++)
          <Object>[
            row,
            row * 2,
            row * 3,
            0.5,
            for (var i = 0; i < 45; i++) row * 100 + i,
            -row,
          ],
      ];
      for (final format in formats) {
        final file = readPly(
          buildPly(format, [PlyTable('vertex', columns, rows)]),
        );
        final vertex = file.element('vertex')!;
        expect(vertex.properties, hasLength(50), reason: format);
        for (final i in [0, 17, 44]) {
          final column = vertex.property('f_rest_$i')!;
          expect(column.values, isA<Float32List>());
          expect(column.values, [
            for (var row = 0; row < 5; row++) row * 100 + i,
          ]);
        }
        expect(vertex.property('scale_0')!.values, [0, -1, -2, -3, -4]);
        expect(vertex.property('opacity')!.toFloat32List(), [
          0.5,
          0.5,
          0.5,
          0.5,
          0.5,
        ]);
        // With no face element the mesh is a point list.
        expect(plyToMeshData(file).primitiveType, PrimitiveType.point);
      }
    });

    test('converts a column to 32-bit floats', () {
      final file = readPly(
        buildPly('ascii', const [
          PlyTable(
            'vertex',
            [
              PlyColumn('x', 'float'),
              PlyColumn('y', 'double'),
              PlyColumn('n', 'uchar'),
            ],
            [
              [1.5, 2.5, 3],
              [4.5, 5.5, 6],
            ],
          ),
        ]),
      );
      final vertex = file.element('vertex')!;
      final x = vertex.property('x')!;
      expect(identical(x.toFloat32List(), x.values), isTrue);
      expect(vertex.property('y')!.toFloat32List(), isA<Float32List>());
      expect(vertex.property('y')!.toFloat32List(), [2.5, 5.5]);
      expect(vertex.property('n')!.toFloat32List(), [3, 6]);
    });

    test('accepts float spellings in ASCII integer columns', () {
      final file = readPly(
        textBytes(
          'ply\nformat ascii 1.0\n'
          'element vertex 2\nproperty uchar red\nproperty int id\n'
          'end_header\n'
          '255.0 -3\n1e1 +12\n',
        ),
      );
      final vertex = file.element('vertex')!;
      expect(vertex.property('red')!.values, [255, 10]);
      expect(vertex.property('id')!.values, [-3, 12]);
    });

    test('reads ASCII rows broken across lines', () {
      final file = readPly(
        textBytes(
          'ply\nformat ascii 1.0\n'
          'element vertex 2\nproperty float x\nproperty float y\n'
          'element face 1\nproperty list uchar int vertex_indices\n'
          'end_header\n'
          '1\n2 3\n\n4\n3 0 1\n0\n',
        ),
      );
      expect(file.element('vertex')!.property('x')!.values, [1, 3]);
      expect(file.element('vertex')!.property('y')!.values, [2, 4]);
      expect(file.element('face')!.property('vertex_indices')!.values, [
        0,
        1,
        0,
      ]);
    });

    test('reads an element with rows and no properties', () {
      for (final format in formats) {
        final file = readPly(
          buildPly(format, [
            const PlyTable('marker', [], [[], [], []]),
            const PlyTable('vertex', xyz, triangleRows),
          ]),
        );
        expect(file.element('marker')!.count, 3);
        expect(file.element('vertex')!.property('x')!.values, [0, 1, 0]);
      }
    });
  });

  group('readPly errors', () {
    void expectHeaderError(String header, List<String> parts) {
      expect(() => readPly(textBytes(header)), throwsFormat(parts));
    }

    test('rejects malformed headers', () {
      expectHeaderError('', ['PLY', 'magic']);
      expectHeaderError('solid cube\n', ['PLY', 'magic']);
      expectHeaderError('plyformat ascii 1.0\nend_header\n', ['PLY', 'magic']);
      expectHeaderError('ply\nformat ascii 1.0\nelement vertex 0\n', [
        'PLY',
        'end_header',
      ]);
      expectHeaderError('ply\nelement vertex 0\nend_header\n', [
        'PLY',
        'format',
      ]);
      expectHeaderError('ply\nformat ascii\nend_header\n', ['PLY', 'format']);
      expectHeaderError('ply\nformat binary_middle_endian 1.0\nend_header\n', [
        'PLY',
        'binary_middle_endian',
      ]);
      expectHeaderError(
        'ply\nformat ascii 1.0\nproperty float x\nend_header\n',
        ['PLY', 'line 3', 'before any element'],
      );
      expectHeaderError(
        'ply\nformat ascii 1.0\nelement vertex many\nend_header\n',
        ['PLY', 'line 3', 'row count'],
      );
      expectHeaderError(
        'ply\nformat ascii 1.0\nelement vertex -1\nend_header\n',
        ['PLY', 'row count'],
      );
      expectHeaderError(
        'ply\nformat ascii 1.0\nelement vertex 1\nproperty half x\n'
        'end_header\n',
        ['PLY', 'line 4', '"half"'],
      );
      expectHeaderError(
        'ply\nformat ascii 1.0\nelement vertex 1\nproperty float\n'
        'end_header\n',
        ['PLY', 'line 4'],
      );
      expectHeaderError(
        'ply\nformat ascii 1.0\nelement face 1\n'
        'property list float int vertex_indices\nend_header\n',
        ['PLY', 'float count'],
      );
      expectHeaderError('ply\nformat ascii 1.0\nvertex 3\nend_header\n', [
        'PLY',
        'line 3',
        '"vertex"',
      ]);
    });

    test('rejects a truncated scalar body', () {
      for (final format in binaryFormats) {
        final bytes = buildPly(format, cubeTables());
        final headerLength = plyHeader(format, cubeTables()).length;
        // Eight rows of fifteen bytes are declared.
        final truncated = Uint8List.sublistView(bytes, 0, headerLength + 100);
        expect(
          () => readPly(truncated),
          throwsFormat(['PLY', 'truncated', '"vertex"', '120 bytes', '100']),
        );
      }
    });

    test('rejects a truncated list body', () {
      for (final format in binaryFormats) {
        final bytes = buildPly(format, cubeTables());
        // Cuts inside the last face's values, then inside its count.
        for (final cut in [3, 17]) {
          final truncated = Uint8List.sublistView(bytes, 0, bytes.length - cut);
          expect(
            () => readPly(truncated),
            throwsFormat(['PLY', 'truncated', '"face"', 'row 5 of 6']),
            reason: '$format cut $cut',
          );
        }
      }
    });

    test('rejects a truncated ASCII body', () {
      final text = String.fromCharCodes(buildPly('ascii', cubeTables()));
      final lines = text.trimRight().split('\n');
      final withoutLastFace =
          '${lines.sublist(0, lines.length - 1).join('\n')}\n';
      expect(
        () => readPly(textBytes(withoutLastFace)),
        throwsFormat(['PLY', 'truncated', '"face"', 'row 5 of 6']),
      );
      final midRow = text.substring(0, text.trimRight().length - 4);
      expect(
        () => readPly(textBytes(midRow)),
        throwsFormat(['PLY', 'truncated', '"face"']),
      );
    });

    test('rejects a row count the body cannot hold without allocating', () {
      for (final format in formats) {
        final header =
            'ply\nformat $format 1.0\n'
            'element vertex 4000000000\n'
            'property double x\nproperty double y\nproperty double z\n'
            'end_header\n';
        expect(
          () => readPly(textBytes('${header}0 0 0\n')),
          throwsFormat(['PLY', 'truncated', '"vertex"']),
          reason: format,
        );
      }
    });

    test('rejects a list length that runs past the file', () {
      for (final format in binaryFormats) {
        final bytes = buildPly(format, const [
          PlyTable(
            'face',
            [PlyColumn('vertex_indices', 'int', countType: 'int')],
            [
              [
                [0, 1, 2],
              ],
            ],
          ),
        ]);
        final headerLength = bytes.length - 16;
        final data = ByteData.sublistView(bytes);
        final endian = format == 'binary_little_endian'
            ? Endian.little
            : Endian.big;
        data.setInt32(headerLength, 0x7FFFFFFF, endian);
        expect(() => readPly(bytes), throwsFormat(['PLY', 'truncated']));
        data.setInt32(headerLength, -1, endian);
        expect(() => readPly(bytes), throwsFormat(['PLY', 'negative']));
      }
      expect(
        () => readPly(
          textBytes(
            'ply\nformat ascii 1.0\nelement face 1\n'
            'property list uchar int vertex_indices\nend_header\n'
            '200 0 1 2\n',
          ),
        ),
        throwsFormat(['PLY', 'truncated']),
      );
    });

    test('rejects malformed ASCII numbers', () {
      expect(
        () => readPly(
          textBytes(
            'ply\nformat ascii 1.0\nelement vertex 1\n'
            'property float x\nproperty float y\nend_header\n'
            '1.0 abc\n',
          ),
        ),
        throwsFormat(['PLY', 'line 7', 'number']),
      );
    });
  });

  group('plyToMeshData', () {
    test('gives the same mesh from all three encodings', () {
      final meshes = [
        for (final format in formats)
          readPlyMesh(buildPly(format, cubeTables())),
      ];
      final reference = meshes.first;
      expect(reference.primitiveType, PrimitiveType.triangle);
      expect(reference.vertexCount, 8);
      expect(reference.triangleCount, 12);
      expect(reference.positions, cubeCorners);
      expect(reference.indices, isA<Uint32List>());
      expect(reference.indices, cubeTriangleIndices());
      expect(reference.texCoords, isNull);
      expectClose(reference.colors!.sublist(0, 8), [
        0, 0.2, 0.4, 1, //
        1, 0.2, 0.4, 1,
      ]);
      // Generated normals lean along each corner's diagonal.
      expect(reference.normals, hasLength(24));
      for (var i = 0; i < 24; i++) {
        expect(reference.normals![i] * reference.positions[i], greaterThan(0));
      }
      for (final mesh in meshes.skip(1)) {
        expect(mesh.positions, reference.positions);
        expect(mesh.indices, reference.indices);
        expect(mesh.colors, reference.colors);
        expect(mesh.normals, reference.normals);
        expect(mesh.primitiveType, reference.primitiveType);
      }
    });

    test('returns points when there is no face element', () {
      for (final format in formats) {
        final mesh = readPlyMesh(
          buildPly(format, [
            const PlyTable(
              'vertex',
              [
                ...xyz,
                PlyColumn('red', 'uchar'),
                PlyColumn('green', 'uchar'),
                PlyColumn('blue', 'uchar'),
              ],
              [
                [1, 2, 3, 255, 0, 51],
                [4, 5, 6, 0, 255, 102],
              ],
            ),
          ]),
        );
        expect(mesh.primitiveType, PrimitiveType.point, reason: format);
        expect(mesh.vertexCount, 2);
        expect(mesh.positions, [1, 2, 3, 4, 5, 6]);
        expect(mesh.indices, isNull);
        expect(mesh.normals, isNull);
        expect(mesh.triangleCount, 0);
        expectClose(mesh.colors!, [1, 0, 0.2, 1, 0, 1, 0.4, 1]);
      }
    });

    test('returns points when the face element is empty', () {
      final mesh = readPlyMesh(
        buildPly('binary_little_endian', [
          const PlyTable(
            'vertex',
            [
              ...xyz,
              PlyColumn('nx', 'float'),
              PlyColumn('ny', 'float'),
              PlyColumn('nz', 'float'),
            ],
            [
              [1, 2, 3, 0, 1, 0],
            ],
          ),
          const PlyTable('face', [
            PlyColumn('vertex_indices', 'int', countType: 'uchar'),
          ], []),
        ]),
      );
      expect(mesh.primitiveType, PrimitiveType.point);
      expect(mesh.indices, isNull);
      // Stored normals are kept, none are generated.
      expect(mesh.normals, [0, 1, 0]);
    });

    test('narrows double precision positions', () {
      const columns = [
        PlyColumn('x', 'double'),
        PlyColumn('y', 'float64'),
        PlyColumn('z', 'double'),
      ];
      const rows = <List<Object>>[
        [0.1, 1234567.890123, -1e-3],
        [1.0000000001, 2, 3],
      ];
      for (final format in formats) {
        final file = readPly(
          buildPly(format, [const PlyTable('vertex', columns, rows)]),
        );
        final x = file.element('vertex')!.property('x')!;
        expect(x.type, PlyScalarType.float64);
        expect(x.values, isA<Float64List>());
        expect(x.values, [0.1, 1.0000000001], reason: format);
        final mesh = plyToMeshData(file);
        expect(mesh.positions, isA<Float32List>());
        expect(
          mesh.positions,
          Float32List.fromList([
            0.1,
            1234567.890123,
            -1e-3,
            1.0000000001,
            2,
            3,
          ]),
        );
      }
    });

    test('reads integer positions', () {
      final mesh = readPlyMesh(
        buildPly('binary_big_endian', const [
          PlyTable(
            'vertex',
            [
              PlyColumn('x', 'short'),
              PlyColumn('y', 'int'),
              PlyColumn('z', 'uchar'),
            ],
            [
              [-5, 100000, 7],
            ],
          ),
        ]),
      );
      expect(mesh.positions, [-5, 100000, 7]);
    });

    test('keeps stored normals and reads each texture coordinate naming', () {
      for (final names in const [
        ['s', 't'],
        ['u', 'v'],
        ['texture_u', 'texture_v'],
      ]) {
        final tables = [
          PlyTable(
            'vertex',
            [
              ...xyz,
              const PlyColumn('nx', 'float'),
              const PlyColumn('ny', 'float'),
              const PlyColumn('nz', 'float'),
              PlyColumn(names[0], 'float'),
              PlyColumn(names[1], 'float'),
            ],
            const [
              [0, 0, 0, 0, 0, -1, 0.25, 0.75],
              [1, 0, 0, 0, 0, -1, 0.5, 1],
              [0, 1, 0, 0, 0, -1, 1, 0],
            ],
          ),
          const PlyTable(
            'face',
            [PlyColumn('vertex_index', 'uint', countType: 'uchar')],
            [
              [
                [0, 1, 2],
              ],
            ],
          ),
        ];
        final mesh = readPlyMesh(buildPly('binary_little_endian', tables));
        expect(mesh.normals, [0, 0, -1, 0, 0, -1, 0, 0, -1]);
        expect(mesh.texCoords, [0.25, 0.25, 0.5, 0, 1, 1], reason: names[0]);
        expect(mesh.indices, [0, 1, 2]);

        final unflipped = readPlyMesh(
          buildPly('ascii', tables),
          options: const PlyReadOptions(flipTexCoordV: false),
        );
        expect(unflipped.texCoords, [0.25, 0.75, 0.5, 1, 1, 0]);
      }
    });

    test('normalizes colors by their type', () {
      List<double> colorsOf(
        String type,
        List<Object> channels, {
        String prefix = '',
      }) {
        final mesh = readPlyMesh(
          buildPly('binary_little_endian', [
            PlyTable(
              'vertex',
              [
                ...xyz,
                PlyColumn('${prefix}red', type),
                PlyColumn('${prefix}green', type),
                PlyColumn('${prefix}blue', type),
                if (channels.length == 4) PlyColumn('${prefix}alpha', type),
              ],
              [
                [0, 0, 0, ...channels],
              ],
            ),
          ]),
        );
        return mesh.colors!;
      }

      expectClose(colorsOf('uchar', [255, 51, 0]), [1, 0.2, 0, 1]);
      expectClose(colorsOf('uint8', [255, 51, 0, 102]), [1, 0.2, 0, 0.4]);
      expectClose(colorsOf('ushort', [65535, 13107, 0, 26214]), [
        1,
        0.2,
        0,
        0.4,
      ]);
      expectClose(colorsOf('float', [0.25, 0.5, 2, 0.75]), [
        0.25,
        0.5,
        2,
        0.75,
      ]);
      expectClose(colorsOf('double', [0.25, 0.5, 1]), [0.25, 0.5, 1, 1]);
      expectClose(colorsOf('uchar', [255, 51, 0, 102], prefix: 'diffuse_'), [
        1,
        0.2,
        0,
        0.4,
      ]);
    });

    test('fan triangulates polygons and skips degenerate faces', () {
      const tables = [
        PlyTable('vertex', xyz, [
          [0, 0, 0],
          [1, 0, 0],
          [1, 1, 0],
          [0, 1, 0],
          [-1, 0.5, 0],
        ]),
        PlyTable(
          'face',
          [PlyColumn('vertex_indices', 'ushort', countType: 'ushort')],
          [
            [
              [0, 1, 2],
            ],
            [
              [0, 1],
            ],
            [
              [0, 1, 2, 3],
            ],
            [<int>[]],
            [
              [0, 1, 2, 3, 4],
            ],
          ],
        ),
      ];
      for (final format in formats) {
        final mesh = readPlyMesh(buildPly(format, tables));
        expect(mesh.indices, [
          0, 1, 2, //
          0, 1, 2, 0, 2, 3,
          0, 1, 2, 0, 2, 3, 0, 3, 4,
        ], reason: format);
        expectClose(mesh.normals!.sublist(0, 3), [0, 0, 1]);
      }
    });

    test('rotates a Z-up file to Y-up', () {
      final mesh = readPlyMesh(
        buildPly('ascii', const [
          PlyTable(
            'vertex',
            [
              ...xyz,
              PlyColumn('nx', 'float'),
              PlyColumn('ny', 'float'),
              PlyColumn('nz', 'float'),
            ],
            [
              [1, 2, 3, 0, 0, 1],
            ],
          ),
        ]),
        options: const PlyReadOptions(sourceUpAxis: UpAxis.z),
      );
      expect(mesh.positions, [1, 3, -2]);
      expect(mesh.normals, [0, 1, 0]);
    });

    test('rejects face indices outside the vertices', () {
      for (final bad in [3, -1]) {
        for (final format in formats) {
          final bytes = buildPly(format, [
            const PlyTable('vertex', xyz, triangleRows),
            PlyTable(
              'face',
              const [PlyColumn('vertex_indices', 'int', countType: 'uchar')],
              [
                [
                  [0, 1, bad],
                ],
              ],
            ),
          ]);
          expect(
            () => readPlyMesh(bytes),
            throwsFormat(['PLY', 'vertex $bad', '3']),
            reason: '$format $bad',
          );
        }
      }
    });

    test('rejects files with no usable vertex or face layout', () {
      expect(
        () => readPlyMesh(
          buildPly('ascii', const [PlyTable('point', xyz, triangleRows)]),
        ),
        throwsFormat(['PLY', '"vertex"']),
      );
      expect(
        () => readPlyMesh(
          buildPly('ascii', const [
            PlyTable(
              'vertex',
              [PlyColumn('x', 'float'), PlyColumn('y', 'float')],
              [
                [0, 0],
              ],
            ),
          ]),
        ),
        throwsFormat(['PLY', 'x, y and z']),
      );
      expect(
        () => readPlyMesh(
          buildPly('ascii', const [
            PlyTable('vertex', xyz, triangleRows),
            PlyTable(
              'face',
              [PlyColumn('corners', 'int', countType: 'uchar')],
              [
                [
                  [0, 1, 2],
                ],
              ],
            ),
          ]),
        ),
        throwsFormat(['PLY', 'vertex_indices']),
      );
      expect(
        () => readPlyMesh(
          buildPly('ascii', const [
            PlyTable('vertex', xyz, triangleRows),
            PlyTable(
              'face',
              [PlyColumn('vertex_indices', 'float', countType: 'uchar')],
              [
                [
                  [0, 1, 2],
                ],
              ],
            ),
          ]),
        ),
        throwsFormat(['PLY', 'floats']),
      );
    });
  });
}
