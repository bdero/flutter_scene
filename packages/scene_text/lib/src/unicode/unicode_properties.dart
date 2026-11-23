import 'dart:convert';
import 'dart:typed_data';

part 'unicode_tables.g.dart';

/// Unicode properties for every code point from U+0000 through U+10FFFF.
///
/// Out-of-range values use each property's default. Only [decompose] may
/// allocate a result record. Other lookups allocate nothing.
abstract final class UnicodeProperties {
  /// The general category of [cp].
  static GeneralCategory generalCategory(int cp) =>
      GeneralCategory.values[_generalCategoryTable.lookup(cp)];

  /// The script of [cp].
  static UnicodeScript script(int cp) =>
      UnicodeScript.values[_scriptTable.lookup(cp)];

  /// The scripts using [cp], as a cached immutable list.
  ///
  /// Defaults to the single value returned by [script].
  static List<UnicodeScript> scriptExtensions(int cp) =>
      _scriptExtensionSets[_scriptExtensionsTable.lookup(cp)];

  /// The line breaking class of [cp].
  static LineBreakClass lineBreak(int cp) =>
      LineBreakClass.values[_lineBreakTable.lookup(cp)];

  /// The grapheme breaking class of [cp].
  static GraphemeBreak graphemeBreak(int cp) =>
      GraphemeBreak.values[_graphemeBreakTable.lookup(cp)];

  /// The word breaking class of [cp].
  static WordBreak wordBreak(int cp) =>
      WordBreak.values[_wordBreakTable.lookup(cp)];

  /// The sentence breaking class of [cp].
  static SentenceBreak sentenceBreak(int cp) =>
      SentenceBreak.values[_sentenceBreakTable.lookup(cp)];

  /// The bidirectional class of [cp].
  static BidiClass bidiClass(int cp) =>
      BidiClass.values[_bidiClassTable.lookup(cp)];

  /// The East Asian width class of [cp].
  static EastAsianWidth eastAsianWidth(int cp) =>
      EastAsianWidth.values[_eastAsianWidthTable.lookup(cp)];

  /// The Indic conjunct breaking class of [cp].
  static IndicConjunctBreak indicConjunctBreak(int cp) =>
      IndicConjunctBreak.values[_indicConjunctBreakTable.lookup(cp)];

  /// The Indic syllabic category of [cp].
  static IndicSyllabicCategory indicSyllabicCategory(int cp) =>
      IndicSyllabicCategory.values[_indicSyllabicCategoryTable.lookup(cp)];

  /// The Indic positional category of [cp].
  static IndicPositionalCategory indicPositionalCategory(int cp) =>
      IndicPositionalCategory.values[_indicPositionalCategoryTable.lookup(cp)];

  /// The canonical combining class of [cp], or zero for a starter.
  static int combiningClass(int cp) => _combiningClassTable.lookup(cp);

  /// The first level of the canonical decomposition of [cp], or null.
  ///
  /// Singletons have a zero second element. Compatibility mappings are
  /// omitted. Hangul returns (L, V) for LV syllables and (LV, T) for LVT.
  static (int, int)? decompose(int cp) {
    // Unicode 18.0, section 3.12, Hangul Syllable Decomposition.
    final syllable = cp - _hangulBase;
    if (syllable >= 0 && syllable < _hangulCount) {
      final trailing = syllable % _hangulTCount;
      if (trailing != 0) return (cp - trailing, _hangulTBase + trailing);
      return (
        _hangulLBase + syllable ~/ _hangulNCount,
        _hangulVBase + (syllable % _hangulNCount) ~/ _hangulTCount,
      );
    }
    final index = _decomposeTable.lookup(cp);
    if (index == 0) return null;
    return (_decompositionData[index * 2], _decompositionData[index * 2 + 1]);
  }

  /// The primary canonical composite of [a] and [b], or null.
  ///
  /// Full composition exclusions and singleton mappings are omitted.
  /// Hangul L + V and LV + T pairs compose algorithmically.
  static int? compose(int a, int b) {
    if (a < 0 || a > 0x10ffff || b < 0 || b > 0x10ffff) return null;
    // Unicode 18.0, section 3.12, Hangul Syllable Composition.
    final leading = a - _hangulLBase, vowel = b - _hangulVBase;
    if (leading >= 0 &&
        leading < _hangulLCount &&
        vowel >= 0 &&
        vowel < _hangulVCount) {
      return _hangulBase + (leading * _hangulVCount + vowel) * _hangulTCount;
    }
    final syllable = a - _hangulBase, trailing = b - _hangulTBase;
    if (syllable >= 0 &&
        syllable < _hangulCount &&
        syllable % _hangulTCount == 0 &&
        trailing > 0 &&
        trailing < _hangulTCount) {
      return a + trailing;
    }
    final data = _compositionData;
    if (a < data[0] || a > data[data.length - 3]) return null;
    var low = 0, high = data.length ~/ 3;
    while (low < high) {
      final middle = (low + high) ~/ 2, offset = middle * 3;
      final first = data[offset], second = data[offset + 1];
      if (a == first && b == second) return data[offset + 2];
      if (a < first || (a == first && b < second)) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return null;
  }

  /// The bidirectional mirroring glyph of [cp], or [cp] if none exists.
  static int mirroringGlyph(int cp) {
    final mirror = _mirroringGlyphTable.lookup(cp);
    return mirror == 0 ? cp : mirror;
  }

  /// The orientation of [cp] in vertical text.
  static VerticalOrientation verticalOrientation(int cp) =>
      VerticalOrientation.values[_verticalOrientationTable.lookup(cp)];

  /// The cursive joining type of [cp].
  static JoiningType joiningType(int cp) =>
      JoiningType.values[_joiningTypeTable.lookup(cp)];

  /// The cursive joining group of [cp].
  static JoiningGroup joiningGroup(int cp) =>
      JoiningGroup.values[_joiningGroupTable.lookup(cp)];

  /// Whether [cp] has the Default_Ignorable_Code_Point property.
  static bool isDefaultIgnorable(int cp) =>
      _isDefaultIgnorableTable.lookup(cp) != 0;

  /// Whether [cp] has the Emoji property.
  static bool isEmoji(int cp) => _isEmojiTable.lookup(cp) != 0;

  /// Whether [cp] has emoji presentation by default.
  static bool isEmojiPresentation(int cp) =>
      _isEmojiPresentationTable.lookup(cp) != 0;

  /// Whether [cp] is an emoji modifier.
  static bool isEmojiModifier(int cp) => _isEmojiModifierTable.lookup(cp) != 0;

  /// Whether [cp] can serve as an emoji modifier base.
  static bool isEmojiModifierBase(int cp) =>
      _isEmojiModifierBaseTable.lookup(cp) != 0;

  /// Whether [cp] is an emoji component.
  static bool isEmojiComponent(int cp) =>
      _isEmojiComponentTable.lookup(cp) != 0;

  /// Whether [cp] has the Extended_Pictographic property.
  static bool isExtendedPictographic(int cp) =>
      _isExtendedPictographicTable.lookup(cp) != 0;
}

const int _hangulBase = 0xac00;
const int _hangulLBase = 0x1100;
const int _hangulVBase = 0x1161;
const int _hangulTBase = 0x11a7;
const int _hangulLCount = 19;
const int _hangulVCount = 21;
const int _hangulTCount = 28;
const int _hangulNCount = _hangulVCount * _hangulTCount;
const int _hangulCount = _hangulLCount * _hangulNCount;

final class _UnicodeTable {
  _UnicodeTable(this._shift, this._stage1, this._stage2, this._defaultValue)
    : _blockSize = 1 << _shift,
      _mask = (1 << _shift) - 1;

  final int _shift;
  final List<int> _stage1;
  final List<int> _stage2;
  final int _defaultValue;
  final int _blockSize;
  final int _mask;

  int lookup(int cp) {
    if (cp < 0 || cp > 0x10ffff) return _defaultValue;
    return _stage2[_stage1[cp >> _shift] * _blockSize + (cp & _mask)];
  }
}

Uint16List _decodeUint16(String encoded) {
  final bytes = base64Decode(encoded);
  final values = Uint16List(bytes.length ~/ 2);
  for (var i = 0; i < values.length; i++) {
    values[i] = bytes[i * 2] | bytes[i * 2 + 1] << 8;
  }
  return values;
}

Uint32List _decodeUint32(String encoded) {
  final bytes = ByteData.sublistView(base64Decode(encoded));
  final values = Uint32List(bytes.lengthInBytes ~/ 4);
  for (var i = 0; i < values.length; i++) {
    values[i] = bytes.getUint32(i * 4, Endian.little);
  }
  return values;
}
