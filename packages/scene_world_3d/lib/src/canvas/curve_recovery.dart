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
/// dart:ui exposes no path points, so this works from the metric alone,
/// which is Skia's measurement of the path. It splits each curve in halves
/// of its parameter until the pieces are flat within half a unit, and maps
/// distance to the parameter linearly within a piece. A first pass reads
/// the curve's kind and extent off those pieces (see [_pieceGuesses]). A
/// second pass fits a simulation of the measurement, which pins the control
/// points to the samples' float precision and gives the curve's length, so
/// its end lands within about a millionth of the contour. Where the next
/// segment meets the curve at an angle, the end is where the metric's
/// tangent jumps (see [_settleEnd]). [exactStart] says [start] is an exact
/// segment boundary; a start predicted by the previous curve is refined
/// with the rest. [unit] is the path's coordinate magnitude, which sets the
/// float noise the fits must reach.
///
/// Should no guess of the first pass fit, a slower one fits a cubic, or a
/// conic for arcs, with a free parameter per sample to ever shorter spans,
/// which places the curve's end to within a percent or so, and seeds the
/// second pass with windows shrinking from there. When only that fits, its
/// curve is returned, on the path to within the noise but possibly divided
/// differently from the engine's.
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

  // The second pass from a guess ending at [end], which is good to a few
  // thousandths, so the window stops short of it, even where the contour
  // seems to end there, since a short segment can follow.
  RecoveredCurve? polish(
    PathVerb kind,
    Float64List p,
    double end, {
    double reach = 0.99,
  }) {
    final windowEnd = _f32(start + (math.min(end, length) - start) * reach);
    if (windowEnd <= s1) return null;
    return _fitMeasured(
      metric,
      [(kind, p)],
      start,
      sx,
      sy,
      s1,
      windowEnd,
      extend: false,
      exactStart: exactStart,
      tolerance: tolerance,
      unit: unit,
    );
  }

  for (final (kind, p, end) in _pieceGuesses(
    metric,
    start,
    sx,
    sy,
    exactStart: exactStart,
    tolerance: tolerance,
    near: s1 - start,
  )) {
    var curve = polish(kind, p, end);
    // A guess doubled from a short first piece can run a few percent past
    // the dyadic prefix it stands for, and a window across that prefix's
    // end fits no one curve. Half the window stays within it, where the
    // fit pins the prefix, which then doubles below.
    if (curve == null && kind != PathVerb.conic) {
      curve = polish(kind, p, end, reach: 0.5);
    }
    if (curve == null) continue;
    // A dyadic prefix of a cubic or quad measures as the whole does, so the
    // polished curve doubles while the metric keeps to its continuation.
    while (curve!.verb != PathVerb.conic && curve.end < length) {
      final next = _doubled(metric, curve, start, sx, sy, tolerance);
      if (next == null) break;
      final longer = polish(curve.verb, next.$1, next.$2);
      if (longer == null) break;
      curve = longer;
    }
    return curve;
  }

  // Otherwise the slower first pass finds the longest span from s1 that one
  // curve fits.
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
      seed.guesses(
        seed.isConic ? PathVerb.conic : PathVerb.cubic,
        sx,
        sy,
        unit,
      ),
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
      best.guesses(
        kind == PathVerb.conic ? PathVerb.cubic : PathVerb.conic,
        sx,
        sy,
        unit,
      ),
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

// The first pass, which reads a curve off Skia's pieces of it. The metric
// splits each curve in halves of its parameter (see [_Measured]) and maps
// distance linearly to the parameter within a piece, so along one piece
// the position is a polynomial in distance, of degree three at most, or
// for a conic a ratio of quadratics. Both fit exactly by linear least
// squares, and the curve's first piece ends where its chord equals its
// length. A conic's denominator returns to one where the conic ends,
// which places that end. The first piece of a cubic or quad is a dyadic
// share of it, and every dyadic prefix of a polynomial curve measures
// exactly as the whole does, so the piece doubles along itself while the
// metric keeps to it. Returns guesses for the second pass, each a kind,
// its parameters, and where the curve ends.
List<(PathVerb, Float64List, double)> _pieceGuesses(
  ui.PathMetric metric,
  double start,
  double sx,
  double sy, {
  required bool exactStart,
  required double tolerance,
  required double near,
}) {
  final remaining = metric.length - start;
  final probe = _Probe(metric, start, near);
  // The longest window from the start that one piece fits cleanly, halving
  // from the rest of the contour. A window across several pieces whose
  // rates differ little can fit within the noise, but only just, and its
  // fit places the piece's end poorly.
  var w = remaining;
  final minW = math.max(remaining * 1e-6, tolerance);
  var pieces = const <_Piece>[];
  while (w >= minW) {
    pieces = _fitPieces(probe, w, sx, sy, exactStart, tolerance / 2);
    if (pieces.isNotEmpty) break;
    w /= 2;
  }
  final whole = w >= remaining;
  final guesses = <(PathVerb, Float64List, double)>[];
  // Guesses tried after the rest, longest or not.
  final later = <(PathVerb, Float64List, double)>[];
  for (final piece in pieces) {
    if (piece.rational) {
      for (final (kind, p, length) in _conicGuesses(
        piece,
        probe,
        w,
        whole,
        remaining,
        sx,
        sy,
        exactStart,
        tolerance,
      )) {
        guesses.add((kind, p, start + length));
      }
      continue;
    }
    final (fits, nearMisses) = _polyGuesses(
      piece,
      probe,
      w,
      whole,
      remaining,
      sx,
      sy,
      exactStart,
      tolerance,
    );
    for (final (kind, p, length) in fits) {
      guesses.add((kind, p, start + length));
    }
    for (final (kind, p, length) in nearMisses) {
      later.add((kind, p, start + length));
    }
  }
  // A curve's dyadic prefix, or a short piece of another kind of curve, can
  // fit the metric as well as the curve does, so the guess explaining the
  // most of the contour comes first. Near ties keep their order, which
  // puts a quad before the cubic raising it. A conic weighing about one
  // is a quad's piece, which fits as a conic, so those come last.
  bool quadLike(int i) =>
      guesses[i].$1 == PathVerb.conic && (guesses[i].$2[4] - 1).abs() <= 1e-2;
  final order = List.generate(guesses.length, (i) => i)
    ..sort((a, b) {
      final qa = quadLike(a), qb = quadLike(b);
      if (qa != qb) return qa ? 1 : -1;
      final ea = guesses[a].$3, eb = guesses[b].$3;
      if ((ea - eb).abs() > (ea - start).abs() * 1e-3) return eb.compareTo(ea);
      return a.compareTo(b);
    });
  return [
    for (final i in order)
      if (!quadLike(i)) guesses[i],
    ...later,
    for (final i in order)
      if (quadLike(i)) guesses[i],
  ];
}

// The cubic or quad [curve] doubled along itself, with where that would
// end, when the metric keeps to it past the curve's end, or null.
(Float64List, double)? _doubled(
  ui.PathMetric metric,
  RecoveredCurve curve,
  double start,
  double sx,
  double sy,
  double tolerance,
) {
  final total = metric.length;
  final model = _Measured(curve.verb, sx, sy);
  final p = Float64List.fromList([...curve.points, 0]);
  final doubled = Float64List(p.length);
  if (!model._extended(p, 2, doubled)) return null;
  final end = start + model.length(doubled);
  if (!(end > curve.end) || end > total * (1 + 1e-3)) return null;
  final reach = math.min(end, total);
  final at = Float64List(6);
  for (final f in const [0.35, 0.7, 1.0]) {
    final d = _f32(curve.end + (reach - curve.end) * f);
    final q = metric.getTangentForOffset(d)!.position;
    final t = model._tAt(d - start);
    final dd = _distanceNear(model, t, q.dx, q.dy, at);
    if (dd > tolerance * 300) return null;
  }
  return (doubled, end);
}

// Positions along the metric from a curve's start, by distance from it.
final class _Probe {
  _Probe(this.metric, this.start, this.near);

  final ui.PathMetric metric;
  final double start;

  // The closest to the start that samples go, past a predicted start's
  // error.
  final double near;
  final Map<double, ui.Offset> _positions = {};

  // The distance the metric reads for [s], a float.
  double distance(double s) => _f32(start + s) - start;

  ui.Offset at(double s) {
    final d = _f32(start + s);
    return _positions[d] ??= metric.getTangentForOffset(d)!.position;
  }
}

// A piece of a curve fitted over a window, as a function of u, the
// distance from the curve's start as a share of the window, about (rx, ry).
// A polynomial piece is x = c0 + c1 u + c2 u^2 + c3 u^3, and a rational
// one divides c0 + c1 u + c2 u^2 by 1 + w1 u + w2 u^2.
final class _Piece {
  _Piece(this.degree, this.rx, this.ry, this.cx, this.cy, this.cw);

  final int degree;
  final double rx, ry;
  final Float64List cx, cy;

  // The denominator's w1 and w2, null for a polynomial.
  final Float64List? cw;
  double residual = 0;

  bool get rational => cw != null;

  void eval(double u, Float64List out) {
    var x = 0.0, y = 0.0;
    for (var k = degree; k >= 0; k--) {
      x = x * u + cx[k];
      y = y * u + cy[k];
    }
    final w = cw;
    if (w != null) {
      final den = 1 + u * (w[0] + u * w[1]);
      x /= den;
      y /= den;
    }
    out[0] = rx + x;
    out[1] = ry + y;
  }

  // The polynomial over u in [0, tau] as a cubic or quad's points after
  // its start, with the second pass's start shift.
  Float64List bezier(double tau) {
    final x0 = rx + cx[0], y0 = ry + cy[0];
    final a1x = cx[1] * tau, a1y = cy[1] * tau;
    final a2x = cx[2] * tau * tau, a2y = cy[2] * tau * tau;
    if (degree == 2) {
      return Float64List.fromList([
        x0 + a1x / 2,
        y0 + a1y / 2,
        x0 + a1x + a2x,
        y0 + a1y + a2y,
        0,
      ]);
    }
    final a3x = cx[3] * tau * tau * tau, a3y = cy[3] * tau * tau * tau;
    return Float64List.fromList([
      x0 + a1x / 3,
      y0 + a1y / 3,
      x0 + (2 * a1x + a2x) / 3,
      y0 + (2 * a1y + a2y) / 3,
      x0 + a1x + a2x + a3x,
      y0 + a1y + a2y + a3y,
      0,
    ]);
  }
}

// Samples across the window [0, w] from the start, as shares of the window
// and positions about (sx, sy). Eight are even, and more run toward the
// start at quarters of the distance, so that a curve much shorter than the
// window, which even samples can skip, breaks the fit. An exact start is a
// sample too; a predicted one is only near the curve's start, so fits
// leave the constant free.
(List<double>, List<double>, List<double>) _windowSamples(
  _Probe probe,
  double w,
  double sx,
  double sy,
  bool exactStart,
) {
  const n = 8;
  final us = <double>[if (exactStart) 0];
  final xs = <double>[if (exactStart) 0];
  final ys = <double>[if (exactStart) 0];
  var ladder = 0;
  while (w / (4 * n) * math.pow(4, -ladder) >= probe.near) {
    ladder++;
  }
  for (var k = -ladder; k <= n; k++) {
    if (k == 0) continue;
    final s = k > 0 ? w * k / n : w / n * math.pow(4, k).toDouble();
    final q = probe.at(s);
    us.add(probe.distance(s) / w);
    xs.add(q.dx - sx);
    ys.add(q.dy - sy);
  }
  return (us, xs, ys);
}

// The largest distance from the samples to [piece].
double _pieceResidual(
  _Piece piece,
  (List<double>, List<double>, List<double>) samples,
) {
  final (us, xs, ys) = samples;
  final out = Float64List(2);
  var worst = 0.0;
  for (var j = 0; j < us.length; j++) {
    piece.eval(us[j], out);
    final dx = out[0] - piece.rx - xs[j], dy = out[1] - piece.ry - ys[j];
    worst = math.max(worst, math.sqrt(dx * dx + dy * dy));
  }
  return worst;
}

// The polynomial of [degree] through the samples, by least squares.
_Piece? _fitPolynomial(
  (List<double>, List<double>, List<double>) samples,
  int degree,
  bool exactStart,
  double sx,
  double sy,
) {
  final (us, xs, ys) = samples;
  final free = exactStart ? 0 : 1;
  final nu = degree + free;
  final cx = Float64List(degree + 1), cy = Float64List(degree + 1);
  final basis = Float64List(nu);
  for (final (values, c) in [(xs, cx), (ys, cy)]) {
    final a = Float64List(nu * (nu + 1));
    for (var j = 0; j < us.length; j++) {
      var power = free == 1 ? 1.0 : us[j];
      for (var r = 0; r < nu; r++) {
        basis[r] = power;
        power *= us[j];
      }
      for (var r = 0; r < nu; r++) {
        for (var col = 0; col < nu; col++) {
          a[r * (nu + 1) + col] += basis[r] * basis[col];
        }
        a[r * (nu + 1) + nu] += basis[r] * values[j];
      }
    }
    if (!_solve(a, nu)) return null;
    for (var r = 0; r < nu; r++) {
      c[r + 1 - free] = a[r * (nu + 1) + nu];
    }
  }
  return _Piece(degree, sx, sy, cx, cy, null);
}

// The ratio of quadratics through the samples, by least squares on
// x (1 + w1 u + w2 u^2) = c0 + c1 u + c2 u^2, which is linear in the
// unknowns. With [end], the denominator is pinned to one at u = end, as a
// conic ending there has it.
_Piece? _fitRational(
  (List<double>, List<double>, List<double>) samples,
  bool exactStart,
  double sx,
  double sy, {
  double? end,
}) {
  final (us, xs, ys) = samples;
  final free = exactStart ? 0 : 1;
  // The unknowns are (c0), c1, c2 for x, then for y, then w1 (and w2).
  final per = 2 + free;
  final weights = end == null ? 2 : 1;
  final nu = per * 2 + weights;
  final a = Float64List(nu * (nu + 1));
  final row = Float64List(nu);
  for (var j = 0; j < us.length; j++) {
    final u = us[j];
    for (var axis = 0; axis < 2; axis++) {
      final v = axis == 0 ? xs[j] : ys[j];
      row.fillRange(0, nu, 0);
      final base = axis * per;
      if (free == 1) row[base] = 1;
      row[base + free] = u;
      row[base + free + 1] = u * u;
      if (end == null) {
        row[nu - 2] = -v * u;
        row[nu - 1] = -v * u * u;
      } else {
        row[nu - 1] = -v * (u - u * u / end);
      }
      for (var r = 0; r < nu; r++) {
        if (row[r] == 0) continue;
        for (var col = 0; col < nu; col++) {
          a[r * (nu + 1) + col] += row[r] * row[col];
        }
        a[r * (nu + 1) + nu] += row[r] * v;
      }
    }
  }
  if (!_solve(a, nu)) return null;
  double at(int i) => a[i * (nu + 1) + nu];
  final cx = Float64List(3), cy = Float64List(3);
  for (var k = 0; k < per; k++) {
    cx[k + 1 - free] = at(k);
    cy[k + 1 - free] = at(per + k);
  }
  final cw = end == null
      ? Float64List.fromList([at(nu - 2), at(nu - 1)])
      : Float64List.fromList([at(nu - 1), -at(nu - 1) / end]);
  return _Piece(2, sx, sy, cx, cy, cw);
}

// The pieces that fit eight samples across the window [0, w] from the
// start to [tolerance], closest first: a cubic (or quad) and a conic.
List<_Piece> _fitPieces(
  _Probe probe,
  double w,
  double sx,
  double sy,
  bool exactStart,
  double tolerance,
) {
  final samples = _windowSamples(probe, w, sx, sy, exactStart);
  final fits = <_Piece>[];
  for (final piece in [
    _fitPolynomial(samples, 3, exactStart, sx, sy),
    _fitRational(samples, exactStart, sx, sy),
  ]) {
    if (piece == null) continue;
    piece.residual = _pieceResidual(piece, samples);
    if (piece.residual <= tolerance) fits.add(piece);
  }
  return fits..sort((a, b) => a.residual.compareTo(b.residual));
}

// The conic whose first piece [piece] is. Skia's conics weigh both ends by
// one, so the denominator 1 + w1 u + w2 u^2 is one again where the conic
// ends, u = -w1 / w2 in the first piece's distance scale. That is poorly
// placed when the piece is a small share of the conic, but the piece spans
// 2^-m of the conic's parameter, so the scale is 2^m times the piece's
// length, which its chord gives exactly. The denominator picks m, and the
// piece is fitted again with its end pinned there. The neighboring m come
// after.
List<(PathVerb, Float64List, double)> _conicGuesses(
  _Piece piece,
  _Probe probe,
  double w,
  bool whole,
  double remaining,
  double sx,
  double sy,
  bool exactStart,
  double tolerance,
) {
  final guesses = <(PathVerb, Float64List, double)>[];
  void add(_Piece fit, double tau) {
    final guess = _conic(fit, tau, remaining, sx, sy);
    if (guess != null) guesses.add(guess);
  }

  double? scaleOf(_Piece fit, double w) {
    final cw = fit.cw!;
    final scale = -cw[0] / cw[1] * w;
    return scale > w / 2 && scale.isFinite ? scale : null;
  }

  // A piece across the rest of the contour ends with it.
  if (whole) {
    final scale = scaleOf(piece, w);
    if (scale != null) add(piece, scale / w);
    return guesses;
  }
  // A window a little past the first piece can still fit when the
  // parameter's rate changes little there, so the denominator is read
  // again from the first piece alone.
  final first = _pieceEnd(
    piece,
    probe,
    w,
    remaining,
    sx,
    sy,
    exactStart,
    tolerance,
  );
  // Failing the pinned fits, the window's own denominator places the end.
  void direct() {
    final scale = scaleOf(piece, w);
    if (scale != null) add(piece, scale / w);
  }

  if (first == null) {
    direct();
    return guesses;
  }
  final samples = _windowSamples(probe, first, sx, sy, exactStart);
  final refit = _fitRational(samples, exactStart, sx, sy);
  final scale = refit == null ? null : scaleOf(refit, first);
  if (scale == null) {
    direct();
    return guesses;
  }
  final m = (math.log(scale / first) / math.ln2).round();
  for (final k in [m, m + 1, m - 1]) {
    if (k < 0 || k > 8) continue;
    final tau = (1 << k).toDouble();
    final pinned = _fitRational(samples, exactStart, sx, sy, end: tau);
    if (pinned == null) continue;
    final residual = _pieceResidual(pinned, samples);
    if (residual > tolerance * 4) continue;
    add(pinned, tau);
  }
  direct();
  return guesses;
}

// The conic of [piece] ending at u = tau, with its length.
(PathVerb, Float64List, double)? _conic(
  _Piece piece,
  double tau,
  double remaining,
  double sx,
  double sy,
) {
  final cw = piece.cw!;
  final weight = 1 + cw[0] * tau / 2;
  if (!(weight > 0)) return null;
  final x0 = piece.cx[0], y0 = piece.cy[0];
  final x1 = piece.cx[1] * tau, y1 = piece.cy[1] * tau;
  final x2 = piece.cx[2] * tau * tau, y2 = piece.cy[2] * tau * tau;
  final p = Float64List.fromList([
    sx + (x0 + x1 / 2) / weight,
    sy + (y0 + y1 / 2) / weight,
    sx + x0 + x1 + x2,
    sy + y0 + y1 + y2,
    weight,
    0,
  ]);
  final length = _Measured(PathVerb.conic, sx, sy).length(p);
  if (!(length > 0) || length > remaining * 1.02) return null;
  // A conic just past the contour's end ends with it.
  return (PathVerb.conic, p, math.min(length, remaining));
}

// The cubic, or the quad it raises, whose first piece [piece] is. The
// piece ends where its chord equals its length, and the curve doubles from
// there while one cubic fits the samples. Besides the last doubling, the
// one before it is a guess, in case the last ran past the curve's end.
// Apart from them comes a failed doubling that stayed near the samples.
(List<(PathVerb, Float64List, double)>, List<(PathVerb, Float64List, double)>)
_polyGuesses(
  _Piece piece,
  _Probe probe,
  double w,
  bool whole,
  double remaining,
  double sx,
  double sy,
  bool exactStart,
  double tolerance,
) {
  final model = _Measured(PathVerb.cubic, sx, sy);
  // The samples on the curve so far, with their parameters.
  final qx = <double>[], qy = <double>[], ts = <double>[];
  Float64List p;
  // A quad's first piece is quadratic in distance, as is a quad's whole
  // when it is one piece, so a quad is a guess only where a quadratic fits
  // the samples about as well as the cubic does.
  bool quadratic((List<double>, List<double>, List<double>) samples) {
    final fit = _fitPolynomial(samples, 2, exactStart, sx, sy);
    return fit != null && _pieceResidual(fit, samples) <= tolerance;
  }

  bool quadLike;
  if (whole) {
    p = piece.bezier(1);
    quadLike = quadratic(_windowSamples(probe, w, sx, sy, exactStart));
  } else {
    final first = _pieceEnd(
      piece,
      probe,
      w,
      remaining,
      sx,
      sy,
      exactStart,
      tolerance,
    );
    if (first == null) return (const [], const []);
    // A window a little past the first piece can still fit when the
    // parameter's rate changes little there, so the piece is fitted again
    // on its own.
    final samples = _windowSamples(probe, first, sx, sy, exactStart);
    final refit = _fitPolynomial(samples, 3, exactStart, sx, sy);
    if (refit == null) return (const [], const []);
    p = refit.bezier(1);
    quadLike = quadratic(samples);
    final (us, xs, ys) = samples;
    for (var j = 0; j < us.length; j++) {
      if (us[j] <= 0) continue;
      qx.add(xs[j] + sx);
      qy.add(ys[j] + sy);
      ts.add(us[j]);
    }
  }
  // Any stretch of a cubic is a cubic, so with every sample's parameter
  // free a doubling can fit a little more or less than the dyadic prefix
  // it stands for, and over several doublings (more pieces at larger
  // sizes) the guess drifts off the curve's end. Within the first piece
  // the parameter is linear in distance, so from an exact start those
  // samples' parameters are known and are held; a predicted start offsets
  // them, so they stay free there.
  final held = exactStart ? ts.length : 0;
  var length = model.length(p);
  if (!(length > 0)) return (const [], const []);
  final guesses = <(PathVerb, Float64List, double)>[];
  (PathVerb, Float64List, double)? nearMiss;
  if (!whole) {
    final doubled = Float64List(p.length);
    final trial = Float64List(p.length);
    final at = Float64List(6);
    while (model._extended(p, 2, doubled)) {
      final next = model.length(doubled);
      if (!(next > length) || next > remaining * (1 + 1e-3)) break;
      final reach = math.min(next, remaining);
      final added = ts.length;
      // A sample far off the doubled curve shows the curve ended before.
      var keeps = true, near = true;
      for (final f in const [0.25, 0.5, 0.75, 1.0]) {
        final s = probe.distance(length + (reach - length) * f);
        final q = probe.at(length + (reach - length) * f);
        final t = model._tAt(s);
        final dd = _distanceNear(model, t, q.dx, q.dy, at);
        if (dd > tolerance * 1e4) {
          keeps = near = false;
          break;
        }
        qx.add(q.dx);
        qy.add(q.dy);
        ts.add(t);
      }
      // Otherwise the curve continues when one cubic fits the samples so
      // far to the noise. Extrapolating the shorter curve to test it is
      // poorly conditioned where the curve turns late.
      final tried = [
        for (var j = 0; j < ts.length; j++) j < added ? ts[j] / 2 : ts[j],
      ];
      if (keeps) {
        trial.setAll(0, doubled);
        final pinned = [...tried];
        var worst = _fitCubicGeometric(
          trial,
          sx,
          sy,
          qx,
          qy,
          pinned,
          held: held,
        );
        // Where the held fit misses, the free one decides as before.
        if (worst > tolerance) {
          trial.setAll(0, doubled);
          worst = _fitCubicGeometric(trial, sx, sy, qx, qy, tried);
        } else {
          tried.setAll(0, pinned);
        }
        keeps = worst <= tolerance;
      }
      if (!keeps) {
        qx.length = qy.length = ts.length = added;
        // A first piece placed a little off makes each doubling miss the
        // curve's dyadic prefixes, so the curve can end just short of a
        // doubling that stays near it but fails the fit. Within a window
        // short of its end, that doubling still fits the curve. It rarely
        // does, and the curve before it doubles after its second pass
        // anyway, so it comes after the rest.
        if (near && next <= remaining) {
          nearMiss = (PathVerb.cubic, Float64List.fromList(doubled), next);
        }
        break;
      }
      guesses
        ..clear()
        ..add((PathVerb.cubic, Float64List.fromList(p), length));
      p.setAll(0, trial);
      ts.setAll(0, tried);
      length = model.length(p);
    }
  }
  guesses.insert(0, (PathVerb.cubic, p, length));
  // A cubic that raises a quad is likelier a quad, which Skia splits
  // differently, so the quad comes first.
  List<(PathVerb, Float64List, double)> withQuads(
    List<(PathVerb, Float64List, double)> guesses,
  ) => [
    for (final (kind, c, length) in guesses) ...[
      if (quadLike) ?_raisedQuad(c, sx, sy, tolerance * 6000),
      (kind, c, length),
    ],
  ];
  return (withQuads(guesses), withQuads([?nearMiss]));
}

// The quad that the cubic [c] from (sx, sy) raises, within [tolerance],
// with its length, or null.
(PathVerb, Float64List, double)? _raisedQuad(
  Float64List c,
  double sx,
  double sy,
  double tolerance,
) {
  final q1x = sx + (c[0] - sx) * 1.5, q1y = sy + (c[1] - sy) * 1.5;
  final q2x = c[4] + (c[2] - c[4]) * 1.5, q2y = c[5] + (c[3] - c[5]) * 1.5;
  if ((q1x - q2x).abs() > tolerance || (q1y - q2y).abs() > tolerance) {
    return null;
  }
  final quad = Float64List.fromList([
    (q1x + q2x) / 2,
    (q1y + q2y) / 2,
    c[4],
    c[5],
    0,
  ]);
  return (PathVerb.quad, quad, _Measured(PathVerb.quad, sx, sy).length(quad));
}

// Fits the cubic [p] from (sx, sy) to the samples by damped Gauss-Newton,
// with a parameter per sample starting from [ts], the last held at the
// cubic's end, and returns the largest distance left from a sample to it.
// Distance along the curve is not modeled, so this places the curve, not
// Skia's measurement of it.
double _fitCubicGeometric(
  Float64List p,
  double sx,
  double sy,
  List<double> qx,
  List<double> qy,
  List<double> ts, {
  int held = 0,
}) {
  final n = ts.length;
  final c = Float64List(8)
    ..[0] = sx
    ..[1] = sy;
  final at = Float64List(4);
  final trialP = Float64List(6), trialT = Float64List(n);
  double cost(Float64List pp, List<double> tt) {
    c.setRange(2, 8, pp);
    var sum = 0.0;
    for (var j = 0; j < n; j++) {
      _cubicAt(c, tt[j], at);
      final rx = at[0] - qx[j], ry = at[1] - qy[j];
      sum += rx * rx + ry * ry;
    }
    return sum;
  }

  final hpt = Float64List(n * 6), htt = Float64List(n), gt = Float64List(n);
  final a = Float64List(6 * 7);
  final hpp = Float64List(9), gp = Float64List(6), b = Float64List(3);
  var current = cost(p, ts);
  var lambda = 1e-6;
  for (var iter = 0; iter < 12 && current > 0; iter++) {
    hpp.fillRange(0, 9, 0);
    gp.fillRange(0, 6, 0);
    c.setRange(2, 8, p);
    for (var j = 0; j < n; j++) {
      final t = ts[j];
      _cubicAt(c, t, at);
      final rx = at[0] - qx[j], ry = at[1] - qy[j];
      final u = 1 - t;
      b
        ..[0] = 3 * u * u * t
        ..[1] = 3 * u * t * t
        ..[2] = t * t * t;
      for (var k = 0; k < 3; k++) {
        for (var l = 0; l < 3; l++) {
          hpp[k * 3 + l] += b[k] * b[l];
        }
        gp[k * 2] += b[k] * rx;
        gp[k * 2 + 1] += b[k] * ry;
        hpt[j * 6 + k * 2] = b[k] * at[2];
        hpt[j * 6 + k * 2 + 1] = b[k] * at[3];
      }
      // The last sample's parameter is held, as are the first [held].
      htt[j] = j == n - 1 || j < held ? 0 : at[2] * at[2] + at[3] * at[3];
      gt[j] = at[2] * rx + at[3] * ry;
    }
    var accepted = false;
    for (var attempt = 0; attempt < 10; attempt++) {
      // The points' block is the Bernstein products, alike for x and y.
      for (var r = 0; r < 6; r++) {
        for (var col = 0; col < 6; col++) {
          final v = r % 2 == col % 2 ? hpp[(r ~/ 2) * 3 + col ~/ 2] : 0.0;
          a[r * 7 + col] = r == col ? v * (1 + lambda) : v;
        }
        a[r * 7 + 6] = -gp[r];
      }
      // Eliminate the per-sample parameters (a Schur complement).
      for (var j = 0; j < n; j++) {
        if (htt[j] == 0) continue;
        final h = htt[j] * (1 + lambda);
        for (var r = 0; r < 6; r++) {
          final hr = hpt[j * 6 + r] / h;
          if (hr == 0) continue;
          for (var col = 0; col < 6; col++) {
            a[r * 7 + col] -= hr * hpt[j * 6 + col];
          }
          a[r * 7 + 6] += hr * gt[j];
        }
      }
      if (!_solve(a, 6)) break;
      for (var r = 0; r < 6; r++) {
        trialP[r] = p[r] + a[r * 7 + 6];
      }
      for (var j = 0; j < n; j++) {
        if (htt[j] == 0) {
          trialT[j] = ts[j];
          continue;
        }
        var dot = gt[j];
        for (var r = 0; r < 6; r++) {
          dot += hpt[j * 6 + r] * a[r * 7 + 6];
        }
        trialT[j] = ts[j] - dot / (htt[j] * (1 + lambda));
      }
      final next = cost(trialP, trialT);
      if (next.isFinite && next <= current) {
        p.setRange(0, 6, trialP);
        ts.setAll(0, trialT);
        accepted = current - next > current * 1e-6;
        current = next;
        lambda = math.max(lambda / 10, 1e-12);
        break;
      }
      lambda *= 10;
    }
    if (!accepted) break;
  }
  c.setRange(2, 8, p);
  var worst = 0.0;
  for (var j = 0; j < n; j++) {
    _cubicAt(c, ts[j], at);
    final rx = at[0] - qx[j], ry = at[1] - qy[j];
    worst = math.max(worst, math.sqrt(rx * rx + ry * ry));
  }
  return worst;
}

// Where the first piece ends, or null. Skia ends it exactly where its
// chord equals its length, so the candidates are the fitted piece's chord
// roots, each also placed by where the samples leave the piece (see
// [_departure]), and the metric's own chord from the start judges them. A
// root inside the piece holds as well as its end (the chord can equal the
// length partway), while one past the end, read off the piece's
// continuation, does not, so the farthest candidate that holds about as
// well as the best is the end.
double? _pieceEnd(
  _Piece piece,
  _Probe probe,
  double w,
  double remaining,
  double sx,
  double sy,
  bool exactStart,
  double tolerance,
) {
  final roots = _chordRoots(piece, w, w / 4, math.min(4 * w, remaining));
  if (roots.isEmpty) return null;
  final start = Float64List(2);
  piece.eval(0, start);
  double chord(double x) {
    final q = probe.at(x);
    final dx = q.dx - start[0], dy = q.dy - start[1];
    return math.sqrt(dx * dx + dy * dy) - probe.distance(x);
  }

  // A root read off the fitted piece past its window is a little off, so a
  // secant step on the metric's own chord moves it to where that holds,
  // when that is close by.
  final candidates = <(double, double)>[];
  void add(double x) {
    final h0 = chord(x);
    final x1 = x * (1 + 1e-4) + tolerance;
    final h1 = chord(x1);
    if (h1 != h0) {
      final x2 = x1 - h1 * (x1 - x) / (h1 - h0);
      if ((x2 - x).abs() <= x * 1e-3 && x2 > 0 && x2 <= remaining) {
        final h2 = chord(x2);
        if (h2.abs() < h0.abs()) {
          candidates.add((x2, h2.abs()));
          return;
        }
      }
    }
    candidates.add((x, h0.abs()));
  }

  for (final root in roots) {
    add(root);
    final drift = _departure(piece, probe, w, root, remaining, tolerance);
    if (drift != root) add(drift);
  }
  var best = double.infinity;
  for (final (_, m) in candidates) {
    best = math.min(best, m);
  }
  final holds = math.max(tolerance * 20, best * 4);
  // Whether one piece of the same kind fits the window [0, x].
  bool fitsTo(double x, double within) {
    final samples = _windowSamples(probe, x, sx, sy, exactStart);
    final fit = piece.rational
        ? _fitRational(samples, exactStart, sx, sy)
        : _fitPolynomial(samples, 3, exactStart, sx, sy);
    return fit != null && _pieceResidual(fit, samples) <= within;
  }

  // Past the window, the chord alone can nearly hold on the next piece, so
  // a candidate there also needs one piece to fit up to it.
  candidates.sort((a, b) => b.$1.compareTo(a.$1));
  for (final (x, m) in candidates) {
    if (m > holds) continue;
    if (x > w * (1 + 1e-3) && !fitsTo(x, tolerance)) continue;
    return x;
  }
  return null;
}

// Where the metric leaves [piece] near [guess], an end its chord gives.
// The chord places the end poorly where it turns about as fast as the
// piece there, but past the end the next piece runs at another rate, so
// the samples drift from the piece's continuation along its tangent, at
// first in proportion to the distance past the end. A quadratic through
// three drifts crosses zero at the end. Returns [guess] when the drift is
// too small to read.
double _departure(
  _Piece piece,
  _Probe probe,
  double w,
  double guess,
  double remaining,
  double tolerance,
) {
  final at = Float64List(2), ahead = Float64List(2), behind = Float64List(2);
  final xs = Float64List(3), es = Float64List(3);
  var n = 0;
  for (final f in const [1.04, 1.1, 1.18]) {
    final x = probe.distance(guess * f);
    if (x > remaining) return guess;
    final q = probe.at(guess * f);
    piece.eval(x / w, at);
    piece.eval(x / w + 1e-4, ahead);
    piece.eval(x / w - 1e-4, behind);
    final tx = ahead[0] - behind[0], ty = ahead[1] - behind[1];
    final tl = math.sqrt(tx * tx + ty * ty);
    if (tl == 0) return guess;
    final e = ((q.dx - at[0]) * tx + (q.dy - at[1]) * ty) / tl;
    if (e.abs() <= tolerance * 4) return guess;
    xs[n] = x;
    es[n++] = e;
  }
  // The quadratic through the drifts, in Newton's divided differences.
  final d01 = (es[1] - es[0]) / (xs[1] - xs[0]);
  final d12 = (es[2] - es[1]) / (xs[2] - xs[1]);
  final d012 = (d12 - d01) / (xs[2] - xs[0]);
  double e(double x) => es[0] + (x - xs[0]) * (d01 + (x - xs[1]) * d012);
  double de(double x) => d01 + (2 * x - xs[0] - xs[1]) * d012;
  var x = guess;
  for (var i = 0; i < 8; i++) {
    final slope = de(x);
    if (slope == 0) return guess;
    x -= e(x) / slope;
  }
  // A crossing far from the chord's end belongs to another piece.
  return x > guess * 0.9 && x < guess * 1.04 && x.isFinite ? x : guess;
}

// Where the piece's chord from its start equals the distance along it,
// within [lo, hi], in order. Skia ends the piece at one of them.
List<double> _chordRoots(_Piece piece, double w, double lo, double hi) {
  final out = Float64List(2);
  piece.eval(0, out);
  final x0 = out[0], y0 = out[1];
  double g(double s) {
    piece.eval(s / w, out);
    final dx = out[0] - x0, dy = out[1] - y0;
    return math.sqrt(dx * dx + dy * dy) - s;
  }

  // Sign changes are roots; an extremum near zero is a root the chord
  // touches without crossing, where the chord turns about as fast as the
  // piece does at its end.
  const steps = 48;
  final xs = Float64List(steps + 1), gs = Float64List(steps + 1);
  for (var i = 0; i <= steps; i++) {
    xs[i] = lo + (hi - lo) * i / steps;
    gs[i] = g(xs[i]);
  }
  final roots = <double>[];
  for (var i = 1; i <= steps; i++) {
    if (gs[i - 1] == 0) {
      roots.add(xs[i - 1]);
    } else if ((gs[i - 1] < 0) != (gs[i] < 0)) {
      var l = xs[i - 1], h = xs[i], gl = gs[i - 1];
      for (var k = 0; k < 60 && h - l > l * 1e-15; k++) {
        final m = (l + h) / 2;
        final gm = g(m);
        if ((gm < 0) == (gl < 0)) {
          l = m;
          gl = gm;
        } else {
          h = m;
        }
      }
      roots.add((l + h) / 2);
    } else if (i < steps &&
        (gs[i] - gs[i - 1]) * (gs[i + 1] - gs[i]) < 0 &&
        (gs[i] < 0) == (gs[i] - gs[i - 1] > 0) &&
        gs[i].abs() <= w * 1e-3) {
      // The extremum, by golden-section search.
      final sign = gs[i] < 0 ? -1.0 : 1.0;
      var l = xs[i - 1], h = xs[i + 1];
      const r = 0.6180339887498949;
      var c = h - r * (h - l), d = l + r * (h - l);
      var gc = sign * g(c), gd = sign * g(d);
      for (var k = 0; k < 60 && h - l > l * 1e-14; k++) {
        if (gc < gd) {
          h = d;
          d = c;
          gd = gc;
          c = h - r * (h - l);
          gc = sign * g(c);
        } else {
          l = c;
          c = d;
          gc = gd;
          d = l + r * (h - l);
          gd = sign * g(d);
        }
      }
      roots.add((l + h) / 2);
    }
  }
  // A piece ending at the end of the range, as one ending the contour does,
  // shows no sign change there.
  if (gs[steps].abs() <= w * 1e-3 && (roots.isEmpty || roots.last < hi)) {
    roots.add(hi);
  }
  return roots;
}

// The distance from (qx, qy) to the loaded polynomial curve of [model]
// near the parameter t, by Newton's method on the nearest point.
double _distanceNear(
  _Measured model,
  double t,
  double qx,
  double qy,
  Float64List at,
) {
  for (var i = 0; i < 4; i++) {
    _polynomialAt(model.kind, model._c, t, at);
    final rx = at[0] - qx, ry = at[1] - qy;
    final f = rx * at[2] + ry * at[3];
    final df = at[2] * at[2] + at[3] * at[3] + rx * at[4] + ry * at[5];
    if (df <= 0) break;
    t -= f / df;
  }
  _polynomialAt(model.kind, model._c, t, at);
  final rx = at[0] - qx, ry = at[1] - qy;
  return math.sqrt(rx * rx + ry * ry);
}

// Position, first and second derivative of the cubic or quad [c] at t.
void _polynomialAt(PathVerb kind, Float64List c, double t, Float64List out) {
  final u = 1 - t;
  if (kind == PathVerb.quad) {
    for (var k = 0; k < 2; k++) {
      out[k] = u * u * c[k] + 2 * u * t * c[2 + k] + t * t * c[4 + k];
      out[2 + k] = 2 * (u * (c[2 + k] - c[k]) + t * (c[4 + k] - c[2 + k]));
      out[4 + k] = 2 * (c[4 + k] - 2 * c[2 + k] + c[k]);
    }
    return;
  }
  _cubicAt(c, t, out);
  for (var k = 0; k < 2; k++) {
    out[4 + k] =
        6 * u * (c[4 + k] - 2 * c[2 + k] + c[k]) +
        6 * t * (c[6 + k] - 2 * c[4 + k] + c[2 + k]);
  }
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

  // Second-pass guesses of [kind] from the fit, for a curve from (sx, sy).
  // A quad raised to a cubic has the same shape, so a cubic whose control
  // points raise a quad tries the quad first, since Skia splits the two
  // differently unless they happen to split alike.
  List<(PathVerb, Float64List)> guesses(
    PathVerb kind,
    double sx,
    double sy,
    double unit,
  ) {
    if (kind == PathVerb.conic) {
      if (!hasConic) return const [];
      return [
        (PathVerb.conic, Float64List.fromList([cx, cy, p3x, p3y, conic[0], 0])),
      ];
    }
    final c = cubicPoints;
    return [
      if (raisesQuad(unit * 3e-3))
        (
          PathVerb.quad,
          Float64List.fromList([
            sx + (c[0] - sx) * 1.5,
            sy + (c[1] - sy) * 1.5,
            c[4],
            c[5],
            0,
          ]),
        ),
      (PathVerb.cubic, Float64List.fromList([...c, 0])),
    ];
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

// The second pass over the window ending [windowEnd], from each of
// [guesses] in turn. Their parameters are the curve's points after its
// start (and a conic's weight), plus a shift of its start distance when
// that start was predicted.
RecoveredCurve? _fitMeasured(
  ui.PathMetric metric,
  List<(PathVerb, Float64List)> guesses,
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
  if (guesses.isEmpty) return null;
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
    var kink = false;
    if (end > sampleStart) {
      (end, kink) = _settleEnd(model, p, metric, start, end, ds, qs, tolerance);
    }
    // An end a kink placed is exact, so a few samples past the window show
    // whether the fit holds to it, which mostly saves a second fit.
    if (end > windowEnd && windowEnd < total && kink) {
      final reach = math.min(start + (end - start) * 0.9999, total);
      final at = Float64List(4);
      final shift = exactStart ? 0.0 : p[model.shiftIndex];
      model._load(p);
      var holds = true;
      for (var i = 1; i <= 4 && holds; i++) {
        final d = _f32(windowEnd + (reach - windowEnd) * i / 4);
        final q = metric.getTangentForOffset(d)!.position;
        model._at(d - start - shift, at);
        final dx = at[0] - q.dx, dy = at[1] - q.dy;
        holds = dx * dx + dy * dy <= tolerance * tolerance;
      }
      if (holds) return math.min(end, total);
    }
    if (end > windowEnd && windowEnd < total) {
      // A curve predicted to end at the contour's end samples it exactly,
      // unless a kink places its end, short of a segment after it.
      sample(
        !kink && end >= total * (1 - 1e-6)
            ? total
            : math.min(start + (end - start) * 0.9999, total),
      );
      if (model.fit(p, ds, qs, unit, tolerance) > tolerance) return null;
      end = start + p[model.shiftIndex] + model.length(p);
      if (end > sampleStart) {
        (end, kink) = _settleEnd(
          model,
          p,
          metric,
          start,
          end,
          ds,
          qs,
          tolerance,
        );
      }
    }
    if (end > total + total * 1e-5 || end <= sampleStart) return null;
    if (kink) return math.min(end, total);
    return (end - total).abs() <= total * 1e-5 ? total : end;
  }

  sample(windowEnd);
  for (final (k, guess) in guesses) {
    for (final flip in const [false, true]) {
      final model = _Measured(k, sx, sy, exactStart: exactStart);
      final p = Float64List.fromList(guess);
      if (extend) model.extend(p, ds, qs, unit);
      // A guess standing just inside Skia's flatness, a little off a curve
      // just past it, is measured in other pieces, which a fit cannot
      // cross, so the split is tried the other way too.
      if (flip) {
        final stray = model.rootStray(p);
        if (stray.abs() > 2e-3) break;
        model.flatBias = stray > 0 ? stray + 1e-3 : stray - 1e-3;
      }
      var end = fit(model, p);
      // The fit must hold as Skia splits it.
      if (flip && end != null) {
        model.flatBias = 0;
        final r = Float64List(ds.length * 3);
        if (model._residuals(p, ds, qs, r) > tolerance) end = null;
      }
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
            Float64List.fromList([
              (q1x + q2x) / 2,
              (q1y + q2y) / 2,
              p[4],
              p[5],
            ]),
            1,
            end,
          );
        }
      }
      return model.curve(p, end);
    }
  }
  return null;
}

// Where the fitted curve [p] ends, moved from [end] to a kink in the
// metric's tangent near it, and whether a kink placed it. Skia maps
// distance to the parameter by chords, so sliding a curve's end along its
// tangent barely moves the samples, and the fit places the end loosely
// along it, which a corner after it shows plainly. The metric's tangent is
// the curve's up to its end and the next segment's after, so where the two
// meet at an angle, however slight, the tangent jumps between two adjacent
// distances, the first of which is the end.
(double, bool) _settleEnd(
  _Measured model,
  Float64List p,
  ui.PathMetric metric,
  double start,
  double end,
  Float64List ds,
  Float64List qs,
  double tolerance,
) {
  final total = metric.length;
  model._load(p);
  final shift = model.exactStart ? 0.0 : p[model.shiftIndex];
  final length = end - start - shift;
  final at = Float64List(4);
  // The sine of the metric's tangent away from the curve's continuation.
  double turn(double d) {
    final v = metric.getTangentForOffset(d)!.vector;
    model._at(d - start - shift, at);
    final l = math.sqrt(at[2] * at[2] + at[3] * at[3]);
    return l == 0 ? 0 : (at[2] * v.dy - at[3] * v.dx).abs() / l;
  }

  // From the last sample outward until the tangent has turned well off
  // the curve. An end placed past the turn has turned already, so the turn
  // is sought back to within the fitted window.
  var first = _f32(start + (end - start) * 0.9998);
  var base = turn(first);
  double far, turned;
  if (base > 1e-4) {
    far = first;
    turned = base;
    first = _f32(start + (end - start) * 0.99);
    base = turn(first);
  } else {
    var offset = math.max(length * 1e-4, tolerance * 4);
    while (true) {
      far = _f32(math.min(end + offset, total));
      turned = turn(far);
      if (turned > math.max(base * 128, 1.6e-4)) break;
      if (far >= total || offset > length / 4) return (end, false);
      offset *= 2;
    }
  }
  // The turn past what the fit's noise explains.
  final level = math.max(base * 8, 1e-5);
  if (!(turned > level)) return (end, false);
  // Adjacent distances either side of where the turn crosses [level].
  (double, double, double, double) crossing(
    double level,
    double lo,
    double hi,
  ) {
    var tlo = turn(lo), thi = turn(hi);
    while (true) {
      final mid = _f32((lo + hi) / 2);
      if (mid <= lo || mid >= hi) break;
      final t = turn(mid);
      if (t > level) {
        hi = mid;
        thi = t;
      } else {
        lo = mid;
        tlo = t;
      }
    }
    return (lo, hi, tlo, thi);
  }

  final (lo, hi, tlo, thi) = crossing(level, first, far);
  // A jump between adjacent distances well past the turn's own steps is a
  // kink, and the first of them the end. A turn that grows gradually is a
  // smooth join, where the next curve fits from an end a little off.
  final step = turn(_f32(hi + (hi - lo))) - thi;
  final jump = thi - tlo;
  if (!(jump >= level / 2 && jump > step.abs() * 4)) return (end, false);
  final settled = lo;
  if (settled >= total) return (end, false);
  if ((settled - end).abs() <= tolerance * 0.02) return (end, true);
  final k = model._tAt(settled - start - shift);
  final moved = Float64List.fromList(p);
  if (!model._extended(p, k, moved)) return (end, false);
  final r = Float64List(ds.length * 3);
  final worst = model._residuals(moved, ds, qs, r);
  if (worst > tolerance) return (end, false);
  p.setAll(0, moved);
  return (settled, true);
}

// Skia's measurement of one curve (SkContourMeasure). The curve's parameter
// range is split in halves while a piece is more than half a unit from flat,
// to a depth of eight, and distance along each piece is its chord, mapped
// linearly to the piece's parameter range.
final class _Measured {
  _Measured(this.kind, this.sx, this.sy, {this.exactStart = true});

  final PathVerb kind;
  final double sx, sy;

  // Whether the curve's start distance is exact rather than a parameter.
  final bool exactStart;

  // Added to Skia's half unit of flatness, to split a curve that stands
  // just inside it the other way.
  double flatBias = 0;

  // How far [p]'s control points stray from its chord past the half unit
  // at which the measurement splits it.
  double rootStray(Float64List p) {
    _load(p);
    switch (kind) {
      case PathVerb.cubic:
        return _cubicStray(_c) - 0.5;
      case PathVerb.quad:
        return _quadStray(_c) - 0.5;
      case PathVerb.conic:
        final at = _conicScratch;
        _conicAt(_c, _w, _tValue(_kMaxT >> 1), at);
        return math.max(
              (at[0] - (_c[0] + _c[4]) / 2).abs(),
              (at[1] - (_c[1] + _c[5]) / 2).abs(),
            ) -
            0.5;
      case PathVerb.line:
        return double.infinity;
    }
  }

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

  void _load(Float64List p) {
    _c[0] = sx;
    _c[1] = sy;
    for (var i = 0; i < pointParams; i++) {
      _c[i + 2] = p[i];
    }
    _w = kind == PathVerb.conic ? p[4] : 1;
    _leaf = 0;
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
          if (depth < 8 &&
              ((maxt - mint) >> 10) != 0 &&
              _cubicCurvy(q, 0.5 + flatBias)) {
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
          if (depth < 8 &&
              ((maxt - mint) >> 10) != 0 &&
              _quadCurvy(q, 0.5 + flatBias)) {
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
          final curvy =
              math.max((hx - mx).abs(), (hy - my).abs()) > 0.5 + flatBias;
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

  // The parameter at distance d, as Skia maps it.
  double _tAt(double d) {
    final n = _leafD.length;
    var k = _leaf < n && (_leaf == 0 || _leafD[_leaf - 1] < d) ? _leaf : 0;
    while (k < n - 1 && _leafD[k] < d) {
      k++;
    }
    _leaf = k;
    final d0 = k == 0 ? 0.0 : _leafD[k - 1];
    final t0 = k == 0 ? 0.0 : _leafT[k - 1];
    return t0 + (_leafT[k] - t0) * (d - d0) / (_leafD[k] - d0);
  }

  void _at(double d, Float64List out) {
    final t = _tAt(d);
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

  // At t on the loaded curve, its position, first and second derivative
  // into _e, and per shape parameter the derivatives of its position and
  // of its first derivative into _g, four to a parameter.
  final Float64List _e = Float64List(6);
  final Float64List _g = Float64List(24);

  void _derivatives(double t) {
    final c = _c, e = _e, g = _g;
    final u = 1 - t;
    switch (kind) {
      case PathVerb.cubic:
      case PathVerb.quad:
        _polynomialAt(kind, c, t, e);
        final cubic = kind == PathVerb.cubic;
        final n = cubic ? 3 : 2;
        for (var i = 0; i < n; i++) {
          // Bernstein weights of the point after the start, and their
          // derivatives.
          final double b, db;
          if (cubic) {
            b = i == 0 ? 3 * u * u * t : (i == 1 ? 3 * u * t * t : t * t * t);
            db = i == 0
                ? 3 * u * u - 6 * u * t
                : (i == 1 ? 6 * u * t - 3 * t * t : 3 * t * t);
          } else {
            b = i == 0 ? 2 * u * t : t * t;
            db = i == 0 ? 2 - 4 * t : 2 * t;
          }
          for (var a = 0; a < 2; a++) {
            final j = (i * 2 + a) * 4;
            g[j + a] = b;
            g[j + 1 - a] = 0;
            g[j + 2 + a] = db;
            g[j + 3 - a] = 0;
          }
        }
      case PathVerb.conic:
        final w = _w;
        final b0 = u * u, b1 = 2 * u * t, b2 = t * t;
        final db0 = -2 * u, db1 = 2 - 4 * t, db2 = 2 * t;
        final den = b0 + w * b1 + b2;
        final dden = db0 + w * db1 + db2;
        final ddden = 4 - 4 * w;
        for (var a = 0; a < 2; a++) {
          final p0 = c[a], p1 = c[2 + a], p2 = c[4 + a];
          final x = (b0 * p0 + w * b1 * p1 + b2 * p2) / den;
          final dx = (db0 * p0 + w * db1 * p1 + db2 * p2 - x * dden) / den;
          final ddx =
              (2 * p0 - 4 * w * p1 + 2 * p2 - 2 * dx * dden - x * ddden) / den;
          e[a] = x;
          e[2 + a] = dx;
          e[4 + a] = ddx;
          // The control point, then the end point, then the weight.
          final c1 = w * b1 / den, c2 = b2 / den;
          final j1 = a * 4, j2 = (2 + a) * 4;
          g[j1 + a] = c1;
          g[j1 + 1 - a] = 0;
          g[j1 + 2 + a] = (w * db1 - c1 * dden) / den;
          g[j1 + 3 - a] = 0;
          g[j2 + a] = c2;
          g[j2 + 1 - a] = 0;
          g[j2 + 2 + a] = (db2 - c2 * dden) / den;
          g[j2 + 3 - a] = 0;
          final dw = b1 * (p1 - x) / den;
          g[16 + a] = dw;
          g[18 + a] = (db1 * p1 - dw * dden - x * db1 - dx * b1) / den;
        }
      case PathVerb.line:
        break;
    }
  }

  // Per leaf and shape parameter, the derivative of the leaf's end
  // distance, through its chords.
  Float64List _dD = Float64List(0);
  final Float64List _dPrev = Float64List(12);
  final Float64List _dSum = Float64List(6);

  void _leafDerivatives() {
    final ns = shapeParams;
    final n = _leafD.length;
    if (_dD.length < n * ns) _dD = Float64List(n * ns * 2);
    _dPrev.fillRange(0, ns * 2, 0);
    _dSum.fillRange(0, ns, 0);
    var px = sx, py = sy;
    for (var l = 0; l < n; l++) {
      _derivatives(_leafT[l]);
      final x = _e[0], y = _e[1];
      final dx = x - px, dy = y - py;
      final len = math.sqrt(dx * dx + dy * dy);
      final ux = len == 0 ? 0.0 : dx / len, uy = len == 0 ? 0.0 : dy / len;
      for (var j = 0; j < ns; j++) {
        final gx = _g[j * 4], gy = _g[j * 4 + 1];
        _dSum[j] += ux * (gx - _dPrev[j * 2]) + uy * (gy - _dPrev[j * 2 + 1]);
        _dPrev[j * 2] = gx;
        _dPrev[j * 2 + 1] = gy;
        _dD[l * ns + j] = _dSum[j];
      }
      px = x;
      py = y;
    }
  }

  // The residuals of [p] at the samples into [r], as [_residuals] gives
  // them, and their derivatives in the first [np] parameters into [jac],
  // one row of r's length per parameter: the shape parameters, then the
  // start shift. The leaf structure is held, so distance moves with the
  // parameters only through the leaves' chords.
  double _jacobian(
    Float64List p,
    Float64List ds,
    Float64List qs,
    Float64List r,
    Float64List jac,
    int np,
  ) {
    _load(p);
    if (_leafD.isEmpty) return double.infinity;
    _leafDerivatives();
    final ns = shapeParams;
    final shift = exactStart ? 0.0 : p[shiftIndex];
    final m = ds.length * 3;
    final weight = _tangentWeight;
    var worst = 0.0;
    for (var i = 0; i < ds.length; i++) {
      final d = ds[i] - shift;
      final t = _tAt(d);
      final k = _leaf;
      final d0 = k == 0 ? 0.0 : _leafD[k - 1];
      final t0 = k == 0 ? 0.0 : _leafT[k - 1];
      final length = _leafD[k] - d0;
      final rate = (_leafT[k] - t0) / length;
      final alpha = (d - d0) / length;
      _derivatives(t);
      final vx = _e[2], vy = _e[3], ax = _e[4], ay = _e[5];
      final rx = _e[0] - qs[i * 4], ry = _e[1] - qs[i * 4 + 1];
      final qtx = qs[i * 4 + 2], qty = qs[i * 4 + 3];
      final tl = math.sqrt(vx * vx + vy * vy);
      final f = tl == 0 ? 0.0 : weight * (vx * qty - vy * qtx) / tl;
      r[i * 3] = rx;
      r[i * 3 + 1] = ry;
      r[i * 3 + 2] = f;
      worst = math.max(worst, math.sqrt(rx * rx + ry * ry));
      // The tangent residual's gradient in the first derivative.
      final fx = tl == 0 ? 0.0 : (weight * qty - f * vx / tl) / tl;
      final fy = tl == 0 ? 0.0 : (-weight * qtx - f * vy / tl) / tl;
      for (var j = 0; j < np; j++) {
        double dt, dcx = 0, dcy = 0, dvx = 0, dvy = 0;
        if (j < ns) {
          final dd0 = k == 0 ? 0.0 : _dD[(k - 1) * ns + j];
          final dd1 = _dD[k * ns + j];
          dt = -rate * (dd0 + alpha * (dd1 - dd0));
          dcx = _g[j * 4];
          dcy = _g[j * 4 + 1];
          dvx = _g[j * 4 + 2];
          dvy = _g[j * 4 + 3];
        } else {
          dt = -rate;
        }
        jac[j * m + i * 3] = dcx + vx * dt;
        jac[j * m + i * 3 + 1] = dcy + vy * dt;
        jac[j * m + i * 3 + 2] = fx * (dvx + ax * dt) + fy * (dvy + ay * dt);
      }
    }
    return worst;
  }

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

  // Damped Gauss-Newton; returns the largest remaining distance from a
  // sample to the simulated measurement.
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
    final r = Float64List(m), rp = Float64List(m);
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
    // The cost weighs tangents too, which a start predicted a little early
    // reads off the previous curve, so the fit can trade the samples'
    // positions, which are what must fit, for them. The iterate placing the
    // samples best is kept.
    var bestWorst = worst;
    final best = Float64List.fromList(p);
    var current = cost(r);
    var lambda = 1e-9;
    final jtj = Float64List(np * np), jtr = Float64List(np);
    for (var iter = 0; iter < 30; iter++) {
      final bestBefore = bestWorst;
      _jacobian(p, ds, qs, r, jac, np);
      for (var i = 0; i < np; i++) {
        for (var j = i; j < np; j++) {
          var s = 0.0;
          for (var e = 0; e < m; e++) {
            s += jac[i * m + e] * jac[j * m + e];
          }
          jtj[i * np + j] = jtj[j * np + i] = s;
        }
        var g = 0.0;
        for (var e = 0; e < m; e++) {
          g += jac[i * m + e] * r[e];
        }
        jtr[i] = g;
      }
      var accepted = false;
      for (var attempt = 0; attempt < 8; attempt++) {
        for (var i = 0; i < np; i++) {
          for (var j = 0; j < np; j++) {
            final s = jtj[i * np + j];
            a[i * (np + 1) + j] = i == j ? s * (1 + lambda) : s;
          }
          a[i * (np + 1) + np] = -jtr[i];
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
          if (w < bestWorst) {
            bestWorst = w;
            best.setAll(0, p);
          }
          lambda = math.max(lambda / 10, 1e-12);
          break;
        }
        lambda *= 10;
      }
      if (!accepted) break;
      // A wrong model or a window running past the curve stalls far out.
      if (iter >= 5 && worst > tolerance * 50) break;
      // Once the samples sit well within tolerance, gains are in the
      // tangents, which need not fit as closely; nor is a fit that leaves
      // a placement that already fit worth following.
      if (iter >= 3 &&
          bestWorst <= tolerance * 0.25 &&
          bestWorst > bestBefore * 0.9) {
        break;
      }
      if (bestBefore <= tolerance * 0.5 &&
          worst > bestBefore * 2 &&
          worst > tolerance) {
        break;
      }
    }
    if (bestWorst < worst) {
      p.setAll(0, best);
      worst = bestWorst;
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

// How far a cubic's control points stray from its chord, by Skia's cheap
// distance; past half a unit, the measurement splits it.
double _cubicStray(Float64List q) {
  double stray(double px, double py, double x, double y) =>
      math.max((x - px).abs(), (y - py).abs());
  return math.max(
    stray(q[2], q[3], q[0] + (q[6] - q[0]) / 3, q[1] + (q[7] - q[1]) / 3),
    stray(
      q[4],
      q[5],
      q[0] + (q[6] - q[0]) * 2 / 3,
      q[1] + (q[7] - q[1]) * 2 / 3,
    ),
  );
}

bool _cubicCurvy(Float64List q, double limit) => _cubicStray(q) > limit;

double _quadStray(Float64List q) {
  final dx = q[2] / 2 - (q[0] + q[4]) / 4;
  final dy = q[3] / 2 - (q[1] + q[5]) / 4;
  return math.max(dx.abs(), dy.abs());
}

bool _quadCurvy(Float64List q, double limit) => _quadStray(q) > limit;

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
