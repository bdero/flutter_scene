import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/geometry/mesh_geometry.dart';
import 'package:vector_math/vector_math.dart';

/// The polygons that fill the cut faces a scene's clip planes leave in
/// closed meshes, one for each plane.
///
/// A cap is the part of its plane inside every other plane, out to the
/// scene's bounds. The color pass draws it where its stencil count says the
/// plane runs through the inside of a mesh.
final class SectionCaps {
  // A quad cut by up to eleven other planes gains a corner for each.
  static const int _maxCorners = 16;

  final List<_Cap> _caps = [];
  int _count = 0;

  /// Caps in use this frame, one for each scene plane row.
  int get count => _count;

  /// The cap of plane row [row], or null when the other planes leave none
  /// of it.
  MeshGeometry? geometryOf(int row) =>
      _caps[row].visible ? _caps[row].geometry : null;

  /// Fits a cap to each of the first [count] rows of [planes] (a normal and
  /// a constant each, keeping the positive side), sized to cover [bounds].
  void update(Float32List planes, int count, Aabb3 bounds) {
    _count = count;
    while (_caps.length < count) {
      _caps.add(_Cap());
    }
    final center = bounds.center;
    final reach = bounds.max.distanceTo(bounds.min) * 0.5 + 1e-3;
    for (var row = 0; row < count; row++) {
      _caps[row].fit(planes, count, row, center, reach);
    }
  }
}

/// The corners of the cap of plane [row] among the first [count] rows of
/// [planes]: the plane's square of half-width [reach] around [sceneCenter],
/// cut by every other plane. Writes world positions (three floats a corner,
/// winding counter-clockwise seen from the side the plane cuts away) into
/// [positions] and returns how many, zero when nothing is left.
int cutSectionCap(
  Float32List planes,
  int count,
  int row,
  Vector3 sceneCenter,
  double reach,
  Float32List positions, {
  Float32List? texCoords,
}) {
  final o = row * 4;
  final normal = Vector3(planes[o], planes[o + 1], planes[o + 2]);
  final length = normal.length;
  if (length < 1e-12) return 0;
  normal.scale(1.0 / length);
  final constant = planes[o + 3] / length;
  // The scene center dropped onto the plane.
  final origin = sceneCenter - normal * (normal.dot(sceneCenter) + constant);
  // The cap faces the side that was cut away, so u cross v is the reversed
  // normal.
  final helper = normal.x.abs() < 0.9 ? Vector3(1, 0, 0) : Vector3(0, 1, 0);
  final u = helper.cross(normal)..normalize();
  final v = u.cross(normal)..normalize();

  var corners = _corners;
  var clipped = _clipped;
  corners
    ..[0] = -reach
    ..[1] = -reach
    ..[2] = reach
    ..[3] = -reach
    ..[4] = reach
    ..[5] = reach
    ..[6] = -reach
    ..[7] = reach;
  var cornerCount = 4;
  for (var other = 0; other < count && cornerCount > 0; other++) {
    if (other == row) continue;
    final p = other * 4;
    final nx = planes[p], ny = planes[p + 1], nz = planes[p + 2];
    // The other plane's distance over this one, as a + b s + c t.
    final a = nx * origin.x + ny * origin.y + nz * origin.z + planes[p + 3];
    final b = nx * u.x + ny * u.y + nz * u.z;
    final c = nx * v.x + ny * v.y + nz * v.z;
    var kept = 0;
    for (var i = 0; i < cornerCount; i++) {
      final j = (i + 1) % cornerCount;
      final s0 = corners[i * 2], t0 = corners[i * 2 + 1];
      final s1 = corners[j * 2], t1 = corners[j * 2 + 1];
      final d0 = a + b * s0 + c * t0;
      final d1 = a + b * s1 + c * t1;
      if (d0 >= 0) {
        clipped[kept * 2] = s0;
        clipped[kept * 2 + 1] = t0;
        kept++;
      }
      if ((d0 >= 0) != (d1 >= 0)) {
        final f = d0 / (d0 - d1);
        clipped[kept * 2] = s0 + (s1 - s0) * f;
        clipped[kept * 2 + 1] = t0 + (t1 - t0) * f;
        kept++;
      }
    }
    cornerCount = math.min(kept, SectionCaps._maxCorners);
    final swap = corners;
    corners = clipped;
    clipped = swap;
  }
  _corners = corners;
  _clipped = clipped;
  if (cornerCount < 3) return 0;
  for (var i = 0; i < cornerCount; i++) {
    final s = corners[i * 2], t = corners[i * 2 + 1];
    final x = origin.x + u.x * s + v.x * t;
    final y = origin.y + u.y * s + v.y * t;
    final z = origin.z + u.z * s + v.z * t;
    positions[i * 3] = x;
    positions[i * 3 + 1] = y;
    positions[i * 3 + 2] = z;
    if (texCoords != null) {
      // World units along the plane, anchored to the world, so a pattern
      // holds still while the bounds change.
      texCoords[i * 2] = u.x * x + u.y * y + u.z * z;
      texCoords[i * 2 + 1] = v.x * x + v.y * y + v.z * z;
    }
  }
  return cornerCount;
}

// Corners as plane coordinates, two scratch lists swapped while clipping.
Float64List _corners = Float64List(SectionCaps._maxCorners * 2 + 8);
Float64List _clipped = Float64List(SectionCaps._maxCorners * 2 + 8);

final class _Cap {
  MeshGeometry? geometry;
  bool visible = false;

  final Float32List _positions = Float32List(SectionCaps._maxCorners * 3);
  final Float32List _normals = Float32List(SectionCaps._maxCorners * 3);
  final Float32List _texCoords = Float32List(SectionCaps._maxCorners * 2);
  final Float32List _last = Float32List(SectionCaps._maxCorners * 3 + 3);

  void fit(
    Float32List planes,
    int count,
    int row,
    Vector3 sceneCenter,
    double reach,
  ) {
    final cornerCount = cutSectionCap(
      planes,
      count,
      row,
      sceneCenter,
      reach,
      _positions,
      texCoords: _texCoords,
    );
    visible = cornerCount >= 3;
    if (!visible) return;
    final o = row * 4;
    final normal = Vector3(planes[o], planes[o + 1], planes[o + 2])
      ..normalize();
    for (var i = 0; i < SectionCaps._maxCorners; i++) {
      // Spare corners sit on the last one, leaving empty triangles.
      if (i >= cornerCount) {
        final last = cornerCount - 1;
        _positions.setRange(i * 3, i * 3 + 3, _positions, last * 3);
        _texCoords.setRange(i * 2, i * 2 + 2, _texCoords, last * 2);
      }
      _normals[i * 3] = -normal.x;
      _normals[i * 3 + 1] = -normal.y;
      _normals[i * 3 + 2] = -normal.z;
    }

    var changed = geometry == null;
    for (var i = 0; i < _positions.length; i++) {
      if (_last[i] != _positions[i]) {
        _last[i] = _positions[i];
        changed = true;
      }
    }
    for (var i = 0; i < 3; i++) {
      if (_last[_positions.length + i] != _normals[i]) {
        _last[_positions.length + i] = _normals[i];
        changed = true;
      }
    }
    if (!changed) return;
    final existing = geometry;
    if (existing == null) {
      geometry = MeshGeometry.fromArrays(
        positions: Float32List.fromList(_positions),
        normals: Float32List.fromList(_normals),
        texCoords: Float32List.fromList(_texCoords),
        indices: [
          for (var i = 1; i < SectionCaps._maxCorners - 1; i++) ...[
            0,
            i,
            i + 1,
          ],
        ],
        storage: GeometryStorage.updatable,
      );
      return;
    }
    existing
      ..updatePositions(_positions)
      ..updateNormals(_normals)
      ..updateTexCoords(_texCoords);
  }
}
