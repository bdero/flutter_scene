import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_indic.dart';
import 'ot_shape_indic_table.dart';
import 'ot_shape_myanmar_machine.g.dart';

const _myanmarBasicFeatures = ['rphf', 'pref', 'blwf', 'pstf'];
const _myanmarOtherFeatures = ['pres', 'abvs', 'blws', 'psts'];
const _consonantFlagsMyanmar =
    (1 << myaSMExC) |
    (1 << myaSMExCS) |
    (1 << myaSMExRa) |
    (1 << myaSMExIV) |
    (1 << myaSMExGB) |
    (1 << myaSMExDOTTEDCIRCLE);

/// Shapes Myanmar syllables with kinzi, medial and vowel reordering.
final class ComplexShaperMyanmar extends OtComplexShaper {
  /// Creates the Myanmar syllable shaper.
  const ComplexShaperMyanmar();

  /// Schedules reordering and the ordered basic shaping features.
  @override
  void collectFeatures(OtMapBuilder builder) {
    builder.addGSUBPause(setupSyllablesMyanmar);
    builder.enableFeature('locl', ffGlobal | ffPerSyllable);
    builder.enableFeature('ccmp', ffGlobal | ffPerSyllable);
    builder.addGSUBPause(reorderMyanmar);
    for (final feature in _myanmarBasicFeatures) {
      builder.enableFeature(feature, ffGlobal | ffManualZwj | ffPerSyllable);
      builder.addGSUBPause(null);
    }
    builder.addGSUBPause(null);
    for (final feature in _myanmarOtherFeatures) {
      builder.enableFeature(feature, ffGlobal | ffManualZwj);
    }
  }

  /// Saves character categories before substitution.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {
    for (final info in buffer.info) {
      setMyanmarProperties(info);
    }
  }

  /// Clears mark advances before the font's positioning features.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.byGdefEarly;

  /// Leaves mark attachment to the font's positioning features.
  @override
  bool get fallbackPosition => false;

  /// Decomposes even when a composed glyph is available.
  @override
  NormalizationMode get normalizationPreference =>
      NormalizationMode.composedDiacriticsNoShortCircuit;
}

/// Preserves the font's interpretation of legacy Myanmar text.
final class ComplexShaperMyanmarZawgyi extends OtComplexShaper {
  /// Creates the legacy Myanmar shaper.
  const ComplexShaperMyanmarZawgyi();

  /// Preserves the original character sequence.
  @override
  NormalizationMode get normalizationPreference => NormalizationMode.none;

  /// Retains the font's mark advances.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.none;

  /// Leaves mark attachment to the font's positioning features.
  @override
  bool get fallbackPosition => false;
}

/// Assigns a character's Myanmar syllable category.
void setMyanmarProperties(GlyphInfo info) {
  info.complexCategory = indicGetCategories(info.codepoint) & 0xff;
}

/// Whether an unligated glyph can act as the syllable's base consonant.
bool isConsonantMyanmar(GlyphInfo info) =>
    isOneOf(info, _consonantFlagsMyanmar);

/// Identifies syllables and marks their interiors unsafe to break.
bool setupSyllablesMyanmar(
  OtShapePlan plan,
  ShapingFont font,
  ShapingBuffer buffer,
) {
  findSyllablesMyanmar(buffer);
  for (final (start, end) in buffer.syllableIterator()) {
    buffer.unsafeToBreak(start, end);
  }
  return false;
}

/// Positions kinzi, medials and vowels around the syllable's base.
void initialReorderingConsonantSyllableMyanmar(
  ShapingBuffer buffer,
  int start,
  int end,
) {
  final info = buffer.info;
  var base = end;
  var hasReph = false;
  var limit = start;
  if (start + 3 <= end &&
      info[start].complexCategory == myaSMExRa &&
      info[start + 1].complexCategory == myaSMExAs &&
      info[start + 2].complexCategory == myaSMExH) {
    limit += 3;
    base = start;
    hasReph = true;
  }
  if (!hasReph) base = limit;
  for (var i = limit; i < end; i++) {
    if (isConsonantMyanmar(info[i])) {
      base = i;
      break;
    }
  }

  var i = start;
  final endLoop = hasReph ? start + 3 : start;
  for (; i < endLoop; i++) {
    info[i].complexAux = posAfterMain;
  }
  for (; i < base; i++) {
    info[i].complexAux = posPreC;
  }
  if (i < end) {
    info[i].complexAux = posBaseC;
    i++;
  }
  var pos = posAfterMain;
  for (; i < end; i++) {
    final category = info[i].complexCategory;
    if (category == myaSMExMR) {
      info[i].complexAux = posPreC;
      continue;
    }
    if (category == myaSMExVPre) {
      info[i].complexAux = posPreM;
      continue;
    }
    if (category == myaSMExVS) {
      info[i].complexAux = info[i - 1].complexAux;
      continue;
    }
    if (pos == posAfterMain && category == myaSMExVBlw) {
      pos = posBelowC;
      info[i].complexAux = pos;
      continue;
    }
    if (pos == posBelowC && category == myaSMExA) {
      info[i].complexAux = posBeforeSub;
      continue;
    }
    if (pos == posBelowC && category == myaSMExVBlw) {
      info[i].complexAux = pos;
      continue;
    }
    if (pos == posBelowC && category != myaSMExA) {
      pos = posAfterSub;
      info[i].complexAux = pos;
      continue;
    }
    info[i].complexAux = pos;
  }

  buffer.sort(start, end, (a, b) => a.complexAux - b.complexAux);

  var firstLeftMatra = end;
  var lastLeftMatra = end;
  for (var i = start; i < end; i++) {
    if (info[i].complexAux == posPreM) {
      if (firstLeftMatra == end) firstLeftMatra = i;
      lastLeftMatra = i;
    }
  }
  if (firstLeftMatra < lastLeftMatra) {
    buffer.reverseRange(firstLeftMatra, lastLeftMatra + 1);
    var i = firstLeftMatra;
    for (var j = i; j <= lastLeftMatra; j++) {
      if (info[j].complexCategory == myaSMExVPre) {
        buffer.reverseRange(i, j + 1);
        i = j + 1;
      }
    }
  }
}

/// Reorders consonant syllables and repaired broken clusters.
void reorderSyllableMyanmar(ShapingBuffer buffer, int start, int end) {
  final syllableType = buffer.info[start].syllable & 0x0f;
  if (syllableType == myanmarBrokenCluster ||
      syllableType == myanmarConsonantSyllable) {
    initialReorderingConsonantSyllableMyanmar(buffer, start, end);
  }
}

/// Inserts missing bases and reorders each syllable.
bool reorderMyanmar(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer) {
  final inserted = syllabicInsertDottedCircles(
    font,
    buffer,
    myanmarBrokenCluster,
    myaSMExDOTTEDCIRCLE,
    -1,
    -1,
  );
  for (final (start, end) in buffer.syllableIterator()) {
    reorderSyllableMyanmar(buffer, start, end);
  }
  return inserted;
}
