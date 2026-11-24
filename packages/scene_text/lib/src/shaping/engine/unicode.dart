import '../../unicode/unicode_properties.dart';

/// Whether a general category represents a mark.
bool isMarkCategory(GeneralCategory category) =>
    category == GeneralCategory.nonspacingMark ||
    category == GeneralCategory.spacingMark ||
    category == GeneralCategory.enclosingMark;

/// Whether a general category represents a letter.
bool isLetterCategory(GeneralCategory category) =>
    category == GeneralCategory.lowercaseLetter ||
    category == GeneralCategory.uppercaseLetter ||
    category == GeneralCategory.titlecaseLetter ||
    category == GeneralCategory.modifierLetter ||
    category == GeneralCategory.otherLetter;

/// The combining class used while arranging glyphs.
int uniModifiedCombiningClass(int u) {
  if (u == 0x1a60 || u == 0x0fc6) return 254;
  if (u == 0x0f39) return 127;
  final c = UnicodeProperties.combiningClass(u);
  const replacements = {
    10: 22,
    11: 15,
    12: 16,
    13: 17,
    14: 23,
    15: 18,
    16: 19,
    17: 20,
    18: 21,
    19: 14,
    20: 24,
    21: 12,
    22: 25,
    23: 13,
    24: 10,
    25: 11,
    27: 28,
    28: 29,
    29: 30,
    30: 31,
    31: 32,
    32: 33,
    33: 27,
    84: 4,
    91: 5,
    103: 3,
    130: 132,
    132: 131,
  };
  return replacements[c] ?? c;
}

/// Whether shaping should hide this default-ignorable character.
bool isDefaultIgnorable(int cp) {
  if (cp == 0x115f ||
      cp == 0x1160 ||
      cp == 0x3164 ||
      cp == 0xffa0 ||
      (cp >= 0x1bca0 && cp <= 0x1bca3)) {
    return false;
  }
  return UnicodeProperties.isDefaultIgnorable(cp);
}

/// Whether [cp] is a standard variation selector.
bool uniIsVariationSelector(int cp) =>
    cp >= 0xfe00 && cp <= 0xfe0f || cp >= 0xe0100 && cp <= 0xe01ef;

/// Whether [cp] forms a regional-indicator pair.
bool isRegionalIndicator(int cp) => cp >= 0x1f1e6 && cp <= 0x1f1ff;

/// No synthetic space adjustment.
const notSpace = 0;

/// A full-em space.
const spaceEM = 1;

/// A half-em space.
const spaceEM2 = 2;

/// A third-em space.
const spaceEM3 = 3;

/// A quarter-em space.
const spaceEM4 = 4;

/// A fifth-em space.
const spaceEM5 = 5;

/// A sixth-em space.
const spaceEM6 = 6;

/// A sixteenth-em space.
const spaceEM16 = 16;

/// Four eighteenths of an em.
const space4EM18 = 17;

/// A regular space.
const space = 18;

/// A tabular-digit space.
const spaceFigure = 19;

/// A punctuation-width space.
const spacePunctuation = 20;

/// A narrow space.
const spaceNarrow = 21;

/// The synthetic metric to use when a space has no nominal glyph.
int uniSpaceFallbackType(int cp) => switch (cp) {
  0x20 || 0xa0 => space,
  0x2000 || 0x2002 => spaceEM2,
  0x2001 || 0x2003 || 0x3000 => spaceEM,
  0x2004 => spaceEM3,
  0x2005 => spaceEM4,
  0x2006 => spaceEM6,
  0x2007 => spaceFigure,
  0x2008 => spacePunctuation,
  0x2009 => spaceEM5,
  0x200a => spaceEM16,
  0x202f => spaceNarrow,
  0x205f => space4EM18,
  _ => notSpace,
};
