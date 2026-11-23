import 'dart:math' as math;
import 'dart:typed_data';

import 'font_data.dart';
import 'outline.dart';
import 'variations.dart';

/// CFF or CFF2 outlines in their charstrings' font units.
final class CffTable {
  /// Reads the table directory, dictionaries and subroutine indices.
  CffTable(this._data, {required bool cff2, required int numGlyphs})
    : _cff2 = cff2 {
    final major = _data.u8(0);
    if (major != (cff2 ? 2 : 1) || _data.u8(1) != 0) {
      throw const FontFormatException('unsupported CFF version');
    }
    final headerSize = _data.u8(2);
    if (headerSize < (cff2 ? 5 : 4)) {
      throw const FontFormatException('short CFF header');
    }
    _data.check(0, headerSize);
    Map<int, List<double>> top;
    if (cff2) {
      final size = _data.u16(3);
      top = _dict(_data.sub(headerSize, size), cff2: true);
      _global = _Index.read(_data, headerSize + size, true);
    } else {
      final offSize = _data.u8(3);
      if (offSize < 1 || offSize > 4) {
        throw const FontFormatException('invalid CFF header offset size');
      }
      final names = _Index.read(_data, headerSize, false);
      final tops = _Index.read(_data, names.end, false);
      if (names.count != 1 || tops.count != 1) {
        throw const FontFormatException('CFF requires one font');
      }
      top = _dict(tops.at(0));
      final strings = _Index.read(_data, tops.end, false);
      _stringCount = strings.count;
      _strings = strings;
      _global = _Index.read(_data, strings.end, false);
      if (_dictInt(top, 1206, fallback: 2) != 2) {
        throw const FontFormatException('unsupported CFF charstring type');
      }
    }
    _charStrings = _Index.read(_data, _dictInt(top, 17), cff2);
    if (_charStrings.count != numGlyphs) {
      throw const FontFormatException('CFF glyph count disagrees with maxp');
    }
    final variationOffset = _dictInt(top, 24, fallback: 0);
    _regions = cff2 && variationOffset != 0
        ? _variationRegions(_data, variationOffset)
        : const [];
    if (cff2 && variationOffset != 0) {
      final length = _data.u16(variationOffset);
      _storeBytes = length == 65535
          ? _data.from(variationOffset + 2)
          : _data.sub(variationOffset + 2, length);
    }
    final fdArray = _dictInt(top, 1236, fallback: 0);
    if (fdArray != 0) {
      final array = _Index.read(_data, fdArray, cff2);
      if (array.count == 0) {
        throw const FontFormatException('empty CFF FDArray');
      }
      _private = [
        for (var i = 0; i < array.count; i++)
          _readPrivate(_dict(array.at(i), cff2: cff2)),
      ];
      final select = _dictInt(top, 1237, fallback: 0);
      if (select == 0) {
        if (!cff2 || array.count != 1) {
          throw const FontFormatException('missing CFF FDSelect');
        }
        _fdSelect = Uint16List(numGlyphs);
      } else {
        _fdSelect = _readFdSelect(select, numGlyphs, array.count);
      }
    } else {
      if (cff2 || top.containsKey(1230)) {
        throw const FontFormatException('missing CFF FDArray');
      }
      _private = [_readPrivate(top)];
      _fdSelect = Uint16List(numGlyphs);
    }
    if (!cff2 && !top.containsKey(1230)) {
      _sids = _readCharset(_dictInt(top, 15, fallback: 0), numGlyphs);
    }
  }

  final FontBytes _data;
  final bool _cff2;
  late final _Index _global;
  late final _Index _charStrings;
  late final List<_Private> _private;
  late final Uint16List _fdSelect;
  late final List<int> _regions;
  FontBytes? _storeBytes;
  ItemVariationStore? _store;
  List<int>? _sids;
  int _stringCount = 0;
  _Index? _strings;

  /// The charset name of [glyph], or null for CID-keyed and CFF2 fonts.
  String? glyphName(int glyph) {
    final sids = _sids;
    if (sids == null || glyph < 0 || glyph >= sids.length) return null;
    final sid = sids[glyph];
    if (sid < _standardStrings.length) return _standardStrings[sid];
    final index = sid - _standardStrings.length;
    final strings = _strings;
    if (strings == null || index >= strings.count) return null;
    final bytes = strings.at(index);
    return String.fromCharCodes([
      for (var i = 0; i < bytes.length; i++) bytes.u8(i),
    ]);
  }

  /// Decodes one glyph, returning an empty outline for an invalid glyph ID.
  /// A CFF2 glyph's blends apply at the normalized [coordinates], one per
  /// axis, and at the default instance when they are empty or all zero.
  GlyphOutline outline(int glyph, [List<double> coordinates = const []]) {
    if (glyph < 0 || glyph >= _charStrings.count) return GlyphOutline.empty;
    final sink = OutlineBuilder();
    _draw(glyph, sink, 0, _Budget(), _blendScalars(coordinates));
    return sink.build();
  }

  // Per vsindex, the scalars of its regions at [coordinates], or null at the
  // default instance.
  List<Float64List>? _blendScalars(List<double> coordinates) {
    final bytes = _storeBytes;
    if (bytes == null || coordinates.every((c) => c == 0)) return null;
    // OpenType 1.9.1, CFF2 table, VariationStore: an item variation store
    // whose item data list region indices and no delta sets.
    final store = _store ??= ItemVariationStore.parse(
      bytes,
      0,
      axisCount: coordinates.length,
    );
    final all = store.scalars(coordinates);
    return [
      for (var k = 0; k < _regions.length; k++)
        Float64List.fromList([
          for (final index in store.regionIndexes(k)) all[index],
        ]),
    ];
  }

  void _draw(
    int glyph,
    PathSink sink,
    int depth,
    _Budget budget,
    List<Float64List>? scalars,
  ) {
    if (depth > 10) {
      throw const FontFormatException('CFF components nest too deeply');
    }
    final interpreter = _CharString(
      this,
      _private[_fdSelect[glyph]],
      sink,
      depth,
      budget,
      scalars,
    );
    interpreter.run(_charStrings.at(glyph), 0);
    interpreter.close();
  }

  void _component(int code, PathSink sink, int depth, _Budget budget) {
    if (code < 0 || code > 255 || _sids == null) {
      throw const FontFormatException('invalid CFF accent component');
    }
    final sid = _standardEncoding[code];
    final glyph = _sids!.indexOf(sid);
    if (glyph < 0) {
      throw const FontFormatException('missing CFF accent component');
    }
    _draw(glyph, sink, depth + 1, budget, null);
  }

  _Private _readPrivate(Map<int, List<double>> dict) {
    final values = dict[18];
    if (values == null) return const _Private(null, 0);
    if (values.length != 2) {
      throw const FontFormatException('invalid CFF Private DICT operands');
    }
    final size = _integer(values[0]), offset = _integer(values[1]);
    final pd = _dict(_data.sub(offset, size), cff2: _cff2, regions: _regions);
    final subrs = _dictInt(pd, 19, fallback: 0);
    final vsindex = _dictInt(pd, 22, fallback: 0);
    if (_cff2 && pd.containsKey(22)) _regionCount(_regions, vsindex);
    return _Private(
      subrs == 0 ? null : _Index.read(_data, offset + subrs, _cff2),
      vsindex,
    );
  }

  Uint16List _readFdSelect(int offset, int glyphs, int fonts) {
    final format = _data.u8(offset++);
    final result = Uint16List(glyphs);
    if (format == 0) {
      _data.check(offset, glyphs);
      for (var i = 0; i < glyphs; i++) {
        final fd = _data.u8(offset + i);
        if (fd >= fonts) {
          throw const FontFormatException('CFF FDSelect index out of range');
        }
        result[i] = fd;
      }
      return result;
    }
    if (format != 3 && !(format == 4 && _cff2)) {
      throw const FontFormatException('unsupported CFF FDSelect format');
    }
    final wide = format == 4;
    final count = wide ? _data.u32(offset) : _data.u16(offset);
    offset += wide ? 4 : 2;
    final stride = wide ? 6 : 3;
    _data.check(offset, count * stride + (wide ? 4 : 2));
    if (count == 0 || count > glyphs) {
      throw const FontFormatException('invalid CFF FDSelect ranges');
    }
    var previous = 0;
    for (var i = 0; i < count; i++) {
      final record = offset + i * stride;
      final start = wide ? _data.u32(record) : _data.u16(record);
      final fd = wide ? _data.u16(record + 4) : _data.u8(record + 2);
      final end = wide
          ? _data.u32(record + stride)
          : _data.u16(record + stride);
      if (start != previous || end <= start || end > glyphs || fd >= fonts) {
        throw const FontFormatException('invalid CFF FDSelect range');
      }
      result.fillRange(start, end, fd);
      previous = end;
    }
    if (previous != glyphs) {
      throw const FontFormatException('invalid CFF FDSelect sentinel');
    }
    return result;
  }

  List<int> _readCharset(int offset, int glyphs) {
    if (offset < 0) {
      throw const FontFormatException('negative CFF charset offset');
    }
    if (offset <= 2) {
      final predefined = offset == 0
          ? List<int>.generate(229, (i) => i)
          : offset == 1
          ? _expertCharset
          : _expertSubsetCharset;
      if (glyphs > predefined.length) {
        throw const FontFormatException('CFF predefined charset is too short');
      }
      return predefined.sublist(0, glyphs);
    }
    final format = _data.u8(offset++);
    final result = <int>[if (glyphs > 0) 0];
    if (format > 2) {
      throw const FontFormatException('unsupported CFF charset format');
    }
    if (format == 0) _data.check(offset, (glyphs - 1) * 2);
    while (result.length < glyphs) {
      final first = _data.u16(offset);
      offset += 2;
      final left = format == 0
          ? 0
          : format == 1
          ? _data.u8(offset++)
          : _data.u16(offset);
      if (format == 2) offset += 2;
      if (left + 1 > glyphs - result.length ||
          first + left >= 391 + _stringCount) {
        throw const FontFormatException('CFF charset range out of bounds');
      }
      for (var i = 0; i <= left; i++) {
        result.add(first + i);
      }
    }
    return result;
  }
}

final class _Private {
  const _Private(this.subrs, this.vsindex);
  final _Index? subrs;
  final int vsindex;
}

// OpenType 1.9.1, CFF and CFF2 tables, INDEX structure.
final class _Index {
  _Index(this.data, this.offsets, this.end);
  final FontBytes data;
  final List<int> offsets;
  final int end;
  int get count => offsets.length - 1;

  static _Index read(FontBytes data, int offset, bool cff2) {
    final count = cff2 ? data.u32(offset) : data.u16(offset);
    offset += cff2 ? 4 : 2;
    if (count == 0) return _Index(data.sub(offset, 0), const [0], offset);
    final size = data.u8(offset++);
    if (size < 1 || size > 4) {
      throw const FontFormatException('invalid CFF INDEX offset size');
    }
    data.check(offset, (count + 1) * size);
    final offsets = <int>[];
    var previous = 1;
    for (var i = 0; i <= count; i++) {
      var value = 0;
      for (var j = 0; j < size; j++) {
        value = value * 256 + data.u8(offset++);
      }
      if ((i == 0 && value != 1) || value < previous) {
        throw const FontFormatException('invalid CFF INDEX offsets');
      }
      previous = value;
      offsets.add(value - 1);
    }
    final length = offsets.last;
    return _Index(data.sub(offset, length), offsets, offset + length);
  }

  FontBytes at(int index) {
    if (index < 0 || index >= count) {
      throw const FontFormatException('CFF INDEX item out of range');
    }
    return data.sub(offsets[index], offsets[index + 1] - offsets[index]);
  }
}

final class _Reader {
  _Reader(this.data);
  final FontBytes data;
  int offset = 0;
  int byte() => data.u8(offset++);

  double number(int first, {bool dict = false}) {
    if (first >= 32 && first <= 246) return (first - 139).toDouble();
    if (first >= 247 && first <= 250) {
      return ((first - 247) * 256 + byte() + 108).toDouble();
    }
    if (first >= 251 && first <= 254) {
      return (-(first - 251) * 256 - byte() - 108).toDouble();
    }
    if (first == 28) {
      final value = data.i16(offset);
      offset += 2;
      return value.toDouble();
    }
    if (first == 255 && !dict) {
      final value = data.fixed(offset);
      offset += 4;
      return value;
    }
    if (first == 29 && dict) {
      final value = data.i32(offset);
      offset += 4;
      return value.toDouble();
    }
    if (first == 30 && dict) {
      final text = StringBuffer();
      var ended = false;
      while (!ended) {
        final value = byte();
        for (final nibble in [value >> 4, value & 15]) {
          if (nibble == 15) {
            ended = true;
            break;
          }
          if (nibble == 13) {
            throw const FontFormatException('invalid CFF real digit');
          }
          text.write(
            nibble < 10
                ? '$nibble'
                : const {10: '.', 11: 'E', 12: 'E-', 14: '-'}[nibble],
          );
        }
      }
      final value = double.tryParse(text.toString());
      if (value == null || !value.isFinite) {
        throw const FontFormatException('invalid CFF real number');
      }
      return value;
    }
    throw const FontFormatException('invalid CFF number encoding');
  }
}

int _integer(double value) {
  if (!value.isFinite ||
      value.abs() > 4294967295 ||
      value.truncateToDouble() != value) {
    throw const FontFormatException('invalid CFF integer operand');
  }
  return value.toInt();
}

int _dictInt(Map<int, List<double>> dict, int operator, {int? fallback}) {
  final values = dict[operator];
  if (values == null && fallback != null) return fallback;
  if (values == null || values.length != 1) {
    throw const FontFormatException('missing or invalid CFF DICT operand');
  }
  return _integer(values[0]);
}

Map<int, List<double>> _dict(
  FontBytes data, {
  bool cff2 = false,
  List<int> regions = const [],
}) {
  final reader = _Reader(data);
  final result = <int, List<double>>{};
  var stack = <double>[];
  var vsindex = 0;
  while (reader.offset < data.length) {
    final first = reader.byte();
    if (first >= 28 && first != 31) {
      stack.add(reader.number(first, dict: true));
      if (stack.length > (cff2 ? 513 : 48)) {
        throw const FontFormatException('CFF DICT stack overflow');
      }
      continue;
    }
    final op = first == 12 ? 1200 + reader.byte() : first;
    if (cff2 && op == 23) {
      _blend(stack, _regionCount(regions, vsindex));
      continue;
    }
    if (cff2 && op == 22) {
      if (stack.length != 1) {
        throw const FontFormatException('invalid CFF DICT vsindex');
      }
      vsindex = _integer(stack.single);
      _regionCount(regions, vsindex);
    }
    result[op] = stack;
    stack = <double>[];
  }
  if (stack.isNotEmpty) {
    throw const FontFormatException('unterminated CFF DICT operands');
  }
  return result;
}

List<int> _variationRegions(FontBytes data, int offset) {
  final length = data.u16(offset);
  final store = length == 65535
      ? data.from(offset + 2)
      : data.sub(offset + 2, length);
  if (store.u16(0) != 1) {
    throw const FontFormatException('unsupported CFF variation store format');
  }
  final regionOffset = store.u32(2);
  final count = store.u16(6);
  store.check(8, count * 4);
  final axes = store.u16(regionOffset);
  final regions = store.u16(regionOffset + 2);
  store.check(regionOffset + 4, axes * regions * 6);
  for (var i = 0; i < axes * regions; i++) {
    final p = regionOffset + 4 + i * 6;
    final start = store.f2dot14(p);
    final peak = store.f2dot14(p + 2);
    final end = store.f2dot14(p + 4);
    if (start < -1 || end > 1 || start > peak || peak > end) {
      throw const FontFormatException('invalid CFF variation region');
    }
  }
  final counts = <int>[];
  for (var i = 0; i < count; i++) {
    final p = store.u32(8 + i * 4);
    final items = store.u16(p);
    final words = store.u16(p + 2);
    final regionCount = store.u16(p + 4);
    store.check(p + 6, regionCount * 2);
    if (items != 0 || words != 0) {
      throw const FontFormatException('unexpected CFF variation delta sets');
    }
    for (var j = 0; j < regionCount; j++) {
      if (store.u16(p + 6 + j * 2) >= regions) {
        throw const FontFormatException(
          'CFF variation region index out of range',
        );
      }
    }
    counts.add(regionCount);
  }
  return counts;
}

int _regionCount(List<int> regions, int index) {
  if (index < 0 || index >= regions.length) {
    throw const FontFormatException('CFF variation index out of range');
  }
  return regions[index];
}

// Replaces the blend's count defaults and their deltas with the defaults
// moved by each delta times its region's scalar (none at the default
// instance). The deltas follow the defaults, [regions] per default.
void _blend(List<double> stack, int regions, [Float64List? scalars]) {
  if (stack.isEmpty) {
    throw const FontFormatException('CFF blend stack underflow');
  }
  final count = _integer(stack.removeLast());
  if (count < 1 || count > stack.length ~/ (regions + 1)) {
    throw const FontFormatException('invalid CFF blend operand count');
  }
  final first = stack.length - count * (regions + 1);
  if (scalars != null && scalars.length == regions) {
    for (var i = 0; i < count; i++) {
      final deltas = first + count + i * regions;
      var moved = stack[first + i];
      for (var r = 0; r < regions; r++) {
        moved += stack[deltas + r] * scalars[r];
      }
      stack[first + i] = moved;
    }
  }
  stack.removeRange(stack.length - count * regions, stack.length);
}

final class _Budget {
  int remaining = 1000000;
  void step() {
    if (--remaining < 0) {
      throw const FontFormatException(
        'CFF charstring execution limit exceeded',
      );
    }
  }
}

// OpenType 1.9.1, CFF and CFF2 tables, Type 2 CharStrings.
final class _CharString {
  _CharString(
    this.font,
    this.private,
    this.sink,
    this.componentDepth,
    this.budget,
    this.scalars,
  ) : vsindex = private.vsindex;
  final CffTable font;
  final _Private private;
  final PathSink sink;
  final int componentDepth;
  final _Budget budget;

  /// Per vsindex, region scalars at the instance, or null at the default.
  final List<Float64List>? scalars;
  final List<double> stack = [];
  final Float64List transient = Float64List(32);
  double x = 0, y = 0;
  bool open = false, widthSeen = false, maskSeen = false, ended = false;
  int stems = 0;
  int vsindex;

  void push(double value) {
    if (!value.isFinite || stack.length >= (font._cff2 ? 513 : 48)) {
      throw const FontFormatException('invalid CFF operand or stack overflow');
    }
    stack.add(value);
  }

  double pop() {
    if (stack.isEmpty) throw const FontFormatException('CFF stack underflow');
    return stack.removeLast();
  }

  void need(int count) {
    if (stack.length < count) {
      throw const FontFormatException('CFF stack underflow');
    }
  }

  List<double> take() {
    final values = List<double>.of(stack);
    stack.clear();
    return values;
  }

  List<double> width([int parity = 0]) {
    if (!widthSeen) {
      if (!font._cff2 && stack.isNotEmpty && stack.length % 2 != parity) {
        stack.removeAt(0);
      }
      widthSeen = true;
    }
    return take();
  }

  void exact(List<double> values, int count) {
    if (values.length != count) {
      throw const FontFormatException('invalid CFF operator operand count');
    }
  }

  void multiple(
    List<double> values,
    int stride, {
    int extra = 0,
    int minimum = 1,
  }) {
    if (values.length < stride * minimum + extra ||
        (values.length - extra) % stride != 0) {
      throw const FontFormatException('invalid CFF path operand count');
    }
  }

  void close() {
    if (open) sink.close();
    open = false;
  }

  void move(double dx, double dy) {
    close();
    x += dx;
    y += dy;
    finitePoint();
    sink.moveTo(x, y);
    open = true;
  }

  void finitePoint() {
    if (!x.isFinite || !y.isFinite) {
      throw const FontFormatException('nonfinite CFF coordinate');
    }
  }

  void line(double dx, double dy) {
    if (!open) move(0, 0);
    x += dx;
    y += dy;
    finitePoint();
    sink.lineTo(x, y);
  }

  void curve(double a, double b, double c, double d, double e, double f) {
    if (!open) move(0, 0);
    final x1 = x + a, y1 = y + b;
    final x2 = x1 + c, y2 = y1 + d;
    x = x2 + e;
    y = y2 + f;
    if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
      throw const FontFormatException('nonfinite CFF control point');
    }
    finitePoint();
    sink.cubicTo(x1, y1, x2, y2, x, y);
  }

  void six(List<double> values, int i) => curve(
    values[i],
    values[i + 1],
    values[i + 2],
    values[i + 3],
    values[i + 4],
    values[i + 5],
  );

  void hints() {
    final values = width();
    if (values.length.isOdd || maskSeen) {
      throw const FontFormatException('invalid CFF stem operands');
    }
    stems += values.length ~/ 2;
  }

  void run(FontBytes bytes, int depth) {
    if (depth > 10) {
      throw const FontFormatException('CFF subroutines nest too deeply');
    }
    final reader = _Reader(bytes);
    while (reader.offset < bytes.length && !ended) {
      budget.step();
      final op = reader.byte();
      if (op == 28 || op >= 32) {
        push(reader.number(op));
        continue;
      }
      switch (op) {
        case 1:
        case 3:
        case 18:
        case 23:
          hints();
        case 19:
        case 20:
          if (!maskSeen) {
            hints();
            maskSeen = true;
          } else if (stack.isNotEmpty) {
            throw const FontFormatException('operands after CFF hintmask');
          }
          final count = (stems + 7) ~/ 8;
          bytes.check(reader.offset, count);
          reader.offset += count;
        case 4:
          final values = width(1);
          exact(values, 1);
          move(0, values[0]);
        case 21:
          final values = width();
          exact(values, 2);
          move(values[0], values[1]);
        case 22:
          final values = width(1);
          exact(values, 1);
          move(values[0], 0);
        case 5:
          final values = take();
          multiple(values, 2);
          for (var i = 0; i < values.length; i += 2) {
            line(values[i], values[i + 1]);
          }
        case 6:
        case 7:
          final values = take();
          multiple(values, 1);
          var horizontal = op == 6;
          for (final value in values) {
            line(horizontal ? value : 0, horizontal ? 0 : value);
            horizontal = !horizontal;
          }
        case 8:
          final values = take();
          multiple(values, 6);
          for (var i = 0; i < values.length; i += 6) {
            six(values, i);
          }
        case 24:
          final values = take();
          multiple(values, 6, extra: 2);
          for (var i = 0; i < values.length - 2; i += 6) {
            six(values, i);
          }
          line(values[values.length - 2], values.last);
        case 25:
          final values = take();
          multiple(values, 2, extra: 6);
          for (var i = 0; i < values.length - 6; i += 2) {
            line(values[i], values[i + 1]);
          }
          six(values, values.length - 6);
        case 26:
        case 27:
          final values = take();
          final optional = values.length.isOdd;
          multiple(values, 4, extra: optional ? 1 : 0);
          var other = optional ? values[0] : 0.0;
          for (var i = optional ? 1 : 0; i < values.length; i += 4) {
            if (op == 26) {
              curve(
                other,
                values[i],
                values[i + 1],
                values[i + 2],
                0,
                values[i + 3],
              );
            } else {
              curve(
                values[i],
                other,
                values[i + 1],
                values[i + 2],
                values[i + 3],
                0,
              );
            }
            other = 0;
          }
        case 30:
        case 31:
          final values = take();
          final optional = values.length.isOdd;
          multiple(values, 4, extra: optional ? 1 : 0);
          var horizontal = op == 31;
          final limit = values.length - (optional ? 1 : 0);
          for (var i = 0; i < limit; i += 4) {
            final other = optional && i + 4 == limit ? values.last : 0.0;
            if (horizontal) {
              curve(
                values[i],
                0,
                values[i + 1],
                values[i + 2],
                other,
                values[i + 3],
              );
            } else {
              curve(
                0,
                values[i],
                values[i + 1],
                values[i + 2],
                values[i + 3],
                other,
              );
            }
            horizontal = !horizontal;
          }
        case 10:
        case 29:
          final subrs = op == 10 ? private.subrs : font._global;
          final index = _integer(pop());
          if (subrs == null) {
            throw const FontFormatException('missing CFF local subroutines');
          }
          final count = subrs.count;
          final bias = count < 1240
              ? 107
              : count < 33900
              ? 1131
              : 32768;
          run(subrs.at(index + bias), depth + 1);
        case 11:
          if (depth == 0 || font._cff2) {
            throw const FontFormatException('unexpected CFF return operator');
          }
          return;
        case 14:
          if (font._cff2) {
            throw const FontFormatException('endchar in a CFF2 charstring');
          }
          close();
          final values = width();
          if (values.isNotEmpty) {
            exact(values, 4);
            final base = _integer(values[2]), accent = _integer(values[3]);
            font._component(base, sink, componentDepth, budget);
            font._component(
              accent,
              _TranslatedSink(sink, values[0], values[1]),
              componentDepth,
              budget,
            );
          }
          ended = true;
        case 15:
          if (!font._cff2) {
            throw const FontFormatException('vsindex in a CFF charstring');
          }
          vsindex = _integer(pop());
          _regionCount(font._regions, vsindex);
        case 16:
          if (!font._cff2) {
            throw const FontFormatException('blend in a CFF charstring');
          }
          _blend(
            stack,
            _regionCount(font._regions, vsindex),
            scalars?[vsindex],
          );
        case 12:
          escaped(reader.byte());
        default:
          throw FontFormatException('unsupported CFF charstring operator $op');
      }
    }
    if (depth == 0) {
      if (!font._cff2 && !ended) {
        throw const FontFormatException('CFF charstring has no endchar');
      }
      if (font._cff2 && stack.isNotEmpty) {
        throw const FontFormatException('unused CFF2 charstring operands');
      }
    } else if (!font._cff2 && !ended) {
      throw const FontFormatException('CFF subroutine has no return');
    }
  }

  void escaped(int op) {
    switch (op) {
      case 0:
        if (font._cff2) throw const FontFormatException('dotsection in CFF2');
      case 3:
      case 4:
      case 10:
      case 11:
      case 12:
      case 15:
      case 24:
        final b = pop(), a = pop();
        final result = switch (op) {
          3 => a != 0 && b != 0 ? 1.0 : 0.0,
          4 => a != 0 || b != 0 ? 1.0 : 0.0,
          10 => a + b,
          11 => a - b,
          12 => a / b,
          15 => a == b ? 1.0 : 0.0,
          _ => a * b,
        };
        push(result);
      case 5:
        push(pop() == 0 ? 1 : 0);
      case 9:
        push(pop().abs());
      case 14:
        push(-pop());
      case 18:
        pop();
      case 20:
        final index = _integer(pop()), value = pop();
        if (index < 0 || index >= transient.length) {
          throw const FontFormatException('CFF transient index out of range');
        }
        transient[index] = value;
      case 21:
        final index = _integer(pop());
        if (index < 0 || index >= transient.length) {
          throw const FontFormatException('CFF transient index out of range');
        }
        push(transient[index]);
      case 22:
        final v2 = pop(), v1 = pop(), s2 = pop(), s1 = pop();
        push(v1 <= v2 ? s1 : s2);
      case 23:
        // TODO(text-cff-random): use the Private DICT seed for random values.
        push(0.5);
      case 26:
        push(math.sqrt(pop()));
      case 27:
        need(1);
        push(stack.last);
      case 28:
        need(2);
        final last = stack.length - 1;
        final value = stack[last];
        stack[last] = stack[last - 1];
        stack[last - 1] = value;
      case 29:
        var index = _integer(pop());
        need(1);
        index = index.clamp(0, stack.length - 1);
        push(stack[stack.length - 1 - index]);
      case 30:
        final shift = _integer(pop()), count = _integer(pop());
        if (count < 0 || count > stack.length) {
          throw const FontFormatException('invalid CFF roll count');
        }
        if (count > 0) {
          final amount = shift % count;
          final start = stack.length - count;
          final values = stack.sublist(start);
          for (var i = 0; i < count; i++) {
            stack[start + (i + amount) % count] = values[i];
          }
        }
      case 34:
        final a = take();
        exact(a, 7);
        curve(a[0], 0, a[1], a[2], a[3], 0);
        curve(a[4], 0, a[5], -a[2], a[6], 0);
      case 35:
        final a = take();
        exact(a, 13);
        six(a, 0);
        six(a, 6);
      case 36:
        final a = take();
        exact(a, 9);
        curve(a[0], a[1], a[2], a[3], a[4], 0);
        curve(a[5], 0, a[6], a[7], a[8], -(a[1] + a[3] + a[7]));
      case 37:
        final a = take();
        exact(a, 11);
        final dx = a[0] + a[2] + a[4] + a[6] + a[8];
        final dy = a[1] + a[3] + a[5] + a[7] + a[9];
        six(a, 0);
        curve(
          a[6],
          a[7],
          a[8],
          a[9],
          dx.abs() > dy.abs() ? a[10] : -dx,
          dx.abs() > dy.abs() ? -dy : a[10],
        );
      default:
        throw FontFormatException('unsupported CFF escaped operator $op');
    }
  }
}

final class _TranslatedSink implements PathSink {
  _TranslatedSink(this.sink, this.dx, this.dy);
  final PathSink sink;
  final double dx, dy;
  double _sum(double value, double delta) {
    final result = value + delta;
    if (!result.isFinite) {
      throw const FontFormatException('nonfinite CFF component coordinate');
    }
    return result;
  }

  @override
  void moveTo(double x, double y) => sink.moveTo(_sum(x, dx), _sum(y, dy));
  @override
  void lineTo(double x, double y) => sink.lineTo(_sum(x, dx), _sum(y, dy));
  @override
  void quadTo(double cx, double cy, double x, double y) =>
      sink.quadTo(_sum(cx, dx), _sum(cy, dy), _sum(x, dx), _sum(y, dy));
  @override
  void cubicTo(double a, double b, double c, double d, double x, double y) =>
      sink.cubicTo(
        _sum(a, dx),
        _sum(b, dy),
        _sum(c, dx),
        _sum(d, dy),
        _sum(x, dx),
        _sum(y, dy),
      );
  @override
  void close() => sink.close();
}

// OpenType 1.9.1, CFF table, predefined encodings and charsets.
const _standardEncoding = <int>[
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  1,
  2,
  3,
  4,
  5,
  6,
  7,
  8,
  9,
  10,
  11,
  12,
  13,
  14,
  15,
  16,
  17,
  18,
  19,
  20,
  21,
  22,
  23,
  24,
  25,
  26,
  27,
  28,
  29,
  30,
  31,
  32,
  33,
  34,
  35,
  36,
  37,
  38,
  39,
  40,
  41,
  42,
  43,
  44,
  45,
  46,
  47,
  48,
  49,
  50,
  51,
  52,
  53,
  54,
  55,
  56,
  57,
  58,
  59,
  60,
  61,
  62,
  63,
  64,
  65,
  66,
  67,
  68,
  69,
  70,
  71,
  72,
  73,
  74,
  75,
  76,
  77,
  78,
  79,
  80,
  81,
  82,
  83,
  84,
  85,
  86,
  87,
  88,
  89,
  90,
  91,
  92,
  93,
  94,
  95,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  96,
  97,
  98,
  99,
  100,
  101,
  102,
  103,
  104,
  105,
  106,
  107,
  108,
  109,
  110,
  0,
  111,
  112,
  113,
  114,
  0,
  115,
  116,
  117,
  118,
  119,
  120,
  121,
  122,
  0,
  123,
  0,
  124,
  125,
  126,
  127,
  128,
  129,
  130,
  131,
  0,
  132,
  133,
  0,
  134,
  135,
  136,
  137,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  138,
  0,
  139,
  0,
  0,
  0,
  0,
  140,
  141,
  142,
  143,
  0,
  0,
  0,
  0,
  0,
  144,
  0,
  0,
  0,
  145,
  0,
  0,
  146,
  147,
  148,
  149,
  0,
  0,
  0,
  0,
];
const _expertCharset = <int>[
  0,
  1,
  229,
  230,
  231,
  232,
  233,
  234,
  235,
  236,
  237,
  238,
  13,
  14,
  15,
  99,
  239,
  240,
  241,
  242,
  243,
  244,
  245,
  246,
  247,
  248,
  27,
  28,
  249,
  250,
  251,
  252,
  253,
  254,
  255,
  256,
  257,
  258,
  259,
  260,
  261,
  262,
  263,
  264,
  265,
  266,
  109,
  110,
  267,
  268,
  269,
  270,
  271,
  272,
  273,
  274,
  275,
  276,
  277,
  278,
  279,
  280,
  281,
  282,
  283,
  284,
  285,
  286,
  287,
  288,
  289,
  290,
  291,
  292,
  293,
  294,
  295,
  296,
  297,
  298,
  299,
  300,
  301,
  302,
  303,
  304,
  305,
  306,
  307,
  308,
  309,
  310,
  311,
  312,
  313,
  314,
  315,
  316,
  317,
  318,
  158,
  155,
  163,
  319,
  320,
  321,
  322,
  323,
  324,
  325,
  326,
  150,
  164,
  169,
  327,
  328,
  329,
  330,
  331,
  332,
  333,
  334,
  335,
  336,
  337,
  338,
  339,
  340,
  341,
  342,
  343,
  344,
  345,
  346,
  347,
  348,
  349,
  350,
  351,
  352,
  353,
  354,
  355,
  356,
  357,
  358,
  359,
  360,
  361,
  362,
  363,
  364,
  365,
  366,
  367,
  368,
  369,
  370,
  371,
  372,
  373,
  374,
  375,
  376,
  377,
  378,
];
const _expertSubsetCharset = <int>[
  0,
  1,
  231,
  232,
  235,
  236,
  237,
  238,
  13,
  14,
  15,
  99,
  239,
  240,
  241,
  242,
  243,
  244,
  245,
  246,
  247,
  248,
  27,
  28,
  249,
  250,
  251,
  253,
  254,
  255,
  256,
  257,
  258,
  259,
  260,
  261,
  262,
  263,
  264,
  265,
  266,
  109,
  110,
  267,
  268,
  269,
  270,
  272,
  300,
  301,
  302,
  305,
  314,
  315,
  158,
  155,
  163,
  320,
  321,
  322,
  323,
  324,
  325,
  326,
  150,
  164,
  169,
  327,
  328,
  329,
  330,
  331,
  332,
  333,
  334,
  335,
  336,
  337,
  338,
  339,
  340,
  341,
  342,
  343,
  344,
  345,
  346,
];

// OpenType 1.9.1, CFF table, standard strings.
const _standardStrings = <String>[
  '.notdef',
  'space',
  'exclam',
  'quotedbl',
  'numbersign',
  'dollar',
  'percent',
  'ampersand',
  'quoteright',
  'parenleft',
  'parenright',
  'asterisk',
  'plus',
  'comma',
  'hyphen',
  'period',
  'slash',
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'colon',
  'semicolon',
  'less',
  'equal',
  'greater',
  'question',
  'at',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  'bracketleft',
  'backslash',
  'bracketright',
  'asciicircum',
  'underscore',
  'quoteleft',
  'a',
  'b',
  'c',
  'd',
  'e',
  'f',
  'g',
  'h',
  'i',
  'j',
  'k',
  'l',
  'm',
  'n',
  'o',
  'p',
  'q',
  'r',
  's',
  't',
  'u',
  'v',
  'w',
  'x',
  'y',
  'z',
  'braceleft',
  'bar',
  'braceright',
  'asciitilde',
  'exclamdown',
  'cent',
  'sterling',
  'fraction',
  'yen',
  'florin',
  'section',
  'currency',
  'quotesingle',
  'quotedblleft',
  'guillemotleft',
  'guilsinglleft',
  'guilsinglright',
  'fi',
  'fl',
  'endash',
  'dagger',
  'daggerdbl',
  'periodcentered',
  'paragraph',
  'bullet',
  'quotesinglbase',
  'quotedblbase',
  'quotedblright',
  'guillemotright',
  'ellipsis',
  'perthousand',
  'questiondown',
  'grave',
  'acute',
  'circumflex',
  'tilde',
  'macron',
  'breve',
  'dotaccent',
  'dieresis',
  'ring',
  'cedilla',
  'hungarumlaut',
  'ogonek',
  'caron',
  'emdash',
  'AE',
  'ordfeminine',
  'Lslash',
  'Oslash',
  'OE',
  'ordmasculine',
  'ae',
  'dotlessi',
  'lslash',
  'oslash',
  'oe',
  'germandbls',
  'onesuperior',
  'logicalnot',
  'mu',
  'trademark',
  'Eth',
  'onehalf',
  'plusminus',
  'Thorn',
  'onequarter',
  'divide',
  'brokenbar',
  'degree',
  'thorn',
  'threequarters',
  'twosuperior',
  'registered',
  'minus',
  'eth',
  'multiply',
  'threesuperior',
  'copyright',
  'Aacute',
  'Acircumflex',
  'Adieresis',
  'Agrave',
  'Aring',
  'Atilde',
  'Ccedilla',
  'Eacute',
  'Ecircumflex',
  'Edieresis',
  'Egrave',
  'Iacute',
  'Icircumflex',
  'Idieresis',
  'Igrave',
  'Ntilde',
  'Oacute',
  'Ocircumflex',
  'Odieresis',
  'Ograve',
  'Otilde',
  'Scaron',
  'Uacute',
  'Ucircumflex',
  'Udieresis',
  'Ugrave',
  'Yacute',
  'Ydieresis',
  'Zcaron',
  'aacute',
  'acircumflex',
  'adieresis',
  'agrave',
  'aring',
  'atilde',
  'ccedilla',
  'eacute',
  'ecircumflex',
  'edieresis',
  'egrave',
  'iacute',
  'icircumflex',
  'idieresis',
  'igrave',
  'ntilde',
  'oacute',
  'ocircumflex',
  'odieresis',
  'ograve',
  'otilde',
  'scaron',
  'uacute',
  'ucircumflex',
  'udieresis',
  'ugrave',
  'yacute',
  'ydieresis',
  'zcaron',
  'exclamsmall',
  'Hungarumlautsmall',
  'dollaroldstyle',
  'dollarsuperior',
  'ampersandsmall',
  'Acutesmall',
  'parenleftsuperior',
  'parenrightsuperior',
  'twodotenleader',
  'onedotenleader',
  'zerooldstyle',
  'oneoldstyle',
  'twooldstyle',
  'threeoldstyle',
  'fouroldstyle',
  'fiveoldstyle',
  'sixoldstyle',
  'sevenoldstyle',
  'eightoldstyle',
  'nineoldstyle',
  'commasuperior',
  'threequartersemdash',
  'periodsuperior',
  'questionsmall',
  'asuperior',
  'bsuperior',
  'centsuperior',
  'dsuperior',
  'esuperior',
  'isuperior',
  'lsuperior',
  'msuperior',
  'nsuperior',
  'osuperior',
  'rsuperior',
  'ssuperior',
  'tsuperior',
  'ff',
  'ffi',
  'ffl',
  'parenleftinferior',
  'parenrightinferior',
  'Circumflexsmall',
  'hyphensuperior',
  'Gravesmall',
  'Asmall',
  'Bsmall',
  'Csmall',
  'Dsmall',
  'Esmall',
  'Fsmall',
  'Gsmall',
  'Hsmall',
  'Ismall',
  'Jsmall',
  'Ksmall',
  'Lsmall',
  'Msmall',
  'Nsmall',
  'Osmall',
  'Psmall',
  'Qsmall',
  'Rsmall',
  'Ssmall',
  'Tsmall',
  'Usmall',
  'Vsmall',
  'Wsmall',
  'Xsmall',
  'Ysmall',
  'Zsmall',
  'colonmonetary',
  'onefitted',
  'rupiah',
  'Tildesmall',
  'exclamdownsmall',
  'centoldstyle',
  'Lslashsmall',
  'Scaronsmall',
  'Zcaronsmall',
  'Dieresissmall',
  'Brevesmall',
  'Caronsmall',
  'Dotaccentsmall',
  'Macronsmall',
  'figuredash',
  'hypheninferior',
  'Ogoneksmall',
  'Ringsmall',
  'Cedillasmall',
  'questiondownsmall',
  'oneeighth',
  'threeeighths',
  'fiveeighths',
  'seveneighths',
  'onethird',
  'twothirds',
  'zerosuperior',
  'foursuperior',
  'fivesuperior',
  'sixsuperior',
  'sevensuperior',
  'eightsuperior',
  'ninesuperior',
  'zeroinferior',
  'oneinferior',
  'twoinferior',
  'threeinferior',
  'fourinferior',
  'fiveinferior',
  'sixinferior',
  'seveninferior',
  'eightinferior',
  'nineinferior',
  'centinferior',
  'dollarinferior',
  'periodinferior',
  'commainferior',
  'Agravesmall',
  'Aacutesmall',
  'Acircumflexsmall',
  'Atildesmall',
  'Adieresissmall',
  'Aringsmall',
  'AEsmall',
  'Ccedillasmall',
  'Egravesmall',
  'Eacutesmall',
  'Ecircumflexsmall',
  'Edieresissmall',
  'Igravesmall',
  'Iacutesmall',
  'Icircumflexsmall',
  'Idieresissmall',
  'Ethsmall',
  'Ntildesmall',
  'Ogravesmall',
  'Oacutesmall',
  'Ocircumflexsmall',
  'Otildesmall',
  'Odieresissmall',
  'OEsmall',
  'Oslashsmall',
  'Ugravesmall',
  'Uacutesmall',
  'Ucircumflexsmall',
  'Udieresissmall',
  'Yacutesmall',
  'Thornsmall',
  'Ydieresissmall',
  '001.000',
  '001.001',
  '001.002',
  '001.003',
  'Black',
  'Bold',
  'Book',
  'Light',
  'Medium',
  'Regular',
  'Roman',
  'Semibold',
];
