import 'dart:convert';
import 'dart:typed_data';

part 'unicode_tables.g.dart';

/// Unicode properties for every code point from U+0000 through U+10FFFF.
///
/// Out-of-range values use each property's default. Lookups return enum
/// values, booleans or cached immutable lists without allocating.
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
