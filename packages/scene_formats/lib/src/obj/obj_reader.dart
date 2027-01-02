import 'dart:typed_data';

import 'package:scene_3d/scene.dart' show MeshData;

import '../ascii_scanner.dart';
import '../buffers.dart';
import '../triple_index_table.dart';
import '../up_axis.dart';

const int _hash = 0x23;
const int _slash = 0x2F;
const int _letterF = 0x66;
const int _letterG = 0x67;
const int _letterN = 0x6E;
const int _letterO = 0x6F;
const int _letterT = 0x74;
const int _letterV = 0x76;

// Marks a face corner with no texture coordinate or normal.
const int _absent = 0xFFFFFFFF;

/// Options for [readObj].
/// {@category OBJ}
class ObjReadOptions {
  const ObjReadOptions({
    this.flipTexCoordV = true,
    this.sourceUpAxis = UpAxis.y,
  });

  /// Whether to replace each `vt` v with `1 - v`. OBJ puts the texture
  /// origin at the bottom left, meshes in memory put it at the top left.
  final bool flipTexCoordV;

  /// The up axis the file was authored with.
  final UpAxis sourceUpAxis;
}

/// One drawable piece of an [ObjModel], the faces of one object or group
/// that share a material.
/// {@category OBJ}
class ObjMesh {
  ObjMesh({required this.name, required this.materialName, required this.data});

  /// The name from the latest `o` or `g` statement, empty when the faces
  /// came before any.
  final String name;

  /// The name from the active `usemtl` statement, or null when none was
  /// active.
  final String? materialName;

  /// An indexed triangle list. Carries texture coordinates when any face
  /// names them and colors when the file has per-vertex colors.
  final MeshData data;
}

/// The contents of an OBJ file, as returned by [readObj].
/// {@category OBJ}
class ObjModel {
  ObjModel({required this.meshes, required this.materialLibraries});

  /// The meshes in file order.
  final List<ObjMesh> meshes;

  /// The file names listed by `mtllib` statements, to pass to `readMtl`
  /// once loaded.
  final List<String> materialLibraries;

  /// Every mesh concatenated into one, dropping names and materials.
  ///
  /// An attribute only some meshes carry is filled in on the others, texture
  /// coordinates with zero and colors with opaque white.
  MeshData merged() {
    if (meshes.isEmpty) {
      return MeshData(
        positions: Float32List(0),
        vertexCount: 0,
        indices: Uint32List(0),
      );
    }
    if (meshes.length == 1) return meshes.first.data;

    final anyNormals = meshes.any((m) => m.data.normals != null);
    final anyTexCoords = meshes.any((m) => m.data.texCoords != null);
    final anyColors = meshes.any((m) => m.data.colors != null);
    final merged = MeshData.merge([
      for (final mesh in meshes)
        _withAttributes(
          mesh.data,
          normals: anyNormals,
          texCoords: anyTexCoords,
          colors: anyColors,
        ),
    ]);
    return MeshData(
      positions: merged.positions,
      vertexCount: merged.vertexCount,
      normals: merged.normals,
      texCoords: merged.texCoords,
      colors: merged.colors,
      indices: Uint32List.fromList(merged.indices!),
    );
  }

  static MeshData _withAttributes(
    MeshData data, {
    required bool normals,
    required bool texCoords,
    required bool colors,
  }) {
    final count = data.vertexCount;
    return MeshData(
      positions: data.positions,
      vertexCount: count,
      normals: data.normals ?? (normals ? Float32List(count * 3) : null),
      texCoords: data.texCoords ?? (texCoords ? Float32List(count * 2) : null),
      colors:
          data.colors ??
          (colors
              ? (Float32List(count * 4)..fillRange(0, count * 4, 1.0))
              : null),
      indices: data.indices,
    );
  }
}

/// Reads a Wavefront OBJ file.
///
/// Produces one [ObjMesh] per material within each object or group. Faces
/// are deduplicated into indexed triangle lists on their `v/vt/vn` triples,
/// polygons are fan triangulated, and negative indices count back from the
/// latest element. Normals are generated for faces that name none.
///
/// Reads `v` (with an optional trailing `r g b` color, passed through with
/// no transfer function applied), `vt`, `vn`, `f`, `o`, `g`, `usemtl` and
/// `mtllib`. Every other statement is skipped, including lines (`l`), points
/// (`p`), smoothing groups (`s`) and free-form geometry.
///
/// Throws a [FormatException] for a malformed number or a face index that
/// names an element the file has not defined yet.
/// {@category OBJ}
ObjModel readObj(
  Uint8List bytes, {
  ObjReadOptions options = const ObjReadOptions(),
}) => _ObjParser(bytes, options).parse();

class _MeshBuilder {
  _MeshBuilder(this.name, this.materialName);

  final String name;
  final String? materialName;

  // Distinct (position, texture coordinate, normal) index triples.
  final TripleIndexTable vertices = TripleIndexTable();
  final Uint32Buffer indices = Uint32Buffer();
  bool anyTexCoords = false;
  bool anyNormals = false;
  bool allNormals = true;
}

class _ObjParser {
  _ObjParser(this._bytes, this._options)
    : _scanner = AsciiScanner(_bytes, format: 'OBJ', continuations: true);

  final Uint8List _bytes;
  final ObjReadOptions _options;
  final AsciiScanner _scanner;

  final FloatBuffer _positions = FloatBuffer(1024);
  final FloatBuffer _texCoords = FloatBuffer(1024);
  final FloatBuffer _normals = FloatBuffer(1024);

  // RGB per position, allocated at the first colored vertex.
  FloatBuffer? _colors;
  int _positionCount = 0;
  int _texCoordCount = 0;
  int _normalCount = 0;

  final List<_MeshBuilder> _meshes = [];
  final List<String> _materialLibraries = [];

  // The meshes of the current object or group by material name.
  Map<String?, _MeshBuilder> _groupMeshes = {};
  String _groupName = '';
  String? _materialName;
  _MeshBuilder? _current;

  Uint32List _cornerScratch = Uint32List(48);

  ObjModel parse() {
    final s = _scanner;
    final bytes = _bytes;
    // A UTF-8 byte order mark.
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      s.pos = 3;
    }
    while (true) {
      s.skipWhitespace();
      if (s.isAtEnd) break;
      final start = s.pos;
      final tokenEnd = s.scanToken();
      final length = tokenEnd - start;
      final c0 = bytes[start];
      s.pos = tokenEnd;
      // TODO(obj): Read l and p statements into line and point meshes. They
      // are skipped along with every other statement not matched here.
      if (length == 1) {
        if (c0 == _letterV) {
          _readPosition();
        } else if (c0 == _letterF) {
          _readFace();
        } else if (c0 == _letterO || c0 == _letterG) {
          _groupName = s.restOfLine();
          _groupMeshes = {};
          _current = null;
        }
      } else if (length == 2 && c0 == _letterV) {
        final c1 = bytes[start + 1];
        if (c1 == _letterT) {
          _readTexCoord();
        } else if (c1 == _letterN) {
          _readNormal();
        }
      } else if (length == 6) {
        if (s.tokenIs(start, tokenEnd, 'usemtl')) {
          final name = s.restOfLine();
          _materialName = name.isEmpty ? null : name;
          _current = null;
        } else if (s.tokenIs(start, tokenEnd, 'mtllib')) {
          _addMaterialLibraries(s.restOfLine());
        }
      }
      s.skipLine();
    }
    return ObjModel(
      meshes: [for (final mesh in _meshes) _build(mesh)],
      materialLibraries: _materialLibraries,
    );
  }

  void _readPosition() {
    final s = _scanner;
    s.skipInlineSpace();
    final x = s.readDouble();
    s.skipInlineSpace();
    final y = s.readDouble();
    s.skipInlineSpace();
    final z = s.readDouble();
    _positions.add3(x, y, z);
    final index = _positionCount++;

    // Three more values are a color. A lone fourth is a weight, ignored.
    var r = 1.0;
    var g = 1.0;
    var b = 1.0;
    var extras = 0;
    s.skipInlineSpace();
    while (extras < 3 && !_atStatementEnd()) {
      final value = s.readDouble();
      if (extras == 0) {
        r = value;
      } else if (extras == 1) {
        g = value;
      } else {
        b = value;
      }
      extras++;
      s.skipInlineSpace();
    }
    var colors = _colors;
    if (extras < 3) {
      if (colors == null) return;
      r = g = b = 1.0;
    }
    colors ??= _colors = FloatBuffer(1024)..fill(index * 3, 1.0);
    colors.add3(r, g, b);
  }

  void _readTexCoord() {
    final s = _scanner;
    s.skipInlineSpace();
    final u = s.readDouble();
    s.skipInlineSpace();
    final v = _atStatementEnd() ? 0.0 : s.readDouble();
    _texCoords.add2(u, _options.flipTexCoordV ? 1.0 - v : v);
    _texCoordCount++;
  }

  void _readNormal() {
    final s = _scanner;
    s.skipInlineSpace();
    final x = s.readDouble();
    s.skipInlineSpace();
    final y = s.readDouble();
    s.skipInlineSpace();
    final z = s.readDouble();
    _normals.add3(x, y, z);
    _normalCount++;
  }

  void _readFace() {
    final s = _scanner;
    final bytes = _bytes;
    final end = s.end;
    var corners = _cornerScratch;
    var count = 0;
    while (true) {
      s.skipInlineSpace();
      if (_atStatementEnd()) break;
      final v = _resolve(s.readInt(), _positionCount, 'vertex');
      var t = _absent;
      var n = _absent;
      if (s.pos < end && bytes[s.pos] == _slash) {
        s.pos++;
        if (_atIndex()) t = _resolve(s.readInt(), _texCoordCount, 'vt');
        if (s.pos < end && bytes[s.pos] == _slash) {
          s.pos++;
          if (_atIndex()) n = _resolve(s.readInt(), _normalCount, 'vn');
        }
      }
      if (count * 3 == corners.length) {
        corners = _cornerScratch = Uint32List(corners.length * 2)
          ..setRange(0, corners.length, corners);
      }
      corners[count * 3] = v;
      corners[count * 3 + 1] = t;
      corners[count * 3 + 2] = n;
      count++;
    }
    if (count < 3) return;

    final mesh = _current ??= _meshForCurrentMaterial();
    final first = _vertex(mesh, corners, 0);
    var previous = _vertex(mesh, corners, 1);
    for (var i = 2; i < count; i++) {
      final next = _vertex(mesh, corners, i);
      mesh.indices.add3(first, previous, next);
      previous = next;
    }
  }

  // Whether the statement is out of values, at the line end or a trailing
  // comment.
  bool _atStatementEnd() {
    final s = _scanner;
    return s.isAtLineEnd || _bytes[s.pos] == _hash;
  }

  // Whether the scanner sits on the start of an index, not a slash or blank.
  bool _atIndex() {
    final s = _scanner;
    if (s.pos >= s.end) return false;
    final c = _bytes[s.pos];
    return c > 0x20 && c != _slash;
  }

  int _resolve(int index, int count, String kind) {
    final resolved = index > 0 ? index - 1 : count + index;
    if (index == 0 || resolved < 0 || resolved >= count) {
      throw _scanner.error(
        'face references $kind $index but $count are defined',
      );
    }
    return resolved;
  }

  int _vertex(_MeshBuilder mesh, Uint32List corners, int corner) {
    final t = corners[corner * 3 + 1];
    final n = corners[corner * 3 + 2];
    if (t != _absent) mesh.anyTexCoords = true;
    if (n == _absent) {
      mesh.allNormals = false;
    } else {
      mesh.anyNormals = true;
    }
    return mesh.vertices.lookupOrAdd(corners[corner * 3], t, n);
  }

  _MeshBuilder _meshForCurrentMaterial() {
    final existing = _groupMeshes[_materialName];
    if (existing != null) return existing;
    final mesh = _MeshBuilder(_groupName, _materialName);
    _groupMeshes[_materialName] = mesh;
    _meshes.add(mesh);
    return mesh;
  }

  // A statement lists several libraries only when every word is an .mtl
  // name, otherwise the line is one file name that contains spaces.
  void _addMaterialLibraries(String line) {
    if (line.isEmpty) return;
    final words = <String>[];
    var start = -1;
    for (var i = 0; i <= line.length; i++) {
      final blank = i == line.length || line.codeUnitAt(i) <= 0x20;
      if (!blank) {
        if (start < 0) start = i;
        continue;
      }
      if (start < 0) continue;
      words.add(line.substring(start, i));
      start = -1;
    }
    if (words.every((word) => word.toLowerCase().endsWith('.mtl'))) {
      _materialLibraries.addAll(words);
      return;
    }
    _materialLibraries.add(line);
  }

  ObjMesh _build(_MeshBuilder mesh) {
    final table = mesh.vertices;
    final count = table.length;
    final sourcePositions = _positions.data;
    final positions = Float32List(count * 3);
    for (var i = 0; i < count; i++) {
      final v = table.a(i) * 3;
      positions[i * 3] = sourcePositions[v];
      positions[i * 3 + 1] = sourcePositions[v + 1];
      positions[i * 3 + 2] = sourcePositions[v + 2];
    }

    Float32List? texCoords;
    if (mesh.anyTexCoords) {
      final source = _texCoords.data;
      texCoords = Float32List(count * 2);
      for (var i = 0; i < count; i++) {
        final t = table.b(i);
        if (t == _absent) continue;
        texCoords[i * 2] = source[t * 2];
        texCoords[i * 2 + 1] = source[t * 2 + 1];
      }
    }

    Float32List? colors;
    final sourceColors = _colors?.data;
    if (sourceColors != null) {
      colors = Float32List(count * 4);
      for (var i = 0; i < count; i++) {
        final v = table.a(i) * 3;
        colors[i * 4] = sourceColors[v];
        colors[i * 4 + 1] = sourceColors[v + 1];
        colors[i * 4 + 2] = sourceColors[v + 2];
        colors[i * 4 + 3] = 1.0;
      }
    }

    final indices = mesh.indices.toList();
    Float32List? normals;
    if (mesh.anyNormals) {
      // Corners without a normal take the generated one.
      normals = mesh.allNormals
          ? Float32List(count * 3)
          : MeshData.build(positions: positions, indices: indices).normals!;
      final source = _normals.data;
      for (var i = 0; i < count; i++) {
        final n = table.c(i);
        if (n == _absent) continue;
        normals[i * 3] = source[n * 3];
        normals[i * 3 + 1] = source[n * 3 + 1];
        normals[i * 3 + 2] = source[n * 3 + 2];
      }
    }

    final data = MeshData.build(
      positions: positions,
      normals: normals,
      texCoords: texCoords,
      colors: colors,
      indices: indices,
    );
    if (_options.sourceUpAxis == UpAxis.z) {
      rotateZUpToYUp(data.positions);
      rotateZUpToYUp(data.normals!);
    }
    return ObjMesh(
      name: mesh.name,
      materialName: mesh.materialName,
      data: data,
    );
  }
}
