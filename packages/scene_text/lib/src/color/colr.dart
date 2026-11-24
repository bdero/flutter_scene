import 'dart:math' as math;
import 'dart:typed_data';

import '../font/font_data.dart';
import '../font/font_face.dart';
import '../font/variations.dart';
import 'glyph_painter.dart';
import 'palette.dart';

/// Layer records and paint graphs from an OpenType COLR table.
// OpenType 1.9.1, COLR table, version 0 and version 1.
final class ColrTable {
  ColrTable._(this._data, this._palettes, this._coordinates);

  /// Reads a valid color table, treating malformed tables as absent.
  static ColrTable? tryParse(FontFace face, PaletteTable palettes) {
    final bytes = face.tableBytes('COLR');
    if (bytes == null) return null;
    try {
      final table = ColrTable._(
        FontBytes(bytes),
        palettes,
        face.normalizedCoordinates,
      );
      table._parse();
      return table;
    } on FontFormatException {
      return null;
    }
  }

  final FontBytes _data;
  final PaletteTable _palettes;
  final Float64List _coordinates;
  final List<(int, int, int)> _v0 = [];
  final List<(int, int)> _v1 = [];
  final List<int?> _layers = [];
  final List<(int, int, int?)> _clips = [];
  final Map<int, int> _validatedDepths = {};
  ItemVariationStore? _store;
  DeltaSetIndexMap? _indexMap;
  List<double>? _scalars;
  final Map<int, double> _deltas = {};
  var _storeOffset = 0;
  var _layerRecords = 0;
  var _layerCount = 0;

  void _parse() {
    final b = _data;
    b.check(0, 14);
    final version = b.u16(0);
    final baseCount = b.u16(2);
    final bases = b.u32(4);
    _layerRecords = b.u32(8);
    _layerCount = b.u16(12);
    b.check(bases, baseCount * 6);
    b.check(_layerRecords, _layerCount * 4);
    for (var i = 0; i < baseCount; i++) {
      final p = bases + i * 6;
      _v0.add((b.u16(p), b.u16(p + 2), b.u16(p + 4)));
    }
    if (version == 0) return;
    b.check(14, 20);
    final baseList = b.u32(14);
    final layerList = b.u32(18);
    final clipList = b.u32(22);
    final indexMap = b.u32(26);
    final store = b.u32(30);
    if (baseList != 0) {
      final count = b.u32(baseList);
      b.check(baseList + 4, count * 6);
      for (var i = 0; i < count; i++) {
        final p = baseList + 4 + i * 6;
        final offset = b.u32(p + 2);
        final paint = offset == 0 ? -1 : baseList + offset;
        if (paint >= 0) _validatePaint(paint, 0);
        _v1.add((b.u16(p), paint));
      }
    }
    if (layerList != 0) {
      final count = b.u32(layerList);
      b.check(layerList + 4, count * 4);
      for (var i = 0; i < count; i++) {
        final offset = b.u32(layerList + 4 + i * 4);
        final paint = offset == 0 ? null : layerList + offset;
        if (paint != null) _validatePaint(paint, 0);
        _layers.add(paint);
      }
    }
    if (clipList != 0) {
      final count = b.u32(clipList + 1);
      b.check(clipList + 5, count * 7);
      for (var i = 0; i < count; i++) {
        final p = clipList + 5 + i * 7;
        final offset = b.u24(p + 4);
        final box = offset == 0 ? null : clipList + offset;
        if (box != null) {
          final format = b.u8(box);
          if (format == 1 || format == 2) {
            b.check(box, format == 1 ? 9 : 13);
          }
        }
        _clips.add((b.u16(p), b.u16(p + 2), box));
      }
    }
    if (indexMap != 0) {
      _indexMap = DeltaSetIndexMap.parse(b, indexMap);
    }
    if (store != 0) {
      _storeOffset = store;
      final regionList = store + b.u32(store + 2);
      final axes = b.u16(regionList);
      _store = ItemVariationStore.parse(b, store, axisCount: axes);
      if (_coordinates.any((c) => c != 0)) {
        final coordinates = List<double>.generate(
          axes,
          (i) => i < _coordinates.length ? _coordinates[i] : 0,
        );
        final scalars = _store!.scalars(coordinates);
        for (var region = 0; region < scalars.length; region++) {
          var scalar = 1.0;
          for (var axis = 0; axis < axes; axis++) {
            final at = regionList + 4 + (region * axes + axis) * 6;
            final start = b.i16(at);
            final peak = b.i16(at + 2);
            final end = b.i16(at + 4);
            final coordinate = (coordinates[axis] * 16384).toInt();
            if (peak == 0 || coordinate == peak) continue;
            if (coordinate == 0) {
              scalar = 0;
              break;
            }
            if (start > peak || peak > end || (start < 0 && end > 0)) {
              continue;
            }
            if (coordinate <= start || coordinate >= end) {
              scalar = 0;
              break;
            }
            final factor = coordinate < peak
                ? _f((coordinate - start) / (peak - start))
                : _f((end - coordinate) / (end - peak));
            scalar = _f(scalar * factor);
          }
          scalars[region] = scalar;
        }
        _scalars = scalars;
      }
    }
    _validatedDepths.clear();
  }

  static const _sizes = [
    1,
    6,
    5,
    9,
    16,
    20,
    16,
    20,
    12,
    16,
    6,
    3,
    7,
    7,
    8,
    12,
    8,
    12,
    12,
    16,
    6,
    10,
    10,
    14,
    6,
    10,
    10,
    14,
    8,
    12,
    12,
    16,
    8,
  ];

  void _validatePaint(int p, int depth) {
    if (depth >= 64) {
      throw const FontFormatException('paint nesting limit exceeded');
    }
    final knownDepth = _validatedDepths[p];
    if (knownDepth != null && knownDepth >= depth) return;
    final b = _data;
    final format = b.u8(p);
    if (format > 32 || format == 0) return;
    b.check(p, _sizes[format]);
    void child(int at) {
      final offset = b.u24(at);
      if (offset != 0) _validatePaint(p + offset, depth + 1);
    }

    if (format >= 4 && format <= 9) {
      final offset = b.u24(p + 1);
      if (offset != 0) {
        final line = p + offset;
        final count = b.u16(line + 1);
        b.check(line + 3, count * (format.isOdd ? 10 : 6));
      }
    } else if (format == 10 || (format >= 12 && format <= 31)) {
      child(p + 1);
      if (format == 12 || format == 13) {
        final offset = b.u24(p + 4);
        if (offset != 0) b.check(p + offset, format == 12 ? 24 : 28);
      }
    } else if (format == 32) {
      child(p + 1);
      child(p + 5);
    }
    _validatedDepths[p] = depth;
  }

  /// Whether the table contains layers or a paint graph for [glyph].
  bool hasGlyph(int glyph) => _findV0(glyph) != null || _findV1(glyph) != null;

  (int, int)? _findV0(int glyph) {
    var low = 0, high = _v0.length - 1;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final record = _v0[mid];
      if (glyph < record.$1) {
        high = mid - 1;
      } else if (glyph > record.$1) {
        low = mid + 1;
      } else {
        return (record.$2, record.$3);
      }
    }
    return null;
  }

  int? _findV1(int glyph) {
    var low = 0, high = _v1.length - 1;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final record = _v1[mid];
      if (glyph < record.$1) {
        high = mid - 1;
      } else if (glyph > record.$1) {
        low = mid + 1;
      } else {
        return record.$2;
      }
    }
    return null;
  }

  /// Emits a glyph's paint graph, returning false when no record exists.
  bool paint(
    int glyph,
    GlyphPainter painter, {
    required int palette,
    required int foreground,
  }) {
    final root = _findV1(glyph);
    if (root != null) {
      final clip = _clip(glyph);
      var bounded = true;
      if (clip == null) {
        final probe = _BoundedPainter();
        final context = _Context(this, probe, palette, foreground, glyph);
        context.recurse(root);
        bounded = probe.bounded;
      }
      painter.pushTransform(1, 0, 0, 1, 0, 0);
      if (clip != null) {
        painter.pushClipRectangle(clip.$1, clip.$2, clip.$3, clip.$4);
      }
      if (bounded) {
        _Context(this, painter, palette, foreground, glyph).recurse(root);
      }
      if (clip != null) painter.popClip();
      painter.popTransform();
      return true;
    }
    final layers = _findV0(glyph);
    if (layers == null) return false;
    final first = layers.$1;
    final count = math.min(layers.$2, math.max(0, _layerCount - first));
    for (var i = 0; i < count; i++) {
      final p = _layerRecords + (first + i) * 4;
      painter.pushClipGlyph(_data.u16(p));
      painter.paintColor(
        _palettes.resolve(palette, _data.u16(p + 2), 1, foreground),
      );
      painter.popClip();
    }
    return true;
  }

  double _delta(int base, int offset) {
    final scalars = _scalars;
    if (base == 0xffffffff || scalars == null) return 0;
    final index = (base + offset) % 4294967296;
    final mapped = _indexMap?.index(index);
    final outer = mapped?.outer ?? index ~/ 65536;
    final inner = mapped?.inner ?? index % 65536;
    final key = outer * 65536 + inner;
    final cached = _deltas[key];
    if (cached != null) return cached;
    try {
      final indexes = _store!.regionIndexes(outer);
      final offset = _data.u32(_storeOffset + 8 + outer * 4);
      if (offset == 0) return 0;
      final item = _storeOffset + offset;
      if (inner >= _data.u16(item)) return 0;
      final field = _data.u16(item + 2);
      final words = field & 0x7fff;
      final longWords = field & 0x8000 != 0;
      final rowSize = (indexes.length + words) * (longWords ? 2 : 1);
      var at = item + 6 + indexes.length * 2 + inner * rowSize;
      var result = 0.0;
      // The shared reader validates each row. Accumulate its terms in float32.
      for (var i = 0; i < indexes.length; i++) {
        final size = longWords ? (i < words ? 4 : 2) : (i < words ? 2 : 1);
        final coefficient = switch (size) {
          4 => _data.i32(at),
          2 => _data.i16(at),
          _ => _data.i8(at),
        };
        at += size;
        final scalar = scalars[indexes[i]];
        if (scalar != 0) {
          result = _f(scalar * _f(coefficient.toDouble()) + result);
        }
      }
      _deltas[key] = result;
      return result;
    } on FontFormatException {
      return 0;
    }
  }

  (double, double, double, double)? _clip(int glyph) {
    var low = 0;
    var high = _clips.length - 1;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final clip = _clips[mid];
      if (glyph < clip.$1) {
        high = mid - 1;
      } else if (glyph > clip.$2) {
        low = mid + 1;
      } else {
        final p = clip.$3;
        if (p == null) return null;
        final format = _data.u8(p);
        if (format != 1 && format != 2) return null;
        final base = format == 2 ? _data.u32(p + 9) : 0xffffffff;
        int saturate(int value) => value.clamp(-2147483648, 2147483647);
        int value(int i) => saturate(
          _data.i16(p + 1 + i * 2) +
              saturate(_f(_delta(base, i) + 0.5).floor()),
        );
        final xMin = value(0), yMin = value(1);
        final xMax = value(2), yMax = value(3);
        final x = _f(xMin.toDouble()), y = _f(yMax.toDouble());
        final width = _f(saturate(xMax - xMin).toDouble());
        final height = _f(saturate(yMin - yMax).toDouble());
        return (x, _f(y + height), _f(x + width), y);
      }
    }
    return null;
  }
}

final _float = Float32List(1);
double _f(double value) {
  _float[0] = value;
  return _float[0];
}

final class _Context {
  _Context(this.table, this.painter, this.palette, this.foreground, int glyph)
    : glyphPath = [glyph];

  final ColrTable table;
  final GlyphPainter painter;
  final int palette;
  final int foreground;
  final List<int> glyphPath;
  final List<int> layerPath = [];
  var depth = 64;
  var edges = 16384;
  FontBytes get b => table._data;

  void recurse(int? p) {
    if (depth <= 0 || edges <= 0) return;
    depth--;
    edges--;
    if (p != null && p >= 0) _paint(p);
    depth++;
  }

  int? child(int p, int at) {
    final offset = b.u24(p + at);
    return offset == 0 ? null : p + offset;
  }

  PaintColor solid(int p) {
    final base = b.u8(p) == 3 ? b.u32(p + 5) : 0xffffffff;
    final alpha = _f(_f(b.i16(p + 3) + table._delta(base, 0)) / 16384);
    return table._palettes.resolve(palette, b.u16(p + 1), alpha, foreground);
  }

  ColorLine line(int p, bool variable) {
    final offset = b.u24(p + 1);
    if (offset == 0) return ColorLine(extend: ExtendMode.pad, stops: const []);
    final at = p + offset;
    final extend = b.u8(at);
    final count = b.u16(at + 1);
    final size = variable ? 10 : 6;
    b.check(at + 3, count * size);
    final stops = <ColorStop>[];
    for (var i = 0; i < count; i++) {
      final s = at + 3 + i * size;
      final base = variable ? b.u32(s + 6) : 0xffffffff;
      final offset = _f(_f(b.i16(s) + table._delta(base, 0)) / 16384);
      final alpha = _f(_f(b.i16(s + 4) + table._delta(base, 1)) / 16384);
      stops.add(
        ColorStop(
          offset: offset,
          color: table._palettes.resolve(
            palette,
            b.u16(s + 2),
            alpha,
            foreground,
          ),
        ),
      );
    }
    return ColorLine(
      extend: ExtendMode.values[extend == 1 || extend == 2 ? extend : 0],
      stops: List.unmodifiable(stops),
    );
  }

  void identity() => painter.pushTransform(1, 0, 0, 1, 0, 0);

  void _paint(int p) {
    final format = b.u8(p);
    if (format == 1) {
      final count = b.u8(p + 1);
      final first = b.u32(p + 2);
      layerPath.add(0);
      for (var i = first; i < first + count; i++) {
        layerPath[layerPath.length - 1] = i;
        if (layerPath.length > 1 &&
            layerPath[(layerPath.length - 1) ~/ 2] == i) {
          break;
        }
        recurse(i < table._layers.length ? table._layers[i] : null);
      }
      layerPath.removeLast();
      return;
    }
    if (format == 2 || format == 3) {
      painter.paintColor(solid(p));
      return;
    }
    if (format >= 4 && format <= 9) {
      final variable = format.isOdd;
      final base = variable ? b.u32(p + (format >= 8 ? 12 : 16)) : 0xffffffff;
      double value(int i, {bool unsigned = false, bool fixed = false}) {
        final v = unsigned ? b.u16(p + 4 + i * 2) : b.i16(p + 4 + i * 2);
        final result = _f(v + table._delta(base, i));
        return fixed ? _f(result / 16384) : result;
      }

      final colors = line(p, variable);
      if (format <= 5) {
        painter.paintLinearGradient(
          colors,
          value(0),
          value(1),
          value(2),
          value(3),
          value(4),
          value(5),
        );
      } else if (format <= 7) {
        painter.paintRadialGradient(
          colors,
          value(0),
          value(1),
          value(2, unsigned: true),
          value(3),
          value(4),
          value(5, unsigned: true),
        );
      } else {
        painter.paintSweepGradient(
          colors,
          value(0),
          value(1),
          _f(_f(value(2, fixed: true) + 1) * _f(math.pi)),
          _f(_f(value(3, fixed: true) + 1) * _f(math.pi)),
        );
      }
      return;
    }
    if (format == 10) {
      final glyph = b.u16(p + 4);
      final paint = child(p, 1);
      final childFormat = paint == null ? 0 : b.u8(paint);
      identity();
      painter.pushClipGlyph(glyph);
      if (depth > 0 && edges > 0 && (childFormat == 2 || childFormat == 3)) {
        edges--;
        painter.paintColor(solid(paint!));
      } else {
        identity();
        recurse(paint);
        painter.popTransform();
      }
      painter.popClip();
      painter.popTransform();
      return;
    }
    if (format == 11) {
      final glyph = b.u16(p + 1);
      glyphPath.add(glyph);
      if (glyphPath[(glyphPath.length - 1) ~/ 2] != glyph) {
        identity();
        painter.popTransform();
        final clip = table._clip(glyph);
        if (clip != null) {
          painter.pushClipRectangle(clip.$1, clip.$2, clip.$3, clip.$4);
        }
        final paint = table._findV1(glyph);
        if (paint != null) recurse(paint);
        if (clip != null) painter.popClip();
      }
      glyphPath.removeLast();
      return;
    }
    if (format == 12 || format == 13) {
      final offset = b.u24(p + 4);
      final a = p + offset;
      final base = format == 13 && offset != 0 ? b.u32(a + 24) : 0xffffffff;
      double value(int i) => offset == 0
          ? 0
          : _f(
              _f(_f(b.i32(a + i * 4).toDouble()) + table._delta(base, i)) /
                  65536,
            );
      painter.pushTransform(
        value(0),
        value(1),
        value(2),
        value(3),
        value(4),
        value(5),
      );
      recurse(child(p, 1));
      painter.popTransform();
      return;
    }
    if (format >= 14 && format <= 31) {
      final kind = format.isOdd ? format - 1 : format;
      final base = format.isOdd
          ? b.u32(p + ColrTable._sizes[kind])
          : 0xffffffff;
      double value(int i, {bool fixed = false}) {
        final v = _f(b.i16(p + 4 + i * 2) + table._delta(base, i));
        return fixed ? _f(v / 16384) : v;
      }

      var xx = 1.0, yx = 0.0, xy = 0.0, yy = 1.0, dx = 0.0, dy = 0.0;
      if (kind == 14) {
        dx = value(0);
        dy = value(1);
      } else if (kind >= 16 && kind <= 22) {
        final uniform = kind >= 20;
        final center = kind == 18 || kind == 22;
        xx = value(0, fixed: true);
        yy = uniform ? xx : value(1, fixed: true);
        if (center) {
          final cx = value(uniform ? 1 : 2);
          final cy = value(uniform ? 2 : 3);
          dx = cx == 0 ? 0 : _f(_f(1 - xx) * cx);
          dy = cy == 0 ? 0 : _f(_f(1 - yy) * cy);
        }
      } else if (kind == 24 || kind == 26) {
        final radians = _f(value(0, fixed: true) * _f(math.pi));
        xx = yy = _f(math.cos(radians));
        yx = _f(math.sin(radians));
        xy = -yx;
        if (kind == 26) {
          final cx = value(1), cy = value(2);
          dx = _f(_f(1 - xx) * cx + _f(yx * cy));
          dy = _f(-yx * cx + _f(_f(1 - xx) * cy));
        }
      } else {
        final sx = _f(-value(0, fixed: true) * _f(math.pi));
        final sy = _f(value(1, fixed: true) * _f(math.pi));
        xy = sx == 0 ? 0 : _f(math.tan(sx));
        yx = sy == 0 ? 0 : _f(math.tan(sy));
        if (kind == 30) {
          final cx = value(2), cy = value(3);
          dx = cy == 0 ? 0 : _f(-xy * cy);
          dy = cx == 0 ? 0 : _f(-yx * cx);
        }
      }
      painter.pushTransform(xx, yx, xy, yy, dx, dy);
      recurse(child(p, 1));
      painter.popTransform();
      return;
    }
    if (format == 32) {
      final index = b.u8(p + 4);
      final mode =
          CompositeMode.values[index < CompositeMode.values.length ? index : 0];
      painter.pushGroup();
      recurse(child(p, 5));
      painter.pushGroup();
      recurse(child(p, 1));
      painter.popGroup(mode);
      painter.popGroup(CompositeMode.values[3]);
    }
  }
}

final class _BoundedPainter implements GlyphPainter {
  var clips = 0;
  var bounded = true;
  final List<bool> groups = [];

  void _paint() {
    if (clips == 0) bounded = false;
  }

  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) {}
  @override
  void popTransform() {}
  @override
  void pushClipGlyph(int glyph) {
    clips++;
  }

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {
    clips++;
  }

  @override
  void popClip() {
    if (clips > 0) clips--;
  }

  @override
  void paintColor(PaintColor color) => _paint();
  @override
  void paintImage(GlyphImage image) {}
  @override
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) => _paint();
  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) => _paint();
  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) => _paint();
  @override
  void pushGroup() {
    groups.add(bounded);
    bounded = true;
  }

  @override
  void popGroup(CompositeMode mode) {
    final source = bounded;
    bounded = groups.removeLast();
    switch (mode.index) {
      case 0:
        bounded = true;
      case 1 || 7:
        bounded = source;
      case 2 || 8:
        break;
      case 5 || 6:
        bounded = bounded && source;
      default:
        bounded = bounded || source;
    }
  }
}
