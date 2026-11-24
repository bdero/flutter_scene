import 'dart:math' as math;

import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_arabic.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_normalize.dart';
import 'ot_shape_use_machine.g.dart';
import 'ot_shape_use_table.dart';
import 'ot_shape_vowels_constraints.dart';

const _useBasicFeatures = [
  'rkrf',
  'abvf',
  'blwf',
  'half',
  'pstf',
  'vatu',
  'cjct',
];
const _useTopographicalFeatures = ['isol', 'init', 'medi', 'fina'];
const _useOtherFeatures = ['abvs', 'blws', 'haln', 'pres', 'psts'];
const _joiningFormIsol = 0;
const _joiningFormInit = 1;
const _joiningFormMedi = 2;
const _joiningFormFina = 3;
const _joiningFormNone = 4;

final class _UseShapePlan {
  ComplexShaperArabic? arabicPlan;
  int rphfMask = 0;
}

/// Syllable shaping, repha movement and pre-base vowel reordering.
final class ComplexShaperUSE extends OtComplexShaper {
  final _plan = _UseShapePlan();

  /// Clears mark advances before positioning.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.byGdefEarly;

  /// Leaves attachment to font positioning.
  @override
  bool get fallbackPosition => false;

  /// Always considers decomposed character sequences.
  @override
  NormalizationMode get normalizationPreference =>
      NormalizationMode.composedDiacriticsNoShortCircuit;

  /// Schedules syllable processing, reordering and joining features.
  @override
  void collectFeatures(OtMapBuilder builder) {
    builder.addGSUBPause(setupSyllablesUse);
    for (final tag in ['locl', 'ccmp', 'nukt']) {
      builder.enableFeature(tag, ffGlobal | ffPerSyllable);
    }
    builder.enableFeature('akhn', ffGlobal | ffManualZwj | ffPerSyllable);
    builder.addGSUBPause(clearSubstitutionFlags);
    builder.addFeatureExt('rphf', ffManualZwj | ffPerSyllable, 1);
    builder.addGSUBPause(recordRphfUse);
    builder.addGSUBPause(clearSubstitutionFlags);
    builder.enableFeature('pref', ffGlobal | ffManualZwj | ffPerSyllable);
    builder.addGSUBPause(recordPrefUse);
    for (final tag in _useBasicFeatures) {
      builder.enableFeature(tag, ffGlobal | ffManualZwj | ffPerSyllable);
    }
    builder.addGSUBPause(reorderUse);
    builder.addGSUBPause(null);
    for (final tag in _useTopographicalFeatures) {
      builder.addFeatureExt(tag, 0, 1);
    }
    builder.addGSUBPause(null);
    for (final tag in _useOtherFeatures) {
      builder.enableFeature(tag, ffGlobal | ffManualZwj);
    }
  }

  /// Stores masks and optional cursive joining behavior.
  @override
  void dataCreate(OtShapePlan plan) {
    _plan.rphfMask = plan.otMap.getMask1('rphf');
    if (_joiningScripts.contains(plan.script)) {
      _plan.arabicPlan = ComplexShaperArabic()..dataCreate(plan);
    }
  }

  /// Saves character categories and cursive joining masks.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {
    _plan.arabicPlan?.setupMasks(plan, buffer, font);
    for (final info in buffer.info) {
      info.complexCategory = useGetCategory(info.codepoint);
    }
  }

  /// Limits repha substitution to the start of each syllable.
  void setupRphfMask(ShapingBuffer buffer) {
    if (_plan.rphfMask == 0) return;
    for (final (start, end) in buffer.syllableIterator()) {
      final limit = buffer.info[start].complexCategory == useSMExR
          ? 1
          : math.min(3, end - start);
      for (var i = start; i < start + limit; i++) {
        buffer.info[i].mask |= _plan.rphfMask;
      }
    }
  }

  /// Assigns joining forms to adjacent orthographic syllables.
  void setupTopographicalMasks(OtShapePlan plan, ShapingBuffer buffer) {
    if (_plan.arabicPlan != null) return;
    final masks = [
      for (final tag in _useTopographicalFeatures) plan.otMap.getMask1(tag),
    ];
    var allMasks = 0;
    for (var i = 0; i < masks.length; i++) {
      if (masks[i] == plan.otMap.globalMask) masks[i] = 0;
      allMasks |= masks[i];
    }
    if (allMasks == 0) return;
    final otherMasks = ~allMasks;
    var lastStart = 0, lastForm = _joiningFormNone;
    final info = buffer.info;
    for (final (start, end) in buffer.syllableIterator()) {
      final type = info[start].syllable & 15;
      if (type == useHieroglyphCluster || type == useNonCluster) {
        lastForm = _joiningFormNone;
      } else {
        final join =
            lastForm == _joiningFormFina || lastForm == _joiningFormIsol;
        if (join) {
          lastForm = lastForm == _joiningFormFina
              ? _joiningFormMedi
              : _joiningFormInit;
          for (var i = lastStart; i < start; i++) {
            info[i].mask = (info[i].mask & otherMasks) | masks[lastForm];
          }
        }
        lastForm = join ? _joiningFormFina : _joiningFormIsol;
        for (var i = start; i < end; i++) {
          info[i].mask = (info[i].mask & otherMasks) | masks[lastForm];
        }
      }
      lastStart = start;
    }
  }

  /// Identifies syllables before substitutions and assigns feature masks.
  bool setupSyllablesUse(
    OtShapePlan plan,
    ShapingFont font,
    ShapingBuffer buffer,
  ) {
    findSyllablesUse(buffer);
    for (final (start, end) in buffer.syllableIterator()) {
      buffer.unsafeToBreak(start, end);
    }
    setupRphfMask(buffer);
    setupTopographicalMasks(plan, buffer);
    return false;
  }

  /// Recognizes a repha produced by substitution.
  bool recordRphfUse(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer) {
    if (_plan.rphfMask == 0) return false;
    final info = buffer.info;
    for (final (start, end) in buffer.syllableIterator()) {
      for (var i = start; i < end && info[i].mask & _plan.rphfMask != 0; i++) {
        if (info[i].substituted) {
          info[i].complexCategory = useSMExR;
          break;
        }
      }
    }
    return false;
  }

  /// Separates invalid vowel sequences before normalization.
  @override
  void preprocessText(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) => preprocessTextVowelConstraints(buffer);

  /// Prevents recomposition of split matras.
  @override
  int? compose(OtNormalizeContext context, int a, int b) {
    final category = UnicodeProperties.generalCategory(a);
    if (category == GeneralCategory.nonspacingMark ||
        category == GeneralCategory.spacingMark ||
        category == GeneralCategory.enclosingMark) {
      return null;
    }
    return UnicodeProperties.compose(a, b);
  }
}

const _joiningScripts = {
  'Adlm',
  'Arab',
  'Chrs',
  'Rohg',
  'Mand',
  'Mani',
  'Mong',
  'Nkoo',
  'Ougr',
  'Phag',
  'Phlp',
  'Sogd',
  'Syrc',
};

/// Recognizes a pre-base form produced by substitution.
bool recordPrefUse(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer) {
  for (final (start, end) in buffer.syllableIterator()) {
    for (var i = start; i < end; i++) {
      if (buffer.info[i].substituted) {
        buffer.info[i].complexCategory = useSMExVPre;
        break;
      }
    }
  }
  return false;
}

/// Whether a virama still participates in reordering.
bool isHalantUse(GlyphInfo info) =>
    (info.complexCategory == useSMExH ||
        info.complexCategory == useSMExHVM ||
        info.complexCategory == useSMExIS) &&
    !info.ligated;

const _postBaseCategories = {
  useSMExFAbv,
  useSMExFBlw,
  useSMExFPst,
  useSMExFMAbv,
  useSMExFMBlw,
  useSMExFMPst,
  useSMExMAbv,
  useSMExMBlw,
  useSMExMPst,
  useSMExMPre,
  useSMExVAbv,
  useSMExVBlw,
  useSMExVPst,
  useSMExVPre,
  useSMExVMAbv,
  useSMExVMBlw,
  useSMExVMPst,
  useSMExVMPre,
};

/// Moves repha and pre-base vowels within one syllable.
void reorderSyllableUse(ShapingBuffer buffer, int start, int end) {
  final type = buffer.info[start].syllable & 15;
  if (type != useViramaTerminatedCluster &&
      type != useSakotTerminatedCluster &&
      type != useStandardCluster &&
      type != useSymbolCluster &&
      type != useBrokenCluster) {
    return;
  }
  final info = buffer.info;
  if (info[start].complexCategory == useSMExR && end - start > 1) {
    for (var i = start + 1; i < end; i++) {
      final postBase =
          _postBaseCategories.contains(info[i].complexCategory) ||
          isHalantUse(info[i]);
      if (postBase || i == end - 1) {
        if (postBase) i--;
        buffer.mergeClusters(start, i + 1);
        final repha = info[start];
        for (var j = start; j < i; j++) {
          info[j] = info[j + 1];
        }
        info[i] = repha;
        break;
      }
    }
  }
  var j = start;
  for (var i = start; i < end; i++) {
    final category = info[i].complexCategory;
    if (isHalantUse(info[i])) {
      j = i + 1;
    } else if ((category == useSMExVPre || category == useSMExVMPre) &&
        info[i].ligComp == 0 &&
        j < i) {
      buffer.mergeClusters(j, i + 1);
      final vowel = info[i];
      for (var k = i; k > j; k--) {
        info[k] = info[k - 1];
      }
      info[j] = vowel;
    }
  }
}

/// Supplies missing bases and reorders each syllable.
bool reorderUse(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer) {
  final inserted = syllabicInsertDottedCircles(
    font,
    buffer,
    useBrokenCluster,
    useSMExB,
    useSMExR,
    -1,
  );
  for (final (start, end) in buffer.syllableIterator()) {
    reorderSyllableUse(buffer, start, end);
  }
  return inserted;
}
