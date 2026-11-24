// Mirrors the color glyph shader (shaders/flutter_scene_canvas_color_glyph
// .frag) in doubles, for tests and for checking the GPU against the CPU. The
// program layout is documented there and written by color_glyphs.dart.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/src/text/area_coverage.dart';

/// A premultiplied or straight RGBA color in [0, 1].
final class Rgba {
  const Rgba(this.r, this.g, this.b, this.a);

  static const transparent = Rgba(0, 0, 0, 0);

  final double r, g, b, a;

  Rgba operator *(double k) => Rgba(r * k, g * k, b * k, a * k);
  Rgba operator +(Rgba o) => Rgba(r + o.r, g + o.g, b + o.b, a + o.a);

  /// Componentwise product, which tints a premultiplied color by another.
  Rgba times(Rgba o) => Rgba(r * o.r, g * o.g, b * o.b, a * o.a);

  Rgba premultiplied() => Rgba(r * a, g * a, b * a, a);

  Rgba clamped() => Rgba(
    r.clamp(0.0, 1.0),
    g.clamp(0.0, 1.0),
    b.clamp(0.0, 1.0),
    a.clamp(0.0, 1.0),
  );

  @override
  String toString() =>
      'Rgba(${r.toStringAsFixed(4)}, ${g.toStringAsFixed(4)}, '
      '${b.toStringAsFixed(4)}, ${a.toStringAsFixed(4)})';
}

/// The premultiplied color the color glyph [program] paints over the
/// axis-aligned box of [boxW] by [boxH] font units centered on ([px],
/// [py]), with [foreground] (straight RGBA) where a layer asks for it.
Rgba colorCoverage(
  Float32List program,
  double px,
  double py,
  double boxW,
  double boxH,
  Rgba foreground,
) {
  double at(int texel, int component) => program[texel * 4 + component];

  var remaining = at(1, 0).round();
  var cursor = at(1, 1).round();
  var acc = Rgba.transparent;
  final groups = <Rgba>[];
  while (remaining > 0) {
    final kind = at(cursor, 0).round();
    if (kind <= 1) {
      final clips = at(cursor, 1).round();
      final offsets = [
        at(cursor, 2),
        at(cursor, 3),
        at(cursor + 1, 0),
        at(cursor + 1, 1),
      ];
      var coverage = 1.0;
      for (var k = 0; k < clips && coverage > 0; k++) {
        coverage *= _clipCoverage(
          program,
          offsets[k].round(),
          px,
          py,
          boxW,
          boxH,
        );
      }
      var color = Rgba.transparent;
      if (coverage > 0) {
        if (kind == 1) {
          color = _gradient(
            program,
            at(cursor + 1, 3).round(),
            px,
            py,
            foreground,
          );
        } else {
          final c = Rgba(
            at(cursor + 2, 0),
            at(cursor + 2, 1),
            at(cursor + 2, 2),
            at(cursor + 2, 3),
          );
          final straight = at(cursor + 1, 2) > 0.5
              ? Rgba(
                  foreground.r,
                  foreground.g,
                  foreground.b,
                  foreground.a * c.a,
                )
              : c;
          color = straight.premultiplied();
        }
      }
      final src = color * coverage.clamp(0.0, 1.0);
      acc = src + acc * (1 - src.a);
      cursor += 3;
    } else if (kind == 2) {
      groups.add(acc);
      acc = Rgba.transparent;
      cursor += 1;
    } else {
      final dst = groups.isEmpty ? Rgba.transparent : groups.removeLast();
      acc = composite(acc, dst, at(cursor, 1).round());
      cursor += 1;
    }
    remaining--;
  }
  return acc;
}

double _clipCoverage(
  Float32List program,
  int clip,
  double px,
  double py,
  double boxW,
  double boxH,
) {
  final o = clip * 4;
  if (px + boxW < program[o] ||
      px - boxW > program[o + 2] ||
      py + boxH < program[o + 1] ||
      py - boxH > program[o + 3]) {
    return 0;
  }
  return areaCoverage(Float32List.sublistView(program, o), px, py, boxW, boxH);
}

double _extend(double t, int extend) {
  if (extend == 1) return t - t.floorToDouble();
  if (extend == 2) {
    final folded = t.abs() % 2;
    return folded > 1 ? 2 - folded : folded;
  }
  return t.clamp(0.0, 1.0);
}

Rgba _stopColor(Float32List p, int texel, Rgba foreground) {
  final o = texel * 4;
  final c = Rgba(p[o + 4], p[o + 5], p[o + 6], p[o + 7]);
  final straight = p[o + 1] > 0.5
      ? Rgba(foreground.r, foreground.g, foreground.b, foreground.a * c.a)
      : c;
  return straight.premultiplied();
}

Rgba _evalStops(Float32List p, int stops, int count, double t, Rgba fg) {
  var previous = p[stops * 4];
  var previousColor = _stopColor(p, stops, fg);
  if (t <= previous) return previousColor;
  var color = previousColor;
  for (var i = 1; i < count; i++) {
    final texel = stops + 2 * i;
    final offset = p[texel * 4];
    final c = _stopColor(p, texel, fg);
    if (t < offset) {
      final span = offset - previous;
      final k = span > 0 ? (t - previous) / span : 0.0;
      return previousColor * (1 - k) + c * k;
    }
    color = c;
    previous = offset;
    previousColor = c;
  }
  return color;
}

Rgba _gradient(Float32List p, int gradient, double px, double py, Rgba fg) {
  double at(int texel, int component) => p[(gradient + texel) * 4 + component];
  final kind = at(0, 0).round();
  final extend = at(0, 1).round();
  final count = at(0, 2).round();
  final qx = at(1, 0) * px + at(1, 2) * py + at(2, 0);
  final qy = at(1, 1) * px + at(1, 3) * py + at(2, 1);
  double t;
  if (kind == 0) {
    final dx = at(3, 2) - at(3, 0), dy = at(3, 3) - at(3, 1);
    final length2 = dx * dx + dy * dy;
    if (length2 <= 0) return Rgba.transparent;
    t = ((qx - at(3, 0)) * dx + (qy - at(3, 1)) * dy) / length2;
  } else if (kind == 1) {
    final c0x = at(3, 0), c0y = at(3, 1), r0 = at(3, 2);
    final cdx = at(3, 3) - c0x, cdy = at(4, 0) - c0y;
    final dr = at(4, 1) - r0;
    final pdx = qx - c0x, pdy = qy - c0y;
    final a = cdx * cdx + cdy * cdy - dr * dr;
    final b = pdx * cdx + pdy * cdy + r0 * dr;
    final c = pdx * pdx + pdy * pdy - r0 * r0;
    if (a.abs() > 1e-9) {
      final disc = b * b - a * c;
      if (disc < 0) return Rgba.transparent;
      final root = math.sqrt(disc);
      final t1 = (b + root) / a, t2 = (b - root) / a;
      t = r0 + t1 * dr >= 0 ? t1 : t2;
    } else {
      if (b.abs() <= 1e-9) return Rgba.transparent;
      t = 0.5 * c / b;
    }
    if (r0 + t * dr < 0) return Rgba.transparent;
  } else {
    final span = at(3, 3) - at(3, 2);
    if (span.abs() <= 1e-9) return Rgba.transparent;
    var angle = math.atan2(qy - at(3, 1), qx - at(3, 0));
    if (angle < 0) angle += 2 * math.pi;
    t = (angle - at(3, 2)) / span;
  }
  return _evalStops(p, gradient + 5, count, _extend(t, extend), fg);
}

double _luminosity(double r, double g, double b) =>
    0.299 * r + 0.587 * g + 0.114 * b;

List<double> _clipColor(List<double> c) {
  final l = _luminosity(c[0], c[1], c[2]);
  final lo = math.min(math.min(c[0], c[1]), c[2]);
  final hi = math.max(math.max(c[0], c[1]), c[2]);
  var r = c;
  if (lo < 0 && l - lo > 0) {
    r = [for (final v in r) l + (v - l) * l / (l - lo)];
  }
  if (hi > 1 && hi - l > 0) {
    r = [for (final v in r) l + (v - l) * (1 - l) / (hi - l)];
  }
  return r;
}

List<double> _setLuminosity(List<double> c, double l) {
  final d = l - _luminosity(c[0], c[1], c[2]);
  return _clipColor([for (final v in c) v + d]);
}

double _saturation(List<double> c) =>
    math.max(math.max(c[0], c[1]), c[2]) - math.min(math.min(c[0], c[1]), c[2]);

List<double> _setSaturation(List<double> c, double s) {
  final lo = math.min(math.min(c[0], c[1]), c[2]);
  final hi = math.max(math.max(c[0], c[1]), c[2]);
  return [for (final v in c) hi > lo ? (v - lo) * s / (hi - lo) : 0.0];
}

double _blend(double s, double d, int mode) {
  switch (mode) {
    case 13:
      return s + d - s * d;
    case 14:
      return d <= 0.5 ? 2 * s * d : 1 - 2 * (1 - s) * (1 - d);
    case 15:
      return math.min(s, d);
    case 16:
      return math.max(s, d);
    case 17:
      return d <= 0 ? 0 : (s >= 1 ? 1 : math.min(1, d / (1 - s)));
    case 18:
      return d >= 1 ? 1 : (s <= 0 ? 0 : 1 - math.min(1, (1 - d) / s));
    case 19:
      return s <= 0.5 ? 2 * s * d : 1 - 2 * (1 - s) * (1 - d);
    case 20:
      if (s <= 0.5) return d - (1 - 2 * s) * d * (1 - d);
      final dd = d <= 0.25 ? ((16 * d - 12) * d + 4) * d : math.sqrt(d);
      return d + (2 * s - 1) * (dd - d);
    case 21:
      return (s - d).abs();
    case 22:
      return s + d - 2 * s * d;
    default:
      return s * d;
  }
}

/// [src] composited over [dst] (both premultiplied) by COLR composite
/// [mode], as the shader does.
Rgba composite(Rgba src, Rgba dst, int mode) {
  final sa = src.a, da = dst.a;
  Rgba r;
  switch (mode) {
    case 0:
      r = Rgba.transparent;
    case 1:
      r = src;
    case 2:
      r = dst;
    case 4:
      r = dst + src * (1 - da);
    case 5:
      r = src * da;
    case 6:
      r = dst * sa;
    case 7:
      r = src * (1 - da);
    case 8:
      r = dst * (1 - sa);
    case 9:
      r = src * da + dst * (1 - sa);
    case 10:
      r = dst * sa + src * (1 - da);
    case 11:
      r = src * (1 - da) + dst * (1 - sa);
    case 12:
      final sum = src + dst;
      r = Rgba(
        math.min(sum.r, 1),
        math.min(sum.g, 1),
        math.min(sum.b, 1),
        math.min(sum.a, 1),
      );
    default:
      if (mode < 13) {
        r = src + dst * (1 - sa);
        break;
      }
      final us = sa > 0
          ? [src.r / sa, src.g / sa, src.b / sa]
          : [0.0, 0.0, 0.0];
      final ud = da > 0
          ? [dst.r / da, dst.g / da, dst.b / da]
          : [0.0, 0.0, 0.0];
      var b = [for (var i = 0; i < 3; i++) _blend(us[i], ud[i], mode)];
      if (mode == 24) {
        b = _setLuminosity(
          _setSaturation(us, _saturation(ud)),
          _luminosity(ud[0], ud[1], ud[2]),
        );
      } else if (mode == 25) {
        b = _setLuminosity(
          _setSaturation(ud, _saturation(us)),
          _luminosity(ud[0], ud[1], ud[2]),
        );
      } else if (mode == 26) {
        b = _setLuminosity(us, _luminosity(ud[0], ud[1], ud[2]));
      } else if (mode == 27) {
        b = _setLuminosity(ud, _luminosity(us[0], us[1], us[2]));
      }
      double channel(int i) =>
          sa * da * b[i] + sa * (1 - da) * us[i] + (1 - sa) * da * ud[i];
      r = Rgba(channel(0), channel(1), channel(2), sa + da - sa * da);
  }
  return r.clamped();
}
