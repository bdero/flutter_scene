import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/src/canvas/earcut.dart';
import 'package:flutter_scene/src/canvas/path_contours.dart';
import 'package:flutter_scene/src/geometry/mesh_geometry.dart';
import 'package:flutter_scene/src/material/material.dart';
import 'package:flutter_scene/src/mesh.dart';
import 'package:scene_text/scene_text.dart';

/// One filled region of an outline: an outer ring and the holes inside it,
/// as (x, y) pairs with y up, the outer ring counterclockwise and the holes
/// clockwise.
final class OutlinePolygon {
  OutlinePolygon(this.outer, this.holes);

  final Float64List outer;
  final List<Float64List> holes;

  /// Triangle index triples into [outer] followed by each hole, wound
  /// counterclockwise.
  Int32List triangulate() {
    final xy = Float64List(outer.length + holes.fold(0, (n, h) => n + h.length))
      ..setAll(0, outer);
    final starts = <int>[];
    var o = outer.length;
    for (final hole in holes) {
      starts.add(o ~/ 2);
      xy.setAll(o, hole);
      o += hole.length;
    }
    return triangulatePolygonWithHoles(xy, starts);
  }
}

final class _RingFlattener implements PathSink {
  _RingFlattener(this.tolerance, this.flipY);

  final double tolerance;
  final bool flipY;
  final List<Float64List> rings = [];
  final List<double> _ring = [];
  double _x = 0, _y = 0;

  void _add(double x, double y) {
    final n = _ring.length;
    if (n >= 2 && _ring[n - 2] == x && _ring[n - 1] == y) return;
    _ring
      ..add(x)
      ..add(y);
  }

  @override
  void moveTo(double x, double y) {
    _finish();
    _x = x;
    _y = flipY ? -y : y;
    _add(_x, _y);
  }

  @override
  void lineTo(double x, double y) {
    _x = x;
    _y = flipY ? -y : y;
    _add(_x, _y);
  }

  @override
  void quadTo(double cx, double cy, double x, double y) {
    final x0 = _x, y0 = _y;
    final y1 = flipY ? -cy : cy, y2 = flipY ? -y : y;
    final ddx = x0 - 2 * cx + x, ddy = y0 - 2 * y1 + y2;
    final n = math.max(
      1,
      math.sqrt(math.sqrt(ddx * ddx + ddy * ddy) / (4 * tolerance)).ceil(),
    );
    for (var i = 1; i <= n; i++) {
      final t = i / n, u = 1 - t;
      _add(
        u * u * x0 + 2 * u * t * cx + t * t * x,
        u * u * y0 + 2 * u * t * y1 + t * t * y2,
      );
    }
    _x = x;
    _y = y2;
  }

  @override
  void cubicTo(
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x,
    double y,
  ) {
    final x0 = _x, y0 = _y;
    final y1 = flipY ? -c1y : c1y, y2 = flipY ? -c2y : c2y;
    final y3 = flipY ? -y : y;
    final ax = x0 - 2 * c1x + c2x, ay = y0 - 2 * y1 + y2;
    final bx = c1x - 2 * c2x + x, by = y1 - 2 * y2 + y3;
    final dd = 6 * math.sqrt(math.max(ax * ax + ay * ay, bx * bx + by * by));
    final n = math.max(1, math.sqrt(dd / (8 * tolerance)).ceil());
    for (var i = 1; i <= n; i++) {
      final t = i / n, u = 1 - t;
      _add(
        u * u * u * x0 +
            3 * u * u * t * c1x +
            3 * u * t * t * c2x +
            t * t * t * x,
        u * u * u * y0 +
            3 * u * u * t * y1 +
            3 * u * t * t * y2 +
            t * t * t * y3,
      );
    }
    _x = x;
    _y = y3;
  }

  @override
  void close() => _finish();

  void _finish() {
    // Drop a closing point equal to the start.
    if (_ring.length >= 4 &&
        _ring[0] == _ring[_ring.length - 2] &&
        _ring[1] == _ring[_ring.length - 1]) {
      _ring.length -= 2;
    }
    if (_ring.length >= 6) rings.add(Float64List.fromList(_ring));
    _ring.clear();
  }
}

double _signedArea(Float64List ring) {
  var sum = 0.0;
  final n = ring.length ~/ 2;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    sum += ring[j * 2] * ring[i * 2 + 1] - ring[i * 2] * ring[j * 2 + 1];
  }
  return sum / 2;
}

bool _contains(Float64List ring, double x, double y) {
  var inside = false;
  final n = ring.length ~/ 2;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    final yi = ring[i * 2 + 1], yj = ring[j * 2 + 1];
    if ((yi > y) == (yj > y)) continue;
    final xi = ring[i * 2], xj = ring[j * 2];
    if (x < xi + (y - yi) * (xj - xi) / (yj - yi)) inside = !inside;
  }
  return inside;
}

// A point just inside [ring] (whose signed area is [area]): the middle of
// its longest edge, nudged toward the interior. A vertex can sit on another
// ring that touches this one, where containment is ambiguous.
(double, double) _interiorPoint(Float64List ring, double area) {
  final n = ring.length ~/ 2;
  var best = 0, bestLength = -1.0;
  for (var i = 0; i < n; i++) {
    final j = (i + 1) % n;
    final dx = ring[j * 2] - ring[i * 2],
        dy = ring[j * 2 + 1] - ring[i * 2 + 1];
    final length = dx * dx + dy * dy;
    if (length > bestLength) {
      bestLength = length;
      best = i;
    }
  }
  final j = (best + 1) % n;
  final dx = ring[j * 2] - ring[best * 2];
  final dy = ring[j * 2 + 1] - ring[best * 2 + 1];
  // The interior is left of travel for a counterclockwise ring.
  final sign = area > 0 ? 1.0 : -1.0;
  const nudge = 1e-4;
  return (
    (ring[best * 2] + ring[j * 2]) / 2 - dy * nudge * sign,
    (ring[best * 2 + 1] + ring[j * 2 + 1]) / 2 + dx * nudge * sign,
  );
}

Float64List _reversed(Float64List ring) {
  final n = ring.length ~/ 2;
  final out = Float64List(ring.length);
  for (var i = 0; i < n; i++) {
    out[i * 2] = ring[(n - 1 - i) * 2];
    out[i * 2 + 1] = ring[(n - 1 - i) * 2 + 1];
  }
  return out;
}

/// The filled regions of [outline], its curves flattened to within
/// [tolerance] outline units. With [flipY], outline y is negated first, so
/// y-down outlines (a [TextLayout]'s placed outlines) come out y up.
///
/// Rings are classified by how many others contain them, so a ring inside
/// an even number of rings is an outer ring and one inside an odd number is
/// a hole of its innermost container, which fills non-overlapping contours
/// the same as both fill rules.
// TODO(text-overlap-union): union overlapping contours under nonzero first;
// two same-direction contours that overlap classify as an outer ring and a
// hole here. Overlaps left 16 of Roboto's 1275 glyphs, 204 of SF's 2915 and
// 224 of Arial Unicode's 50351 filling the wrong area (Georgia none).
List<OutlinePolygon> polygonsOfOutline(
  GlyphOutline outline, {
  double tolerance = 0.5,
  bool flipY = false,
}) {
  final flattener = _RingFlattener(tolerance, flipY);
  outline.replay(flattener);
  flattener._finish();
  final rings = flattener.rings;
  final areas = [for (final r in rings) _signedArea(r)];
  final depth = List.filled(rings.length, 0);
  final parent = List.filled(rings.length, -1);
  for (var i = 0; i < rings.length; i++) {
    if (areas[i] == 0) continue;
    final (x, y) = _interiorPoint(rings[i], areas[i]);
    var smallest = double.infinity;
    for (var j = 0; j < rings.length; j++) {
      if (i == j || areas[j].abs() <= areas[i].abs()) continue;
      if (!_contains(rings[j], x, y)) continue;
      depth[i]++;
      if (areas[j].abs() < smallest) {
        smallest = areas[j].abs();
        parent[i] = j;
      }
    }
  }
  final polygons = <int, OutlinePolygon>{};
  for (var i = 0; i < rings.length; i++) {
    if (depth[i].isOdd || areas[i] == 0) continue;
    polygons[i] = OutlinePolygon(
      areas[i] > 0 ? rings[i] : _reversed(rings[i]),
      [],
    );
  }
  for (var i = 0; i < rings.length; i++) {
    if (depth[i].isEven || areas[i] == 0) continue;
    final owner = polygons[parent[i]];
    if (owner == null) continue;
    owner.holes.add(areas[i] < 0 ? rings[i] : _reversed(rings[i]));
  }
  return polygons.values.toList();
}

/// [outline]'s contours as the canvas stroker and flattener take them, each
/// closed, in the outline's units.
List<PathContour> pathContoursOfOutline(GlyphOutline outline) {
  final sink = _ContourSink();
  outline.replay(sink);
  sink.close();
  return sink.contours;
}

final class _ContourSink implements PathSink {
  final List<PathContour> contours = [];
  final List<double> _points = [];
  final List<PathVerb> _verbs = [];

  @override
  void moveTo(double x, double y) {
    close();
    _points
      ..add(x)
      ..add(y);
  }

  @override
  void lineTo(double x, double y) {
    _verbs.add(PathVerb.line);
    _points
      ..add(x)
      ..add(y);
  }

  @override
  void quadTo(double cx, double cy, double x, double y) {
    _verbs.add(PathVerb.quad);
    _points.addAll([cx, cy, x, y]);
  }

  @override
  void cubicTo(
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x,
    double y,
  ) {
    _verbs.add(PathVerb.cubic);
    _points.addAll([c1x, c1y, c2x, c2y, x, y]);
  }

  @override
  void close() {
    if (_verbs.isNotEmpty) {
      contours.add(
        PathContour(
          Float64List.fromList(_points),
          List.of(_verbs),
          Float64List(0),
          closed: true,
        ),
      );
    }
    _points.clear();
    _verbs.clear();
  }
}

/// Builds meshes from text outlines.
abstract final class TextGeometry {
  /// [layout] extruded into a solid: its front face in the z = 0 plane
  /// facing +z, its back face at z = -[depth], and walls between them.
  ///
  /// Layout units scale by [scale] into the mesh's units, with y flipped to
  /// point up, so the layout's top left lands at the origin and its lines
  /// run toward -y. Curves flatten to within [tolerance] layout units. The
  /// front, walls and back draw with [material], or [sideMaterial] and
  /// [backMaterial] when given. Walls shade smoothly across corners gentler
  /// than [smoothAngle] radians, so flattened curves look round.
  ///
  /// Caps take texture coordinates from their position in mesh units, and
  /// walls from distance along the outline (u) and depth (v).
  // TODO(text-bevel): add bevels with their own material slot, insetting
  // rings clamped to the local stroke thickness and re-triangulating the
  // caps from the innermost ring.
  static Mesh extrude(
    TextLayout layout, {
    required double depth,
    required Material material,
    Material? sideMaterial,
    Material? backMaterial,
    double scale = 1,
    double tolerance = 0.05,
    double smoothAngle = 0.6,
  }) {
    final front = _Buffers(), side = _Buffers(), back = _Buffers();
    for (final run in layout.runs) {
      for (var i = 0; i < run.length; i++) {
        final outline = layout.placedOutline(run, i);
        for (final polygon in polygonsOfOutline(
          outline,
          tolerance: tolerance,
          flipY: true,
        )) {
          _addCaps(polygon, front, back, scale, depth);
          for (final ring in [polygon.outer, ...polygon.holes]) {
            _addWalls(ring, side, scale, depth, smoothAngle);
          }
        }
      }
    }
    return Mesh.primitives(
      primitives: [
        if (front.isNotEmpty) MeshPrimitive(front.build(), material),
        if (side.isNotEmpty)
          MeshPrimitive(side.build(), sideMaterial ?? material),
        if (back.isNotEmpty)
          MeshPrimitive(back.build(), backMaterial ?? material),
      ],
    );
  }

  static void _addCaps(
    OutlinePolygon polygon,
    _Buffers front,
    _Buffers back,
    double scale,
    double depth,
  ) {
    final triangles = polygon.triangulate();
    if (triangles.isEmpty) return;
    final points = [polygon.outer, ...polygon.holes];
    final frontBase = front.vertexCount, backBase = back.vertexCount;
    for (final ring in points) {
      for (var k = 0; k < ring.length; k += 2) {
        final x = ring[k] * scale, y = ring[k + 1] * scale;
        front.vertex(x, y, 0, 0, 0, 1, x, -y);
        back.vertex(x, y, -depth, 0, 0, -1, -x, -y);
      }
    }
    for (var k = 0; k < triangles.length; k += 3) {
      front.triangle(
        frontBase + triangles[k],
        frontBase + triangles[k + 1],
        frontBase + triangles[k + 2],
      );
      // The back faces -z, so its triangles wind the other way.
      back.triangle(
        backBase + triangles[k],
        backBase + triangles[k + 2],
        backBase + triangles[k + 1],
      );
    }
  }

  static void _addWalls(
    Float64List ring,
    _Buffers side,
    double scale,
    double depth,
    double smoothAngle,
  ) {
    final n = ring.length ~/ 2;
    if (n < 3) return;
    // Each edge's outward normal: right of travel, since outer rings run
    // counterclockwise and holes clockwise.
    final nx = Float64List(n), ny = Float64List(n);
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final dx = ring[j * 2] - ring[i * 2],
          dy = ring[j * 2 + 1] - ring[i * 2 + 1];
      final length = math.sqrt(dx * dx + dy * dy);
      if (length == 0) continue;
      nx[i] = dy / length;
      ny[i] = -dx / length;
    }
    final cosLimit = math.cos(smoothAngle);
    // A vertex's normal on edge e: the two edges' average when they meet at
    // a gentle angle, else the edge's own.
    (double, double) normalAt(int vertex, int edge) {
      final other = edge == vertex ? (vertex - 1 + n) % n : vertex;
      final dot = nx[edge] * nx[other] + ny[edge] * ny[other];
      if (dot < cosLimit) return (nx[edge], ny[edge]);
      final sx = nx[edge] + nx[other], sy = ny[edge] + ny[other];
      final length = math.sqrt(sx * sx + sy * sy);
      return length == 0 ? (nx[edge], ny[edge]) : (sx / length, sy / length);
    }

    var distance = 0.0;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final ax = ring[i * 2] * scale, ay = ring[i * 2 + 1] * scale;
      final bx = ring[j * 2] * scale, by = ring[j * 2 + 1] * scale;
      final length = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      if (length == 0) continue;
      final (anx, any) = normalAt(i, i);
      final (bnx, bny) = normalAt(j, i);
      final base = side.vertexCount;
      side
        ..vertex(ax, ay, 0, anx, any, 0, distance, 0)
        ..vertex(bx, by, 0, bnx, bny, 0, distance + length, 0)
        ..vertex(bx, by, -depth, bnx, bny, 0, distance + length, depth)
        ..vertex(ax, ay, -depth, anx, any, 0, distance, depth)
        ..triangle(base, base + 3, base + 2)
        ..triangle(base, base + 2, base + 1);
      distance += length;
    }
  }
}

final class _Buffers {
  final List<double> positions = [];
  final List<double> normals = [];
  final List<double> uvs = [];
  final List<int> indices = [];

  int get vertexCount => positions.length ~/ 3;
  bool get isNotEmpty => indices.isNotEmpty;

  void vertex(
    double x,
    double y,
    double z,
    double nx,
    double ny,
    double nz,
    double u,
    double v,
  ) {
    positions
      ..add(x)
      ..add(y)
      ..add(z);
    normals
      ..add(nx)
      ..add(ny)
      ..add(nz);
    uvs
      ..add(u)
      ..add(v);
  }

  void triangle(int a, int b, int c) => indices
    ..add(a)
    ..add(b)
    ..add(c);

  MeshGeometry build() => MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    normals: Float32List.fromList(normals),
    texCoords: Float32List.fromList(uvs),
    indices: indices,
  );
}
