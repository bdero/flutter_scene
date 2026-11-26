// Word hyphenation by Liang's pattern algorithm (Franklin M. Liang, "Word
// Hy-phen-a-tion by Com-put-er", Stanford, 1983).

import '../unicode/unicode_properties.dart';

/// Finds where words may break with a hyphen, from hyphenation patterns.
///
/// A pattern is letters with digits between them, a dot marking a word
/// edge, so `.hy3ph` means a word starting "hyph" may break between y and p
/// at priority 3. Every pattern found in a word votes on the gaps it spans,
/// the highest digit wins, and odd wins allow a break. Exceptions list
/// whole words with their hyphens, `hy-phen-ation`.
///
/// Patterns come from the app; published per-language pattern sets are the
/// usual source, each under its own license.
// TODO(text-hyphenation-patterns): ship optional per-language pattern sets
// once their licenses are chosen.
final class Hyphenator {
  /// Parses whitespace-separated [patterns] and [exceptions].
  ///
  /// No break falls within [leftMin] characters of a word's start or
  /// [rightMin] of its end.
  Hyphenator(
    String patterns, {
    String exceptions = '',
    this.leftMin = 2,
    this.rightMin = 3,
  }) {
    for (final pattern in patterns.split(_whitespace)) {
      if (pattern.isEmpty) continue;
      final letters = StringBuffer();
      final values = <int>[0];
      for (final rune in pattern.runes) {
        if (rune >= 0x30 && rune <= 0x39) {
          values[values.length - 1] = rune - 0x30;
        } else {
          letters.writeCharCode(rune);
          values.add(0);
        }
      }
      final key = letters.toString();
      _patterns[key] = values;
      _maxLength = _maxLength < key.length ? key.length : _maxLength;
    }
    for (final word in exceptions.split(_whitespace)) {
      if (word.isEmpty) continue;
      final points = <int>[];
      var length = 0;
      for (final rune in word.runes) {
        if (rune == 0x2d) {
          points.add(length);
        } else {
          length += rune > 0xffff ? 2 : 1;
        }
      }
      _exceptions[word.replaceAll('-', '').toLowerCase()] = points;
    }
  }

  static final RegExp _whitespace = RegExp(r'\s+');

  final int leftMin, rightMin;

  final Map<String, List<int>> _patterns = {};
  final Map<String, List<int>> _exceptions = {};
  int _maxLength = 0;

  /// The UTF-16 offsets in [word] where it may break, a hyphen going
  /// before each. A word with anything other than letters and combining
  /// marks has none.
  List<int> hyphenate(String word) {
    final lower = word.toLowerCase();
    if (lower.length != word.length) return const [];
    final exception = _exceptions[lower];
    if (exception != null) return exception;
    // Letters with their UTF-16 offsets; a combining mark rides with the
    // letter before it.
    final offsets = <int>[];
    final letters = <String>[];
    for (var i = 0; i < word.length;) {
      final cp = _codePointAt(word, i);
      final size = cp > 0xffff ? 2 : 1;
      final char = lower.substring(i, i + size);
      final category = UnicodeProperties.generalCategory(cp);
      if (_marks.contains(category) && letters.isNotEmpty) {
        letters[letters.length - 1] += char;
      } else if (_letters.contains(category)) {
        offsets.add(i);
        letters.add(char);
      } else {
        return const [];
      }
      i += size;
    }
    final n = letters.length;
    if (n < leftMin + rightMin) return const [];
    final dotted = ['.', ...letters, '.'];
    final votes = List<int>.filled(dotted.length + 1, 0);
    for (var i = 0; i < dotted.length; i++) {
      final key = StringBuffer();
      for (var j = i; j < dotted.length && j - i < _maxLength; j++) {
        key.write(dotted[j]);
        final values = _patterns[key.toString()];
        if (values == null) continue;
        for (var k = 0; k < values.length; k++) {
          if (values[k] > votes[i + k]) votes[i + k] = values[k];
        }
      }
    }
    // Vote k + 1 sits between letter k - 1 and letter k of the word.
    return [
      for (var k = leftMin; k <= n - rightMin; k++)
        if (votes[k + 1].isOdd) offsets[k],
    ];
  }

  static int _codePointAt(String s, int i) {
    final unit = s.codeUnitAt(i);
    if (unit >= 0xd800 && unit < 0xdc00 && i + 1 < s.length) {
      final low = s.codeUnitAt(i + 1);
      if (low >= 0xdc00 && low < 0xe000) {
        return 0x10000 + (unit - 0xd800) * 0x400 + (low - 0xdc00);
      }
    }
    return unit;
  }

  static const _letters = {
    GeneralCategory.lowercaseLetter,
    GeneralCategory.uppercaseLetter,
    GeneralCategory.titlecaseLetter,
    GeneralCategory.modifierLetter,
    GeneralCategory.otherLetter,
  };

  static const _marks = {
    GeneralCategory.nonspacingMark,
    GeneralCategory.spacingMark,
    GeneralCategory.enclosingMark,
  };
}
