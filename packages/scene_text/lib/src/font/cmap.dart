import 'font_data.dart';

/// Maps code points to glyph ids through one `cmap` subtable.
abstract final class CharacterMap {
  /// The best Unicode subtable of [cmap], or null when it has none this
  /// reader supports.
  static CharacterMap? parse(FontBytes cmap) {
    final count = cmap.u16(2);
    // Lower rank wins: full Unicode before the BMP, Unicode before symbol
    // and Mac Roman.
    FontBytes? best;
    var bestRank = 1 << 30;
    for (var i = 0; i < count; i++) {
      final r = 4 + i * 8;
      final platform = cmap.u16(r), encoding = cmap.u16(r + 2);
      final offset = cmap.u32(r + 4);
      if (offset >= cmap.length) continue;
      final format = cmap.u16(offset);
      final rank = switch ((platform, encoding)) {
        (3, 10) || (0, 4) || (0, 6) => 0,
        (0, _) when encoding != 5 => 1,
        (3, 1) => 2,
        (3, 0) => 3,
        (1, 0) => 4,
        _ => -1,
      };
      if (rank < 0 || rank >= bestRank) continue;
      if (format != 0 &&
          format != 4 &&
          format != 6 &&
          format != 12 &&
          format != 13) {
        continue;
      }
      best = cmap.from(offset);
      bestRank = rank;
    }
    if (best == null) return null;
    final map = switch (best.u16(0)) {
      0 => _ByteMap(best),
      4 => _SegmentMap(best),
      6 => _TrimmedMap(best),
      12 => _GroupMap(best, manyToOne: false),
      _ => _GroupMap(best, manyToOne: true),
    };
    // A symbol subtable maps into the private use area at U+F000.
    return bestRank == 3 ? _SymbolMap(map) : map;
  }

  /// The glyph for [codePoint], or 0 (`.notdef`) when unmapped.
  int glyphOf(int codePoint);
}

final class _ByteMap extends CharacterMap {
  _ByteMap(this._t);
  final FontBytes _t;

  @override
  int glyphOf(int c) => c >= 0 && c < 256 ? _t.u8(6 + c) : 0;
}

final class _TrimmedMap extends CharacterMap {
  _TrimmedMap(this._t) : _first = _t.u16(6), _count = _t.u16(8);
  final FontBytes _t;
  final int _first, _count;

  @override
  int glyphOf(int c) {
    final i = c - _first;
    return i >= 0 && i < _count ? _t.u16(10 + i * 2) : 0;
  }
}

final class _SegmentMap extends CharacterMap {
  _SegmentMap(this._t) : _segments = _t.u16(6) ~/ 2;
  final FontBytes _t;
  final int _segments;

  @override
  int glyphOf(int c) {
    if (c < 0 || c > 0xffff) return 0;
    final ends = 14;
    final starts = ends + _segments * 2 + 2;
    final deltas = starts + _segments * 2;
    final rangeOffsets = deltas + _segments * 2;
    // The first segment whose end is at or past c.
    var lo = 0, hi = _segments;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_t.u16(ends + mid * 2) < c) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo >= _segments) return 0;
    final start = _t.u16(starts + lo * 2);
    if (c < start) return 0;
    final delta = _t.u16(deltas + lo * 2);
    final rangeOffset = _t.u16(rangeOffsets + lo * 2);
    if (rangeOffset == 0) return (c + delta) & 0xffff;
    final at = rangeOffsets + lo * 2 + rangeOffset + (c - start) * 2;
    if (at + 2 > _t.length) return 0;
    final glyph = _t.u16(at);
    return glyph == 0 ? 0 : (glyph + delta) & 0xffff;
  }
}

final class _GroupMap extends CharacterMap {
  _GroupMap(this._t, {required this.manyToOne}) : _groups = _t.u32(12);
  final FontBytes _t;
  final bool manyToOne;
  final int _groups;

  @override
  int glyphOf(int c) {
    var lo = 0, hi = _groups;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      final g = 16 + mid * 12;
      if (_t.u32(g + 4) < c) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo >= _groups) return 0;
    final g = 16 + lo * 12;
    final start = _t.u32(g);
    if (c < start) return 0;
    final glyph = _t.u32(g + 8);
    return manyToOne ? glyph : glyph + (c - start);
  }
}

final class _SymbolMap extends CharacterMap {
  _SymbolMap(this._inner);
  final CharacterMap _inner;

  @override
  int glyphOf(int c) {
    final direct = _inner.glyphOf(c);
    if (direct != 0 || c > 0xff) return direct;
    return _inner.glyphOf(0xf000 + c);
  }
}
