// A CPU implementation of the curve lane's coverage, line for line the
// fragment shader shaders/flutter_scene_canvas_glyph.frag in doubles, for
// tests and for checking the shader's output.

import 'dart:math' as math;
import 'dart:typed_data';

/// The parameter in [0, 1] where the monotone quadratic `a t^2 + b t + c`
/// equals [target].
double monotoneRoot(double a, double b, double c, double target) {
  final cc = c - target;
  if (a.abs() < 1e-12 * (b.abs() + 1e-30)) {
    return b == 0 ? 0 : (-cc / b).clamp(0.0, 1.0);
  }
  final disc = math.max(b * b - 4 * a * cc, 0.0);
  final q = -0.5 * (b + (b < 0 ? -1 : 1) * math.sqrt(disc));
  final t1 = q / a;
  final t2 = q == 0 ? t1 : cc / q;
  // The root inside [0, 1]; a monotone piece has exactly one there.
  final d1 = t1 < 0 ? -t1 : (t1 > 1 ? t1 - 1 : 0);
  final d2 = t2 < 0 ? -t2 : (t2 > 1 ? t2 - 1 : 0);
  return (d1 <= d2 ? t1 : t2).clamp(0.0, 1.0);
}

/// The exact fraction of the axis-aligned box of [boxW] by [boxH] font
/// units centered on ([px], [py]) that the glyph block [texels] covers.
double areaCoverage(
  Float32List texels,
  double px,
  double py,
  double boxW,
  double boxH,
) {
  final minY = texels[1], maxY = texels[3];
  final bands = texels[4].round();
  final windows = texels[5].round();
  final bandSize = math.max((maxY - minY) / bands, 1e-6);
  final y0 = py - boxH / 2, y1 = py + boxH / 2;
  final b0 = ((y0 - minY) / bandSize).floor().clamp(0, bands - 1);
  final b1 = ((y1 - minY) / bandSize).floor().clamp(0, bands - 1);

  var total = 0.0;
  // The rows the box spans: up to two bands, each clipped to its range, or
  // the window of bands around it or the every-curve list clipped to the box.
  final windowed = b1 - b0 < 5 && windows > 0;
  final visits = b1 - b0 > 1
      ? [(windowed ? bands + 1 + (b0 >> 1) : bands, y0, y1)]
      : [
          for (var b = b0; b <= b1; b++)
            (
              b,
              b == 0 ? y0 : math.max(y0, minY + b * bandSize),
              b == bands - 1 ? y1 : math.min(y1, minY + (b + 1) * bandSize),
            ),
        ];
  for (final (band, sliceLo, sliceHi) in visits) {
    if (sliceHi <= sliceLo) continue;
    final h = 2 + band;
    final count = texels[h * 4].round();
    final split = texels[h * 4 + 3];
    // Left of the split, sum crossings to the sample's left through the
    // ascending list; otherwise to its right through the descending one.
    final left = px < split;
    final list = (left ? texels[h * 4 + 2] : texels[h * 4 + 1]).round();
    final lo = (sliceLo - py) / boxH, hi = (sliceHi - py) / boxH;
    for (var i = 0; i < count; i++) {
      final c = texels[list + i].round();
      final u1 = (texels[c * 4] - px) / boxW,
          v1 = (texels[c * 4 + 1] - py) / boxH;
      final u2 = (texels[c * 4 + 2] - px) / boxW,
          v2 = (texels[c * 4 + 3] - py) / boxH;
      final u3 = (texels[c * 4 + 4] - px) / boxW,
          v3 = (texels[c * 4 + 5] - py) / boxH;
      final uMin = math.min(u1, math.min(u2, u3));
      final uMax = math.max(u1, math.max(u2, u3));
      if (left ? uMin >= 0.5 : uMax <= -0.5) break;
      final va = v1.clamp(lo, hi), vb = v3.clamp(lo, hi);
      if (va == vb) continue;
      if (uMax <= -0.5) {
        total += left ? vb - va : 0;
        continue;
      }
      if (uMin >= 0.5) {
        total += left ? 0 : va - vb;
        continue;
      }
      // Power basis: p(t) = a t^2 + b t + c.
      final au = u1 - 2 * u2 + u3, bu = 2 * (u2 - u1);
      final av = v1 - 2 * v2 + v3, bv = 2 * (v2 - v1);
      final ta = va == v1 ? 0.0 : monotoneRoot(av, bv, v1, va);
      final tb = vb == v3 ? 1.0 : monotoneRoot(av, bv, v1, vb);
      final cuts = <double>[ta];
      for (final edge in const [-0.5, 0.5]) {
        final t = monotoneRoot(au, bu, u1, edge);
        if (t > ta && t < tb) cuts.add(t);
      }
      cuts
        ..add(tb)
        ..sort();
      double u(double t) => (au * t + bu) * t + u1;
      double v(double t) => (av * t + bv) * t + v1;
      double dv(double t) => 2 * av * t + bv;
      for (var k = 0; k + 1 < cuts.length; k++) {
        final s0 = cuts[k], s1 = cuts[k + 1];
        if (s1 <= s0) continue;
        final m = 0.5 * (s0 + s1), r = 0.5 * (s1 - s0) / math.sqrt(3);
        final delta = v(s1) - v(s0);
        final um = u(m);
        if (um <= -0.5) {
          total += left ? delta : 0;
        } else if (um >= 0.5) {
          total += left ? 0 : -delta;
        } else {
          // Two-point Gauss-Legendre is exact for the cubic u(t) v'(t).
          final integral =
              0.5 * (s1 - s0) * (u(m - r) * dv(m - r) + u(m + r) * dv(m + r));
          total += left ? 0.5 * delta - integral : -(0.5 * delta + integral);
        }
      }
    }
  }
  return total.abs().clamp(0.0, 1.0);
}
