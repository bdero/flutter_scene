import 'dart:math' as math;
import 'dart:typed_data';

import 'font_data.dart';
import 'gvar.dart';
import 'outline.dart';

const int _onCurve = 0x01;
const int _xShort = 0x02;
const int _yShort = 0x04;
const int _repeat = 0x08;
const int _xSame = 0x10;
const int _ySame = 0x20;
const int _cubic = 0x80;

const int _argsAreWords = 0x0001;
const int _argsAreXY = 0x0002;
const int _haveScale = 0x0008;
const int _moreComponents = 0x0020;
const int _haveXYScale = 0x0040;
const int _haveTwoByTwo = 0x0080;
const int _scaledOffset = 0x0800;

/// Simple glyph flag set when contours may overlap.
const int glyfOverlapSimple = 0x40;

/// Composite glyph flag set when components may overlap.
const int glyfOverlapCompound = 0x0400;

/// The deepest component nesting followed, and the most points a decomposed
/// glyph may have.
const int _maxDepth = 16;
const int _maxPoints = 1 << 16;
const int _maxComponents = 1 << 16;

/// A glyph's points after decomposing components: contour end indices, and
/// per point its position and flags.
final class GlyfPoints {
  GlyfPoints(
    this.x,
    this.y,
    this.flags,
    this.endPoints, {
    this.overlaps = false,
    this.phantomLeftDelta = 0,
    this.advanceDelta = 0,
  });

  final Float64List x;
  final Float64List y;

  /// Per point, [_onCurve] and [_cubic] bits.
  final Uint8List flags;

  /// The index of each contour's last point.
  final List<int> endPoints;

  /// Whether the font marks the glyph's contours or components as
  /// overlapping.
  final bool overlaps;

  /// The left horizontal phantom point's variation adjustment.
  final double phantomLeftDelta;

  /// The advance adjustment from the horizontal phantom points.
  final double advanceDelta;

  int get length => x.length;
}

/// The `glyf` and `loca` tables.
final class GlyfTable {
  GlyfTable(
    this._glyf,
    FontBytes loca, {
    required bool longOffsets,
    required int numGlyphs,
  }) : _offsets = _readLoca(loca, longOffsets, numGlyphs);

  final FontBytes _glyf;
  final Uint32List _offsets;

  int get numGlyphs => _offsets.length - 1;

  // A short loca holds fewer glyphs than maxp counts, as the reference
  // reads it; the glyphs past it are empty.
  static Uint32List _readLoca(FontBytes loca, bool long, int numGlyphs) {
    final count = math.min(numGlyphs + 1, loca.length ~/ (long ? 4 : 2));
    if (count < 2) return Uint32List(1);
    final out = Uint32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = long ? loca.u32(i * 4) : loca.u16(i * 2) * 2;
    }
    return out;
  }

  FontBytes? _glyph(int glyph) {
    if (glyph < 0 || glyph >= numGlyphs) return null;
    final start = _offsets[glyph], end = _offsets[glyph + 1];
    // A glyph running past the table is empty, as the reference reads it.
    if (end <= start || end > _glyf.length) return null;
    return _glyf.sub(start, end - start);
  }

  /// The glyph's decomposed points, or null for an empty glyph.
  GlyfPoints? points(
    int glyph, {
    GvarTable? variations,
    Float64List? coordinates,
  }) {
    final out = _PointList();
    final overlaps = _append(
      glyph,
      out,
      0,
      variations,
      coordinates,
      _ComponentBudget(),
    );
    if (out.length == 0) return null;
    return GlyfPoints(
      Float64List.fromList(out.x),
      Float64List.fromList(out.y),
      Uint8List.fromList(out.flags),
      out.ends,
      overlaps: overlaps,
      phantomLeftDelta: out.phantomLeftDelta,
      advanceDelta: out.advanceDelta,
    );
  }

  /// The advance adjustment from the glyph's horizontal phantom points.
  double advanceDelta(
    int glyph,
    GvarTable variations,
    Float64List coordinates,
  ) {
    final out = _PointList();
    _append(glyph, out, 0, variations, coordinates, _ComponentBudget());
    return out.advanceDelta;
  }

  /// Whether the glyph is a composite.
  bool isComposite(int glyph) {
    final data = _glyph(glyph);
    return data != null && data.i16(0) < 0;
  }

  /// The default horizontal bound used to place the left phantom point.
  int xMin(int glyph) => _glyph(glyph)?.i16(2) ?? 0;

  // Appends [glyph]'s points to [out], returning whether any part is marked
  // overlapping.
  bool _append(
    int glyph,
    _PointList out,
    int depth,
    GvarTable? variations,
    Float64List? coordinates,
    _ComponentBudget budget,
  ) {
    if (depth > _maxDepth) {
      throw const FontFormatException('glyph components nest too deeply');
    }
    final data = _glyph(glyph);
    if (data == null) {
      if (variations != null && coordinates != null) {
        out.setPhantoms(variations.apply(glyph, [], [], [], coordinates), 0);
      }
      return false;
    }
    final contours = data.i16(0);
    return contours >= 0
        ? _appendSimple(data, glyph, contours, out, variations, coordinates)
        : _appendComposite(
            data,
            glyph,
            out,
            depth,
            variations,
            coordinates,
            budget,
          );
  }

  bool _appendSimple(
    FontBytes data,
    int glyph,
    int contours,
    _PointList out,
    GvarTable? variations,
    Float64List? coordinates,
  ) {
    if (contours == 0) {
      if (variations != null && coordinates != null) {
        out.setPhantoms(variations.apply(glyph, [], [], [], coordinates), 0);
      }
      return false;
    }
    final base = out.length;
    data.check(10, contours * 2 + 2);
    var o = 10;
    final ends = <int>[];
    var last = -1;
    for (var i = 0; i < contours; i++) {
      final end = data.u16(o);
      o += 2;
      if (end < last) {
        throw const FontFormatException('contour ends out of order');
      }
      ends.add(end);
      last = end;
    }
    final count = last + 1;
    if (base + count > _maxPoints) {
      throw const FontFormatException('glyph has too many points');
    }
    o += 2 + data.u16(o);
    final flags = Uint8List(count);
    var overlaps = false;
    for (var i = 0; i < count;) {
      final f = data.u8(o++);
      if (i == 0 && f & glyfOverlapSimple != 0) overlaps = true;
      flags[i++] = f;
      if (f & _repeat != 0) {
        var n = data.u8(o++);
        while (n-- > 0 && i < count) {
          flags[i++] = f;
        }
      }
    }
    var x = 0;
    final xs = Float64List(count), ys = Float64List(count);
    for (var i = 0; i < count; i++) {
      final f = flags[i];
      if (f & _xShort != 0) {
        final dx = data.u8(o++);
        x += f & _xSame != 0 ? dx : -dx;
      } else if (f & _xSame == 0) {
        x += data.i16(o);
        o += 2;
      }
      xs[i] = x.toDouble();
    }
    var y = 0;
    for (var i = 0; i < count; i++) {
      final f = flags[i];
      if (f & _yShort != 0) {
        final dy = data.u8(o++);
        y += f & _ySame != 0 ? dy : -dy;
      } else if (f & _ySame == 0) {
        y += data.i16(o);
        o += 2;
      }
      ys[i] = y.toDouble();
    }
    final delta = variations != null && coordinates != null
        ? variations.apply(glyph, xs, ys, ends, coordinates)
        : null;
    if (delta != null) out.setPhantoms(delta, count);
    for (var i = 0; i < count; i++) {
      out.add(
        delta?.x[i] ?? xs[i],
        delta?.y[i] ?? ys[i],
        flags[i] & (_onCurve | _cubic),
      );
    }
    for (final end in ends) {
      out.ends.add(base + end);
    }
    return overlaps;
  }

  bool _appendComposite(
    FontBytes data,
    int glyph,
    _PointList out,
    int depth,
    GvarTable? variations,
    Float64List? coordinates,
    _ComponentBudget budget,
  ) {
    var o = 10;
    var overlaps = false;
    final components = <_Component>[];
    while (true) {
      budget.consume();
      final flags = data.u16(o);
      final component = data.u16(o + 2);
      o += 4;
      if (flags & glyfOverlapCompound != 0) overlaps = true;
      int arg1, arg2;
      if (flags & _argsAreWords != 0) {
        arg1 = flags & _argsAreXY != 0 ? data.i16(o) : data.u16(o);
        arg2 = flags & _argsAreXY != 0 ? data.i16(o + 2) : data.u16(o + 2);
        o += 4;
      } else {
        arg1 = flags & _argsAreXY != 0 ? data.i8(o) : data.u8(o);
        arg2 = flags & _argsAreXY != 0 ? data.i8(o + 1) : data.u8(o + 1);
        o += 2;
      }
      var a = 1.0, b = 0.0, c = 0.0, d = 1.0;
      if (flags & _haveScale != 0) {
        a = d = data.f2dot14(o);
        o += 2;
      } else if (flags & _haveXYScale != 0) {
        a = data.f2dot14(o);
        d = data.f2dot14(o + 2);
        o += 4;
      } else if (flags & _haveTwoByTwo != 0) {
        a = data.f2dot14(o);
        b = data.f2dot14(o + 2);
        c = data.f2dot14(o + 4);
        d = data.f2dot14(o + 6);
        o += 8;
      }
      components.add(_Component(flags, component, arg1, arg2, a, b, c, d));
      if (flags & _moreComponents == 0) break;
    }
    final delta = variations != null && coordinates != null
        ? variations.apply(
            glyph,
            [for (final c in components) c.arg1.toDouble()],
            [for (final c in components) c.arg2.toDouble()],
            [],
            coordinates,
          )
        : null;
    if (delta != null) out.setPhantoms(delta, components.length);
    for (var p = 0; p < components.length; p++) {
      final component = components[p];
      final flags = component.flags;
      final arg1 = component.arg1, arg2 = component.arg2;
      final a = component.a, b = component.b, c = component.c, d = component.d;
      final transformed =
          flags & (_haveScale | _haveXYScale | _haveTwoByTwo) != 0;
      final child = _PointList();
      if (_append(
        component.glyph,
        child,
        depth + 1,
        variations,
        coordinates,
        budget,
      )) {
        overlaps = true;
      }
      if (transformed) {
        for (var i = 0; i < child.length; i++) {
          final x = child.x[i], y = child.y[i];
          child.x[i] = a * x + c * y;
          child.y[i] = b * x + d * y;
        }
      }
      double dx, dy;
      if (flags & _argsAreXY != 0) {
        final offsetX = delta?.x[p] ?? arg1.toDouble();
        final offsetY = delta?.y[p] ?? arg2.toDouble();
        if (transformed && flags & _scaledOffset != 0) {
          // The offset is in the component's space and scales with it.
          dx = a * offsetX + c * offsetY;
          dy = b * offsetX + d * offsetY;
        } else {
          dx = offsetX;
          dy = offsetY;
        }
      } else {
        // Point matching: point arg1 of the components so far meets the
        // child's point arg2. Each composite decomposes into a fresh list,
        // so its points start at zero.
        if (arg1 >= out.length || arg2 >= child.length) {
          throw const FontFormatException(
            'component anchor point out of range',
          );
        }
        dx = out.x[arg1] - child.x[arg2];
        dy = out.y[arg1] - child.y[arg2];
      }
      final base = out.length;
      if (base + child.length > _maxPoints) {
        throw const FontFormatException('glyph has too many points');
      }
      for (var i = 0; i < child.length; i++) {
        out.add(child.x[i] + dx, child.y[i] + dy, child.flags[i]);
      }
      for (final end in child.ends) {
        out.ends.add(base + end);
      }
    }
    return overlaps;
  }
}

final class _ComponentBudget {
  var remaining = _maxComponents;

  void consume() {
    if (remaining-- == 0) {
      throw const FontFormatException('glyph expands too many components');
    }
  }
}

final class _Component {
  _Component(
    this.flags,
    this.glyph,
    this.arg1,
    this.arg2,
    this.a,
    this.b,
    this.c,
    this.d,
  );

  final int flags, glyph, arg1, arg2;
  final double a, b, c, d;
}

final class _PointList {
  final List<double> x = [];
  final List<double> y = [];
  final List<int> flags = [];
  final List<int> ends = [];
  double phantomLeftDelta = 0;
  double advanceDelta = 0;

  int get length => x.length;

  void setPhantoms(GlyphVariation delta, int count) {
    phantomLeftDelta = delta.x[count];
    advanceDelta = delta.x[count + 1] - phantomLeftDelta;
  }

  void add(double px, double py, int f) {
    x.add(px);
    y.add(py);
    flags.add(f);
  }
}

/// Builds the outline of [points], starting each contour at its first
/// on-curve point and expanding the implied on-curve points between
/// consecutive quadratic off-curve points.
GlyphOutline outlineOfGlyfPoints(GlyfPoints points) {
  final b = OutlineBuilder();
  var start = 0;
  for (final end in points.endPoints) {
    _contour(points, start, end, b);
    start = end + 1;
  }
  return b.build();
}

void _contour(GlyfPoints p, int start, int end, PathSink sink) {
  final n = end - start + 1;
  if (n <= 0) return;
  bool on(int i) => p.flags[start + i % n] & _onCurve != 0;
  bool cubic(int i) => p.flags[start + i % n] & _cubic != 0;
  double x(int i) => p.x[start + i % n];
  double y(int i) => p.y[start + i % n];

  var first = -1;
  for (var i = 0; i < n; i++) {
    if (on(i)) {
      first = i;
      break;
    }
  }
  if (first < 0) {
    if (cubic(0)) {
      // All cubic off-curve points, taken in pairs with implied on-curve
      // points between pairs.
      if (n.isOdd) return;
      sink.moveTo((x(n - 1) + x(0)) / 2, (y(n - 1) + y(0)) / 2);
      for (var i = 0; i < n; i += 2) {
        final ex = (x(i + 1) + x(i + 2)) / 2, ey = (y(i + 1) + y(i + 2)) / 2;
        sink.cubicTo(x(i), y(i), x(i + 1), y(i + 1), ex, ey);
      }
    } else {
      // All quadratic off-curve points, starting midway between the last and
      // the first.
      final sx = (x(n - 1) + x(0)) / 2, sy = (y(n - 1) + y(0)) / 2;
      sink.moveTo(sx, sy);
      for (var i = 0; i < n; i++) {
        final last = i == n - 1;
        final ex = last ? sx : (x(i) + x(i + 1)) / 2;
        final ey = last ? sy : (y(i) + y(i + 1)) / 2;
        sink.quadTo(x(i), y(i), ex, ey);
      }
    }
    sink.close();
    return;
  }

  sink.moveTo(x(first), y(first));
  var i = first + 1;
  final stop = first + n;
  while (i <= stop) {
    // Gather the off-curve points up to the next on-curve point, which is
    // the contour's start again at the end.
    var next = i;
    while (next < stop && !on(next)) {
      next++;
    }
    final offs = next - i;
    if (offs == 0) {
      // A line, skipped when it only closes the contour.
      if (next != stop) sink.lineTo(x(next), y(next));
    } else if (cubic(i)) {
      // Cubic off-curve points come in pairs, with implied on-curve points
      // midway between pairs.
      var k = i;
      while (k + 1 < next) {
        final lastPair = k + 2 >= next;
        final ex = lastPair ? x(next) : (x(k + 1) + x(k + 2)) / 2;
        final ey = lastPair ? y(next) : (y(k + 1) + y(k + 2)) / 2;
        sink.cubicTo(x(k), y(k), x(k + 1), y(k + 1), ex, ey);
        k += 2;
      }
    } else {
      for (var k = i; k < next; k++) {
        final lastOff = k == next - 1;
        final ex = lastOff ? x(next) : (x(k) + x(k + 1)) / 2;
        final ey = lastOff ? y(next) : (y(k) + y(k + 1)) / 2;
        sink.quadTo(x(k), y(k), ex, ey);
      }
    }
    i = next + 1;
  }
  sink.close();
}
