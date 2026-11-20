import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// The most corners [polygonsOfPath] looks for across a path before giving
/// up, since each costs a few dozen metric queries.
const int kMaxPathCorners = 256;

/// The contours of [path] as polygons, (x, y) pairs per contour, or null
/// when a contour has a curve or too many corners.
///
/// dart:ui does not expose a path's points, so they are recovered from its
/// metrics. Along a line segment the reported tangent is the segment's
/// direction, identical at every distance, so a binary search for where the
/// tangent stops matching the segment's start finds each corner exactly. A
/// chord no shorter than the arc rules out a later segment that happens to
/// share the direction. Along a curve the tangent turns at once, which shows
/// as a vanishingly short segment, and the path is refused. Collinear
/// corners merge, which leaves the filled region unchanged.
List<Float64List>? polygonsOfPath(ui.Path path) {
  final contours = <Float64List>[];
  var corners = 0;
  for (final metric in path.computeMetrics()) {
    final length = metric.length;
    if (length <= 0) continue;
    final points = <double>[];
    var a = 0.0;
    var tangent = metric.getTangentForOffset(0)!;
    var start = tangent.position;
    points
      ..add(start.dx)
      ..add(start.dy);
    while (a < length) {
      // The segment's direction, sampled just past its start so a start on
      // a corner reads the new segment.
      final probe = math.min(a + 1e-4, (a + length) / 2);
      final direction = metric.getTangentForOffset(probe)!.vector;
      bool onSegment(double b) {
        final t = metric.getTangentForOffset(b)!;
        if ((t.vector.dx - direction.dx).abs() > 1e-6 ||
            (t.vector.dy - direction.dy).abs() > 1e-6) {
          return false;
        }
        return (t.position - start).distance >= (b - a) * (1 - 1e-3) - 1e-4;
      }

      double corner;
      if (onSegment(length)) {
        corner = length;
      } else {
        var lo = probe;
        var hi = length;
        while (hi - lo > math.max(length * 1e-10, 1e-9)) {
          final mid = (lo + hi) / 2;
          if (onSegment(mid)) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        // The first distance past the corner reads the next segment, so
        // the corner is the boundary itself.
        corner = hi;
      }
      // A curve's tangent turns immediately.
      if (corner - a < 1e-3) return null;
      if (++corners > kMaxPathCorners) return null;
      tangent = metric.getTangentForOffset(corner)!;
      final end = tangent.position;
      points
        ..add(end.dx)
        ..add(end.dy);
      a = corner;
      start = end;
    }
    // A closed contour ends where it began.
    if (metric.isClosed && points.length >= 4) {
      final n = points.length;
      if ((points[n - 2] - points[0]).abs() < 1e-3 &&
          (points[n - 1] - points[1]).abs() < 1e-3) {
        points.length = n - 2;
      }
    }
    contours.add(Float64List.fromList(points));
  }
  return contours;
}
