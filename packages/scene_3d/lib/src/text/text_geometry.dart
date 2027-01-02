import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/canvas/earcut.dart';
import 'package:scene_3d/src/canvas/path_contours.dart';
import 'package:scene_3d/src/canvas/polygon_fill.dart';
import 'package:scene_3d/src/geometry/mesh_geometry.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart';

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

/// The filled regions of [outline], its curves flattened to within
/// [tolerance] outline units. With [flipY], outline y is negated first, so
/// y-down outlines (a [TextLayout]'s placed outlines) come out y up.
///
/// Contours resolve under the nonzero rule, so overlapping, crossing and
/// touching contours (variable fonts keep them) union into simple rings.
List<OutlinePolygon> polygonsOfOutline(
  GlyphOutline outline, {
  double tolerance = 0.5,
  bool flipY = false,
}) {
  final flattener = _RingFlattener(tolerance, flipY);
  outline.replay(flattener);
  flattener._finish();
  return [
    for (final p in resolveFill(flattener.rings))
      OutlinePolygon(p.outer, p.holes),
  ];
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

/// The bevel along an extruded face's edge: an inset of [width] across the
/// face and [depth] back along the walls, in mesh units, with a round or a
/// straight profile.
///
/// {@category Geometry}
final class TextBevel {
  /// A quarter-round bevel of [segments] steps.
  const TextBevel.round(this.width, {double? depth, this.segments = 4})
    : depth = depth ?? width,
      round = true;

  /// A straight chamfer.
  const TextBevel.chamfer(this.width, {double? depth})
    : depth = depth ?? width,
      segments = 1,
      round = false;

  final double width;
  final double depth;
  final int segments;
  final bool round;

  // The profile at step [k]: how far inset (0 to 1) and how far forward
  // (0 at the wall, 1 at the face), and the surface normal's outward and
  // forward parts.
  (double inset, double forward, double nOut, double nForward) _step(int k) {
    if (!round) {
      final length = math.sqrt(width * width + depth * depth);
      return (k / segments, k / segments, depth / length, width / length);
    }
    final phi = k / segments * math.pi / 2;
    final nx = depth * math.cos(phi), nz = width * math.sin(phi);
    final length = math.sqrt(nx * nx + nz * nz);
    return (1 - math.cos(phi), math.sin(phi), nx / length, nz / length);
  }
}

/// Builds solid meshes from text outlines, a whole layout at once with
/// [extrude] or a glyph at a time with [extrudeGlyphs].
///
/// {@category Geometry}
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
  /// A [bevel] rounds or chamfers the front edge and draws with
  /// [bevelMaterial], or [material] without one.
  ///
  /// Caps take texture coordinates from their position in mesh units, and
  /// walls from distance along the outline (u) and depth (v).
  static Mesh extrude(
    TextLayout layout, {
    required double depth,
    required Material material,
    Material? sideMaterial,
    Material? backMaterial,
    Material? bevelMaterial,
    TextBevel? bevel,
    double scale = 1,
    double tolerance = 0.05,
    double smoothAngle = 0.6,
  }) {
    final a = extrudeArrays(
      layout,
      depth: depth,
      bevel: bevel,
      scale: scale,
      tolerance: tolerance,
      smoothAngle: smoothAngle,
    );
    final materials = [
      material,
      bevelMaterial ?? material,
      sideMaterial ?? material,
      backMaterial ?? material,
    ];
    return Mesh.primitives(
      primitives: [
        for (final (geometry, slot) in _merged([
          a.front,
          a.bevel,
          a.side,
          a.back,
        ], _groupsOf(materials)))
          MeshPrimitive(geometry, materials[slot]),
      ],
    );
  }

  // For each slot, the first slot that has the same material.
  static List<int> _groupsOf(List<Material> materials) => [
    for (final material in materials)
      materials.indexWhere((other) => identical(other, material)),
  ];

  // One geometry per material in use with the slot it came from.
  static List<(MeshGeometry, int)> _merged(
    List<ExtrusionArrays> slots,
    List<int> groups,
  ) => [
    for (final (arrays, slot) in mergeParts(slots, groups))
      (arrays.build(), slot),
  ];

  /// The arrays of [slots] joined wherever [groups] gives them the same
  /// number, each with its first slot, so parts that share a material share
  /// a draw. Empty results are left out.
  @internal
  static List<(ExtrusionArrays, int)> mergeParts(
    List<ExtrusionArrays> slots,
    List<int> groups,
  ) {
    final merged = <(ExtrusionArrays, int)>[];
    for (var g = 0; g < slots.length; g++) {
      if (groups[g] != g) continue;
      final arrays = ExtrusionArrays._();
      for (var i = g; i < slots.length; i++) {
        if (groups[i] == g) arrays._append(slots[i]);
      }
      if (arrays.isNotEmpty) merged.add((arrays, g));
    }
    return merged;
  }

  /// Each glyph of [layout] extruded as a solid of its own, to move, turn
  /// and fade one letter at a time.
  ///
  /// A glyph's solid is shaped as [extrude] shapes it, with its origin at
  /// the glyph's own origin on the baseline. Put each on a node at its
  /// [ExtrudedGlyph.position] and the text reads as [extrude] draws it.
  /// Glyphs with nothing to draw, such as spaces, are left out.
  static List<ExtrudedGlyph> extrudeGlyphs(
    TextLayout layout, {
    required double depth,
    TextBevel? bevel,
    double scale = 1,
    double tolerance = 0.05,
    double smoothAngle = 0.6,
  }) {
    final glyphs = <ExtrudedGlyph>[];
    for (final run in layout.runs) {
      for (var i = 0; i < run.length; i++) {
        final front = ExtrusionArrays._(), side = ExtrusionArrays._();
        final back = ExtrusionArrays._(), bevels = ExtrusionArrays._();
        final s = run.scale;
        _extrudeOutline(
          run.face.outline(run.glyphs[i]).transformed(s, 0, 0, -s, 0, 0),
          front,
          bevels,
          side,
          back,
          depth: depth,
          bevel: bevel,
          scale: scale,
          tolerance: tolerance,
          smoothAngle: smoothAngle,
        );
        final parts = (front: front, bevel: bevels, side: side, back: back);
        final bounds = _boundsOf([front, bevels, side, back]);
        if (bounds == null) continue;
        glyphs.add(
          ExtrudedGlyph._(
            parts,
            index: run.firstGlyph + i,
            textOffset: run.clusters[i],
            position: Vector3(
              run.positions[i * 2] * scale,
              -run.positions[i * 2 + 1] * scale,
              0,
            ),
            advance: run.advances[i] * scale,
            bounds: bounds,
          ),
        );
      }
    }
    return glyphs;
  }

  static Aabb3? _boundsOf(List<ExtrusionArrays> parts) {
    Aabb3? box;
    final point = Vector3.zero();
    for (final part in parts) {
      final p = part.positions;
      for (var i = 0; i < p.length; i += 3) {
        point.setValues(p[i], p[i + 1], p[i + 2]);
        if (box == null) {
          box = Aabb3.minMax(point.clone(), point.clone());
        } else {
          box.hullPoint(point);
        }
      }
    }
    return box;
  }

  /// [extrude]'s vertex arrays per material slot, before any GPU upload.
  @internal
  static ({
    ExtrusionArrays front,
    ExtrusionArrays bevel,
    ExtrusionArrays side,
    ExtrusionArrays back,
  })
  extrudeArrays(
    TextLayout layout, {
    required double depth,
    TextBevel? bevel,
    double scale = 1,
    double tolerance = 0.05,
    double smoothAngle = 0.6,
  }) {
    final front = ExtrusionArrays._(), side = ExtrusionArrays._();
    final back = ExtrusionArrays._(), bevels = ExtrusionArrays._();
    for (final run in layout.runs) {
      for (var i = 0; i < run.length; i++) {
        _extrudeOutline(
          layout.placedOutline(run, i),
          front,
          bevels,
          side,
          back,
          depth: depth,
          bevel: bevel,
          scale: scale,
          tolerance: tolerance,
          smoothAngle: smoothAngle,
        );
      }
    }
    return (front: front, bevel: bevels, side: side, back: back);
  }

  // Adds the solid of one outline, in layout units with y down.
  static void _extrudeOutline(
    GlyphOutline outline,
    ExtrusionArrays front,
    ExtrusionArrays bevels,
    ExtrusionArrays side,
    ExtrusionArrays back, {
    required double depth,
    required TextBevel? bevel,
    required double scale,
    required double tolerance,
    required double smoothAngle,
  }) {
    for (final polygon in polygonsOfOutline(
      outline,
      tolerance: tolerance,
      flipY: true,
    )) {
      final rings = [polygon.outer, ...polygon.holes];
      if (bevel == null || bevel.width <= 0) {
        _addCaps(polygon, front, back, scale, depth);
        for (final ring in rings) {
          _addWalls(ring, side, scale, 0, depth, smoothAngle);
        }
        continue;
      }
      final bevelDepth = math.min(bevel.depth, depth);
      _addCaps(polygon, null, back, scale, depth);
      final insets = _insets(rings, bevel.width / scale);
      for (var r = 0; r < rings.length; r++) {
        _addWalls(rings[r], side, scale, bevelDepth, depth, smoothAngle);
        _addBevel(
          rings[r],
          insets[r],
          bevel,
          bevelDepth,
          bevels,
          scale,
          smoothAngle,
        );
      }
      // The face is the fully inset rings, resolved in case clamping left
      // them touching.
      final face = [
        for (var r = 0; r < rings.length; r++)
          _offsetRing(rings[r], insets[r], 1),
      ];
      for (final p in resolveFill(face)) {
        _addCaps(OutlinePolygon(p.outer, p.holes), front, null, scale, 0);
      }
    }
  }

  // Per ring, each vertex's displacement for the full inset of [width]
  // (layout units) into the filled side (left of travel): along its miter,
  // shortened where it would pass the middle of the gap to the facing
  // boundary or slide past half an adjacent edge, which keeps the inset
  // rings from folding.
  static List<Float64List> _insets(List<Float64List> rings, double width) {
    final out = <Float64List>[];
    for (var r = 0; r < rings.length; r++) {
      final ring = rings[r];
      final n = ring.length ~/ 2;
      final d = Float64List(ring.length);
      for (var i = 0; i < n; i++) {
        final p = (i - 1 + n) % n, q = (i + 1) % n;
        final x = ring[i * 2], y = ring[i * 2 + 1];
        final e1x = x - ring[p * 2], e1y = y - ring[p * 2 + 1];
        final e2x = ring[q * 2] - x, e2y = ring[q * 2 + 1] - y;
        final l1 = math.sqrt(e1x * e1x + e1y * e1y);
        final l2 = math.sqrt(e2x * e2x + e2y * e2y);
        if (l1 == 0 || l2 == 0) continue;
        // Left normals point into the filled region.
        final n1x = -e1y / l1, n1y = e1x / l1;
        final n2x = -e2y / l2, n2y = e2x / l2;
        final denom = 1 + n1x * n2x + n1y * n2y;
        if (denom < 1e-6) continue;
        var dx = (n1x + n2x) / denom * width;
        var dy = (n1y + n2y) / denom * width;
        final length = math.sqrt(dx * dx + dy * dy);
        var limit = 1.0;
        final hit = _rayHit(rings, r, i, x, y, dx / length, dy / length);
        if (hit.isFinite) limit = math.min(limit, 0.45 * hit / length);
        final along1 = (dx * e1x + dy * e1y).abs() / l1;
        final along2 = (dx * e2x + dy * e2y).abs() / l2;
        if (along1 > 0) limit = math.min(limit, 0.5 * l1 / along1);
        if (along2 > 0) limit = math.min(limit, 0.5 * l2 / along2);
        dx *= limit;
        dy *= limit;
        d[i * 2] = dx;
        d[i * 2 + 1] = dy;
      }
      out.add(d);
    }
    return out;
  }

  // The distance from vertex [vertex] of ring [ringIndex] along (ux, uy) to
  // the first edge it meets, skipping the vertex's own two edges.
  static double _rayHit(
    List<Float64List> rings,
    int ringIndex,
    int vertex,
    double x,
    double y,
    double ux,
    double uy,
  ) {
    var best = double.infinity;
    for (var r = 0; r < rings.length; r++) {
      final ring = rings[r];
      final n = ring.length ~/ 2;
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        if (r == ringIndex && (i == vertex || j == vertex)) continue;
        final ax = ring[i * 2], ay = ring[i * 2 + 1];
        final bx = ring[j * 2], by = ring[j * 2 + 1];
        final ex = bx - ax, ey = by - ay;
        final denom = ux * ey - uy * ex;
        if (denom.abs() < 1e-12) continue;
        final t = ((ax - x) * ey - (ay - y) * ex) / denom;
        final s = ((ax - x) * uy - (ay - y) * ux) / denom;
        if (t > 1e-9 && s >= 0 && s <= 1 && t < best) best = t;
      }
    }
    return best;
  }

  static Float64List _offsetRing(
    Float64List ring,
    Float64List inset,
    double f,
  ) {
    final out = Float64List(ring.length);
    for (var k = 0; k < ring.length; k++) {
      out[k] = ring[k] + inset[k] * f;
    }
    return out;
  }

  static void _addBevel(
    Float64List ring,
    Float64List inset,
    TextBevel bevel,
    double bevelDepth,
    ExtrusionArrays out,
    double scale,
    double smoothAngle,
  ) {
    final n = ring.length ~/ 2;
    final normals = _wallNormals(ring, smoothAngle);
    // Texture u runs along the outline, as on the walls.
    final along = Float64List(n + 1);
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final dx = ring[j * 2] - ring[i * 2],
          dy = ring[j * 2 + 1] - ring[i * 2 + 1];
      along[i + 1] = along[i] + math.sqrt(dx * dx + dy * dy) * scale;
    }
    for (var k = 0; k < bevel.segments; k++) {
      final (f0, z0, o0, w0) = bevel._step(k);
      final (f1, z1, o1, w1) = bevel._step(k + 1);
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        final base = out.vertexCount;
        // Ring k is the back of the strip and ring k + 1 its front.
        for (final (v, f, z, nOut, nForward, edgeEnd) in [
          (i, f1, z1, o1, w1, false),
          (j, f1, z1, o1, w1, true),
          (j, f0, z0, o0, w0, true),
          (i, f0, z0, o0, w0, false),
        ]) {
          final (nx, ny) = normals(v, i, edgeEnd);
          out.vertex(
            (ring[v * 2] + inset[v * 2] * f) * scale,
            (ring[v * 2 + 1] + inset[v * 2 + 1] * f) * scale,
            -bevelDepth * (1 - z),
            nx * nOut,
            ny * nOut,
            nForward,
            along[edgeEnd ? i + 1 : i],
            (k + (z == z1 ? 1 : 0)) / bevel.segments,
          );
        }
        out
          ..triangle(base, base + 3, base + 2)
          ..triangle(base, base + 2, base + 1);
      }
    }
  }

  // The outward wall normal at vertex [vertex] on edge [edge]: the two
  // edges' average where they meet at a gentle angle, else the edge's own.
  static (double, double) Function(int vertex, int edge, bool edgeEnd)
  _wallNormals(Float64List ring, double smoothAngle) {
    final n = ring.length ~/ 2;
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
    return (vertex, edge, edgeEnd) {
      final other = edgeEnd ? (edge + 1) % n : (edge - 1 + n) % n;
      final dot = nx[edge] * nx[other] + ny[edge] * ny[other];
      if (dot < cosLimit) return (nx[edge], ny[edge]);
      final sx = nx[edge] + nx[other], sy = ny[edge] + ny[other];
      final length = math.sqrt(sx * sx + sy * sy);
      return length == 0 ? (nx[edge], ny[edge]) : (sx / length, sy / length);
    };
  }

  // The front cap at z = 0 into [front] and the back cap at z = -[depth]
  // into [back], either skipped when null.
  static void _addCaps(
    OutlinePolygon polygon,
    ExtrusionArrays? front,
    ExtrusionArrays? back,
    double scale,
    double depth,
  ) {
    final triangles = polygon.triangulate();
    if (triangles.isEmpty) return;
    final points = [polygon.outer, ...polygon.holes];
    final frontBase = front?.vertexCount ?? 0;
    final backBase = back?.vertexCount ?? 0;
    for (final ring in points) {
      for (var k = 0; k < ring.length; k += 2) {
        final x = ring[k] * scale, y = ring[k + 1] * scale;
        front?.vertex(x, y, 0, 0, 0, 1, x, -y);
        back?.vertex(x, y, -depth, 0, 0, -1, -x, -y);
      }
    }
    for (var k = 0; k < triangles.length; k += 3) {
      front?.triangle(
        frontBase + triangles[k],
        frontBase + triangles[k + 1],
        frontBase + triangles[k + 2],
      );
      // The back faces -z, so its triangles wind the other way.
      back?.triangle(
        backBase + triangles[k],
        backBase + triangles[k + 2],
        backBase + triangles[k + 1],
      );
    }
  }

  // Walls from z = -[front] back to z = -[depth] along [ring].
  static void _addWalls(
    Float64List ring,
    ExtrusionArrays side,
    double scale,
    double front,
    double depth,
    double smoothAngle,
  ) {
    final n = ring.length ~/ 2;
    if (n < 3) return;
    final normals = _wallNormals(ring, smoothAngle);
    var distance = 0.0;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final ax = ring[i * 2] * scale, ay = ring[i * 2 + 1] * scale;
      final bx = ring[j * 2] * scale, by = ring[j * 2 + 1] * scale;
      final length = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      if (length == 0) continue;
      final (anx, any) = normals(i, i, false);
      final (bnx, bny) = normals(j, i, true);
      final base = side.vertexCount;
      side
        ..vertex(ax, ay, -front, anx, any, 0, distance, front)
        ..vertex(bx, by, -front, bnx, bny, 0, distance + length, front)
        ..vertex(bx, by, -depth, bnx, bny, 0, distance + length, depth)
        ..vertex(ax, ay, -depth, anx, any, 0, distance, depth)
        ..triangle(base, base + 3, base + 2)
        ..triangle(base, base + 2, base + 1);
      distance += length;
    }
  }
}

/// One glyph from [TextGeometry.extrudeGlyphs]: its solid, and where it
/// stands in the text.
///
/// {@category Geometry}
final class ExtrudedGlyph {
  ExtrudedGlyph._(
    this._parts, {
    required this.index,
    required this.textOffset,
    required this.position,
    required this.advance,
    required this.bounds,
  });

  final ({
    ExtrusionArrays front,
    ExtrusionArrays bevel,
    ExtrusionArrays side,
    ExtrusionArrays back,
  })
  _parts;

  /// The solid's vertex arrays per material slot.
  @internal
  ({
    ExtrusionArrays front,
    ExtrusionArrays bevel,
    ExtrusionArrays side,
    ExtrusionArrays back,
  })
  get arrays => _parts;

  /// The glyph's place in the layout, counting every glyph from the first.
  final int index;

  /// The UTF-16 index in the layout's text where the glyph's cluster starts.
  final int textOffset;

  /// Where the glyph's origin stands in the text, in mesh units with y up.
  final Vector3 position;

  /// How far the pen moves past the glyph, in mesh units.
  final double advance;

  /// The solid's box around the glyph's origin. The front face is at z = 0.
  final Aabb3 bounds;

  // Geometry built so far, by which parts were drawn together, each with
  // the slot whose material draws it.
  final Map<String, List<(MeshGeometry, int)>> _built = {};

  /// The solid drawn with [material], or with [bevelMaterial], [sideMaterial]
  /// and [backMaterial] on those parts when given. Parts that share a
  /// material share a draw, and meshes from one glyph share its geometry.
  Mesh mesh(
    Material material, {
    Material? bevelMaterial,
    Material? sideMaterial,
    Material? backMaterial,
  }) {
    final arrays = [_parts.front, _parts.bevel, _parts.side, _parts.back];
    final materials = [
      material,
      bevelMaterial ?? material,
      sideMaterial ?? material,
      backMaterial ?? material,
    ];
    final groups = TextGeometry._groupsOf(materials);
    final built = _built[groups.join()] ??= TextGeometry._merged(
      arrays,
      groups,
    );
    return Mesh.primitives(
      primitives: [
        for (final (geometry, slot) in built)
          MeshPrimitive(geometry, materials[slot]),
      ],
    );
  }
}

/// One material slot's vertices from [TextGeometry.extrudeArrays]: per
/// vertex a position and normal (three floats) and texture coordinates
/// (two), and triangle indices.
final class ExtrusionArrays {
  ExtrusionArrays._();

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

  void _append(ExtrusionArrays other) {
    final first = vertexCount;
    positions.addAll(other.positions);
    normals.addAll(other.normals);
    uvs.addAll(other.uvs);
    for (final index in other.indices) {
      indices.add(first + index);
    }
  }

  /// The arrays as a mesh geometry.
  MeshGeometry build() => MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    normals: Float32List.fromList(normals),
    texCoords: Float32List.fromList(uvs),
    indices: indices,
  );
}
