import 'dart:typed_data';

import '../../unicode/unicode_properties.dart';
import 'unicode.dart' as uni;

final _unicodeKeys = Uint32List(256);
final _unicodeValues = Uint32List(256);

/// Mutable advances, offsets and attachment bookkeeping for one glyph.
final class GlyphPosition {
  /// Creates a position in scaled font units.
  GlyphPosition({
    this.xAdvance = 0,
    this.yAdvance = 0,
    this.xOffset = 0,
    this.yOffset = 0,
    this.attachChain = 0,
    this.attachType = 0,
  });

  /// Horizontal pen advance.
  int xAdvance;

  /// Vertical pen advance.
  int yAdvance;

  /// Horizontal displacement from the pen.
  int xOffset;

  /// Vertical displacement from the pen.
  int yOffset;

  /// Relative index of the attachment parent.
  int attachChain;

  /// Attachment kind, zero for unattached glyphs.
  int attachType;

  /// Copies this position.
  GlyphPosition copy() => GlyphPosition(
    xAdvance: xAdvance,
    yAdvance: yAdvance,
    xOffset: xOffset,
    yOffset: yOffset,
    attachChain: attachChain,
    attachType: attachType,
  );
}

/// A glyph's source character, cluster and shaping properties.
final class GlyphInfo {
  // TODO(text-shaper-speed): Reuse glyph records or use arrays for their fields.
  /// Creates a glyph record before font mapping.
  GlyphInfo(this.codepoint, {this.cluster = 0, this.glyph = 0, this.mask = 0}) {
    setUnicodeProps();
  }

  GlyphInfo._copy(GlyphInfo source)
    : codepoint = source.codepoint,
      glyph = source.glyph,
      cluster = source.cluster,
      mask = source.mask,
      unicodeProps = source.unicodeProps,
      glyphProps = source.glyphProps,
      ligProps = source.ligProps,
      syllable = source.syllable,
      complexCategory = source.complexCategory,
      complexAux = source.complexAux;

  /// The source Unicode code point.
  int codepoint;

  /// The glyph index selected from the font.
  int glyph;

  /// The source index represented by this glyph.
  int cluster;

  /// Feature masks and glyph flags in one 32-bit lane.
  int mask;

  /// Packed Unicode properties.
  int unicodeProps = 0;

  /// Glyph class and substitution state.
  int glyphProps = 0;

  /// Packed ligature ID and component state.
  int ligProps = 0;

  /// The script shaper's syllable identifier.
  int syllable = 0;

  /// Scratch category for script shaping.
  int complexCategory = 0;

  /// Scratch auxiliary field for script shaping.
  int complexAux = 0;

  /// Copies all glyph state.
  GlyphInfo copy() => GlyphInfo._copy(this);

  /// Refreshes Unicode properties after changing the source character.
  void setUnicodeProps() {
    final cp = codepoint;
    if (cp >= 0 && cp <= 0x10ffff) {
      final slot = (cp ^ (cp >> 8)) & 255;
      if (_unicodeKeys[slot] == cp + 1) {
        unicodeProps = _unicodeValues[slot];
        return;
      }
      _setUnicodeProps();
      _unicodeKeys[slot] = cp + 1;
      _unicodeValues[slot] = unicodeProps;
      return;
    }
    _setUnicodeProps();
  }

  void _setUnicodeProps() {
    final gc = UnicodeProperties.generalCategory(codepoint);
    unicodeProps = gc.index;
    if (codepoint < 0x80) return;
    if (uni.isDefaultIgnorable(codepoint)) {
      unicodeProps |= 0x20;
      if (codepoint == 0x200c) unicodeProps |= 0x200;
      if (codepoint == 0x200d) unicodeProps |= 0x100;
      if ((codepoint >= 0x180b && codepoint <= 0x180d) ||
          codepoint == 0x180f ||
          (codepoint >= 0xe0020 && codepoint <= 0xe007f) ||
          codepoint == 0x034f) {
        unicodeProps |= 0x40;
      }
    }
    if (uni.isMarkCategory(gc)) {
      unicodeProps |= 0x80 | (uni.uniModifiedCombiningClass(codepoint) << 8);
    }
  }

  /// The Unicode general category retained during shaping.
  GeneralCategory get generalCategory =>
      GeneralCategory.values[unicodeProps & 31];

  /// Replaces the category and clears category-specific data.
  void setGeneralCategory(GeneralCategory category) {
    unicodeProps = category.index | (unicodeProps & 0xe0);
  }

  /// Whether the character is a combining mark.
  bool get isUnicodeMark => uni.isMarkCategory(generalCategory);

  /// Whether the character is a space separator.
  bool get isUnicodeSpace => generalCategory == GeneralCategory.spaceSeparator;

  /// Whether the character has the format category.
  bool get isUnicodeFormat => generalCategory == GeneralCategory.format;

  /// Whether this is a zero-width joiner.
  bool get isZwj => isUnicodeFormat && (unicodeProps & 0x100) != 0;

  /// Whether this is a zero-width non-joiner.
  bool get isZwnj => isUnicodeFormat && (unicodeProps & 0x200) != 0;

  /// Whether this continues the preceding grapheme.
  bool get isContinuation => (unicodeProps & 0x80) != 0;

  /// Marks a grapheme continuation.
  void setContinuation() => unicodeProps |= 0x80;

  /// Removes the grapheme continuation flag.
  void clearContinuation() => unicodeProps &= ~0x80;

  /// The combining class used for shaping.
  int get modifiedCombiningClass => isUnicodeMark ? unicodeProps >> 8 : 0;

  /// Replaces a mark's shaping combining class.
  set modifiedCombiningClass(int value) {
    if (isUnicodeMark) unicodeProps = (value << 8) | (unicodeProps & 0xff);
  }

  /// The combining class used for positioning.
  int get combiningClass => modifiedCombiningClass;

  /// Replaces a mark's positioning combining class.
  set combiningClass(int value) => modifiedCombiningClass = value;

  /// Whether this is an unsubstituted default-ignorable character.
  bool get isDefaultIgnorable => (unicodeProps & 0x20) != 0 && !substituted;

  /// Whether this is an unsubstituted default-ignorable character.
  bool get defaultIgnorable => isDefaultIgnorable;

  /// Makes the character participate normally in matching.
  void clearDefaultIgnorable() => unicodeProps &= ~0x20;

  /// Whether the character remains hidden but participates in matching.
  bool get isHidden => (unicodeProps & 0x40) != 0;

  /// Whether the character remains hidden but participates in matching.
  bool get hidden => isHidden;

  /// Removes the hidden matching exception.
  void unhide() => unicodeProps &= ~0x40;

  /// Whether a substitution produced this glyph.
  bool get substituted => (glyphProps & 0x10) != 0;

  /// Whether a ligature substitution produced this glyph.
  bool get ligated => (glyphProps & 0x20) != 0;

  /// Whether a multiple substitution produced this glyph.
  bool get multiplied => (glyphProps & 0x40) != 0;

  /// Whether this glyph has the mark class.
  bool get isMark => (glyphProps & 8) != 0;

  /// Whether this glyph has the base class.
  bool get isBaseGlyph => (glyphProps & 2) != 0;

  /// Whether this glyph has the ligature class.
  bool get isLigature => (glyphProps & 4) != 0;

  /// The ligature tracking identifier.
  int get ligID => ligProps >> 5;

  /// Whether ligature component count is stored in this record.
  bool get ligatedInternal => (ligProps & 0x10) != 0;

  /// The component associated with this mark or multiplied glyph.
  int get ligComp => ligatedInternal ? 0 : ligProps & 15;

  /// The number of components represented by this glyph.
  int get ligNumComps => isLigature && ligatedInternal ? ligProps & 15 : 1;

  /// Components contributed when forming another ligature.
  int get ligNumCompsInLigation => multiplied && ligComp != 0 ? 0 : ligNumComps;

  /// Records the parent ligature of a mark.
  void setLigPropsForMark(int id, int component) =>
      ligProps = (id << 5) | (component & 15);

  /// Records a ligature and its component count.
  void setLigPropsForLigature(int id, int count) =>
      ligProps = (id << 5) | 0x10 | (count & 15);

  /// Clears substitution expansion and ligation state.
  void clearLigatedAndMultiplied() => glyphProps &= ~0x60;

  /// Whether a ligature has not subsequently expanded.
  bool get ligatedAndDidntMultiply => ligated && !multiplied;

  /// Whether this is a variation selector retained for fallback output.
  bool get isVariationSelector =>
      isUnicodeFormat && (unicodeProps & 0x400) != 0;

  /// Selects variation-selector fallback handling.
  void setVariationSelector(bool customize) {
    setGeneralCategory(
      customize ? GeneralCategory.format : GeneralCategory.nonspacingMark,
    );
    if (customize) unicodeProps |= 0x400;
  }

  /// Sets the variation-selector fallback flag.
  set isVariationSelector(bool value) => setVariationSelector(value);

  /// The metric fallback selected for an unmapped space.
  int get unicodeSpaceFallbackType => isUnicodeSpace ? unicodeProps >> 8 : 0;

  /// The metric fallback selected for an unmapped space.
  int get spaceFallbackType => unicodeSpaceFallbackType;

  /// Selects the metric fallback for an unmapped space.
  set spaceFallbackType(int value) => unicodeSpaceFallbackType = value;

  /// Selects the metric fallback for an unmapped space.
  set unicodeSpaceFallbackType(int value) {
    if (isUnicodeSpace) unicodeProps = (value << 8) | (unicodeProps & 0xff);
  }

  /// Assigns a merged cluster and its glyph flags.
  void setCluster(int value, int flags) {
    if (cluster != value) mask = (mask & ~7) | (flags & 7);
    cluster = value;
  }
}
