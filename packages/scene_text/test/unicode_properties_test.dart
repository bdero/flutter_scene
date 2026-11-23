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

  test('combining class preserves numeric canonical ordering values', () {
    // UnicodeData.txt lines 66, 770, 790, 821, 1445 and 20055.
    expect(UnicodeProperties.combiningClass(0x41), 0);
    expect(UnicodeProperties.combiningClass(0x301), 230);
    expect(UnicodeProperties.combiningClass(0x315), 232);
    expect(UnicodeProperties.combiningClass(0x334), 1);
    expect(UnicodeProperties.combiningClass(0x5b0), 10);
    expect(UnicodeProperties.combiningClass(0x110ba), 7);
  });

  test('canonical decomposition returns only its first level', () {
    // UnicodeData.txt lines 198, 234, 507, 7676 and 40451.
    expect(UnicodeProperties.decompose(0xc5), (0x41, 0x30a));
    expect(UnicodeProperties.decompose(0xe9), (0x65, 0x301));
    expect(UnicodeProperties.decompose(0x1fa), (0xc5, 0x301));
    expect(UnicodeProperties.decompose(0x212b), (0xc5, 0));
    expect(UnicodeProperties.decompose(0x2f800), (0x4e3d, 0));
    // UnicodeData.txt lines 66, 161 and 15822.
    expect(UnicodeProperties.decompose(0x41), isNull);
    expect(UnicodeProperties.decompose(0xa0), isNull);
    expect(UnicodeProperties.decompose(0xfb01), isNull);
  });

  test(
    'composition accepts canonical pairs including supplementary values',
    () {
      // UnicodeData.txt lines 198, 234, 507, 2424 and 20023.
      expect(UnicodeProperties.compose(0x41, 0x30a), 0xc5);
      expect(UnicodeProperties.compose(0x65, 0x301), 0xe9);
      expect(UnicodeProperties.compose(0xc5, 0x301), 0x1fa);
      expect(UnicodeProperties.compose(0x9c7, 0x9be), 0x9cb);
      expect(UnicodeProperties.compose(0x11099, 0x110ba), 0x1109a);
      expect(UnicodeProperties.compose(0x30a, 0x41), isNull);
      // UnicodeData.txt line 15822 has a compatibility mapping.
      expect(UnicodeProperties.compose(0x66, 0x69), isNull);
    },
  );

  test('composition rejects exclusions, singletons and non-starters', () {
    // UnicodeData.txt line 2325 and CompositionExclusions.txt line 42.
    expect(UnicodeProperties.decompose(0x958), (0x915, 0x93c));
    expect(UnicodeProperties.compose(0x915, 0x93c), isNull);
    // UnicodeData.txt line 7676 and Unicode 18.0 section 3.11.
    expect(UnicodeProperties.compose(0xc5, 0), isNull);
    // UnicodeData.txt line 837 and CompositionExclusions.txt line 215.
    expect(UnicodeProperties.decompose(0x344), (0x308, 0x301));
    expect(UnicodeProperties.compose(0x308, 0x301), isNull);
    // UnicodeData.txt lines 3477 to 3479 and CompositionExclusions.txt line 216.
    expect(UnicodeProperties.combiningClass(0xf73), 0);
    expect(UnicodeProperties.combiningClass(0xf71), 129);
    expect(UnicodeProperties.decompose(0xf73), (0xf71, 0xf72));
    expect(UnicodeProperties.compose(0xf71, 0xf72), isNull);
  });

  test('Hangul decomposes and composes at syllable and jamo boundaries', () {
    // UnicodeData.txt lines 15267 to 15268 and Unicode 18.0 section 3.12.
    for (final (syllable, first, second) in [
      (0xac00, 0x1100, 0x1161),
      (0xac01, 0xac00, 0x11a8),
      (0xac1b, 0xac00, 0x11c2),
      (0xac1c, 0x1100, 0x1162),
      (0xd788, 0x1112, 0x1175),
      (0xd7a3, 0xd788, 0x11c2),
    ]) {
      expect(UnicodeProperties.decompose(syllable), (first, second));
      expect(UnicodeProperties.compose(first, second), syllable);
    }
    for (final cp in [0xabff, 0xd7a4, 0x1100, 0x1161, 0x11a8]) {
      expect(UnicodeProperties.decompose(cp), isNull);
    }
    for (final (first, second) in [
      (0x10ff, 0x1161),
      (0x1113, 0x1161),
      (0x1100, 0x1160),
      (0x1100, 0x1176),
      (0xac00, 0x11a7),
      (0xac00, 0x11c3),
      (0xac01, 0x11a8),
      (0xabff, 0x11a8),
      (0xd7a4, 0x11a8),
    ]) {
      expect(UnicodeProperties.compose(first, second), isNull);
    }
  });

  test('mirroring maps paired glyphs and preserves unmapped code points', () {
    // BidiMirroring.txt lines 74, 75, 98 and 101.
    expect(UnicodeProperties.mirroringGlyph(0x28), 0x29);
    expect(UnicodeProperties.mirroringGlyph(0x29), 0x28);
    expect(UnicodeProperties.mirroringGlyph(0x2208), 0x220b);
    expect(UnicodeProperties.mirroringGlyph(0x220b), 0x2208);
    // BidiMirroring.txt line 72.
    expect(UnicodeProperties.mirroringGlyph(0x41), 0x41);
    expect(UnicodeProperties.mirroringGlyph(0x378), 0x378);
  });

  test('vertical orientation covers transforms and unassigned defaults', () {
    // VerticalOrientation.txt lines 95, 1198, 1204 and 1330.
    expect(
      UnicodeProperties.verticalOrientation(0x41),
      VerticalOrientation.rotated,
    );
    expect(
      UnicodeProperties.verticalOrientation(0x3001),
      VerticalOrientation.transformedUpright,
    );
    expect(
      UnicodeProperties.verticalOrientation(0x3008),
      VerticalOrientation.transformedRotated,
    );
    expect(
      UnicodeProperties.verticalOrientation(0x4e00),
      VerticalOrientation.upright,
    );
    // VerticalOrientation.txt lines 893, 1260, 1516 and 2572.
    for (final cp in [0x2065, 0x3097, 0xe000, 0x3fffd]) {
      expect(
        UnicodeProperties.verticalOrientation(cp),
        VerticalOrientation.upright,
      );
    }
    // VerticalOrientation.txt line 78.
    for (final cp in [0x378, 0x10ffff]) {
      expect(
        UnicodeProperties.verticalOrientation(cp),
        VerticalOrientation.rotated,
      );
    }
  });

  test('joining types use long aliases and explicit format overrides', () {
    // ArabicShaping.txt lines 142, 143, 167 and 756.
    // PropertyValueAliases.txt lines 1132 to 1137.
    expect(UnicodeProperties.joiningType(0x627), JoiningType.rightJoining);
    expect(UnicodeProperties.joiningType(0x628), JoiningType.dualJoining);
    expect(UnicodeProperties.joiningType(0x640), JoiningType.joinCausing);
    expect(UnicodeProperties.joiningType(0x10acd), JoiningType.leftJoining);
    // ArabicShaping.txt lines 127, 678 and 679 override the Cf default.
    expect(UnicodeProperties.joiningType(0x600), JoiningType.nonJoining);
    expect(UnicodeProperties.joiningType(0x200c), JoiningType.nonJoining);
    expect(UnicodeProperties.joiningType(0x200d), JoiningType.joinCausing);
    // ArabicShaping.txt lines 114 to 119.
    // UnicodeData.txt lines 770, 7613, 7417 and 14559 are unlisted Mn, Me or Cf.
    for (final cp in [0x301, 0x20dd, 0x200b, 0xa8e0]) {
      expect(UnicodeProperties.joiningType(cp), JoiningType.transparent);
    }
    // ArabicShaping.txt line 119 and UnicodeData.txt line 66.
    expect(UnicodeProperties.joiningType(0x41), JoiningType.nonJoining);
  });

  test('joining groups normalize schematic names and retain defaults', () {
    // ArabicShaping.txt lines 142, 143, 291 and 756.
    // PropertyValueAliases.txt lines 1017 to 1019 and 1073.
    expect(UnicodeProperties.joiningGroup(0x627), JoiningGroup.alef);
    expect(UnicodeProperties.joiningGroup(0x628), JoiningGroup.beh);
    expect(UnicodeProperties.joiningGroup(0x710), JoiningGroup.alaph);
    expect(
      UnicodeProperties.joiningGroup(0x10acd),
      JoiningGroup.manichaeanHeth,
    );
    // ArabicShaping.txt lines 167 and 688.
    expect(UnicodeProperties.joiningGroup(0x640), JoiningGroup.noJoiningGroup);
    expect(UnicodeProperties.joiningGroup(0xa840), JoiningGroup.noJoiningGroup);
    // extracted/DerivedJoiningGroup.txt line 17.
    expect(UnicodeProperties.joiningGroup(0x41), JoiningGroup.noJoiningGroup);
  });

  test(
    'default ignorables include reserved values and variation selectors',
    () {
      // DerivedCoreProperties.txt lines 10942, 10943, 10950, 10953 and 10967.
      for (final cp in [0xad, 0x34f, 0x200d, 0x2065, 0xe0100, 0xe01ef]) {
        expect(UnicodeProperties.isDefaultIgnorable(cp), isTrue);
      }
      // DerivedCoreProperties.txt lines 10923 to 10931.
      for (final cp in [0x41, 0x301, 0x600, 0xfff9, 0x13430]) {
        expect(UnicodeProperties.isDefaultIgnorable(cp), isFalse);
      }
    },
  );

  test('shaping properties preserve unassigned and range defaults', () {
    // UnicodeData.txt lines 15341 to 15348 and 41338 to 41341.
    for (final cp in [0x378, 0xd800, 0xdfff, 0xe000, 0x10fffd, 0x10ffff]) {
      expect(UnicodeProperties.combiningClass(cp), 0);
      expect(UnicodeProperties.decompose(cp), isNull);
      // BidiMirroring.txt line 72.
      expect(UnicodeProperties.mirroringGlyph(cp), cp);
      // extracted/DerivedJoiningType.txt and DerivedJoiningGroup.txt line 17.
      expect(UnicodeProperties.joiningType(cp), JoiningType.nonJoining);
      expect(UnicodeProperties.joiningGroup(cp), JoiningGroup.noJoiningGroup);
      // DerivedCoreProperties.txt lines 10923 to 10931.
      expect(UnicodeProperties.isDefaultIgnorable(cp), isFalse);
    }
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
    for (final cp in [
      -1,
      -0x100000000,
      0x110000,
      0x100000041,
      0x100000301,
      0x10000212b,
      0x100000028,
      0x100003001,
      0x100000628,
      0x1000000ad,
    ]) {
      // PropertyValueAliases.txt line 783.
      expect(UnicodeProperties.generalCategory(cp), GeneralCategory.unassigned);
      // LineBreak.txt line 53.
      expect(UnicodeProperties.lineBreak(cp), LineBreakClass.unknown);
      // extracted/DerivedBidiClass.txt line 27.
      expect(UnicodeProperties.bidiClass(cp), BidiClass.leftToRight);
      // EastAsianWidth.txt line 41.
      expect(UnicodeProperties.eastAsianWidth(cp), EastAsianWidth.neutral);
      _expectOtherDefaults(cp);
      expect(UnicodeProperties.combiningClass(cp), 0);
      expect(UnicodeProperties.decompose(cp), isNull);
      expect(UnicodeProperties.mirroringGlyph(cp), cp);
      expect(
        UnicodeProperties.verticalOrientation(cp),
        VerticalOrientation.rotated,
      );
      expect(UnicodeProperties.joiningType(cp), JoiningType.nonJoining);
      expect(UnicodeProperties.joiningGroup(cp), JoiningGroup.noJoiningGroup);
      expect(UnicodeProperties.isDefaultIgnorable(cp), isFalse);
      expect(UnicodeProperties.compose(cp, 0x301), isNull);
      expect(UnicodeProperties.compose(0x41, cp), isNull);
    }
    expect(UnicodeProperties.compose(0x100000041, 0x30a), isNull);
    expect(UnicodeProperties.compose(0x41, 0x10000030a), isNull);
    expect(UnicodeProperties.compose(0x100001100, 0x1161), isNull);
    expect(UnicodeProperties.compose(0x1100, 0x100001161), isNull);
    expect(UnicodeProperties.compose(0x10000ac00, 0x11a8), isNull);
    expect(UnicodeProperties.compose(0xac00, 0x1000011a8), isNull);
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
