import 'dart:typed_data';

import 'font_data.dart';

/// Interpolated points and phantom-point adjustments for one glyph.
final class GlyphVariation {
  /// Copies the original points and appends four zero phantom adjustments.
  GlyphVariation(List<double> originalX, List<double> originalY)
    : x = Float64List(originalX.length + 4),
      y = Float64List(originalY.length + 4) {
    x.setRange(0, originalX.length, originalX);
    y.setRange(0, originalY.length, originalY);
  }

  /// Horizontal coordinates, followed by four phantom adjustments.
  final Float64List x;

  /// Vertical coordinates, followed by four phantom adjustments.
  final Float64List y;
}

/// The glyph variation table, shared by all instances of a face.
final class GvarTable {
  /// Parses the header and shared tuples, checking the face dimensions.
  GvarTable(FontBytes data, {required int axisCount, required int glyphCount})
    : _axisCount = axisCount {
    if (data.u16(0) != 1 || data.u16(2) != 0) {
      throw const FontFormatException('unsupported gvar version');
    }
    if (axisCount == 0 ||
        data.u16(4) != axisCount ||
        data.u16(12) != glyphCount) {
      throw const FontFormatException('gvar dimensions do not match the face');
    }
    final sharedCount = data.u16(6);
    final sharedOffset = data.u32(8);
    data.check(sharedOffset, sharedCount * axisCount * 2);
    _shared = List.generate(
      sharedCount,
      (i) => _tuple(data, sharedOffset + i * axisCount * 2),
      growable: false,
    );
    final longOffsets = data.u16(14) & 1 != 0;
    final arrayOffset = data.u32(16);
    _data = data.from(arrayOffset);
    data.check(20, (glyphCount + 1) * (longOffsets ? 4 : 2));
    _offsets = Uint32List(glyphCount + 1);
    var previous = 0;
    for (var i = 0; i <= glyphCount; i++) {
      final offset = longOffsets
          ? data.u32(20 + 4 * i)
          : data.u16(20 + 2 * i) * 2;
      if (offset < previous || offset > _data.length) {
        throw const FontFormatException('gvar glyph offsets out of range');
      }
      _offsets[i] = previous = offset;
    }
  }

  final int _axisCount;
  late final FontBytes _data;
  late final Uint32List _offsets;
  late final List<Float64List> _shared;

  Float64List _tuple(FontBytes data, int offset) {
    data.check(offset, _axisCount * 2);
    return Float64List.fromList([
      for (var i = 0; i < _axisCount; i++) data.f2dot14(offset + 2 * i),
    ]);
  }

  /// Interpolates the original points or composite offsets.
  ///
  /// [x] and [y] exclude phantom points. Empty [ends] disables interpolation,
  /// as required for composite offsets and phantom points.
  GlyphVariation apply(
    int glyph,
    List<double> x,
    List<double> y,
    List<int> ends,
    Float64List coordinates,
  ) {
    if (coordinates.length != _axisCount || x.length != y.length) {
      throw const FontFormatException('gvar coordinate count mismatch');
    }
    final count = x.length + 4;
    final result = GlyphVariation(x, y);
    if (glyph < 0 || glyph + 1 >= _offsets.length) return result;
    final start = _offsets[glyph], end = _offsets[glyph + 1];
    if (start == end) return result;
    final data = _data.sub(start, end - start);
    final flags = data.u16(0);
    final tupleCount = flags & 0x0fff;
    var offset = data.u16(2);
    final headers = data.sub(4, offset - 4);
    headers.check(0, tupleCount * 4);
    final sharedReader = _PackedReader(data.from(offset));
    final sharedPoints = flags & 0x8000 != 0
        ? sharedReader.points(count)
        : null;
    offset += sharedReader.offset;
    var h = 0;
    for (var t = 0; t < tupleCount; t++) {
      final size = headers.u16(h);
      final index = headers.u16(h + 2);
      h += 4;
      Float64List peak;
      if (index & 0x8000 != 0) {
        peak = _tuple(headers, h);
        h += _axisCount * 2;
      } else {
        final sharedIndex = index & 0x0fff;
        if (sharedIndex >= _shared.length) {
          throw const FontFormatException(
            'gvar shared tuple index out of range',
          );
        }
        peak = _shared[sharedIndex];
      }
      Float64List? lower, upper;
      if (index & 0x4000 != 0) {
        lower = _tuple(headers, h);
        h += _axisCount * 2;
        upper = _tuple(headers, h);
        h += _axisCount * 2;
      }
      final reader = _PackedReader(data.sub(offset, size));
      offset += size;
      final scalar = _scalar(coordinates, peak, lower, upper);
      if (scalar == 0) continue;
      final points = index & 0x2000 != 0 ? reader.points(count) : sharedPoints;
      final deltaCount = points?.length ?? count;
      final dx = reader.deltas(deltaCount);
      final dy = reader.deltas(deltaCount);
      if (points == null) {
        for (var i = 0; i < count; i++) {
          result.x[i] += dx[i] * scalar;
          result.y[i] += dy[i] * scalar;
        }
      } else {
        final tx = Float64List(count), ty = Float64List(count);
        final touched = Uint8List(count);
        for (var i = 0; i < points.length; i++) {
          final p = points[i];
          touched[p] = 1;
          tx[p] += dx[i];
          ty[p] += dy[i];
        }
        _interpolate(x, y, ends, touched, tx, ty);
        for (var i = 0; i < count; i++) {
          result.x[i] += tx[i] * scalar;
          result.y[i] += ty[i] * scalar;
        }
      }
    }
    return result;
  }
}

// OpenType 1.9.1, Variations overview, interpolation of instance values.
double _scalar(
  Float64List coordinates,
  Float64List peak,
  Float64List? lower,
  Float64List? upper,
) {
  var scalar = 1.0;
  for (var i = 0; i < peak.length; i++) {
    final p = peak[i], c = coordinates[i];
    final lo = lower?[i] ?? (p < 0 ? p : 0.0);
    final hi = upper?[i] ?? (p > 0 ? p : 0.0);
    if (p == 0 || lo > p || p > hi || (lo < 0 && hi > 0)) continue;
    if (c < lo || c > hi) return 0;
    if (c == p) continue;
    scalar *= c < p ? (c - lo) / (p - lo) : (hi - c) / (hi - p);
  }
  return scalar;
}

final class _PackedReader {
  _PackedReader(this.data);

  final FontBytes data;
  int offset = 0;

  List<int>? points(int pointCount) {
    var count = data.u8(offset++);
    if (count == 0) return null;
    if (count & 0x80 != 0) {
      count = (count & 0x7f) * 256 + data.u8(offset++);
    }
    data.check(offset, count);
    final result = List<int>.filled(count, 0);
    var point = 0;
    for (var i = 0; i < count;) {
      final control = data.u8(offset++);
      final run = (control & 0x7f) + 1;
      if (run > count - i) {
        throw const FontFormatException('gvar point run exceeds its count');
      }
      final words = control & 0x80 != 0;
      data.check(offset, run * (words ? 2 : 1));
      for (var k = 0; k < run; k++) {
        point += words ? data.u16(offset) : data.u8(offset);
        offset += words ? 2 : 1;
        if (point >= pointCount) {
          throw const FontFormatException('gvar point index out of range');
        }
        result[i++] = point;
      }
    }
    return result;
  }

  Float64List deltas(int count) {
    // A control byte can encode at most 64 deltas.
    data.check(offset, (count + 63) ~/ 64);
    final result = Float64List(count);
    for (var i = 0; i < count;) {
      final control = data.u8(offset++);
      final run = (control & 0x3f) + 1;
      if (run > count - i) {
        throw const FontFormatException('gvar delta run exceeds its count');
      }
      if (control & 0x80 != 0) {
        i += run;
        continue;
      }
      final words = control & 0x40 != 0;
      data.check(offset, run * (words ? 2 : 1));
      for (var k = 0; k < run; k++) {
        result[i++] = (words ? data.i16(offset) : data.i8(offset)).toDouble();
        offset += words ? 2 : 1;
      }
    }
    return result;
  }
}

// OpenType 1.9.1, gvar, inferred deltas for un-referenced point numbers.
void _interpolate(
  List<double> x,
  List<double> y,
  List<int> ends,
  Uint8List touched,
  Float64List dx,
  Float64List dy,
) {
  var start = 0;
  for (final end in ends) {
    if (end < start || end >= x.length) {
      throw const FontFormatException('gvar contour endpoint out of range');
    }
    var first = -1;
    for (var i = start; i <= end; i++) {
      if (touched[i] != 0) {
        first = i;
        break;
      }
    }
    if (first >= 0) {
      var previous = first;
      for (var step = 1; step <= end - start + 1; step++) {
        final next = start + (first - start + step) % (end - start + 1);
        if (touched[next] == 0) continue;
        var i = previous == end ? start : previous + 1;
        while (i != next) {
          dx[i] = _inferred(x[i], x[previous], x[next], dx[previous], dx[next]);
          dy[i] = _inferred(y[i], y[previous], y[next], dy[previous], dy[next]);
          i = i == end ? start : i + 1;
        }
        previous = next;
      }
    }
    start = end + 1;
  }
}

double _inferred(double value, double a, double b, double da, double db) {
  if (a == b) return da == db ? da : 0;
  if (a > b) {
    final oldA = a, oldDelta = da;
    a = b;
    da = db;
    b = oldA;
    db = oldDelta;
  }
  if (value <= a) return da;
  if (value >= b) return db;
  final scale = (db - da) / (b - a);
  final adjustment = (value - a) * scale;
  return da + adjustment;
}
