import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/scene.dart' show MeshData;

import '../ascii_scanner.dart';
import '../buffers.dart';
import '../triple_index_table.dart';
import '../up_axis.dart';

const int _binaryHeaderSize = 84;
const int _binaryTriangleSize = 50;

// How far past the first word to look for a keyword when telling a text
// file from a binary one whose header starts with the same word.
const int _sniffWindow = 4096;

/// Options for [readStl].
/// {@category STL}
class StlReadOptions {
  const StlReadOptions({this.weld = false, this.sourceUpAxis = UpAxis.y});

  /// Whether to merge corners at identical positions into an indexed mesh
  /// with smooth generated normals. When false the result is an unindexed
  /// triangle list with one flat normal per facet.
  final bool weld;

  /// The up axis the file was authored with. STL files are commonly Z-up.
  final UpAxis sourceUpAxis;
}

/// Reads a binary or ASCII STL file, telling the two apart from the content.
///
/// A file whose size matches its binary triangle count is binary even when
/// its header starts with `solid`. Every `solid` block of an ASCII file is
/// concatenated. Facet normals come from the file, and are recomputed from
/// the corners (counter-clockwise front) when zero or not finite. The
/// per-triangle attribute word of a binary file is ignored.
///
/// Throws a [FormatException] for a truncated or malformed file.
/// {@category STL}
MeshData readStl(
  Uint8List bytes, {
  StlReadOptions options = const StlReadOptions(),
}) {
  if (_isBinary(bytes)) return _readBinary(bytes, options);
  if (_looksAscii(bytes)) return _readAscii(bytes, options);
  if (bytes.length < _binaryHeaderSize) {
    throw FormatException(
      'STL file is ${bytes.length} bytes, too short for the '
      '$_binaryHeaderSize byte binary header and not ASCII',
    );
  }
  return _readBinary(bytes, options);
}

bool _isBinary(Uint8List bytes) {
  if (bytes.length < _binaryHeaderSize) return false;
  final count = ByteData.sublistView(bytes).getUint32(80, Endian.little);
  return _binaryHeaderSize + count * _binaryTriangleSize == bytes.length;
}

bool _looksAscii(Uint8List bytes) {
  var start = 0;
  while (start < bytes.length && bytes[start] <= 0x20) {
    start++;
  }
  if (!_matchesAt(bytes, start, 'solid')) return false;
  final end = math.min(bytes.length, start + _sniffWindow);
  for (var i = start + 5; i < end; i++) {
    if (_matchesAt(bytes, i, 'facet') || _matchesAt(bytes, i, 'endsolid')) {
      return true;
    }
  }
  return false;
}

bool _matchesAt(Uint8List bytes, int at, String lowercase) {
  if (at + lowercase.length > bytes.length) return false;
  for (var i = 0; i < lowercase.length; i++) {
    if ((bytes[at + i] | 0x20) != lowercase.codeUnitAt(i)) return false;
  }
  return true;
}

MeshData _readBinary(Uint8List bytes, StlReadOptions options) {
  final data = ByteData.sublistView(bytes);
  final count = data.getUint32(80, Endian.little);
  final expected = _binaryHeaderSize + count * _binaryTriangleSize;
  if (bytes.length < expected) {
    throw FormatException(
      'STL binary file is truncated, $count triangles need $expected bytes '
      'and the file has ${bytes.length}',
    );
  }
  // TODO(stl): Surface the two byte attribute word after each triangle,
  // which some writers use for a 15-bit color, as a per-vertex color.
  final positions = Float32List(count * 9);
  final normals = Float32List(count * 9);
  var offset = _binaryHeaderSize;
  for (var t = 0; t < count; t++) {
    final at = t * 9;
    final nx = data.getFloat32(offset, Endian.little);
    final ny = data.getFloat32(offset + 4, Endian.little);
    final nz = data.getFloat32(offset + 8, Endian.little);
    for (var i = 0; i < 9; i++) {
      positions[at + i] = data.getFloat32(offset + 12 + i * 4, Endian.little);
    }
    _setFacetNormal(positions, normals, at, nx, ny, nz);
    offset += _binaryTriangleSize;
  }
  return _finish(positions, normals, options);
}

MeshData _readAscii(Uint8List bytes, StlReadOptions options) {
  final s = AsciiScanner(bytes, format: 'STL');
  final positions = FloatBuffer(1024);
  // The facet normal per triangle.
  final facetNormals = FloatBuffer(512);
  while (true) {
    s.skipWhitespace();
    if (s.isAtEnd) break;
    final start = s.pos;
    final tokenEnd = s.scanToken();
    s.pos = tokenEnd;
    if (s.tokenIs(start, tokenEnd, 'facet')) {
      _readFacet(s, positions, facetNormals);
    } else if (s.tokenIs(start, tokenEnd, 'solid')) {
      _skipName(s, 'facet', 'endsolid');
    } else if (s.tokenIs(start, tokenEnd, 'endsolid')) {
      _skipName(s, 'solid', 'solid');
    }
  }
  final count = positions.length ~/ 9;
  final outPositions = positions.toList();
  final normals = Float32List(count * 9);
  final facet = facetNormals.data;
  for (var t = 0; t < count; t++) {
    _setFacetNormal(
      outPositions,
      normals,
      t * 9,
      facet[t * 3],
      facet[t * 3 + 1],
      facet[t * 3 + 2],
    );
  }
  return _finish(outPositions, normals, options);
}

// Skips a solid's name, which runs to the end of the line unless one of the
// given keywords follows on the same line.
void _skipName(AsciiScanner s, String stopA, String stopB) {
  while (true) {
    s.skipInlineSpace();
    if (s.isAtLineEnd) return;
    final start = s.pos;
    final tokenEnd = s.scanToken();
    if (s.tokenIs(start, tokenEnd, stopA) ||
        s.tokenIs(start, tokenEnd, stopB)) {
      return;
    }
    s.pos = tokenEnd;
  }
}

double _readComponent(AsciiScanner s) {
  s.skipWhitespace();
  return s.readDouble();
}

void _readFacet(
  AsciiScanner s,
  FloatBuffer positions,
  FloatBuffer facetNormals,
) {
  final facetLine = s.line;
  var nx = 0.0;
  var ny = 0.0;
  var nz = 0.0;
  var corners = 0;
  while (true) {
    s.skipWhitespace();
    if (s.isAtEnd) {
      throw FormatException(
        'STL facet on line $facetLine has no endfacet before the file ends',
      );
    }
    final start = s.pos;
    final tokenEnd = s.scanToken();
    s.pos = tokenEnd;
    if (s.tokenIs(start, tokenEnd, 'vertex')) {
      final x = _readComponent(s);
      final y = _readComponent(s);
      final z = _readComponent(s);
      positions.add3(x, y, z);
      corners++;
    } else if (s.tokenIs(start, tokenEnd, 'normal')) {
      nx = _readComponent(s);
      ny = _readComponent(s);
      nz = _readComponent(s);
    } else if (s.tokenIs(start, tokenEnd, 'endfacet')) {
      break;
    } else if (!s.tokenIs(start, tokenEnd, 'outer') &&
        !s.tokenIs(start, tokenEnd, 'loop') &&
        !s.tokenIs(start, tokenEnd, 'endloop')) {
      throw s.error(
        'unexpected "${s.text(start, tokenEnd)}" inside the facet that '
        'starts on line $facetLine',
      );
    }
  }
  if (corners != 3) {
    throw FormatException(
      'STL facet on line $facetLine has $corners vertices, expected 3',
    );
  }
  facetNormals.add3(nx, ny, nz);
}

// Writes the triangle's normal to its three corners, falling back to the
// geometric normal when the stored one is unusable.
void _setFacetNormal(
  Float32List positions,
  Float32List normals,
  int at,
  double nx,
  double ny,
  double nz,
) {
  var lengthSquared = nx * nx + ny * ny + nz * nz;
  if (!(lengthSquared > 0) || !lengthSquared.isFinite) {
    final ax = positions[at];
    final ay = positions[at + 1];
    final az = positions[at + 2];
    final e1x = positions[at + 3] - ax;
    final e1y = positions[at + 4] - ay;
    final e1z = positions[at + 5] - az;
    final e2x = positions[at + 6] - ax;
    final e2y = positions[at + 7] - ay;
    final e2z = positions[at + 8] - az;
    nx = e1y * e2z - e1z * e2y;
    ny = e1z * e2x - e1x * e2z;
    nz = e1x * e2y - e1y * e2x;
    lengthSquared = nx * nx + ny * ny + nz * nz;
  }
  if (lengthSquared > 0 && lengthSquared.isFinite) {
    final scale = 1.0 / math.sqrt(lengthSquared);
    nx *= scale;
    ny *= scale;
    nz *= scale;
  } else {
    nx = ny = nz = 0.0;
  }
  for (var corner = 0; corner < 3; corner++) {
    normals[at + corner * 3] = nx;
    normals[at + corner * 3 + 1] = ny;
    normals[at + corner * 3 + 2] = nz;
  }
}

MeshData _finish(
  Float32List positions,
  Float32List normals,
  StlReadOptions options,
) {
  if (options.sourceUpAxis == UpAxis.z) {
    rotateZUpToYUp(positions);
    rotateZUpToYUp(normals);
  }
  if (!options.weld) {
    return MeshData(
      positions: positions,
      vertexCount: positions.length ~/ 3,
      normals: normals,
    );
  }

  // Keyed on the float bit patterns, with negative zero folded into zero.
  final cornerCount = positions.length ~/ 3;
  for (var i = 0; i < positions.length; i++) {
    positions[i] = positions[i] + 0.0;
  }
  final bits = Uint32List.sublistView(positions);
  final table = TripleIndexTable(1024);
  final indices = Uint32List(cornerCount);
  for (var corner = 0; corner < cornerCount; corner++) {
    final at = corner * 3;
    final index = table.lookupOrAdd(bits[at], bits[at + 1], bits[at + 2]);
    indices[corner] = index;
    // A new vertex lands at or before its source corner, so compacting in
    // place never overwrites a corner still to be read.
    positions[index * 3] = positions[at];
    positions[index * 3 + 1] = positions[at + 1];
    positions[index * 3 + 2] = positions[at + 2];
  }
  return MeshData.build(
    positions: positions.sublist(0, table.length * 3),
    indices: indices,
  );
}
