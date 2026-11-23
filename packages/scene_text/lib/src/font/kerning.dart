import 'font_data.dart';

/// A pair adjustment in font units: the first glyph's placement and advance
/// change, and the second's.
typedef PairAdjustment = ({
  double firstX,
  double firstAdvance,
  double secondX,
  double secondAdvance,
  bool consumesSecond,
});

/// Pair kerning from the GPOS `kern` feature's pair adjustment lookups, or
/// failing those, the legacy `kern` table.
///
/// This is the provisional shaper's positioning. Full GPOS (marks, cursive,
/// contextual lookups, device and variation adjustments) belongs to the
/// shaping port.
// TODO(text-gpos-full): apply every GPOS lookup type through the shaping
// port, with device and variation deltas, and drop this class.
abstract final class PairKerning {
  /// Kerning for [script] (an OpenType script tag, `latn` for Latin) from
  /// [gpos] when it has a `kern` feature, else from [kern], else null.
  static PairKerning? parse({FontBytes? gpos, FontBytes? kern, int? script}) {
    if (gpos != null) {
      final lookups = _GposPairs.parse(gpos, script ?? tagOf('latn'));
      if (lookups != null) return lookups;
    }
    if (kern != null) return _KernTable.parse(kern);
    return null;
  }

  /// The adjustment between [first] and [second], or null when the pair is
  /// not kerned.
  PairAdjustment? adjust(int first, int second);
}

/// A GPOS or GSUB Coverage table: the glyph's coverage index, or -1.
int coverageIndex(FontBytes t, int glyph) {
  switch (t.u16(0)) {
    case 1:
      var lo = 0, hi = t.u16(2);
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final g = t.u16(4 + mid * 2);
        if (g == glyph) return mid;
        if (g < glyph) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return -1;
    case 2:
      var lo = 0, hi = t.u16(2);
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final r = 4 + mid * 6;
        if (glyph < t.u16(r)) {
          hi = mid;
        } else if (glyph > t.u16(r + 2)) {
          lo = mid + 1;
        } else {
          return t.u16(r + 4) + glyph - t.u16(r);
        }
      }
      return -1;
    default:
      return -1;
  }
}

/// A ClassDef table: the glyph's class, 0 when unlisted.
int glyphClass(FontBytes t, int glyph) {
  switch (t.u16(0)) {
    case 1:
      final start = t.u16(2), count = t.u16(4);
      final i = glyph - start;
      return i >= 0 && i < count ? t.u16(6 + i * 2) : 0;
    case 2:
      var lo = 0, hi = t.u16(2);
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final r = 4 + mid * 6;
        if (glyph < t.u16(r)) {
          hi = mid;
        } else if (glyph > t.u16(r + 2)) {
          lo = mid + 1;
        } else {
          return t.u16(r + 4);
        }
      }
      return 0;
    default:
      return 0;
  }
}

/// The lookup indices of [feature] for [script]'s default language system
/// (or `DFLT`'s when the script is absent), in lookup order.
List<int> featureLookups(FontBytes table, int script, int feature) {
  final scripts = table.from(table.u16(4));
  final features = table.from(table.u16(6));
  FontBytes? langSys;
  for (final want in [script, tagOf('DFLT')]) {
    for (var i = 0; i < scripts.u16(0); i++) {
      if (scripts.u32(2 + i * 6) != want) continue;
      final s = scripts.from(scripts.u16(2 + i * 6 + 4));
      final def = s.u16(0);
      if (def != 0) langSys = s.from(def);
      break;
    }
    if (langSys != null) break;
  }
  if (langSys == null) return const [];
  final lookups = <int>{};
  final required = langSys.u16(2);
  final indices = [
    if (required != 0xffff) required,
    for (var i = 0; i < langSys.u16(4); i++) langSys.u16(6 + i * 2),
  ];
  for (final f in indices) {
    if (f >= features.u16(0)) continue;
    final r = 2 + f * 6;
    if (features.u32(r) != feature) continue;
    final ft = features.from(features.u16(r + 4));
    for (var k = 0; k < ft.u16(2); k++) {
      lookups.add(ft.u16(4 + k * 2));
    }
  }
  return lookups.toList()..sort();
}

int _valueSize(int format) {
  var n = 0;
  for (var f = format & 0xff; f != 0; f >>= 1) {
    n += f & 1;
  }
  return n * 2;
}

// The x placement and x advance of a ValueRecord at [o].
(double, double) _value(FontBytes t, int o, int format) {
  var x = 0.0, advance = 0.0;
  var at = o;
  if (format & 1 != 0) {
    x = t.i16(at).toDouble();
    at += 2;
  }
  if (format & 2 != 0) at += 2;
  if (format & 4 != 0) advance = t.i16(at).toDouble();
  return (x, advance);
}

final class _GposPairs extends PairKerning {
  _GposPairs(this._subtables);

  final List<List<FontBytes>> _subtables;

  static _GposPairs? parse(FontBytes gpos, int script) {
    final lookups = featureLookups(gpos, script, tagOf('kern'));
    if (lookups.isEmpty) return null;
    final list = gpos.from(gpos.u16(8));
    final out = <List<FontBytes>>[];
    for (final index in lookups) {
      if (index >= list.u16(0)) continue;
      final lookup = list.from(list.u16(2 + index * 2));
      final type = lookup.u16(0);
      final subtables = <FontBytes>[];
      for (var s = 0; s < lookup.u16(4); s++) {
        var sub = lookup.from(lookup.u16(6 + s * 2));
        if (type == 9) {
          // An extension subtable points on to the real one.
          final ext = sub.u16(2);
          if (ext != 2) continue;
          sub = sub.from(sub.u32(4));
        } else if (type != 2) {
          continue;
        }
        subtables.add(sub);
      }
      if (subtables.isNotEmpty) out.add(subtables);
    }
    return out.isEmpty ? null : _GposPairs(out);
  }

  @override
  PairAdjustment? adjust(int first, int second) {
    var fx = 0.0, fa = 0.0, sx = 0.0, sa = 0.0;
    var consumes = false;
    var any = false;
    for (final lookup in _subtables) {
      // The first subtable of a lookup that covers the pair applies.
      for (final sub in lookup) {
        final r = _pair(sub, first, second);
        if (r == null) continue;
        fx += r.$1;
        fa += r.$2;
        sx += r.$3;
        sa += r.$4;
        consumes = consumes || r.$5;
        any = true;
        break;
      }
    }
    if (!any) return null;
    return (
      firstX: fx,
      firstAdvance: fa,
      secondX: sx,
      secondAdvance: sa,
      consumesSecond: consumes,
    );
  }

  static (double, double, double, double, bool)? _pair(
    FontBytes t,
    int first,
    int second,
  ) {
    final cov = coverageIndex(t.from(t.u16(2)), first);
    if (cov < 0) return null;
    final f1 = t.u16(4), f2 = t.u16(6);
    final s1 = _valueSize(f1), s2 = _valueSize(f2);
    int record;
    switch (t.u16(0)) {
      case 1:
        if (cov >= t.u16(8)) return null;
        final set = t.from(t.u16(10 + cov * 2));
        final stride = 2 + s1 + s2;
        var lo = 0, hi = set.u16(0);
        record = -1;
        while (lo < hi) {
          final mid = (lo + hi) >> 1;
          final g = set.u16(2 + mid * stride);
          if (g == second) {
            record = 2 + mid * stride + 2;
            break;
          }
          if (g < second) {
            lo = mid + 1;
          } else {
            hi = mid;
          }
        }
        if (record < 0) return null;
        final (ax, aa) = _value(set, record, f1);
        final (bx, ba) = _value(set, record + s1, f2);
        return (ax, aa, bx, ba, f2 != 0);
      case 2:
        final c1 = glyphClass(t.from(t.u16(8)), first);
        final c2 = glyphClass(t.from(t.u16(10)), second);
        final n1 = t.u16(12), n2 = t.u16(14);
        if (c1 >= n1 || c2 >= n2) return null;
        record = 16 + (c1 * n2 + c2) * (s1 + s2);
        final (ax, aa) = _value(t, record, f1);
        final (bx, ba) = _value(t, record + s1, f2);
        return (ax, aa, bx, ba, f2 != 0);
      default:
        return null;
    }
  }
}

final class _KernTable extends PairKerning {
  _KernTable(this._tables);

  // Format 0 subtables as (bytes, first pair offset, pair count).
  final List<(FontBytes, int, int)> _tables;

  static _KernTable? parse(FontBytes kern) {
    final out = <(FontBytes, int, int)>[];
    if (kern.u16(0) == 0) {
      var o = 4;
      for (var i = 0; i < kern.u16(2); i++) {
        final length = kern.u16(o + 2);
        final coverage = kern.u16(o + 4);
        // Horizontal, not cross-stream or minimum, format 0.
        if (coverage & 0x7 == 1 && coverage >> 8 == 0) {
          out.add((kern, o + 14, kern.u16(o + 6)));
        }
        if (length < 6) break;
        o += length;
      }
    } else if (kern.u32(0) == 0x00010000) {
      var o = 8;
      for (var i = 0; i < kern.u32(4); i++) {
        final length = kern.u32(o);
        final coverage = kern.u16(o + 4);
        // Not vertical, cross-stream or variation, format 0.
        if (coverage & 0xe000 == 0 && coverage & 0xff == 0) {
          out.add((kern, o + 16, kern.u16(o + 8)));
        }
        if (length < 8 || o + length > kern.length) break;
        o += length;
      }
    }
    return out.isEmpty ? null : _KernTable(out);
  }

  // Each subtable's value is split between the pair, half added to the
  // first glyph's advance and the rest to the second's advance with a
  // matching negative offset, the way shapers apply legacy kerning, so the
  // ink lands in the same place and a caret between the two sits midway.
  @override
  PairAdjustment? adjust(int first, int second) {
    final key = first * 65536 + second;
    var firstAdvance = 0, secondAdvance = 0;
    var any = false;
    for (final (t, pairs, count) in _tables) {
      var lo = 0, hi = count;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final r = pairs + mid * 6;
        final k = t.u16(r) * 65536 + t.u16(r + 2);
        if (k == key) {
          final kern = t.i16(r + 4);
          final half = kern >> 1;
          firstAdvance += half;
          secondAdvance += kern - half;
          any = true;
          break;
        }
        if (k < key) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
    }
    if (!any) return null;
    return (
      firstX: 0,
      firstAdvance: firstAdvance.toDouble(),
      secondX: secondAdvance.toDouble(),
      secondAdvance: secondAdvance.toDouble(),
      consumesSecond: false,
    );
  }
}
