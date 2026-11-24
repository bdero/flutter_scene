part of 'ot_shape_arabic.dart';

const _arabicFallbackFeatures = [
  'init',
  'medi',
  'fina',
  'isol',
  'rlig',
  'rlig',
  'rlig',
];

GsubLookup? _arabicFallbackSynthesizeLookupSingle(
  ShapingFont font,
  int featureIndex,
) {
  final pairs = <(int, int, int)>[];
  for (var u = _firstArabicShape; u <= _lastArabicShape; u++) {
    final s = _arabicShaping[u - _firstArabicShape][featureIndex];
    if (s == 0) continue;
    final (uGlyph, hasU) = font.nominalGlyph(u);
    final (sGlyph, hasS) = font.nominalGlyph(s);
    if (!hasU ||
        !hasS ||
        uGlyph == sGlyph ||
        uGlyph > 0xffff ||
        sGlyph > 0xffff) {
      continue;
    }
    pairs.add((uGlyph, sGlyph, u));
  }
  if (pairs.isEmpty) return null;
  pairs.sort((a, b) {
    final order = a.$1.compareTo(b.$1);
    return order != 0 ? order : a.$3.compareTo(b.$3);
  });
  final uniquePairs = <(int, int, int)>[];
  for (final pair in pairs) {
    if (uniquePairs.isEmpty || uniquePairs.last.$1 != pair.$1) {
      uniquePairs.add(pair);
    }
  }
  return _arabicLookup(1, 8, [
    _arabicSingleSubtable(
      [for (final pair in uniquePairs) pair.$1],
      [for (final pair in uniquePairs) pair.$2],
    ),
  ]);
}

GsubLookup? _arabicFallbackSynthesizeLookupLigature(
  ShapingFont font,
  Map<int, List<(List<int>, int)>> ligatureTable,
  int flags,
) {
  final firstGlyphs = <(int, int)>[];
  for (final first in ligatureTable.keys) {
    final (glyph, found) = font.nominalGlyph(first);
    if (found) firstGlyphs.add((glyph, first));
  }
  if (firstGlyphs.isEmpty) return null;
  firstGlyphs.sort((a, b) {
    final order = a.$1.compareTo(b.$1);
    return order != 0 ? order : a.$2.compareTo(b.$2);
  });
  final glyphs = <int>[];
  final sets = <List<(List<int>, int)>>[];
  for (final first in firstGlyphs) {
    final ligatures = <(List<int>, int)>[];
    for (final ligature in ligatureTable[first.$2]!) {
      final (glyph, found) = font.nominalGlyph(ligature.$2);
      if (!found) continue;
      final components = <int>[];
      for (final cp in ligature.$1) {
        final (component, found) = font.nominalGlyph(cp);
        if (!found) break;
        components.add(component);
      }
      if (components.length == ligature.$1.length) {
        ligatures.add((components, glyph));
      }
    }
    if (glyphs.isNotEmpty && glyphs.last == first.$1) {
      sets.last.addAll(ligatures);
    } else {
      glyphs.add(first.$1);
      sets.add(ligatures);
    }
  }
  return _arabicLookup(4, flags, [_arabicLigatureSubtable(glyphs, sets)]);
}

GsubLookup? _arabicFallbackSynthesizeLookup(
  ShapingFont font,
  int featureIndex,
) => switch (featureIndex) {
  0 || 1 || 2 || 3 => _arabicFallbackSynthesizeLookupSingle(font, featureIndex),
  4 => _arabicFallbackSynthesizeLookupLigature(font, _arabicLigature3Table, 8),
  5 => _arabicFallbackSynthesizeLookupLigature(font, _arabicLigatureTable, 8),
  6 => _arabicFallbackSynthesizeLookupLigature(
    font,
    _arabicLigatureMarkTable,
    0,
  ),
  _ => null,
};

final class _ArabicFallbackPlan {
  _ArabicFallbackPlan(OtShapePlan plan, ShapingFont font) {
    if (!_initUnicode(plan, font)) _initWin1256(plan, font);
  }
  final _lookups = <(GsubLookup, int)>[];

  bool _initUnicode(OtShapePlan plan, ShapingFont font) {
    for (var i = 0; i < _arabicFallbackFeatures.length; i++) {
      final mask = plan.otMap.getMask1(_arabicFallbackFeatures[i]);
      if (mask == 0) continue;
      final lookup = _arabicFallbackSynthesizeLookup(font, i);
      if (lookup != null) _lookups.add((lookup, mask));
    }
    return _lookups.isNotEmpty;
  }

  bool _initWin1256(OtShapePlan plan, ShapingFont font) {
    if (font.glyphOf(0x0627) != 199 ||
        font.glyphOf(0x0644) != 225 ||
        font.glyphOf(0x0649) != 236 ||
        font.glyphOf(0x064a) != 237 ||
        font.glyphOf(0x0652) != 250) {
      return false;
    }
    for (final entry in _arabicWin1256GsubLookups) {
      final mask = plan.otMap.getMask1(entry.$1);
      if (mask != 0) _lookups.add((entry.$2, mask));
    }
    return _lookups.isNotEmpty;
  }

  void shape(ShapingFont font, ShapingBuffer buffer) {
    for (final (lookup, mask) in _lookups) {
      applyGsubLookup(font, buffer, lookup, OtMapLookup(0, mask));
    }
  }
}

// OpenType 1.9.1, GSUB table, Lookup and substitution subtable formats.
GsubLookup _arabicLookup(int type, int flags, List<List<int>> subtables) {
  final words = [type, flags, subtables.length];
  var offset = (3 + subtables.length) * 2;
  for (final subtable in subtables) {
    words.add(offset);
    offset += subtable.length * 2;
  }
  for (final subtable in subtables) {
    words.addAll(subtable);
  }
  final data = ByteData(words.length * 2);
  for (var i = 0; i < words.length; i++) {
    data.setUint16(i * 2, words[i]);
  }
  return GsubLookup.parse(FontBytes(data));
}

List<int> _arabicSingleSubtable(List<int> glyphs, List<int> substitutes) => [
  2,
  (3 + substitutes.length) * 2,
  substitutes.length,
  ...substitutes,
  1,
  glyphs.length,
  ...glyphs,
];

List<int> _arabicLigatureSubtable(
  List<int> glyphs,
  List<List<(List<int>, int)>> sets,
) {
  final coverageOffset = (3 + sets.length) * 2;
  final words = [1, coverageOffset, sets.length];
  var offset = coverageOffset + (2 + glyphs.length) * 2;
  final encodedSets = <List<int>>[];
  for (final set in sets) {
    words.add(offset);
    final encoded = [set.length];
    var ligatureOffset = (1 + set.length) * 2;
    for (final ligature in set) {
      encoded.add(ligatureOffset);
      ligatureOffset += (2 + ligature.$1.length) * 2;
    }
    for (final ligature in set) {
      encoded.addAll([ligature.$2, 1 + ligature.$1.length, ...ligature.$1]);
    }
    encodedSets.add(encoded);
    offset += encoded.length * 2;
  }
  words.addAll([1, glyphs.length, ...glyphs]);
  for (final set in encodedSets) {
    words.addAll(set);
  }
  return words;
}
