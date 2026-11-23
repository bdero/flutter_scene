import '../font/font_data.dart';
import '../font/font_face.dart';
import 'layout_common.dart';

final _gsubCache = Expando<_GsubCache>();

final class _GsubCache {
  _GsubCache(this.table);
  final GsubTable? table;
}

/// Returns the face's cached substitution table, or null for a bad header.
GsubTable? gsubTableOf(FontFace face) {
  final data = face.tableBytes('GSUB');
  if (data == null) return null;
  final cached = _gsubCache[data];
  if (cached != null) return cached.table;
  final table = layoutGuard(() => GsubTable.parse(FontBytes(data)));
  _gsubCache[data] = _GsubCache(table);
  return table;
}

/// Glyph substitution lists with lookup payloads decoded on demand.
final class GsubTable {
  GsubTable._(this._bytes, this._header);

  /// Reads the table header and lists, leaving lookup payloads untouched.
  factory GsubTable.parse(FontBytes bytes) =>
      GsubTable._(bytes, LayoutTableHeader.parse(bytes));

  final FontBytes _bytes;
  final LayoutTableHeader _header;
  final Map<int, GsubLookup?> _lookups = {};

  /// Script and language selections.
  ScriptList? get scriptList => _header.scriptList;

  /// Indexed layout features.
  FeatureList? get featureList => _header.featureList;

  /// Conditional variable-font feature alternatives.
  FeatureVariations? get featureVariations => _header.featureVariations;

  /// The minor version under major version 1.
  int get minorVersion => _header.minorVersion;

  /// The number of lookup slots.
  int get lookupCount => _header.lookupOffsets.length;

  /// Reads and caches a lookup, returning null for absent or malformed slots.
  GsubLookup? lookup(int index) {
    if (index < 0 || index >= lookupCount) return null;
    final offset = _header.lookupOffsets[index];
    if (_lookups.containsKey(offset)) return _lookups[offset];
    return _lookups[offset] = layoutOffset(_bytes, offset, GsubLookup.parse);
  }
}

/// One substitution lookup with resolved extension subtables.
final class GsubLookup {
  GsubLookup._(this.type, this.flag, this.markFilteringSet, this.subtables);

  /// Reads a lookup and independently guards each subtable.
  factory GsubLookup.parse(FontBytes bytes) {
    final declaredType = bytes.u16(0), flag = bytes.u16(2);
    final requestedCount = bytes.u16(4);
    final offsets = layoutUint16s(bytes, 6, requestedCount);
    final markFilteringSet = flag & LookupFlags.useMarkFilteringSet != 0
        ? layoutGuard(() => bytes.u16(6 + requestedCount * 2))
        : null;
    var type = declaredType;
    if (type == 7 && offsets.isNotEmpty) {
      final firstType = layoutOffset(bytes, offsets.first, (subtable) {
        if (subtable.u16(0) != 1) {
          throw const FontFormatException('unsupported extension format');
        }
        subtable.check(0, 8);
        return subtable.u16(2);
      });
      if (firstType != null && firstType != 7) type = firstType;
    }
    final subtables = layoutOffsets(bytes, offsets, (subtable) {
      if (declaredType != 7) return _parseSubtable(type, subtable);
      if (subtable.u16(0) != 1 || subtable.u16(2) != type || type == 7) {
        throw const FontFormatException('inconsistent substitution extension');
      }
      final target = layoutOffset(
        subtable,
        subtable.u32(4),
        (data) => _parseSubtable(type, data),
      );
      if (target == null) {
        throw const FontFormatException('absent substitution extension target');
      }
      return target;
    });
    return GsubLookup._(type, flag, markFilteringSet, subtables);
  }

  /// The lookup type after extension resolution.
  final int type;

  /// Lookup qualifier bits.
  final int flag;

  /// The mark glyph set index when the flag includes 0x10.
  final int? markFilteringSet;

  /// Typed subtables, with malformed targets retained as null.
  final List<LayoutSubtable?> subtables;
}

LayoutSubtable _parseSubtable(int type, FontBytes bytes) => switch (type) {
  1 => SingleSubstitution.parse(bytes),
  2 => MultipleSubstitution.parse(bytes),
  3 => AlternateSubstitution.parse(bytes),
  4 => LigatureSubstitution.parse(bytes),
  5 => ContextSubtable.parse(bytes),
  6 => ChainedContextSubtable.parse(bytes),
  8 => ReverseChainedSingleSubstitution.parse(bytes),
  _ => throw const FontFormatException('unsupported substitution lookup type'),
};

void _formatOne(FontBytes bytes) {
  if (bytes.u16(0) != 1) {
    throw const FontFormatException('unsupported substitution format');
  }
}

/// Replaces each covered glyph with one glyph.
final class SingleSubstitution implements LayoutSubtable {
  SingleSubstitution._(
    this.format,
    this.coverage,
    this.deltaGlyphId,
    this.substitutes,
  );

  /// Reads single substitution format 1 or 2.
  factory SingleSubstitution.parse(FontBytes bytes) {
    final format = bytes.u16(0);
    final coverage = layoutOffset(bytes, bytes.u16(2), Coverage.parse);
    if (format == 1) {
      return SingleSubstitution._(format, coverage, bytes.i16(4), []);
    }
    if (format == 2) {
      return SingleSubstitution._(
        format,
        coverage,
        null,
        layoutUint16s(bytes, 6, bytes.u16(4)),
      );
    }
    throw const FontFormatException('unsupported single substitution format');
  }

  @override
  final int format;

  /// The glyphs eligible for replacement.
  final Coverage? coverage;

  /// The signed delta in format 1, added modulo 65536.
  final int? deltaGlyphId;

  /// Replacement glyph IDs in coverage order for format 2.
  final List<int> substitutes;
}

List<int> _sequence(FontBytes bytes) => layoutUint16s(bytes, 2, bytes.u16(0));

List<List<int>?> _sequences(FontBytes bytes) =>
    layoutOffsets(bytes, layoutUint16s(bytes, 6, bytes.u16(4)), _sequence);

/// Replaces one covered glyph with a glyph sequence.
final class MultipleSubstitution implements LayoutSubtable {
  MultipleSubstitution._(this.coverage, this.sequences);

  /// Reads multiple substitution format 1.
  factory MultipleSubstitution.parse(FontBytes bytes) {
    _formatOne(bytes);
    return MultipleSubstitution._(
      layoutOffset(bytes, bytes.u16(2), Coverage.parse),
      _sequences(bytes),
    );
  }

  @override
  int get format => 1;

  /// The glyphs eligible for replacement.
  final Coverage? coverage;

  /// Replacement sequences in coverage order.
  final List<List<int>?> sequences;
}

/// Supplies alternative glyphs for each covered glyph.
final class AlternateSubstitution implements LayoutSubtable {
  AlternateSubstitution._(this.coverage, this.alternateSets);

  /// Reads alternate substitution format 1.
  factory AlternateSubstitution.parse(FontBytes bytes) {
    _formatOne(bytes);
    return AlternateSubstitution._(
      layoutOffset(bytes, bytes.u16(2), Coverage.parse),
      _sequences(bytes),
    );
  }

  @override
  int get format => 1;

  /// The glyphs with alternatives.
  final Coverage? coverage;

  /// Alternative glyph sets in coverage order.
  final List<List<int>?> alternateSets;
}

/// One ligature match after the first component supplied by its coverage.
final class Ligature {
  Ligature._(this.glyph, this.components);

  /// Reads a ligature record.
  factory Ligature.parse(FontBytes bytes) {
    final glyph = bytes.u16(0), count = bytes.u16(2);
    if (count == 0) {
      throw const FontFormatException('empty ligature component sequence');
    }
    return Ligature._(glyph, layoutUint16s(bytes, 4, count - 1));
  }

  /// The replacement ligature glyph ID.
  final int glyph;

  /// Component glyph IDs after the first component.
  final List<int> components;
}

List<Ligature?> _ligatures(FontBytes bytes) =>
    layoutOffsets(bytes, layoutUint16s(bytes, 2, bytes.u16(0)), Ligature.parse);

/// Replaces a sequence of glyphs with one ligature glyph.
final class LigatureSubstitution implements LayoutSubtable {
  LigatureSubstitution._(this.coverage, this.ligatureSets);

  /// Reads ligature substitution format 1.
  factory LigatureSubstitution.parse(FontBytes bytes) {
    _formatOne(bytes);
    return LigatureSubstitution._(
      layoutOffset(bytes, bytes.u16(2), Coverage.parse),
      layoutOffsets(bytes, layoutUint16s(bytes, 6, bytes.u16(4)), _ligatures),
    );
  }

  @override
  int get format => 1;

  /// First-component glyphs.
  final Coverage? coverage;

  /// Ligature choices by first-component coverage index, in preference order.
  final List<List<Ligature?>?> ligatureSets;
}

/// Single-glyph replacement conditioned on surrounding coverage sequences.
final class ReverseChainedSingleSubstitution implements LayoutSubtable {
  ReverseChainedSingleSubstitution._(
    this.coverage,
    this.backtrackCoverages,
    this.lookaheadCoverages,
    this.substitutes,
  );

  /// Reads reverse chained single substitution format 1.
  factory ReverseChainedSingleSubstitution.parse(FontBytes bytes) {
    _formatOne(bytes);
    var cursor = 4;
    List<Coverage?> coverages() {
      final count = bytes.u16(cursor);
      cursor += 2;
      final out = [
        for (final offset in layoutUint16s(bytes, cursor, count))
          layoutOffset(bytes, offset, Coverage.parse),
      ];
      cursor += count * 2;
      return out;
    }

    final backtrack = coverages(), lookahead = coverages();
    final count = bytes.u16(cursor);
    return ReverseChainedSingleSubstitution._(
      layoutOffset(bytes, bytes.u16(2), Coverage.parse),
      backtrack,
      lookahead,
      layoutUint16s(bytes, cursor + 2, count),
    );
  }

  @override
  int get format => 1;

  /// The glyphs eligible for replacement.
  final Coverage? coverage;

  /// Backtrack coverages, nearest first.
  final List<Coverage?> backtrackCoverages;

  /// Lookahead coverages in reading order.
  final List<Coverage?> lookaheadCoverages;

  /// Replacement glyph IDs in coverage order.
  final List<int> substitutes;
}
