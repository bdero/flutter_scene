import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_indic_table.dart';
import 'ot_shape_khmer_machine.g.dart';
import 'ot_shape_normalize.dart';
import 'unicode.dart';

const _khmerPref = 0;
const _khmerBlwf = 1;
const _khmerAbvf = 2;
const _khmerPstf = 3;
const _khmerCfar = 4;
const _khmerBasicFeatures = 5;
const _khmerFeatures = [
  'pref',
  'blwf',
  'abvf',
  'pstf',
  'cfar',
  'pres',
  'abvs',
  'blws',
  'psts',
];
const _manualJoiners = ffManualZwnj | ffManualZwj;

/// Feature masks for Khmer consonant and vowel reordering.
final class KhmerShapePlan {
  /// Reads masks allocated for the basic shaping features.
  KhmerShapePlan(OtMap map)
    : maskArray = [
        for (var i = 0; i < _khmerFeatures.length; i++)
          i < _khmerBasicFeatures ? map.getMask1(_khmerFeatures[i]) : 0,
      ];

  /// Masks indexed by basic shaping feature.
  final List<int> maskArray;

  /// Moves coeng-ro and left vowels before the base consonant.
  void reorderConsonantSyllable(ShapingBuffer buffer, int start, int end) {
    final info = buffer.info;
    final mask =
        maskArray[_khmerBlwf] | maskArray[_khmerAbvf] | maskArray[_khmerPstf];
    for (var i = start + 1; i < end; i++) {
      info[i].mask |= mask;
    }

    var numCoengs = 0;
    for (var i = start + 1; i < end; i++) {
      if (info[i].complexCategory == khmSMExH &&
          numCoengs <= 2 &&
          i + 1 < end) {
        numCoengs++;
        if (info[i + 1].complexCategory == khmSMExRa) {
          info[i].mask |= maskArray[_khmerPref];
          info[i + 1].mask |= maskArray[_khmerPref];

          buffer.mergeClusters(start, i + 2);
          final coeng = info[i], ro = info[i + 1];
          for (var j = i - 1; j >= start; j--) {
            info[j + 2] = info[j];
          }
          info[start] = coeng;
          info[start + 1] = ro;

          // Following glyphs distinguish the subscript order.
          if (maskArray[_khmerCfar] != 0) {
            for (var j = i + 2; j < end; j++) {
              info[j].mask |= maskArray[_khmerCfar];
            }
          }
          numCoengs = 2;
        }
      } else if (info[i].complexCategory == khmSMExVPre) {
        buffer.mergeClusters(start, i + 1);
        final vowel = info[i];
        for (var j = i; j > start; j--) {
          info[j] = info[j - 1];
        }
        info[start] = vowel;
      }
    }
  }
}

/// Shapes Khmer syllables with coeng and split-vowel reordering.
final class ComplexShaperKhmer extends OtComplexShaper {
  late KhmerShapePlan _plan;

  /// Schedules reordering before the syllable's basic shaping features.
  @override
  void collectFeatures(OtMapBuilder builder) {
    builder.addGSUBPause(setupSyllablesKhmer);
    builder.addGSUBPause(reorderKhmer);
    builder.enableFeature('locl', ffGlobal | ffPerSyllable);
    builder.enableFeature('ccmp', ffGlobal | ffPerSyllable);
    for (var i = 0; i < _khmerBasicFeatures; i++) {
      builder.addFeatureExt(
        _khmerFeatures[i],
        _manualJoiners | ffPerSyllable,
        1,
      );
    }
    builder.addGSUBPause(null);
    for (var i = _khmerBasicFeatures; i < _khmerFeatures.length; i++) {
      builder.enableFeature(_khmerFeatures[i], ffGlobal | _manualJoiners);
    }
  }

  /// Enables required contextual ligatures and disables optional ligatures.
  @override
  void overrideFeatures(OtMapBuilder builder) {
    builder.enableFeature('clig');
    builder.addFeatureExt('liga', ffGlobal, 0);
  }

  /// Stores the compiled basic-feature masks.
  @override
  void dataCreate(OtShapePlan plan) {
    _plan = KhmerShapePlan(plan.otMap);
  }

  /// Saves character categories before substitution.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {
    for (final info in buffer.info) {
      setKhmerProperties(info);
    }
  }

  /// Reorders consonant syllables and repaired broken clusters.
  void reorderSyllableKhmer(ShapingBuffer buffer, int start, int end) {
    final syllableType = buffer.info[start].syllable & 0x0f;
    if (syllableType == khmerBrokenCluster ||
        syllableType == khmerConsonantSyllable) {
      _plan.reorderConsonantSyllable(buffer, start, end);
    }
  }

  /// Inserts missing bases and reorders each syllable.
  bool reorderKhmer(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer) {
    final inserted = syllabicInsertDottedCircles(
      font,
      buffer,
      khmerBrokenCluster,
      khmSMExDOTTEDCIRCLE,
      -1,
      -1,
    );
    for (final (start, end) in buffer.syllableIterator()) {
      reorderSyllableKhmer(buffer, start, end);
    }
    return inserted;
  }

  /// Splits vowel signs whose left component has no canonical decomposition.
  @override
  (int, int)? decompose(OtNormalizeContext context, int ab) {
    switch (ab) {
      case 0x17be:
      case 0x17bf:
      case 0x17c0:
      case 0x17c4:
      case 0x17c5:
        return (0x17c1, ab);
      default:
        return UnicodeProperties.decompose(ab);
    }
  }

  /// Prevents split vowels from recomposing.
  @override
  int? compose(OtNormalizeContext context, int a, int b) {
    if (isMarkCategory(UnicodeProperties.generalCategory(a))) return null;
    return UnicodeProperties.compose(a, b);
  }

  /// Retains the font's mark advances.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.none;

  /// Leaves mark attachment to the font's positioning features.
  @override
  bool get fallbackPosition => false;

  /// Decomposes even when a composed glyph is available.
  @override
  NormalizationMode get normalizationPreference =>
      NormalizationMode.composedDiacriticsNoShortCircuit;
}

/// Assigns a character's Khmer syllable category.
void setKhmerProperties(GlyphInfo info) {
  info.complexCategory = indicGetCategories(info.codepoint) & 0xff;
}

/// Identifies syllables and marks their interiors unsafe to break.
bool setupSyllablesKhmer(
  OtShapePlan plan,
  ShapingFont font,
  ShapingBuffer buffer,
) {
  findSyllablesKhmer(buffer);
  for (final (start, end) in buffer.syllableIterator()) {
    buffer.unsafeToBreak(start, end);
  }
  return false;
}
