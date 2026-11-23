import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

void main() {
  test('identifies the pinned Unicode version', () {
    // ReadMe.txt line 6.
    expect(unicodeVersion, '18.0.0');
  });

  test('general categories distinguish all three kinds of marks', () {
    // UnicodeData.txt line 66.
    expect(
      UnicodeProperties.generalCategory(0x41),
      GeneralCategory.uppercaseLetter,
    );
    // UnicodeData.txt line 770.
    expect(
      UnicodeProperties.generalCategory(0x301),
      GeneralCategory.nonspacingMark,
    );
    // UnicodeData.txt line 2240.
    expect(
      UnicodeProperties.generalCategory(0x903),
      GeneralCategory.spacingMark,
    );
    // UnicodeData.txt line 7613.
    expect(
      UnicodeProperties.generalCategory(0x20dd),
      GeneralCategory.enclosingMark,
    );
  });

  test('script uses long value aliases', () {
    // Scripts.txt line 656.
    expect(UnicodeProperties.script(0x41), UnicodeScript.latin);
    // Scripts.txt line 1625.
    expect(UnicodeProperties.script(0x4e00), UnicodeScript.han);
    // Scripts.txt line 1678.
    expect(UnicodeProperties.script(0x300), UnicodeScript.inherited);
    // Scripts.txt line 400.
    expect(UnicodeProperties.script(0x30fc), UnicodeScript.common);
  });

  test('script extensions override the script and cache immutable lists', () {
    // ScriptExtensions.txt line 27 and Scripts.txt line 656.
    final latin = UnicodeProperties.scriptExtensions(0x41);
    expect(latin, [UnicodeScript.latin]);
    expect(identical(latin, UnicodeProperties.scriptExtensions(0x42)), isTrue);
    expect(() => latin.add(UnicodeScript.greek), throwsUnsupportedError);
    // ScriptExtensions.txt line 60.
    expect(UnicodeProperties.scriptExtensions(0x342), [UnicodeScript.greek]);
    // ScriptExtensions.txt line 183.
    final kana = UnicodeProperties.scriptExtensions(0x30fc);
    expect(
      kana,
      unorderedEquals([UnicodeScript.hiragana, UnicodeScript.katakana]),
    );
    expect(identical(kana, UnicodeProperties.scriptExtensions(0x30fc)), isTrue);
    expect(() => kana[0] = UnicodeScript.latin, throwsUnsupportedError);
  });

  test('line break distinguishes mandatory breaks, spaces and marks', () {
    // LineBreak.txt line 56.
    expect(UnicodeProperties.lineBreak(0xa), LineBreakClass.lineFeed);
    // LineBreak.txt line 60.
    expect(UnicodeProperties.lineBreak(0x20), LineBreakClass.space);
    // LineBreak.txt line 161.
    expect(UnicodeProperties.lineBreak(0x300), LineBreakClass.combiningMark);
    // LineBreak.txt line 897 and PropertyValueAliases.txt line 1188.
    expect(UnicodeProperties.lineBreak(0x200b), LineBreakClass.zwSpace);
  });

  test('grapheme break includes joining and regional indicator values', () {
    // auxiliary/GraphemeBreakProperty.txt line 41.
    expect(UnicodeProperties.graphemeBreak(0xd), GraphemeBreak.cr);
    // auxiliary/GraphemeBreakProperty.txt line 47.
    expect(UnicodeProperties.graphemeBreak(0xa), GraphemeBreak.lf);
    // auxiliary/GraphemeBreakProperty.txt line 84.
    expect(UnicodeProperties.graphemeBreak(0x300), GraphemeBreak.extend);
    // auxiliary/GraphemeBreakProperty.txt line 515.
    expect(
      UnicodeProperties.graphemeBreak(0x1f1e6),
      GraphemeBreak.regionalIndicator,
    );
    // auxiliary/GraphemeBreakProperty.txt line 521.
    expect(UnicodeProperties.graphemeBreak(0x903), GraphemeBreak.spacingMark);
    // auxiliary/GraphemeBreakProperty.txt line 1515.
    expect(UnicodeProperties.graphemeBreak(0x200d), GraphemeBreak.zwj);
  });

  test('word break preserves mixed case long aliases', () {
    // auxiliary/WordBreakProperty.txt line 696.
    expect(UnicodeProperties.wordBreak(0x41), WordBreak.aLetter);
    // auxiliary/WordBreakProperty.txt line 27.
    expect(UnicodeProperties.wordBreak(0x27), WordBreak.singleQuote);
    // auxiliary/WordBreakProperty.txt line 1446.
    expect(UnicodeProperties.wordBreak(0x30), WordBreak.numeric);
    // auxiliary/WordBreakProperty.txt line 1543.
    expect(UnicodeProperties.wordBreak(0x200d), WordBreak.zwj);
  });

  test('sentence break separates abbreviation and sentence terminators', () {
    // auxiliary/SentenceBreakProperty.txt line 2761.
    expect(UnicodeProperties.sentenceBreak(0x2e), SentenceBreak.aTerm);
    // auxiliary/SentenceBreakProperty.txt line 2770.
    expect(UnicodeProperties.sentenceBreak(0x21), SentenceBreak.sTerm);
    // auxiliary/SentenceBreakProperty.txt line 1365.
    expect(UnicodeProperties.sentenceBreak(0x41), SentenceBreak.upper);
  });

  test('bidi class distinguishes right to left text and overrides', () {
    // extracted/DerivedBidiClass.txt line 1267.
    expect(UnicodeProperties.bidiClass(0x5d0), BidiClass.rightToLeft);
    // extracted/DerivedBidiClass.txt line 2487.
    expect(UnicodeProperties.bidiClass(0x627), BidiClass.arabicLetter);
    // extracted/DerivedBidiClass.txt line 2587.
    expect(UnicodeProperties.bidiClass(0x202e), BidiClass.rightToLeftOverride);
  });

  test('east Asian width covers all six values', () {
    // EastAsianWidth.txt line 58.
    expect(UnicodeProperties.eastAsianWidth(0x41), EastAsianWidth.narrow);
    // EastAsianWidth.txt line 1789.
    expect(UnicodeProperties.eastAsianWidth(0xff21), EastAsianWidth.fullwidth);
    // EastAsianWidth.txt line 1515.
    expect(UnicodeProperties.eastAsianWidth(0x4e00), EastAsianWidth.wide);
    // EastAsianWidth.txt line 73.
    expect(UnicodeProperties.eastAsianWidth(0xa1), EastAsianWidth.ambiguous);
    // EastAsianWidth.txt line 1807.
    expect(UnicodeProperties.eastAsianWidth(0xff66), EastAsianWidth.halfwidth);
    // EastAsianWidth.txt line 41.
    expect(UnicodeProperties.eastAsianWidth(0x378), EastAsianWidth.neutral);
  });

  test('Indic conjunct break includes linkers, consonants and extenders', () {
    // DerivedCoreProperties.txt line 13325.
    expect(
      UnicodeProperties.indicConjunctBreak(0x94d),
      IndicConjunctBreak.linker,
    );
    // DerivedCoreProperties.txt line 13354.
    expect(
      UnicodeProperties.indicConjunctBreak(0x915),
      IndicConjunctBreak.consonant,
    );
    // DerivedCoreProperties.txt line 13439.
    expect(
      UnicodeProperties.indicConjunctBreak(0x300),
      IndicConjunctBreak.extend,
    );
  });

  test('Indic syllabic and positional categories retain their meanings', () {
    // IndicSyllabicCategory.txt line 277.
    expect(
      UnicodeProperties.indicSyllabicCategory(0x94d),
      IndicSyllabicCategory.virama,
    );
    // IndicSyllabicCategory.txt line 819.
    expect(
      UnicodeProperties.indicSyllabicCategory(0x915),
      IndicSyllabicCategory.consonant,
    );
    // IndicPositionalCategory.txt line 322.
    expect(
      UnicodeProperties.indicPositionalCategory(0x93f),
      IndicPositionalCategory.left,
    );
    // IndicPositionalCategory.txt line 141.
    expect(
      UnicodeProperties.indicPositionalCategory(0x940),
      IndicPositionalCategory.right,
    );
    // IndicPositionalCategory.txt line 626.
    expect(
      UnicodeProperties.indicPositionalCategory(0x941),
      IndicPositionalCategory.bottom,
    );
  });

  test('emoji flags are independent and include reserved pictographs', () {
    // emoji/emoji-data.txt line 270.
    expect(UnicodeProperties.isEmoji(0x1f600), isTrue);
    // emoji/emoji-data.txt line 585.
    expect(UnicodeProperties.isEmojiPresentation(0x1f600), isTrue);
    // emoji/emoji-data.txt line 764.
    expect(UnicodeProperties.isEmojiModifier(0x1f3fb), isTrue);
    // emoji/emoji-data.txt line 772.
    expect(UnicodeProperties.isEmojiModifierBase(0x261d), isTrue);
    // emoji/emoji-data.txt line 833.
    expect(UnicodeProperties.isEmojiComponent(0x200d), isTrue);
    // emoji/emoji-data.txt line 1102.
    expect(UnicodeProperties.isExtendedPictographic(0x1f600), isTrue);
    // emoji/emoji-data.txt line 1301.
    expect(UnicodeProperties.isExtendedPictographic(0x1fc00), isTrue);
    // emoji/emoji-data.txt line 22.
    expect(UnicodeProperties.isEmoji(0x1fc00), isFalse);
    _expectNoEmoji(0x41);
  });

  test('unassigned code points retain general and block defaults', () {
    // PropertyValueAliases.txt line 783.
    for (final cp in [0x378, 0x590, 0x70e, 0x20c5, 0x3fffd]) {
      expect(UnicodeProperties.generalCategory(cp), GeneralCategory.unassigned);
    }
    // extracted/DerivedBidiClass.txt line 27.
    expect(UnicodeProperties.bidiClass(0x378), BidiClass.leftToRight);
    // extracted/DerivedBidiClass.txt line 30.
    expect(UnicodeProperties.bidiClass(0x590), BidiClass.rightToLeft);
    // extracted/DerivedBidiClass.txt line 36.
    expect(UnicodeProperties.bidiClass(0x70e), BidiClass.arabicLetter);
    // extracted/DerivedBidiClass.txt line 49.
    expect(UnicodeProperties.bidiClass(0x20c5), BidiClass.europeanTerminator);
    // LineBreak.txt line 977.
    expect(UnicodeProperties.lineBreak(0x20c5), LineBreakClass.prefixNumeric);
    // LineBreak.txt line 3733.
    expect(UnicodeProperties.lineBreak(0x3fffd), LineBreakClass.ideographic);
    // EastAsianWidth.txt line 2747.
    expect(UnicodeProperties.eastAsianWidth(0x3fffd), EastAsianWidth.wide);
    // LineBreak.txt line 53.
    expect(UnicodeProperties.lineBreak(0x378), LineBreakClass.unknown);
    _expectOtherDefaults(0x378);
  });

  test('surrogates and private use retain UnicodeData range values', () {
    for (final cp in [0xd800, 0xd900, 0xdb7f, 0xdb80, 0xdbff, 0xdc00, 0xdfff]) {
      // UnicodeData.txt lines 15341 to 15346.
      expect(UnicodeProperties.generalCategory(cp), GeneralCategory.surrogate);
      // LineBreak.txt lines 2524 to 2526.
      expect(UnicodeProperties.lineBreak(cp), LineBreakClass.surrogate);
      // EastAsianWidth.txt lines 1692 to 1694.
      expect(UnicodeProperties.eastAsianWidth(cp), EastAsianWidth.neutral);
      // extracted/DerivedBidiClass.txt line 27.
      expect(UnicodeProperties.bidiClass(cp), BidiClass.leftToRight);
      _expectOtherDefaults(cp);
    }
    for (final cp in [0xe000, 0xf8ff, 0xf0000, 0xffffd, 0x100000, 0x10fffd]) {
      // UnicodeData.txt lines 15347 to 15348 and 41338 to 41341.
      expect(UnicodeProperties.generalCategory(cp), GeneralCategory.privateUse);
      // EastAsianWidth.txt lines 1695, 2751 and 2752.
      expect(UnicodeProperties.eastAsianWidth(cp), EastAsianWidth.ambiguous);
      // LineBreak.txt line 53.
      expect(UnicodeProperties.lineBreak(cp), LineBreakClass.unknown);
      // extracted/DerivedBidiClass.txt line 27.
      expect(UnicodeProperties.bidiClass(cp), BidiClass.leftToRight);
      _expectOtherDefaults(cp);
    }
  });

  test('noncharacters keep boundary neutral bidi values', () {
    for (final cp in [0xfdd0, 0xfffe, 0x10ffff]) {
      // PropertyValueAliases.txt line 783.
      expect(UnicodeProperties.generalCategory(cp), GeneralCategory.unassigned);
      // extracted/DerivedBidiClass.txt lines 2071, 2074 and 2097.
      expect(UnicodeProperties.bidiClass(cp), BidiClass.boundaryNeutral);
      // LineBreak.txt line 53.
      expect(UnicodeProperties.lineBreak(cp), LineBreakClass.unknown);
      // EastAsianWidth.txt line 41.
      expect(UnicodeProperties.eastAsianWidth(cp), EastAsianWidth.neutral);
      _expectOtherDefaults(cp);
    }
  });

  test('out of range integers return defaults before any truncation', () {
    for (final cp in [-1, -0x100000000, 0x110000, 0x100000041]) {
      // PropertyValueAliases.txt line 783.
      expect(UnicodeProperties.generalCategory(cp), GeneralCategory.unassigned);
      // LineBreak.txt line 53.
      expect(UnicodeProperties.lineBreak(cp), LineBreakClass.unknown);
      // extracted/DerivedBidiClass.txt line 27.
      expect(UnicodeProperties.bidiClass(cp), BidiClass.leftToRight);
      // EastAsianWidth.txt line 41.
      expect(UnicodeProperties.eastAsianWidth(cp), EastAsianWidth.neutral);
      _expectOtherDefaults(cp);
    }
  });
}

void _expectOtherDefaults(int cp) {
  // Scripts.txt line 23.
  expect(UnicodeProperties.script(cp), UnicodeScript.unknown);
  // ScriptExtensions.txt line 27 and Scripts.txt line 23.
  expect(UnicodeProperties.scriptExtensions(cp), [UnicodeScript.unknown]);
  // auxiliary/GraphemeBreakProperty.txt line 17.
  expect(UnicodeProperties.graphemeBreak(cp), GraphemeBreak.other);
  // auxiliary/WordBreakProperty.txt line 17.
  expect(UnicodeProperties.wordBreak(cp), WordBreak.other);
  // auxiliary/SentenceBreakProperty.txt line 17.
  expect(UnicodeProperties.sentenceBreak(cp), SentenceBreak.other);
  // DerivedCoreProperties.txt line 13319.
  expect(UnicodeProperties.indicConjunctBreak(cp), IndicConjunctBreak.none);
  // IndicSyllabicCategory.txt line 62.
  expect(
    UnicodeProperties.indicSyllabicCategory(cp),
    IndicSyllabicCategory.other,
  );
  // IndicPositionalCategory.txt line 132.
  expect(
    UnicodeProperties.indicPositionalCategory(cp),
    IndicPositionalCategory.notApplicable,
  );
  _expectNoEmoji(cp);
}

void _expectNoEmoji(int cp) {
  // emoji/emoji-data.txt line 22.
  expect(UnicodeProperties.isEmoji(cp), isFalse);
  // emoji/emoji-data.txt line 453.
  expect(UnicodeProperties.isEmojiPresentation(cp), isFalse);
  // emoji/emoji-data.txt line 762.
  expect(UnicodeProperties.isEmojiModifier(cp), isFalse);
  // emoji/emoji-data.txt line 770.
  expect(UnicodeProperties.isEmojiModifierBase(cp), isFalse);
  // emoji/emoji-data.txt line 828.
  expect(UnicodeProperties.isEmojiComponent(cp), isFalse);
  // emoji/emoji-data.txt line 845.
  expect(UnicodeProperties.isExtendedPictographic(cp), isFalse);
}
