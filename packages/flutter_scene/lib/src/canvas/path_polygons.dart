import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// The most corners [polygonsOfPath] looks for across a path before giving
/// up, since each costs a few dozen metric queries.
const int kMaxPathCorners = 256;

/// The contours of [path] as polygons, (x, y) pairs per contour, or null
/// when a contour has a curve or too many corners. When [closed] is given,
/// whether each contour closes is appended to it.
///
/// dart:ui does not expose a path's points, so they are recovered from its
/// metrics. Along a line segment the reported tangent is the segment's
/// direction, bit for bit the same at every distance, so a binary search for
/// where the tangent stops matching the segment's start finds each corner
/// exactly. A chord no shorter than the arc rules out a later segment that
/// happens to share the direction. Along a curve the tangent turns at once,
/// which shows as a vanishingly short segment, and the path is refused.
/// Consecutive segments whose directions are equal as floats merge, which
/// leaves the filled region and the stroke unchanged; collinear segments
/// whose float directions differ stay apart, as the engine strokes them.
///
/// A contour of zero length has no metrics, so it is missing here even
/// where a stroke would draw it as a dot.
// TODO(scene-canvas-dots): detect zero-length contours (path bounds past
// the recovered points catch some) so stroked dots fall back.
List<Float64List>? polygonsOfPath(ui.Path path, {List<bool>? closed}) {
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
        if (t.vector != direction) return false;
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
    closed?.add(metric.isClosed);
  }
  return contours;
}

/// The rect a single contour traces, corners in either order with
/// collinear points merged, as DlPath::IsRect finds it, or null. Recovered
/// corners carry float noise, so edges count as axis-aligned within a
/// small tolerance. Flutter's display list draws such a path as a rect.
ui.Rect? rectOfPolygons(List<Float64List> contours) {
  if (contours.length != 1) return null;
  final c = contours.single;
  if (c.length != 8) return null;
  bool near(double a, double b) =>
      (a - b).abs() <= 1e-4 * math.max(1.0, math.max(a.abs(), b.abs()));
  // Edge i runs from corner i to corner i + 1; edges alternate between
  // horizontal and vertical, starting with either.
  final firstHorizontal = near(c[1], c[3]);
  for (var i = 0; i < 4; i++) {
    final x0 = c[i * 2], y0 = c[i * 2 + 1];
    final x1 = c[(i * 2 + 2) % 8], y1 = c[(i * 2 + 3) % 8];
    final horizontal = firstHorizontal == i.isEven;
    if (horizontal
        ? !near(y0, y1) || near(x0, x1)
        : !near(x0, x1) || near(y0, y1)) {
      return null;
    }
  }
  return ui.Rect.fromLTRB(
    math.min(math.min(c[0], c[2]), math.min(c[4], c[6])),
    math.min(math.min(c[1], c[3]), math.min(c[5], c[7])),
    math.max(math.max(c[0], c[2]), math.max(c[4], c[6])),
    math.max(math.max(c[1], c[3]), math.max(c[5], c[7])),
  );
}

/// The line a single two-point contour traces, which DlPath::IsLine finds,
/// or null. Flutter's display list draws such a path as a line.
(ui.Offset, ui.Offset)? lineOfPolygons(List<Float64List> contours) {
  if (contours.length != 1 || contours.single.length != 4) return null;
  final c = contours.single;
  return (ui.Offset(c[0], c[1]), ui.Offset(c[2], c[3]));
}
