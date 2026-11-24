import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'harfbuzz.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_normalize.dart';

/// The phase in which mark advances are cleared.
enum ZeroWidthMarks {
  /// Retains mark advances.
  none,

  /// Clears mark advances before positioning.
  byGdefEarly,

  /// Clears mark advances after positioning.
  byGdefLate,
}

/// The script's font-supported normalization policy.
enum NormalizationMode {
  /// Prefers the original characters and skips recomposition.
  none,

  /// Decomposes and recomposes supported diacritics.
  composedDiacritics,

  /// Decomposes supported characters before considering recomposition.
  composedDiacriticsNoShortCircuit,
}

/// Script-specific behavior within the common shaping pipeline.
class OtComplexShaper {
  /// Creates the default script behavior.
  const OtComplexShaper();

  /// The phase in which mark advances are cleared.
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.byGdefLate;

  /// Whether geometric mark attachment and legacy kerning are enabled.
  bool get fallbackPosition => true;

  /// The normalization policy for this script.
  NormalizationMode get normalizationPreference =>
      NormalizationMode.composedDiacritics;

  /// Required positioning script tag, or null for any tag.
  String? get gposTag => null;

  /// Adds script features before common features.
  void collectFeatures(OtMapBuilder builder) {}

  /// Overrides features after caller settings.
  void overrideFeatures(OtMapBuilder builder) {}

  /// Compiles script data after feature masks are allocated.
  void dataCreate(OtShapePlan plan) {}

  /// Transforms characters before normalization.
  void preprocessText(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) {}

  /// Returns a canonical decomposition supported by the script.
  (int, int)? decompose(OtNormalizeContext context, int ab) =>
      UnicodeProperties.decompose(ab);

  /// Returns a composition supported by the script.
  int? compose(OtNormalizeContext context, int a, int b) =>
      UnicodeProperties.compose(a, b);

  /// Assigns script feature masks after normalization.
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {}

  /// Adjusts a canonically ordered combining run.
  void reorderMarks(
    OtShapePlan plan,
    ShapingBuffer buffer,
    int start,
    int end,
  ) {}

  /// Finishes glyph processing after positioning and visual reordering.
  void postprocessGlyphs(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) {}
}

/// Returns the script shaper selected by script, direction and GSUB system.
String categorizeComplex(
  String? script,
  ShapingDirection direction,
  String gsubScript,
) {
  final fallback = gsubScript == 'DFLT' || gsubScript == 'latn';
  switch (script) {
    case 'Arab':
    case 'Syrc':
      return direction.isHorizontal &&
              (gsubScript != 'DFLT' || script == 'Arab')
          ? 'arabic'
          : 'default';
    case 'Adlm':
    case 'Chrs':
    case 'Rohg':
    case 'Mand':
    case 'Mani':
    case 'Mong':
    case 'Nkoo':
    case 'Ougr':
    case 'Phag':
    case 'Phlp':
    case 'Sogd':
      return fallback ? 'default' : 'arabic_joining';
    case 'Thai':
    case 'Laoo':
      return 'thai';
    case 'Hang':
      return 'hangul';
    case 'Hebr':
      return 'hebrew';
    case 'Beng':
    case 'Deva':
    case 'Gujr':
    case 'Guru':
    case 'Knda':
    case 'Mlym':
    case 'Orya':
    case 'Taml':
    case 'Telu':
      return fallback
          ? 'default'
          : gsubScript.endsWith('3')
          ? 'use'
          : 'indic';
    case 'Khmr':
      return 'khmer';
    case 'Mymr':
      return fallback || gsubScript == 'mymr' ? 'default' : 'myanmar';
    case 'Qaag':
      return 'myanmar_zawgyi';
    default:
      return !fallback && _useScripts.contains(script) ? 'use' : 'default';
  }
}

const _useScripts = <String>{
  'Tibt',
  'Mong',
  'Sinh',
  'Buhd',
  'Hano',
  'Tglg',
  'Tagb',
  'Limb',
  'Tale',
  'Bugi',
  'Khar',
  'Sylo',
  'Tfng',
  'Bali',
  'Nkoo',
  'Phag',
  'Cham',
  'Kali',
  'Lepc',
  'Rjng',
  'Saur',
  'Sund',
  'Egyp',
  'Java',
  'Kthi',
  'Mtei',
  'Lana',
  'Tavt',
  'Batk',
  'Brah',
  'Mand',
  'Cakm',
  'Plrd',
  'Shrd',
  'Takr',
  'Dupl',
  'Gran',
  'Khoj',
  'Sind',
  'Mahj',
  'Mani',
  'Modi',
  'Hmng',
  'Phlp',
  'Sidd',
  'Tirh',
  'Ahom',
  'Mult',
  'Adlm',
  'Bhks',
  'Marc',
  'Newa',
  'Gonm',
  'Soyo',
  'Zanb',
  'Dogr',
  'Gong',
  'Rohg',
  'Maka',
  'Medf',
  'Sogo',
  'Sogd',
  'Elym',
  'Nand',
  'Hmnp',
  'Wcho',
  'Chrs',
  'Diak',
  'Kits',
  'Yezi',
  'Cpmn',
  'Ougr',
  'Tnsa',
  'Toto',
  'Vith',
  'Kawi',
  'Nagm',
  'Gara',
  'Gukh',
  'Krai',
  'Onao',
  'Sunu',
  'Todr',
  'Tutg',
  'Berf',
  'Sidt',
  'Tayo',
  'Tols',
  'Jurc',
  'Pcun',
  'Seal',
};

/// Inserts a dotted-circle glyph in each broken syllable.
bool syllabicInsertDottedCircles(
  ShapingFont font,
  ShapingBuffer buffer,
  int brokenSyllableType,
  int dottedcircleCategory,
  int rephaCategory,
  int dottedCirclePosition,
) {
  if (buffer.flags & ShapingBuffer.flagDoNotInsertDottedCircle != 0 ||
      buffer.scratchFlags & 32 == 0) {
    return false;
  }
  final glyph = font.glyphOf(0x25cc);
  if (glyph == 0) return false;
  buffer.clearOutput();
  var lastSyllable = 0;
  while (buffer.idx < buffer.info.length) {
    final current = buffer.cur();
    final syllable = current.syllable;
    if (lastSyllable != syllable && syllable & 15 == brokenSyllableType) {
      lastSyllable = syllable;
      final circle =
          GlyphInfo(
              0,
              glyph: glyph,
              cluster: current.cluster,
              mask: current.mask,
            )
            ..complexCategory = dottedcircleCategory
            ..syllable = syllable;
      if (dottedCirclePosition != -1) circle.complexAux = dottedCirclePosition;
      if (rephaCategory != -1) {
        while (buffer.idx < buffer.info.length &&
            buffer.cur().syllable == lastSyllable &&
            buffer.cur().complexCategory == rephaCategory) {
          buffer.nextGlyph();
        }
      }
      buffer.outInfo.add(circle);
    } else {
      buffer.nextGlyph();
    }
  }
  buffer.swapBuffers();
  return true;
}

/// Clears substitution tracking between script feature stages.
bool clearSubstitutionFlags(
  OtShapePlan plan,
  ShapingFont font,
  ShapingBuffer buffer,
) {
  for (final info in buffer.info) {
    info.glyphProps &= ~0x10;
  }
  return false;
}
