import 'dart:math' as math;

import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'ot_layout.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_indic_machine.g.dart';
import 'ot_shape_indic_table.dart';
import 'ot_shape_normalize.dart';
import 'ot_shape_vowels_constraints.dart';
import 'unicode.dart';

/// Initial ordering position.
const posStart = 0;

/// Initial ra awaiting reph substitution.
const posRaToBecomeReph = 1;

/// Pre-base matra position.
const posPreM = 2;

/// Pre-base consonant position.
const posPreC = 3;

/// Base consonant position.
const posBaseC = 4;

/// Position after the main consonant.
const posAfterMain = 5;

/// Above-base consonant position.
const posAboveC = 6;

/// Position before subjoined consonants.
const posBeforeSub = 7;

/// Below-base consonant position.
const posBelowC = 8;

/// Position after subjoined consonants.
const posAfterSub = 9;

/// Position before post-base consonants.
const posBeforePost = 10;

/// Post-base consonant position.
const posPostC = 11;

/// Position after post-base consonants.
const posAfterPost = 12;

/// Syllable modifier and Vedic sign position.
const posSmvd = 13;

/// Final ordering position.
const posEnd = 14;

const _consonantFlags =
    1 << indSMExC |
    1 << indSMExCS |
    1 << indSMExRa |
    1 << indSMExCM |
    1 << indSMExV |
    1 << indSMExPLACEHOLDER |
    1 << indSMExDOTTEDCIRCLE;
const _joinerFlags = 1 << indSMExZWJ | 1 << indSMExZWNJ;

/// Whether an unligated glyph belongs to a category in [flags].
bool isOneOf(GlyphInfo info, int flags) =>
    !info.ligated &&
    info.complexCategory < 32 &&
    (1 << info.complexCategory) & flags != 0;

bool _isJoiner(GlyphInfo info) => isOneOf(info, _joinerFlags);
bool _isConsonant(GlyphInfo info) => isOneOf(info, _consonantFlags);
bool _isHalant(GlyphInfo info) => isOneOf(info, 1 << indSMExH);

/// Lookup probes for one Indic shaping feature.
final class IndicWouldSubstituteFeature {
  /// Collects the substitution lookups at [featureTag]'s stage.
  IndicWouldSubstituteFeature(OtMap map, String featureTag, this.zeroContext) {
    final stage = map.features[featureTag]?.stage[0];
    lookups = stage == null ? const [] : map.lookups[0][stage];
  }

  /// Lookup descriptors at the selected feature stage.
  late final List<OtMapLookup> lookups;

  /// Whether contextual lookups must have empty surrounding context.
  final bool zeroContext;
  final Map<(int, int, int), bool> _probes = {};

  /// Whether any selected lookup substitutes the supplied glyph sequence.
  bool wouldSubstitute(List<int> glyphs, ShapingFont font) {
    if (lookups.isEmpty) return false;
    final key = glyphs.length == 2 || glyphs.length == 3
        ? (glyphs[0], glyphs[1], glyphs.length == 3 ? glyphs[2] : -1)
        : null;
    if (key != null) {
      final cached = _probes[key];
      if (cached != null) return cached;
    }
    var result = false;
    for (var i = 0; i < lookups.length; i++) {
      if (otLayoutLookupWouldSubstitute(
        font,
        lookups[i].index,
        glyphs,
        zeroContext,
      )) {
        result = true;
        break;
      }
    }
    if (key != null) _probes[key] = result;
    return result;
  }
}

const _rephModeImplicit = 0;
const _rephModeExplicit = 1;
const _rephModeLogRepha = 2;
const _blwfModePreAndPost = 0;
const _blwfModePostOnly = 1;

final class _IndicConfig {
  const _IndicConfig(
    this.script,
    this.hasOldSpec,
    this.virama,
    this.rephPos,
    this.rephMode,
    this.blwfMode,
  );
  final String? script;
  final bool hasOldSpec;
  final int virama, rephPos, rephMode, blwfMode;
}

const _indicConfigs = [
  _IndicConfig(
    null,
    false,
    0,
    posBeforePost,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Deva',
    true,
    0x094d,
    posBeforePost,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Beng',
    true,
    0x09cd,
    posAfterSub,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Guru',
    true,
    0x0a4d,
    posBeforeSub,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Gujr',
    true,
    0x0acd,
    posBeforePost,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Orya',
    true,
    0x0b4d,
    posAfterMain,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Taml',
    true,
    0x0bcd,
    posAfterPost,
    _rephModeImplicit,
    _blwfModePreAndPost,
  ),
  _IndicConfig(
    'Telu',
    true,
    0x0c4d,
    posAfterPost,
    _rephModeExplicit,
    _blwfModePostOnly,
  ),
  _IndicConfig(
    'Knda',
    true,
    0x0ccd,
    posAfterPost,
    _rephModeImplicit,
    _blwfModePostOnly,
  ),
  _IndicConfig(
    'Mlym',
    true,
    0x0d4d,
    posAfterMain,
    _rephModeLogRepha,
    _blwfModePreAndPost,
  ),
];

const _indicFeatures = <(String, int)>[
  ('nukt', ffGlobalManualJoiners | ffPerSyllable),
  ('akhn', ffGlobalManualJoiners | ffPerSyllable),
  ('rphf', ffManualJoiners | ffPerSyllable),
  ('rkrf', ffGlobalManualJoiners | ffPerSyllable),
  ('pref', ffManualJoiners | ffPerSyllable),
  ('blwf', ffManualJoiners | ffPerSyllable),
  ('abvf', ffManualJoiners | ffPerSyllable),
  ('half', ffManualJoiners | ffPerSyllable),
  ('pstf', ffManualJoiners | ffPerSyllable),
  ('vatu', ffGlobalManualJoiners | ffPerSyllable),
  ('cjct', ffGlobalManualJoiners | ffPerSyllable),
  ('init', ffManualJoiners | ffPerSyllable),
  ('pres', ffGlobalManualJoiners | ffPerSyllable),
  ('abvs', ffGlobalManualJoiners | ffPerSyllable),
  ('blws', ffGlobalManualJoiners | ffPerSyllable),
  ('psts', ffGlobalManualJoiners | ffPerSyllable),
  ('haln', ffGlobalManualJoiners | ffPerSyllable),
];
const _indicRphf = 2;
const _indicPref = 4;
const _indicBlwf = 5;
const _indicAbvf = 6;
const _indicHalf = 7;
const _indicPstf = 8;
const _indicInit = 11;
const _indicBasicFeatures = _indicInit;

/// Applies consonant forms, syllable ordering and split-matra placement.
final class ComplexShaperIndic extends OtComplexShaper {
  late _IndicShapePlan _plan;

  /// Retains the font's mark advances.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.none;

  /// Requires font-provided positioning.
  @override
  bool get fallbackPosition => false;

  /// Decomposes supported split matras before recomposition.
  @override
  NormalizationMode get normalizationPreference =>
      NormalizationMode.composedDiacriticsNoShortCircuit;

  /// Collects the ordered basic features and final presentation features.
  @override
  void collectFeatures(OtMapBuilder builder) {
    builder.addGSUBPause(_setupSyllablesIndic);
    builder.enableFeature('locl', ffGlobal | ffPerSyllable);
    builder.enableFeature('ccmp', ffGlobal | ffPerSyllable);
    builder.addGSUBPause(_initialReorderingIndic);
    for (var i = 0; i < _indicBasicFeatures; i++) {
      builder.addFeatureExt(_indicFeatures[i].$1, _indicFeatures[i].$2, 1);
      builder.addGSUBPause(null);
    }
    builder.addGSUBPause(_finalReorderingIndic);
    for (var i = _indicBasicFeatures; i < _indicFeatures.length; i++) {
      builder.addFeatureExt(_indicFeatures[i].$1, _indicFeatures[i].$2, 1);
    }
  }

  /// Disables discretionary Latin ligature behavior.
  @override
  void overrideFeatures(OtMapBuilder builder) {
    builder.addFeatureExt('liga', ffGlobal, 0);
    builder.addGSUBPause(null);
  }

  /// Builds feature probes and caches the script configuration.
  @override
  void dataCreate(OtShapePlan plan) => _plan = _IndicShapePlan(plan);

  /// Inserts dotted circles into disallowed vowel sequences.
  @override
  void preprocessText(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) => preprocessTextVowelConstraints(buffer);

  /// Saves categories for syllable recognition and later mask assignment.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {
    for (final info in buffer.info) {
      final category = indicGetCategories(info.codepoint);
      info.complexCategory = category & 0xff;
      info.complexAux = category >> 8;
    }
  }

  /// Retains the script's atomic letters during canonical decomposition.
  @override
  (int, int)? decompose(OtNormalizeContext context, int ab) => switch (ab) {
    0x0931 || 0x09dc || 0x09dd || 0x0b94 => null,
    _ => UnicodeProperties.decompose(ab),
  };

  /// Keeps split matras decomposed and composes the Bengali ya exception.
  @override
  int? compose(OtNormalizeContext context, int a, int b) {
    if (isMarkCategory(UnicodeProperties.generalCategory(a))) return null;
    if (a == 0x09af && b == 0x09bc) return 0x09df;
    return UnicodeProperties.compose(a, b);
  }

  bool _initialReorderingIndic(
    OtShapePlan plan,
    ShapingFont font,
    ShapingBuffer buffer,
  ) {
    _plan.updateConsonantPositionsIndic(font, buffer);
    final ret = syllabicInsertDottedCircles(
      font,
      buffer,
      indicBrokenCluster,
      indSMExDOTTEDCIRCLE,
      indSMExRepha,
      posEnd,
    );
    for (var start = 0; start < buffer.info.length;) {
      final end = _indicSyllableEnd(buffer.info, start);
      _plan.initialReorderingSyllableIndic(font, buffer, start, end);
      start = end;
    }
    return ret;
  }

  bool _finalReorderingIndic(
    OtShapePlan plan,
    ShapingFont font,
    ShapingBuffer buffer,
  ) {
    for (var start = 0; start < buffer.info.length;) {
      final end = _indicSyllableEnd(buffer.info, start);
      _plan.finalReorderingSyllableIndic(buffer, start, end);
      start = end;
    }
    return false;
  }
}

bool _setupSyllablesIndic(
  OtShapePlan plan,
  ShapingFont font,
  ShapingBuffer buffer,
) {
  findSyllablesIndic(buffer);
  for (var start = 0; start < buffer.info.length;) {
    final end = _indicSyllableEnd(buffer.info, start);
    buffer.unsafeToBreak(start, end);
    start = end;
  }
  return false;
}

int _indicSyllableEnd(List<GlyphInfo> info, int start) {
  final limit = math.min(start + 64, info.length);
  final syllable = info[start].syllable;
  var end = start + 1;
  while (end < limit && info[end].syllable == syllable) {
    end++;
  }
  return end;
}

final class _IndicShapePlan {
  _IndicShapePlan(OtShapePlan plan) {
    config = _indicConfigs.first;
    for (final candidate in _indicConfigs.skip(1)) {
      if (plan.script == candidate.script) {
        config = candidate;
        break;
      }
    }
    isOldSpec =
        config.hasOldSpec && !plan.otMap.tables[0].chosenScript.endsWith('2');
    final zeroContext = !isOldSpec && plan.script != 'Mlym';
    rphf = IndicWouldSubstituteFeature(plan.otMap, 'rphf', zeroContext);
    pref = IndicWouldSubstituteFeature(plan.otMap, 'pref', zeroContext);
    blwf = IndicWouldSubstituteFeature(plan.otMap, 'blwf', zeroContext);
    pstf = IndicWouldSubstituteFeature(plan.otMap, 'pstf', zeroContext);
    vatu = IndicWouldSubstituteFeature(plan.otMap, 'vatu', zeroContext);
    maskArray = [
      for (final (tag, flags) in _indicFeatures)
        flags & ffGlobal != 0 ? 0 : plan.otMap.getMask1(tag),
    ];
  }

  late final IndicWouldSubstituteFeature blwf, pstf, vatu, rphf, pref;
  late final List<int> maskArray;
  late _IndicConfig config;
  late final bool isOldSpec;
  int viramaGlyph = -1;
  final Map<int, int> _consonantPositions = {};

  int loadViramaGlyph(ShapingFont font) {
    if (viramaGlyph == -1) {
      viramaGlyph = config.virama == 0 ? 0 : font.glyphOf(config.virama);
    }
    return viramaGlyph;
  }

  int consonantPositionFromFace(int consonant, int virama, ShapingFont font) {
    final cached = _consonantPositions[consonant];
    if (cached != null) return cached;
    final position = _consonantPositionFromFace(consonant, virama, font);
    _consonantPositions[consonant] = position;
    return position;
  }

  int _consonantPositionFromFace(int consonant, int virama, ShapingFont font) {
    final before = [virama, consonant], after = [consonant, virama];
    if (blwf.wouldSubstitute(before, font) ||
        blwf.wouldSubstitute(after, font) ||
        vatu.wouldSubstitute(before, font) ||
        vatu.wouldSubstitute(after, font)) {
      return posBelowC;
    }
    if (pstf.wouldSubstitute(before, font) ||
        pstf.wouldSubstitute(after, font) ||
        pref.wouldSubstitute(before, font) ||
        pref.wouldSubstitute(after, font)) {
      return posPostC;
    }
    return posBaseC;
  }

  void updateConsonantPositionsIndic(ShapingFont font, ShapingBuffer buffer) {
    final virama = loadViramaGlyph(font);
    if (virama == 0) return;
    for (final info in buffer.info) {
      if (info.complexAux == posBaseC) {
        info.complexAux = consonantPositionFromFace(info.glyph, virama, font);
      }
    }
  }

  void initialReorderingSyllableIndic(
    ShapingFont font,
    ShapingBuffer buffer,
    int start,
    int end,
  ) {
    switch (buffer.info[start].syllable & 0x0f) {
      case indicVowelSyllable:
      case indicConsonantSyllable:
        initialReorderingConsonantSyllable(font, buffer, start, end);
      case indicBrokenCluster:
      case indicStandaloneCluster:
        initialReorderingStandaloneCluster(font, buffer, start, end);
    }
  }

  void initialReorderingStandaloneCluster(
    ShapingFont font,
    ShapingBuffer buffer,
    int start,
    int end,
  ) => initialReorderingConsonantSyllable(font, buffer, start, end);

  void initialReorderingConsonantSyllable(
    ShapingFont font,
    ShapingBuffer buffer,
    int start,
    int end,
  ) {
    final info = buffer.info;
    if (buffer.script == 'Knda' &&
        start + 3 <= end &&
        isOneOf(info[start], 1 << indSMExRa) &&
        isOneOf(info[start + 1], 1 << indSMExH) &&
        isOneOf(info[start + 2], 1 << indSMExZWJ)) {
      buffer.mergeClusters(start + 1, start + 3);
      final t = info[start + 1];
      info[start + 1] = info[start + 2];
      info[start + 2] = t;
    }

    var base = end;
    var hasReph = false;
    var limit = start;
    if (maskArray[_indicRphf] != 0 &&
        start + 3 <= end &&
        ((config.rephMode == _rephModeImplicit &&
                !_isJoiner(info[start + 2])) ||
            (config.rephMode == _rephModeExplicit &&
                info[start + 2].complexCategory == indSMExZWJ))) {
      final glyphs = [info[start].glyph, info[start + 1].glyph];
      if (rphf.wouldSubstitute(glyphs, font) ||
          (config.rephMode == _rephModeExplicit &&
              rphf.wouldSubstitute([...glyphs, info[start + 2].glyph], font))) {
        limit += 2;
        while (limit < end && _isJoiner(info[limit])) {
          limit++;
        }
        base = start;
        hasReph = true;
      }
    } else if (config.rephMode == _rephModeLogRepha &&
        info[start].complexCategory == indSMExRepha) {
      limit++;
      while (limit < end && _isJoiner(info[limit])) {
        limit++;
      }
      base = start;
      hasReph = true;
    }
    var i = end;
    var seenBelow = false;
    do {
      i--;
      if (_isConsonant(info[i])) {
        if (info[i].complexAux != posBelowC &&
            (info[i].complexAux != posPostC || seenBelow)) {
          base = i;
          break;
        }
        if (info[i].complexAux == posBelowC) seenBelow = true;
        base = i;
      } else if (start < i &&
          info[i].complexCategory == indSMExZWJ &&
          info[i - 1].complexCategory == indSMExH) {
        break;
      }
    } while (i > limit);
    if (hasReph && base == start && limit - base <= 2) hasReph = false;

    for (var i = start; i < base; i++) {
      info[i].complexAux = math.min(posPreC, info[i].complexAux);
    }
    if (base < end) info[base].complexAux = posBaseC;
    if (hasReph) info[start].complexAux = posRaToBecomeReph;

    if (isOldSpec) {
      final disallowDoubleHalants = buffer.script == 'Knda';
      for (var i = base + 1; i < end; i++) {
        if (info[i].complexCategory != indSMExH) continue;
        var j = end - 1;
        for (; j > i; j--) {
          if (_isConsonant(info[j]) ||
              (disallowDoubleHalants && info[j].complexCategory == indSMExH)) {
            break;
          }
        }
        if (info[j].complexCategory != indSMExH && j > i) {
          _moveForward(info, i, j);
        }
        break;
      }
    }

    var lastPos = posStart;
    for (var i = start; i < end; i++) {
      final category = info[i].complexCategory;
      if (category < 32 &&
          (1 << category) &
                  (_joinerFlags |
                      1 << indSMExN |
                      1 << indSMExRS |
                      1 << indSMExCM |
                      1 << indSMExH) !=
              0) {
        info[i].complexAux = lastPos;
        if (category == indSMExH && info[i].complexAux == posPreM) {
          for (var j = i; j > start; j--) {
            if (info[j - 1].complexAux != posPreM) {
              info[i].complexAux = info[j - 1].complexAux;
              break;
            }
          }
        }
      } else if (info[i].complexAux != posSmvd) {
        if (category == indSMExMPst &&
            i > start &&
            info[i - 1].complexCategory == indSMExSM) {
          info[i - 1].complexAux = info[i].complexAux;
        }
        lastPos = info[i].complexAux;
      }
    }

    var last = base;
    for (var i = base + 1; i < end; i++) {
      if (_isConsonant(info[i])) {
        for (var j = last + 1; j < i; j++) {
          if (info[j].complexAux < posSmvd) {
            info[j].complexAux = info[i].complexAux;
          }
        }
        last = i;
      } else if (info[i].complexCategory == indSMExM ||
          info[i].complexCategory == indSMExMPst) {
        last = i;
      }
    }

    final syllable = info[start].syllable;
    for (var i = start; i < end; i++) {
      info[i].syllable = (i - start) & 0xff;
    }
    // Retain source order for equal positions.
    final ordered = info.sublist(start, end);
    ordered.sort((a, b) {
      final order = a.complexAux.compareTo(b.complexAux);
      return order != 0 ? order : a.syllable.compareTo(b.syllable);
    });
    info.setRange(start, end, ordered);

    var firstLeftMatra = end, lastLeftMatra = end;
    base = end;
    for (var i = start; i < end; i++) {
      if (info[i].complexAux == posBaseC) {
        base = i;
        break;
      } else if (info[i].complexAux == posPreM) {
        if (firstLeftMatra == end) firstLeftMatra = i;
        lastLeftMatra = i;
      }
    }
    if (firstLeftMatra < lastLeftMatra) {
      buffer.reverseRange(firstLeftMatra, lastLeftMatra + 1);
      var i = firstLeftMatra;
      for (var j = i; j <= lastLeftMatra; j++) {
        if (info[j].complexCategory == indSMExM ||
            info[j].complexCategory == indSMExMPst) {
          buffer.reverseRange(i, j + 1);
          i = j + 1;
        }
      }
    }
    if (isOldSpec || end - start > 127) {
      buffer.mergeClusters(base, end);
    } else {
      for (var i = base; i < end; i++) {
        if (info[i].syllable == 255) continue;
        var ma = i, mi = i;
        var j = start + info[i].syllable;
        while (j != i) {
          mi = math.min(mi, j);
          ma = math.max(ma, j);
          final next = start + info[j].syllable;
          info[j].syllable = 255;
          j = next;
        }
        buffer.mergeClusters(math.max(base, mi), ma + 1);
      }
    }
    for (var i = start; i < end; i++) {
      info[i].syllable = syllable;
    }

    for (
      var i = start;
      i < end && info[i].complexAux == posRaToBecomeReph;
      i++
    ) {
      info[i].mask |= maskArray[_indicRphf];
    }
    var mask = maskArray[_indicHalf];
    if (!isOldSpec && config.blwfMode == _blwfModePreAndPost) {
      mask |= maskArray[_indicBlwf];
    }
    for (var i = start; i < base; i++) {
      info[i].mask |= mask;
    }
    mask =
        maskArray[_indicBlwf] | maskArray[_indicAbvf] | maskArray[_indicPstf];
    for (var i = base + 1; i < end; i++) {
      info[i].mask |= mask;
    }

    if (isOldSpec && buffer.script == 'Deva') {
      for (var i = start; i + 1 < base; i++) {
        if (info[i].complexCategory == indSMExRa &&
            info[i + 1].complexCategory == indSMExH &&
            (i + 2 == base || info[i + 2].complexCategory != indSMExZWJ)) {
          info[i].mask |= maskArray[_indicBlwf];
          info[i + 1].mask |= maskArray[_indicBlwf];
        }
      }
    }
    if (maskArray[_indicPref] != 0 && base + 2 < end) {
      for (var i = base + 1; i + 1 < end; i++) {
        if (pref.wouldSubstitute([info[i].glyph, info[i + 1].glyph], font)) {
          info[i].mask |= maskArray[_indicPref];
          info[i + 1].mask |= maskArray[_indicPref];
          break;
        }
      }
    }
    for (var i = start + 1; i < end; i++) {
      if (!_isJoiner(info[i])) continue;
      final nonJoiner = info[i].complexCategory == indSMExZWNJ;
      var j = i;
      do {
        j--;
        if (nonJoiner) info[j].mask &= ~maskArray[_indicHalf];
      } while (j > start && !_isConsonant(info[j]));
    }
  }

  void finalReorderingSyllableIndic(ShapingBuffer buffer, int start, int end) {
    final info = buffer.info;
    if (viramaGlyph != 0) {
      for (var i = start; i < end; i++) {
        if (info[i].glyph == viramaGlyph &&
            info[i].ligated &&
            info[i].multiplied) {
          info[i].complexCategory = indSMExH;
          info[i].clearLigatedAndMultiplied();
        }
      }
    }

    var tryPref = maskArray[_indicPref] != 0;
    var base = start;
    for (; base < end; base++) {
      if (info[base].complexAux < posBaseC) continue;
      if (tryPref && base + 1 < end) {
        for (var i = base + 1; i < end; i++) {
          if (info[i].mask & maskArray[_indicPref] == 0) continue;
          if (!(info[i].substituted && info[i].ligatedAndDidntMultiply)) {
            base = i;
            while (base < end && _isHalant(info[base])) {
              base++;
            }
            if (base < end) info[base].complexAux = posBaseC;
            tryPref = false;
          }
          break;
        }
        if (base == end) break;
      }
      if (buffer.script == 'Mlym') {
        for (var i = base + 1; i < end; i++) {
          while (i < end && _isJoiner(info[i])) {
            i++;
          }
          if (i == end || !_isHalant(info[i])) break;
          i++;
          while (i < end && _isJoiner(info[i])) {
            i++;
          }
          if (i < end &&
              _isConsonant(info[i]) &&
              info[i].complexAux == posBelowC) {
            base = i;
            info[base].complexAux = posBaseC;
          }
        }
      }
      if (start < base && info[base].complexAux > posBaseC) base--;
      break;
    }
    if (base == end &&
        start < base &&
        isOneOf(info[base - 1], 1 << indSMExZWJ)) {
      base--;
    }
    if (base < end) {
      while (start < base &&
          isOneOf(info[base], 1 << indSMExN | 1 << indSMExH)) {
        base--;
      }
    }

    if (start + 1 < end && start < base) {
      var newPos = base == end ? base - 2 : base - 1;
      if (buffer.script != 'Mlym' && buffer.script != 'Taml') {
        while (true) {
          while (newPos > start &&
              !isOneOf(
                info[newPos],
                1 << indSMExM | 1 << indSMExMPst | 1 << indSMExH,
              )) {
            newPos--;
          }
          if (_isHalant(info[newPos]) && info[newPos].complexAux != posPreM) {
            if (newPos + 1 < end &&
                info[newPos + 1].complexCategory == indSMExZWJ &&
                newPos > start) {
              newPos--;
              continue;
            }
          } else {
            newPos = start;
          }
          break;
        }
      }
      if (start < newPos && info[newPos].complexAux != posPreM) {
        for (var i = newPos; i > start; i--) {
          if (info[i - 1].complexAux != posPreM) continue;
          final oldPos = i - 1;
          if (oldPos < base && base <= newPos) base--;
          _moveForward(info, oldPos, newPos);
          // Merge after moving so the matra retains its final attachment.
          buffer.mergeClusters(newPos, math.min(end, base + 1));
          newPos--;
        }
      } else {
        for (var i = start; i < base; i++) {
          if (info[i].complexAux == posPreM) {
            buffer.mergeClusters(i, math.min(end, base + 1));
            break;
          }
        }
      }
    }

    if (start + 1 < end &&
        info[start].complexAux == posRaToBecomeReph &&
        (info[start].complexCategory == indSMExRepha) !=
            info[start].ligatedAndDidntMultiply) {
      final newRephPos = _rephPosition(info, start, end, base);
      buffer.mergeClusters(start, newRephPos + 1);
      _moveForward(info, start, newRephPos);
      if (start < base && base <= newRephPos) base--;
    }

    if (tryPref && base + 1 < end) {
      for (var i = base + 1; i < end; i++) {
        if (info[i].mask & maskArray[_indicPref] == 0) continue;
        if (info[i].ligatedAndDidntMultiply) {
          var newPos = base;
          if (buffer.script != 'Mlym' && buffer.script != 'Taml') {
            while (newPos > start &&
                !isOneOf(
                  info[newPos - 1],
                  1 << indSMExM | 1 << indSMExMPst | 1 << indSMExH,
                )) {
              newPos--;
            }
          }
          if (newPos > start &&
              _isHalant(info[newPos - 1]) &&
              newPos < end &&
              _isJoiner(info[newPos])) {
            newPos++;
          }
          buffer.mergeClusters(newPos, i + 1);
          final tmp = info[i];
          for (var j = i; j > newPos; j--) {
            info[j] = info[j - 1];
          }
          info[newPos] = tmp;
        }
        break;
      }
    }

    if (info[start].complexAux == posPreM) {
      if (start == 0 || !_wordCategory(info[start - 1].generalCategory)) {
        info[start].mask |= maskArray[_indicInit];
      } else {
        buffer.unsafeToBreak(start - 1, start + 1);
      }
    }
  }

  int _rephPosition(List<GlyphInfo> info, int start, int end, int base) {
    int afterHalant() {
      var position = start + 1;
      while (position < base && !_isHalant(info[position])) {
        position++;
      }
      if (position < base && _isHalant(info[position])) {
        if (position + 1 < base && _isJoiner(info[position + 1])) position++;
        return position;
      }
      return -1;
    }

    if (config.rephPos != posAfterPost) {
      final halant = afterHalant();
      if (halant >= 0) return halant;
      if (config.rephPos == posAfterMain) {
        var position = base;
        while (position + 1 < end &&
            info[position + 1].complexAux <= posAfterMain) {
          position++;
        }
        if (position < end) return position;
      }
      if (config.rephPos == posAfterSub) {
        var position = base;
        while (position + 1 < end &&
            (1 << info[position + 1].complexAux) &
                    (1 << posPostC | 1 << posAfterPost | 1 << posSmvd) ==
                0) {
          position++;
        }
        if (position < end) return position;
      }
    }
    final halant = afterHalant();
    if (halant >= 0) return halant;
    var position = end - 1;
    while (position > start && info[position].complexAux == posSmvd) {
      position--;
    }
    if (_isHalant(info[position])) {
      for (var i = base + 1; i < position; i++) {
        if (info[i].complexCategory == indSMExM ||
            info[i].complexCategory == indSMExMPst) {
          position--;
        }
      }
    }
    return position;
  }
}

void _moveForward(List<GlyphInfo> info, int start, int end) {
  final glyph = info[start];
  for (var i = start; i < end; i++) {
    info[i] = info[i + 1];
  }
  info[end] = glyph;
}

bool _wordCategory(GeneralCategory category) =>
    category == GeneralCategory.unassigned ||
    category == GeneralCategory.privateUse ||
    category == GeneralCategory.surrogate ||
    isLetterCategory(category) ||
    isMarkCategory(category);
