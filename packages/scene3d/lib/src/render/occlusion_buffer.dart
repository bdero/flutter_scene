import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

/// A coarse depth image of a view's large occluders, drawn on the CPU each
/// frame, that answers whether a box is wholly hidden behind them.
///
/// Every answer errs toward visible. An occluder marks a cell only where it
/// covers the whole cell, with the depth of its farthest point there, and a
/// box is hidden only when every cell it touches holds an occluder nearer
/// than the box's nearest point. So a box that shows through any gap, however
/// thin, is never called hidden.
final class OcclusionBuffer {
  /// Creates a buffer of [width] by [height] cells.
  OcclusionBuffer({this.width = 128, this.height = 72})
    : _cells = Float32List(width * height);

  /// Cells across and down.
  final int width, height;

  // The reciprocal view depth (1 / clip w) of the nearest occluder covering
  // each cell, at its farthest point in the cell. Zero where none does.
  final Float32List _cells;

  final Float64List _viewProjection = Float64List(16);
  int _covered = 0;

  /// The view-projection the buffer was last drawn for.
  Float64List get viewProjection => _viewProjection;

  /// The share of cells an occluder covers.
  double get coverage => _covered / _cells.length;

  /// Whether nothing was drawn, so nothing is hidden.
  bool get isEmpty => _covered == 0;

  /// Clears the buffer for a view with [viewProjection].
  void begin(Matrix4 viewProjection) {
    _viewProjection.setAll(0, viewProjection.storage);
    _cells.fillRange(0, _cells.length, 0.0);
    _covered = 0;
  }

  // Polygon scratch: clip-space x, y, w for up to the corners of a quad, cut
  // by the near plane.
  static final Float64List _clip = Float64List(3 * 8);
  static final Float64List _cut = Float64List(3 * 8);
  // Screen x, y and reciprocal w of each corner, in cells.
  static final Float64List _sx = Float64List(8);
  static final Float64List _sy = Float64List(8);
  static final Float64List _sq = Float64List(8);

  // What clip w a point must exceed to be drawn. Nearer points are cut off,
  // which only shrinks an occluder.
  static const double _nearW = 1e-3;
  static const double _farther = 1.0 - 1e-6;

  /// Turns occlusion culling off everywhere, for comparing against drawing
  /// what the frustum keeps.
  static bool enabled = true;

  /// Items the last view's color pass left out because occluders hid them.
  static int lastCulled = 0;

  // The four side planes of the frustum the buffer was drawn for, a unit
  // normal and a constant each.
  final Float64List _sides = Float64List(16);

  /// Notes the [frustum] the buffer serves, so a pass culling for another
  /// view (a shadow map, a reflection) does not use it.
  void serve(Frustum frustum) {
    _loadSide(_sides, 0, frustum.plane0);
    _loadSide(_sides, 4, frustum.plane1);
    _loadSide(_sides, 8, frustum.plane2);
    _loadSide(_sides, 12, frustum.plane3);
  }

  static final Float64List _asked = Float64List(16);

  /// Whether [frustum] looks out of the view this buffer was drawn for.
  /// Its near and far planes may differ, and it may be nudged by a pixel's
  /// worth of jitter.
  bool serves(Frustum frustum) {
    _loadSide(_asked, 0, frustum.plane0);
    _loadSide(_asked, 4, frustum.plane1);
    _loadSide(_asked, 8, frustum.plane2);
    _loadSide(_asked, 12, frustum.plane3);
    for (var i = 0; i < 16; i += 4) {
      for (var k = 0; k < 3; k++) {
        if ((_asked[i + k] - _sides[i + k]).abs() > 2e-3) return false;
      }
      final scale = 1.0 + _sides[i + 3].abs();
      if ((_asked[i + 3] - _sides[i + 3]).abs() > 2e-3 * scale) return false;
    }
    return true;
  }

  static void _loadSide(Float64List out, int offset, Plane plane) {
    final n = plane.normal;
    final length = n.length;
    final scale = length > 0 ? 1.0 / length : 0.0;
    out[offset] = n.x * scale;
    out[offset + 1] = n.y * scale;
    out[offset + 2] = n.z * scale;
    out[offset + 3] = plane.constant * scale;
  }

  /// Draws a flat convex polygon as an occluder. [positions] holds its
  /// [count] corners (three or four) as world-space x, y, z from float
  /// [offset], in either winding.
  void addPolygon(Float32List positions, int offset, int count) {
    assert(count == 3 || count == 4);
    final m = _viewProjection;
    for (var i = 0; i < count; i++) {
      final x = positions[offset + i * 3];
      final y = positions[offset + i * 3 + 1];
      final z = positions[offset + i * 3 + 2];
      _clip[i * 3] = m[0] * x + m[4] * y + m[8] * z + m[12];
      _clip[i * 3 + 1] = m[1] * x + m[5] * y + m[9] * z + m[13];
      _clip[i * 3 + 2] = m[3] * x + m[7] * y + m[11] * z + m[15];
    }
    // Cut away what is behind the eye, which leaves a convex polygon.
    var n = 0;
    for (var i = 0; i < count; i++) {
      final j = (i + 1) % count;
      final wi = _clip[i * 3 + 2], wj = _clip[j * 3 + 2];
      final inside = wi > _nearW;
      if (inside) {
        _cut[n * 3] = _clip[i * 3];
        _cut[n * 3 + 1] = _clip[i * 3 + 1];
        _cut[n * 3 + 2] = wi;
        n++;
      }
      if (inside != (wj > _nearW)) {
        final t = (_nearW - wi) / (wj - wi);
        _cut[n * 3] = _clip[i * 3] + (_clip[j * 3] - _clip[i * 3]) * t;
        _cut[n * 3 + 1] =
            _clip[i * 3 + 1] + (_clip[j * 3 + 1] - _clip[i * 3 + 1]) * t;
        _cut[n * 3 + 2] = _nearW;
        n++;
      }
    }
    if (n < 3) return;

    var minY = double.infinity, maxY = -double.infinity;
    for (var i = 0; i < n; i++) {
      final q = 1.0 / _cut[i * 3 + 2];
      // Cell coordinates, y down.
      final sx = (_cut[i * 3] * q * 0.5 + 0.5) * width;
      final sy = (0.5 - _cut[i * 3 + 1] * q * 0.5) * height;
      _sx[i] = sx;
      _sy[i] = sy;
      _sq[i] = q;
      if (sy < minY) minY = sy;
      if (sy > maxY) maxY = sy;
    }
    // Reciprocal depth is affine on screen, q = a x + b y + c. Solve it from
    // the widest corner triple.
    final x0 = _sx[0], y0 = _sy[0], q0 = _sq[0];
    var a = 0.0, b = 0.0, best = 0.0;
    for (var i = 1; i + 1 < n; i++) {
      final ux = _sx[i] - x0, uy = _sy[i] - y0;
      final vx = _sx[i + 1] - x0, vy = _sy[i + 1] - y0;
      final det = ux * vy - uy * vx;
      if (det.abs() <= best) continue;
      best = det.abs();
      final uq = _sq[i] - q0, vq = _sq[i + 1] - q0;
      a = (uq * vy - uy * vq) / det;
      b = (ux * vq - uq * vx) / det;
    }
    // Edge on, it covers no cell.
    if (best < 1e-9) return;
    final c = q0 - a * x0 - b * y0;
    // The farthest point of a cell is where q is least, half a cell from its
    // middle against the gradient.
    final slack = (a.abs() + b.abs()) * 0.5;

    final firstRow = minY.ceil().clamp(0, height);
    final lastRow = maxY.floor().clamp(0, height);
    for (var row = firstRow; row < lastRow; row++) {
      // A cell is covered when the polygon covers its top and bottom edges,
      // since the polygon is convex.
      final top = row.toDouble(), bottom = row + 1.0;
      var left = -double.infinity, right = double.infinity;
      var spans = true;
      for (var pass = 0; pass < 2 && spans; pass++) {
        final y = pass == 0 ? top : bottom;
        var lo = double.infinity, hi = -double.infinity;
        for (var i = 0; i < n; i++) {
          final j = (i + 1) % n;
          final ya = _sy[i], yb = _sy[j];
          if ((ya <= y) == (yb <= y)) {
            // A corner exactly on the line still bounds the span.
            if (ya == y) {
              if (_sx[i] < lo) lo = _sx[i];
              if (_sx[i] > hi) hi = _sx[i];
            }
            continue;
          }
          final x = _sx[i] + (_sx[j] - _sx[i]) * (y - ya) / (yb - ya);
          if (x < lo) lo = x;
          if (x > hi) hi = x;
        }
        if (lo > hi) {
          spans = false;
        } else {
          if (lo > left) left = lo;
          if (hi < right) right = hi;
        }
      }
      if (!spans) continue;
      final firstCell = left.ceil().clamp(0, width);
      final lastCell = right.floor().clamp(0, width);
      final base = row * width;
      final rowQ = b * (row + 0.5) + c - slack;
      for (var cell = firstCell; cell < lastCell; cell++) {
        // A hair farther than computed, so storing it as a float cannot
        // bring the occluder nearer.
        final q = (a * (cell + 0.5) + rowQ) * _farther;
        if (q <= 0) continue;
        final index = base + cell;
        final held = _cells[index];
        if (q > held) {
          if (held == 0.0) _covered++;
          _cells[index] = q;
        }
      }
    }
  }

  /// Whether the box from (`minX`, `minY`, `minZ`) to (`maxX`, `maxY`,
  /// `maxZ`) is wholly behind the occluders. False whenever that is not
  /// certain: the box reaches the eye's plane, leaves the image, or touches
  /// a cell no occluder covers.
  bool hides(
    double minX,
    double minY,
    double minZ,
    double maxX,
    double maxY,
    double maxZ,
  ) {
    if (_covered == 0) return false;
    final m = _viewProjection;
    var left = double.infinity, right = -double.infinity;
    var top = double.infinity, bottom = -double.infinity;
    var nearest = 0.0;
    for (var corner = 0; corner < 8; corner++) {
      final x = corner & 1 == 0 ? minX : maxX;
      final y = corner & 2 == 0 ? minY : maxY;
      final z = corner & 4 == 0 ? minZ : maxZ;
      final w = m[3] * x + m[7] * y + m[11] * z + m[15];
      // At or behind the eye's plane, so it may fill the view.
      if (w <= _nearW) return false;
      final q = 1.0 / w;
      final sx =
          ((m[0] * x + m[4] * y + m[8] * z + m[12]) * q * 0.5 + 0.5) * width;
      final sy =
          (0.5 - (m[1] * x + m[5] * y + m[9] * z + m[13]) * q * 0.5) * height;
      if (sx < left) left = sx;
      if (sx > right) right = sx;
      if (sy < top) top = sy;
      if (sy > bottom) bottom = sy;
      if (q > nearest) nearest = q;
    }
    // All of it off the image is the frustum test's to drop, not this one's.
    if (right <= 0 || bottom <= 0 || left >= width || top >= height) {
      return false;
    }
    // Only what is on the image can show, so the cells to check are the ones
    // the box touches there, with a cell of margin.
    final firstCell = (left.floor() - 1).clamp(0, width - 1);
    final lastCell = (right.floor() + 1).clamp(0, width - 1);
    final firstRow = (top.floor() - 1).clamp(0, height - 1);
    final lastRow = (bottom.floor() + 1).clamp(0, height - 1);
    final cells = _cells;
    for (var row = firstRow; row <= lastRow; row++) {
      final base = row * width;
      for (var cell = firstCell; cell <= lastCell; cell++) {
        // Hidden only where the occluder's farthest point is still nearer.
        if (cells[base + cell] <= nearest) return false;
      }
    }
    return true;
  }
}
