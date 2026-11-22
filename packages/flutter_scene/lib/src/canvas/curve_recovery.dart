import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// The kinds of segment in a recovered contour, as the engine's path
/// segment receivers see them.
enum PathVerb { line, quad, conic, cubic }

/// A curve recovered from a path's metrics.
final class RecoveredCurve {
  RecoveredCurve(this.verb, this.points, this.weight, this.end);

  /// A quad, conic or cubic.
  final PathVerb verb;

  /// The (x, y) pairs after the curve's start, its control points and
  /// then its end point.
  final Float64List points;

  /// The conic weight, 1 for other curves.
  final double weight;

  /// The distance along the contour where the curve ends.
  final double end;
}

/// Recovers the curve starting [start] along [metric] at (sx, sy), or null.
///
/// dart:ui exposes no path points, so this works from the metric alone.
/// Within one curve the metric is exact, its positions on the curve and
/// its tangents along it. A first pass fits a cubic, or a conic for arcs, to
/// samples of ever shorter spans until one fits, which finds where the
/// curve ends to within a percent or so (a smooth join to the next curve
/// fits for a while, so its exact place is not visible to geometry). A
/// second pass then fits the curve to Skia's measurement of it. The metric
/// splits each curve in halves of its parameter until the pieces are flat
/// within half a unit, and maps distance to the parameter linearly within
/// a piece. Simulating that pins the control points to the samples' float
/// precision and gives the curve's length, so its end lands within about a
/// millionth of the contour. [exactStart] says [start] is an exact segment
/// boundary; a start predicted by the previous curve is refined with the
/// rest. [unit] is the path's coordinate magnitude, which sets the float
/// noise the fits must reach.
///
/// When only the first pass fits, its curve is returned; it lies on the
/// path to within the noise but its subdivision can differ from the
/// engine's.
// TODO(scene-canvas-curves): this depends on Skia's SkContourMeasure, which
// backs PathMetrics on every platform today; a different metric would
// leave only the first pass.
RecoveredCurve? recoverCurve(
  ui.PathMetric metric,
  double start,
  double sx,
  double sy, {
  required bool exactStart,
  required double unit,
}) {
  final length = metric.length;
  final tolerance = unit * 5e-7;
  // Sample just inside the curve, so a start predicted a little early does
  // not read the previous segment.
  final s1 = _f32(start + math.max(length * 1e-5, _ulp(start) * 4));
  if (s1 >= length) return null;

  // The first pass finds the longest span from s1 that one curve fits.
  _Span? best;
  final whole = _Span(metric, s1, length, tolerance);
  if (whole.fits) {
    best = whole;
  } else {
    var lo = s1, hi = length;
    while (hi - lo > (hi - s1) * 1e-2) {
      final mid = _f32((lo + hi) / 2);
      if (mid <= lo || mid >= hi) break;
      final span = _Span(metric, s1, mid, tolerance);
      if (span.fits) {
        lo = mid;
        best = span;
      } else {
        hi = mid;
      }
    }
  }
  if (best == null) return null;

  // The second pass fits Skia's measurement over most of the span, which
  // may overshoot the curve's end slightly, shrinking the window when the
  // samples run past it.
  // A span reaching the contour's end is tried whole first, since its end
  // pins the curve. A conic sweeping past a quarter turn spans several of
  // Skia's quarter arcs (it splits arcs at quadrants), so its first window
  // stays within the first.
  final sweep = best.isConic ? 2 * math.acos(best.conic[0].clamp(0.0, 1.0)) : 0;
  final kind = best.isConic ? PathVerb.conic : PathVerb.cubic;
  for (final fraction in [
    if (best.end >= length) 1.0,
    if (sweep > math.pi / 2 * 1.05) 0.6 * math.pi / 2 / sweep,
    0.95,
    0.8,
    0.6,
    0.45,
    0.3,
    0.2,
    0.12,
    0.07,
  ]) {
    final windowEnd = _f32(start + (best.end - start) * fraction);
    if (windowEnd <= s1) continue;
    // The span's fit seeds the curve well when the span holds one curve.
    // When it holds several, smaller windows reseed with their own fit, a
    // piece of the curve, extended along itself.
    final reseed = fraction < 0.95;
    final seed = reseed ? _Span(metric, s1, windowEnd, tolerance) : best;
    if (!seed.fits) continue;
    final curve = _fitMeasured(
      metric,
      seed,
      seed.isConic ? PathVerb.conic : PathVerb.cubic,
      start,
      sx,
      sy,
      s1,
      windowEnd,
      extend: reseed,
      exactStart: exactStart,
      tolerance: tolerance,
      unit: unit,
    );
    if (curve != null) return curve;
  }
  // A short arc can pass for a cubic in the first pass, and the reverse.
  if (best.hasConic || kind == PathVerb.conic) {
    final curve = _fitMeasured(
      metric,
      best,
      kind == PathVerb.conic ? PathVerb.cubic : PathVerb.conic,
      start,
      sx,
      sy,
      s1,
      _f32(start + (best.end - start) * 0.95),
      extend: true,
      exactStart: exactStart,
      tolerance: tolerance,
      unit: unit,
    );
    if (curve != null) return curve;
  }
  return best.curve();
}

double _f32(double v) => (_f32Scratch..[0] = v)[0];
final Float32List _f32Scratch = Float32List(1);

// The spacing of floats near [v].
double _ulp(double v) {
  final f = _f32(v.abs());
  if (f == 0) return 1e-45;
  final bits = Int32List.sublistView(_f32Scratch..[0] = f);
  bits[0] += 1;
  return _f32Scratch[0] - f;
}

// Sample positions, as fractions of a span.
const List<double> _fractions = [0.08, 0.2, 0.35, 0.5, 0.65, 0.8, 0.92, 0.98];

// A span of the contour with a free-parameter fit of a cubic, and of a
// conic when its end tangents meet ahead of it.
final class _Span {
  _Span(ui.PathMetric metric, this.start, this.end, this._tolerance) {
    final a = metric.getTangentForOffset(start)!;
    final b = metric.getTangentForOffset(end)!;
    p0x = a.position.dx;
    p0y = a.position.dy;
    t0x = a.vector.dx;
    t0y = a.vector.dy;
    p3x = b.position.dx;
    p3y = b.position.dy;
    t3x = b.vector.dx;
    t3y = b.vector.dy;
    for (var i = 0; i < _fractions.length; i++) {
      final q = metric
          .getTangentForOffset(start + (end - start) * _fractions[i])!
          .position;
      qx[i] = q.dx;
      qy[i] = q.dy;
    }
    final chord = math.sqrt(
      (p3x - p0x) * (p3x - p0x) + (p3y - p0y) * (p3y - p0y),
    );
    // A cubic with P1 along the start tangent and P2 back along the end
    // tangent; any piece of a cubic has that form.
    cubic[0] = chord / 3;
    cubic[1] = chord / 3;
    // A conic's control point is where its end tangents meet.
    final det = t0x * t3y - t0y * t3x;
    if (det.abs() >= 1e-9) {
      final dx = p3x - p0x, dy = p3y - p0y;
      final alpha = (dx * t3y - dy * t3x) / det;
      final gamma = (t0x * dy - t0y * dx) / det;
      if (alpha > 0 && gamma > 0) {
        hasConic = true;
        cx = p0x + alpha * t0x;
        cy = p0y + alpha * t0y;
        final cosine = (t0x * t3x + t0y * t3y).clamp(-1.0, 1.0);
        // A circular arc's weight, the cosine of half its sweep.
        conic[0] = math.cos(math.acos(cosine) / 2);
      }
    }
    cubicResidual = _fitFree(cubic, 2, _evalCubicModel);
    if (cubicResidual <= _tolerance) {
      fits = true;
      return;
    }
    if (!hasConic) return;
    conicResidual = _fitFree(conic, 1, _evalConicModel);
    fits = conicResidual <= _tolerance;
  }

  final double start, end;
  final double _tolerance;
  late final double p0x, p0y, t0x, t0y, p3x, p3y, t3x, t3y;
  bool hasConic = false;
  double cx = 0, cy = 0;
  final Float64List qx = Float64List(_fractions.length);
  final Float64List qy = Float64List(_fractions.length);
  final Float64List cubic = Float64List(2);
  final Float64List conic = Float64List(1);
  double cubicResidual = double.infinity;
  double conicResidual = double.infinity;
  bool fits = false;

  bool get isConic => conicResidual < cubicResidual;

  // The fitted cubic's points after its start.
  Float64List get cubicPoints => Float64List.fromList([
    p0x + cubic[0] * t0x,
    p0y + cubic[0] * t0y,
    p3x - cubic[1] * t3x,
    p3y - cubic[1] * t3y,
    p3x,
    p3y,
  ]);

  // Whether the fitted cubic is a quad raised to a cubic, within
  // [tolerance].
  bool raisesQuad(double tolerance) {
    final c = cubicPoints;
    final q1x = p0x + (c[0] - p0x) * 1.5, q1y = p0y + (c[1] - p0y) * 1.5;
    final q2x = p3x + (c[2] - p3x) * 1.5, q2y = p3y + (c[3] - p3y) * 1.5;
    return (q1x - q2x).abs() <= tolerance && (q1y - q2y).abs() <= tolerance;
  }

  // The fitted curve, as a fallback when Skia's measurement cannot be
  // matched. It starts at the span's start rather than the curve's.
  RecoveredCurve curve() => isConic
      ? RecoveredCurve(
          PathVerb.conic,
          Float64List.fromList([cx, cy, p3x, p3y]),
          conic[0],
          end,
        )
      : RecoveredCurve(PathVerb.cubic, cubicPoints, 1, end);

  // Position, derivative in t, and derivatives in the shape parameters, of
  // the cubic model at t.
  void _evalCubicModel(Float64List p, double t, Float64List out) {
    final a = p[0], b = p[1];
    final c = _cubicScratch
      ..[0] = p0x
      ..[1] = p0y
      ..[2] = p0x + a * t0x
      ..[3] = p0y + a * t0y
      ..[4] = p3x - b * t3x
      ..[5] = p3y - b * t3y
      ..[6] = p3x
      ..[7] = p3y;
    _cubicAt(c, t, out);
    final u = 1 - t;
    final b1 = 3 * u * u * t, b2 = 3 * u * t * t;
    out[4] = b1 * t0x;
    out[5] = b1 * t0y;
    out[6] = -b2 * t3x;
    out[7] = -b2 * t3y;
  }

  void _evalConicModel(Float64List p, double t, Float64List out) {
    final w = p[0];
    final u = 1 - t;
    final b0 = u * u, b1 = 2 * u * t, b2 = t * t;
    final den = b0 + w * b1 + b2;
    final x = (b0 * p0x + w * b1 * cx + b2 * p3x) / den;
    final y = (b0 * p0y + w * b1 * cy + b2 * p3y) / den;
    // d/dt of the numerator and denominator.
    final db0 = -2 * u, db1 = 2 - 4 * t, db2 = 2 * t;
    final dden = db0 + w * db1 + db2;
    out[0] = x;
    out[1] = y;
    out[2] = (db0 * p0x + w * db1 * cx + db2 * p3x - x * dden) / den;
    out[3] = (db0 * p0y + w * db1 * cy + db2 * p3y - y * dden) / den;
    out[4] = b1 * (cx - x) / den;
    out[5] = b1 * (cy - y) / den;
  }

  // Fits the shape parameters [p] (one or two) and a parameter per sample
  // by damped Gauss-Newton, returning the largest distance from a sample to
  // the fitted curve.
  double _fitFree(
    Float64List p,
    int np,
    void Function(Float64List p, double t, Float64List out) eval,
  ) {
    final initial = Float64List.fromList(p);
    final residual = _fitFreeFrom(p, np, eval, nearest: true);
    if (residual <= _tolerance) return residual;
    // The nearest points on a poor first guess can land on the wrong part
    // of a looping curve; start again from the samples' share of the span.
    final retry = Float64List.fromList(initial);
    final second = _fitFreeFrom(retry, np, eval, nearest: false);
    if (second >= residual) return residual;
    p.setAll(0, retry);
    return second;
  }

  double _fitFreeFrom(
    Float64List p,
    int np,
    void Function(Float64List p, double t, Float64List out) eval, {
    required bool nearest,
  }) {
    final n = _fractions.length;
    final t = Float64List(n);
    final out = Float64List(8);
    if (nearest) {
      // Each sample starts at the nearest of a few points on the first
      // guess, past the previous sample's, since samples run along it.
      var from = 0;
      for (var i = 0; i < n; i++) {
        var bestD = double.infinity;
        for (var g = from; g <= 32; g++) {
          eval(p, g / 32, out);
          final dx = out[0] - qx[i], dy = out[1] - qy[i];
          final d = dx * dx + dy * dy;
          if (d < bestD) {
            bestD = d;
            t[i] = g / 32;
            from = g;
          }
        }
      }
    } else {
      t.setAll(0, _fractions);
    }
    double cost(Float64List pp, Float64List tt) {
      var sum = 0.0;
      for (var i = 0; i < n; i++) {
        eval(pp, tt[i], out);
        final dx = out[0] - qx[i], dy = out[1] - qy[i];
        sum += dx * dx + dy * dy;
      }
      return sum;
    }

    final hpt = Float64List(n * 2), htt = Float64List(n), gt = Float64List(n);
    final nextP = Float64List(np), nextT = Float64List(n);
    var current = cost(p, t);
    var lambda = 1e-6;
    for (var iter = 0; iter < 60 && current > 0; iter++) {
      double h00 = 0, h01 = 0, h11 = 0, g0 = 0, g1 = 0;
      for (var i = 0; i < n; i++) {
        eval(p, t[i], out);
        final rx = out[0] - qx[i], ry = out[1] - qy[i];
        final dx = out[2], dy = out[3];
        final j0x = out[4], j0y = out[5];
        final j1x = np > 1 ? out[6] : 0.0, j1y = np > 1 ? out[7] : 0.0;
        h00 += j0x * j0x + j0y * j0y;
        h01 += j0x * j1x + j0y * j1y;
        h11 += j1x * j1x + j1y * j1y;
        g0 += j0x * rx + j0y * ry;
        g1 += j1x * rx + j1y * ry;
        hpt[i * 2] = j0x * dx + j0y * dy;
        hpt[i * 2 + 1] = j1x * dx + j1y * dy;
        htt[i] = dx * dx + dy * dy;
        gt[i] = dx * rx + dy * ry;
      }
      var accepted = false;
      for (var attempt = 0; attempt < 12; attempt++) {
        // Eliminate the per-sample parameters (a Schur complement).
        var s00 = h00 * (1 + lambda) + 1e-300, s01 = h01;
        var s11 = np > 1 ? h11 * (1 + lambda) + 1e-300 : 1.0;
        var r0 = g0, r1 = np > 1 ? g1 : 0.0;
        for (var i = 0; i < n; i++) {
          final h = htt[i] * (1 + lambda) + 1e-300;
          final a0 = hpt[i * 2], a1 = np > 1 ? hpt[i * 2 + 1] : 0.0;
          s00 -= a0 * a0 / h;
          s01 -= a0 * a1 / h;
          s11 -= a1 * a1 / h;
          r0 -= a0 * gt[i] / h;
          r1 -= a1 * gt[i] / h;
        }
        double d0, d1;
        if (np > 1) {
          final det = s00 * s11 - s01 * s01;
          if (det == 0 || !det.isFinite) return double.infinity;
          d0 = -(r0 * s11 - r1 * s01) / det;
          d1 = -(s00 * r1 - s01 * r0) / det;
        } else {
          d0 = -r0 / s00;
          d1 = 0;
        }
        nextP[0] = p[0] + d0;
        if (np > 1) nextP[1] = p[1] + d1;
        for (var i = 0; i < n; i++) {
          final h = htt[i] * (1 + lambda) + 1e-300;
          final a0 = hpt[i * 2], a1 = np > 1 ? hpt[i * 2 + 1] : 0.0;
          nextT[i] = (t[i] - (gt[i] + a0 * d0 + a1 * d1) / h).clamp(0.0, 1.0);
        }
        final next = cost(nextP, nextT);
        if (next.isFinite && next <= current) {
          for (var k = 0; k < np; k++) {
            p[k] = nextP[k];
          }
          t.setAll(0, nextT);
          accepted = current - next > current * 1e-12;
          current = next;
          lambda = math.max(lambda / 10, 1e-12);
          break;
        }
        lambda *= 10;
      }
      if (!accepted) break;
    }
    var residual = 0.0;
    for (var i = 0; i < n; i++) {
      eval(p, t[i], out);
      final dx = out[0] - qx[i], dy = out[1] - qy[i];
      residual = math.max(residual, math.sqrt(dx * dx + dy * dy));
    }
    return residual;
  }
}

final Float64List _cubicScratch = Float64List(8);

// Position and derivative of the cubic [c] (four points) at t.
void _cubicAt(Float64List c, double t, Float64List out) {
  final u = 1 - t;
  final b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t;
  out[0] = b0 * c[0] + b1 * c[2] + b2 * c[4] + b3 * c[6];
  out[1] = b0 * c[1] + b1 * c[3] + b2 * c[5] + b3 * c[7];
  final d0 = 3 * u * u, d1 = 6 * u * t, d2 = 3 * t * t;
  out[2] = d0 * (c[2] - c[0]) + d1 * (c[4] - c[2]) + d2 * (c[6] - c[4]);
  out[3] = d0 * (c[3] - c[1]) + d1 * (c[5] - c[3]) + d2 * (c[7] - c[5]);
}

// The second pass over the window ending [windowEnd]. Its parameters are
// the curve's points after its start (and a conic's weight), plus a shift
// of its start distance when that start was predicted.
RecoveredCurve? _fitMeasured(
  ui.PathMetric metric,
  _Span span,
  PathVerb kind,
  double start,
  double sx,
  double sy,
  double sampleStart,
  double windowEnd, {
  required bool extend,
  required bool exactStart,
  required double tolerance,
  required double unit,
}) {
  if (kind == PathVerb.conic && !span.hasConic) return null;
  const samples = 32;
  final ds = Float64List(samples);
  // Per sample its position and unit tangent.
  final qs = Float64List(samples * 4);
  final total = metric.length;
  void sample(double to) {
    for (var i = 0; i < samples; i++) {
      // Clustered toward both ends, where Skia's last pieces are short of
      // samples otherwise. The metric takes distances as floats.
      final f = (1 - math.cos(math.pi * (i + 1) / samples)) / 2;
      final d = _f32(sampleStart + (to - sampleStart) * f);
      final q = metric.getTangentForOffset(d)!;
      ds[i] = d - start;
      qs[i * 4] = q.position.dx;
      qs[i * 4 + 1] = q.position.dy;
      qs[i * 4 + 2] = q.vector.dx;
      qs[i * 4 + 3] = q.vector.dy;
    }
  }

  // Fits [model] from [p], refitting with samples reaching nearly to its
  // predicted end, where the window may have stopped short. Returns where
  // the curve ends, or null when it does not fit.
  double? fit(_Measured model, Float64List p) {
    if (model.fit(p, ds, qs, unit, tolerance) > tolerance) return null;
    var end = start + p[model.shiftIndex] + model.length(p);
    if (end > windowEnd && windowEnd < total) {
      // A curve predicted to end at the contour's end samples it exactly.
      sample(
        end >= total * (1 - 1e-4)
            ? total
            : math.min(start + (end - start) * 0.9999, total),
      );
      if (model.fit(p, ds, qs, unit, tolerance) > tolerance) return null;
      end = start + p[model.shiftIndex] + model.length(p);
    }
    if (end > total + total * 1e-5 || end <= sampleStart) return null;
    return (end - total).abs() <= total * 1e-5 ? total : end;
  }

  sample(windowEnd);
  // A quad raised to a cubic has the same shape, so a cubic whose control
  // points raise a quad tries the quad first, since Skia splits the two
  // differently unless they happen to split alike.
  final kinds = [
    if (kind == PathVerb.cubic && span.raisesQuad(unit * 3e-3)) PathVerb.quad,
    kind,
  ];
  for (final k in kinds) {
    final model = _Measured(k, sx, sy);
    final p = model.guess(span, exactStart);
    if (extend) model.extend(p, ds, qs, unit);
    final end = fit(model, p);
    if (end == null) continue;
    if (k == PathVerb.cubic) {
      // A cubic that raises a quad measures as one only where Skia splits
      // the two alike; report the quad, the likelier source.
      final q1x = sx + (p[0] - sx) * 1.5, q1y = sy + (p[1] - sy) * 1.5;
      final q2x = p[4] + (p[2] - p[4]) * 1.5;
      final q2y = p[5] + (p[3] - p[5]) * 1.5;
      if ((q1x - q2x).abs() <= tolerance * 20 &&
          (q1y - q2y).abs() <= tolerance * 20) {
        return RecoveredCurve(
          PathVerb.quad,
          Float64List.fromList([(q1x + q2x) / 2, (q1y + q2y) / 2, p[4], p[5]]),
          1,
          end,
        );
      }
    }
    return model.curve(p, end);
  }
  return null;
}

// Skia's measurement of one curve (SkContourMeasure). The curve's parameter
// range is split in halves while a piece is more than half a unit from flat,
// to a depth of eight, and distance along each piece is its chord, mapped
// linearly to the piece's parameter range.
final class _Measured {
  _Measured(this.kind, this.sx, this.sy);

  final PathVerb kind;
  final double sx, sy;

  int get pointParams => kind == PathVerb.cubic ? 6 : 4;
  int get shapeParams => pointParams + (kind == PathVerb.conic ? 1 : 0);
  int get shiftIndex => shapeParams;

  // Leaf end distances and parameters, rebuilt per evaluation.
  final List<double> _leafD = [];
  final List<double> _leafT = [];
  final Float64List _c = Float64List(8);
  double _w = 1;
  static final List<Float64List> _lefts = [
    for (var i = 0; i < 8; i++) Float64List(8),
  ];
  static final List<Float64List> _rights = [
    for (var i = 0; i < 8; i++) Float64List(8),
  ];
  final Float64List _atScratch = Float64List(4);
  final Float64List _conicScratch = Float64List(2);

  Float64List guess(_Span span, bool exactStart) {
    final p = Float64List(shapeParams + 1);
    switch (kind) {
      case PathVerb.cubic:
        p.setRange(0, 6, span.cubicPoints);
      case PathVerb.conic:
        p
          ..[0] = span.cx
          ..[1] = span.cy
          ..[2] = span.p3x
          ..[3] = span.p3y
          ..[4] = span.conic[0];
      case PathVerb.quad:
        // The control point of a quad raised to the cubic.
        final c = span.cubicPoints;
        p[0] = sx + (c[0] - sx) * 1.5;
        p[1] = sy + (c[1] - sy) * 1.5;
        p[2] = c[4];
        p[3] = c[5];
      case PathVerb.line:
        break;
    }
    this.exactStart = exactStart;
    return p;
  }

  bool exactStart = true;

  void _load(Float64List p) {
    _c[0] = sx;
    _c[1] = sy;
    for (var i = 0; i < pointParams; i++) {
      _c[i + 2] = p[i];
    }
    _w = kind == PathVerb.conic ? p[4] : 1;
    _leafD.clear();
    _leafT.clear();
    var distance = 0.0;
    void leaf(double x0, double y0, double x1, double y1, int maxt) {
      final d = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
      if (d <= 0) return;
      distance += d;
      _leafD.add(distance);
      _leafT.add(_tValue(maxt));
    }

    switch (kind) {
      case PathVerb.cubic:
        // Each depth's halves, reused across evaluations.
        void cubic(Float64List q, int mint, int maxt, int depth) {
          if (depth < 8 && ((maxt - mint) >> 10) != 0 && _cubicCurvy(q)) {
            final halft = (mint + maxt) >> 1;
            final left = _lefts[depth], right = _rights[depth];
            _chopCubicHalf(q, left, right);
            cubic(left, mint, halft, depth + 1);
            cubic(right, halft, maxt, depth + 1);
          } else {
            leaf(q[0], q[1], q[6], q[7], maxt);
          }
        }
        cubic(_c, 0, _kMaxT, 0);
      case PathVerb.quad:
        void quad(Float64List q, int mint, int maxt, int depth) {
          if (depth < 8 && ((maxt - mint) >> 10) != 0 && _quadCurvy(q)) {
            final halft = (mint + maxt) >> 1;
            final left = _lefts[depth], right = _rights[depth];
            _chopQuadHalf(q, left, right);
            quad(left, mint, halft, depth + 1);
            quad(right, halft, maxt, depth + 1);
          } else {
            leaf(q[0], q[1], q[4], q[5], maxt);
          }
        }
        quad(_c, 0, _kMaxT, 0);
      case PathVerb.conic:
        final at = _conicScratch;
        void conic(
          int mint,
          double minX,
          double minY,
          int maxt,
          double maxX,
          double maxY,
          int depth,
        ) {
          final halft = (mint + maxt) >> 1;
          _conicAt(_c, _w, _tValue(halft), at);
          final hx = at[0], hy = at[1];
          final mx = (minX + maxX) / 2, my = (minY + maxY) / 2;
          final curvy = math.max((hx - mx).abs(), (hy - my).abs()) > 0.5;
          if (depth < 8 && ((maxt - mint) >> 10) != 0 && curvy) {
            conic(mint, minX, minY, halft, hx, hy, depth + 1);
            conic(halft, hx, hy, maxt, maxX, maxY, depth + 1);
          } else {
            leaf(minX, minY, maxX, maxY, maxt);
          }
        }
        conic(0, _c[0], _c[1], _kMaxT, _c[4], _c[5], 0);
      case PathVerb.line:
        break;
    }
  }

  double length(Float64List p) {
    _load(p);
    return _leafD.isEmpty ? 0 : _leafD.last;
  }

  // The position at distance d from the curve's start, extending the end
  // pieces linearly past either end.
  // Samples come in increasing distance, so the leaf search resumes from
  // the last one found.
  int _leaf = 0;

  void _at(double d, Float64List out) {
    final n = _leafD.length;
    var k = _leaf < n && (_leaf == 0 || _leafD[_leaf - 1] < d) ? _leaf : 0;
    while (k < n - 1 && _leafD[k] < d) {
      k++;
    }
    _leaf = k;
    final d0 = k == 0 ? 0.0 : _leafD[k - 1];
    final t0 = k == 0 ? 0.0 : _leafT[k - 1];
    final t = t0 + (_leafT[k] - t0) * (d - d0) / (_leafD[k] - d0);
    switch (kind) {
      case PathVerb.cubic:
        _cubicAt(_c, t, out);
      case PathVerb.quad:
        final u = 1 - t;
        out[0] = u * u * _c[0] + 2 * u * t * _c[2] + t * t * _c[4];
        out[1] = u * u * _c[1] + 2 * u * t * _c[3] + t * t * _c[5];
        out[2] = 2 * (u * (_c[2] - _c[0]) + t * (_c[4] - _c[2]));
        out[3] = 2 * (u * (_c[3] - _c[1]) + t * (_c[5] - _c[3]));
      case PathVerb.conic:
        _conicAt(_c, _w, t, out);
      case PathVerb.line:
        break;
    }
  }

  double _residuals(
    Float64List p,
    Float64List ds,
    Float64List qs,
    Float64List r,
  ) {
    _load(p);
    if (_leafD.isEmpty) return double.infinity;
    final shift = exactStart ? 0.0 : p[shiftIndex];
    final at = _atScratch;
    _leaf = 0;
    var worst = 0.0;
    for (var i = 0; i < ds.length; i++) {
      _at(ds[i] - shift, at);
      final rx = at[0] - qs[i * 4], ry = at[1] - qs[i * 4 + 1];
      r[i * 3] = rx;
      r[i * 3 + 1] = ry;
      // The tangent's sine away from the measured one, weighted so float
      // noise in either costs alike.
      final tl = math.sqrt(at[2] * at[2] + at[3] * at[3]);
      r[i * 3 + 2] = tl == 0
          ? 0
          : _tangentWeight *
                (at[2] * qs[i * 4 + 3] - at[3] * qs[i * 4 + 2]) /
                tl;
      worst = math.max(worst, math.sqrt(rx * rx + ry * ry));
    }
    return worst;
  }

  double _tangentWeight = 1;

  // Moves the end of the guess [p] along its own curve to where the
  // samples fit it best. A guess fitted to a window that stops short of the
  // curve's end is a piece of the curve, and growing it back is a long way
  // for Gauss-Newton; along the curve it is a one-dimensional search.
  void extend(Float64List p, Float64List ds, Float64List qs, double unit) {
    final r = Float64List(ds.length * 3);
    final trial = Float64List(p.length);
    _tangentWeight = unit;
    double costAt(double k) {
      trial.setAll(0, p);
      if (!_extended(p, k, trial)) return double.infinity;
      _residuals(trial, ds, qs, r);
      var sum = 0.0;
      for (final v in r) {
        sum += v * v;
      }
      return sum.isFinite ? sum : double.infinity;
    }

    var bestK = 1.0;
    var best = costAt(1);
    const steps = 24;
    for (var i = 0; i <= steps; i++) {
      // 0.8 to 3, finer near 1.
      final k = 0.8 + 2.2 * math.pow(i / steps, 2);
      final c = costAt(k);
      if (c < best) {
        best = c;
        bestK = k;
      }
    }
    // Golden-section refinement around the best step.
    var lo = math.max(0.8, bestK - 0.1), hi = bestK + 0.1;
    const g = 0.6180339887498949;
    var a = hi - g * (hi - lo), b = lo + g * (hi - lo);
    var fa = costAt(a), fb = costAt(b);
    for (var i = 0; i < 20; i++) {
      if (fa < fb) {
        hi = b;
        b = a;
        fb = fa;
        a = hi - g * (hi - lo);
        fa = costAt(a);
      } else {
        lo = a;
        a = b;
        fa = fb;
        b = lo + g * (hi - lo);
        fb = costAt(b);
      }
    }
    final k = fa < fb ? a : b;
    if (math.min(fa, fb) < best) bestK = k;
    if (bestK != 1) _extended(p, bestK, p);
  }

  // The curve [p] continued to k times its parameter range, into [out].
  bool _extended(Float64List p, double k, Float64List out) {
    _load(p);
    final x0 = sx, y0 = sy;
    switch (kind) {
      case PathVerb.cubic:
        final at = Float64List(4);
        _cubicAt(_c, k, at);
        out
          ..[0] = x0 + k * (_c[2] - x0)
          ..[1] = y0 + k * (_c[3] - y0)
          ..[2] = at[0] - k / 3 * at[2]
          ..[3] = at[1] - k / 3 * at[3]
          ..[4] = at[0]
          ..[5] = at[1];
      case PathVerb.quad:
        final u = 1 - k;
        final ex = u * u * x0 + 2 * u * k * _c[2] + k * k * _c[4];
        final ey = u * u * y0 + 2 * u * k * _c[3] + k * k * _c[5];
        out
          ..[0] = x0 + k * (_c[2] - x0)
          ..[1] = y0 + k * (_c[3] - y0)
          ..[2] = ex
          ..[3] = ey;
      case PathVerb.conic:
        // The same conic to a new end, with the control point where the end
        // tangents meet, and the weight from a point between (in a
        // conic's control triangle, w^2 = b^2 / (4 a c) for any point's
        // barycentric coordinates a, b, c).
        final at = Float64List(4);
        _conicAt(_c, _w, k, at);
        final ex = at[0], ey = at[1], tx = at[2], ty = at[3];
        final sdx = _c[2] - x0, sdy = _c[3] - y0;
        final det = sdx * ty - sdy * tx;
        if (det.abs() < 1e-12) return false;
        final dx = ex - x0, dy = ey - y0;
        final alpha = (dx * ty - dy * tx) / det;
        final gamma = (sdx * dy - sdy * dx) / det;
        if (alpha <= 0 || gamma <= 0) return false;
        final cx = x0 + alpha * sdx, cy = y0 + alpha * sdy;
        _conicAt(_c, _w, k / 2, at);
        // Barycentric coordinates of the midpoint in (start, control, end).
        final v0x = cx - x0, v0y = cy - y0, v1x = ex - x0, v1y = ey - y0;
        final qx = at[0] - x0, qy = at[1] - y0;
        final d = v0x * v1y - v0y * v1x;
        if (d.abs() < 1e-12) return false;
        final bc = (qx * v1y - qy * v1x) / d;
        final bb = (v0x * qy - v0y * qx) / d;
        final ba = 1 - bc - bb;
        if (ba <= 0 || bb <= 0 || bc <= 0) return false;
        out
          ..[0] = cx
          ..[1] = cy
          ..[2] = ex
          ..[3] = ey
          ..[4] = bc / (2 * math.sqrt(ba * bb));
      case PathVerb.line:
        return false;
    }
    return true;
  }

  // Damped Gauss-Newton with a numeric Jacobian; returns the largest
  // remaining distance from a sample to the simulated measurement.
  double fit(
    Float64List p,
    Float64List ds,
    Float64List qs,
    double unit,
    double tolerance,
  ) {
    final np = shapeParams + (exactStart ? 0 : 1);
    final m = ds.length * 3;
    _tangentWeight = unit;
    final r = Float64List(m), rp = Float64List(m), rm = Float64List(m);
    final jac = Float64List(np * m);
    final a = Float64List(np * (np + 1));
    final trial = Float64List(p.length);
    double cost(Float64List v) {
      var s = 0.0;
      for (final x in v) {
        s += x * x;
      }
      return s;
    }

    var worst = _residuals(p, ds, qs, r);
    if (!worst.isFinite) return worst;
    var current = cost(r);
    var lambda = 1e-9;
    for (var iter = 0; iter < 30; iter++) {
      for (var k = 0; k < np; k++) {
        final h = k == 4 && kind == PathVerb.conic ? 1e-7 : unit * 1e-7;
        final v = p[k];
        p[k] = v + h;
        _residuals(p, ds, qs, rp);
        p[k] = v - h;
        _residuals(p, ds, qs, rm);
        p[k] = v;
        for (var i = 0; i < m; i++) {
          jac[k * m + i] = (rp[i] - rm[i]) / (2 * h);
        }
      }
      var accepted = false;
      for (var attempt = 0; attempt < 8; attempt++) {
        for (var i = 0; i < np; i++) {
          for (var j = 0; j < np; j++) {
            var s = 0.0;
            for (var e = 0; e < m; e++) {
              s += jac[i * m + e] * jac[j * m + e];
            }
            a[i * (np + 1) + j] = i == j ? s * (1 + lambda) : s;
          }
          var g = 0.0;
          for (var e = 0; e < m; e++) {
            g += jac[i * m + e] * r[e];
          }
          a[i * (np + 1) + np] = -g;
        }
        if (!_solve(a, np)) return double.infinity;
        trial.setAll(0, p);
        for (var k = 0; k < np; k++) {
          trial[k] += a[k * (np + 1) + np];
        }
        final w = _residuals(trial, ds, qs, rp);
        final next = cost(rp);
        if (w.isFinite && next < current) {
          p.setAll(0, trial);
          r.setAll(0, rp);
          // Stop once well within tolerance and no longer gaining much.
          final gain = current - next;
          accepted = gain > current * (w < tolerance * 0.25 ? 1e-3 : 1e-10);
          current = next;
          worst = w;
          lambda = math.max(lambda / 10, 1e-12);
          break;
        }
        lambda *= 10;
      }
      // A wrong model or a window running past the curve stalls far out.
      if (!accepted || (iter >= 8 && worst > tolerance * 50)) break;
    }
    _load(p);
    return worst;
  }

  RecoveredCurve curve(Float64List p, double end) {
    return RecoveredCurve(
      kind,
      Float64List.fromList(p.sublist(0, pointParams)),
      kind == PathVerb.conic ? p[4] : 1,
      end,
    );
  }
}

// SkContourMeasure keeps parameters as 30-bit fixed point.
const int _kMaxT = 0x3FFFFFFF;

// tValue2Scalar, whose float product rounds the fixed point to 24 bits.
double _tValue(int t) => _f32(t.toDouble()) / 1073741824.0;

bool _cubicCurvy(Float64List q) {
  bool exceeds(double px, double py, double x, double y) =>
      math.max((x - px).abs(), (y - py).abs()) > 0.5;
  return exceeds(
        q[2],
        q[3],
        q[0] + (q[6] - q[0]) / 3,
        q[1] + (q[7] - q[1]) / 3,
      ) ||
      exceeds(
        q[4],
        q[5],
        q[0] + (q[6] - q[0]) * 2 / 3,
        q[1] + (q[7] - q[1]) * 2 / 3,
      );
}

bool _quadCurvy(Float64List q) {
  final dx = q[2] / 2 - (q[0] + q[4]) / 4;
  final dy = q[3] / 2 - (q[1] + q[5]) / 4;
  return math.max(dx.abs(), dy.abs()) > 0.5;
}

void _chopCubicHalf(Float64List q, Float64List left, Float64List right) {
  for (var k = 0; k < 2; k++) {
    final ab = (q[k] + q[2 + k]) / 2;
    final bc = (q[2 + k] + q[4 + k]) / 2;
    final cd = (q[4 + k] + q[6 + k]) / 2;
    final abc = (ab + bc) / 2;
    final bcd = (bc + cd) / 2;
    final mid = (abc + bcd) / 2;
    left[k] = q[k];
    left[2 + k] = ab;
    left[4 + k] = abc;
    left[6 + k] = mid;
    right[k] = mid;
    right[2 + k] = bcd;
    right[4 + k] = cd;
    right[6 + k] = q[6 + k];
  }
}

void _chopQuadHalf(Float64List q, Float64List left, Float64List right) {
  for (var k = 0; k < 2; k++) {
    final ab = (q[k] + q[2 + k]) / 2;
    final bc = (q[2 + k] + q[4 + k]) / 2;
    final mid = (ab + bc) / 2;
    left[k] = q[k];
    left[2 + k] = ab;
    left[4 + k] = mid;
    right[k] = mid;
    right[2 + k] = bc;
    right[4 + k] = q[4 + k];
  }
}

// The conic (c[0..5], weight w) at t.
void _conicAt(Float64List c, double w, double t, Float64List out) {
  final u = 1 - t;
  final b0 = u * u, b1 = 2 * u * t * w, b2 = t * t;
  final den = b0 + b1 + b2;
  final x = (b0 * c[0] + b1 * c[2] + b2 * c[4]) / den;
  final y = (b0 * c[1] + b1 * c[3] + b2 * c[5]) / den;
  out[0] = x;
  out[1] = y;
  if (out.length < 4) return;
  final db0 = -2 * u, db1 = 2 * w * (1 - 2 * t), db2 = 2 * t;
  final dden = db0 + db1 + db2;
  out[2] = (db0 * c[0] + db1 * c[2] + db2 * c[4] - x * dden) / den;
  out[3] = (db0 * c[1] + db1 * c[3] + db2 * c[5] - y * dden) / den;
}

// Solves the n by n system in a's rows (n + 1 wide, right-hand side last)
// in place, leaving the solution in the last column.
bool _solve(Float64List a, int n) {
  final w = n + 1;
  for (var col = 0; col < n; col++) {
    var pivot = col;
    for (var row = col + 1; row < n; row++) {
      if (a[row * w + col].abs() > a[pivot * w + col].abs()) pivot = row;
    }
    if (a[pivot * w + col] == 0) return false;
    if (pivot != col) {
      for (var k = 0; k < w; k++) {
        final tmp = a[col * w + k];
        a[col * w + k] = a[pivot * w + k];
        a[pivot * w + k] = tmp;
      }
    }
    for (var row = 0; row < n; row++) {
      if (row == col) continue;
      final f = a[row * w + col] / a[col * w + col];
      if (f == 0) continue;
      for (var k = col; k < w; k++) {
        a[row * w + k] -= f * a[col * w + k];
      }
    }
  }
  for (var row = 0; row < n; row++) {
    a[row * w + n] /= a[row * w + row];
  }
  return true;
}
