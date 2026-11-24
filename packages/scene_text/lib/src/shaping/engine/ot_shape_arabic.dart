import 'dart:math' as math;
import 'dart:typed_data';

import '../../font/font_data.dart';
import '../../opentype/gsub.dart';
import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'harfbuzz.dart';
import 'ot_layout.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';

part 'ot_shape_arabic_table.dart';
part 'ot_shape_arabic_fallback.dart';
part 'ot_shape_arabic_win1256.dart';

const _flagArabicHasStch = 0x01000000;
const _joiningTypeU = 0;
const _joiningTypeL = 1;
const _joiningTypeR = 2;
const _joiningTypeD = 3;
const _joiningGroupAlaph = 4;
const _joiningGroupDalathRish = 5;
const _joiningTypeT = 6;

int _getJoiningType(int u) {
  final group = UnicodeProperties.joiningGroup(u);
  if (group == JoiningGroup.alaph) return _joiningGroupAlaph;
  if (group == JoiningGroup.dalathRish) return _joiningGroupDalathRish;
  return switch (UnicodeProperties.joiningType(u)) {
    JoiningType.nonJoining => _joiningTypeU,
    JoiningType.leftJoining => _joiningTypeL,
    JoiningType.rightJoining => _joiningTypeR,
    JoiningType.dualJoining || JoiningType.joinCausing => _joiningTypeD,
    JoiningType.transparent => _joiningTypeT,
  };
}

bool _featureIsSyriac(String tag) => tag.endsWith('2') || tag.endsWith('3');

const _arabicFeatures = [
  'isol',
  'fina',
  'fin2',
  'fin3',
  'medi',
  'med2',
  'init',
];
const _arabIsol = 0;
const _arabFina = 1;
const _arabFin2 = 2;
const _arabFin3 = 3;
const _arabMedi = 4;
const _arabMed2 = 5;
const _arabInit = 6;
const _arabNone = 7;
const _arabStchFixed = 8;
const _arabStchRepeating = 9;

const _arabicStateTable = <List<(int, int, int)>>[
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabNone, _arabIsol, 1),
    (_arabNone, _arabIsol, 2),
    (_arabNone, _arabIsol, 1),
    (_arabNone, _arabIsol, 6),
  ],
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabNone, _arabIsol, 1),
    (_arabNone, _arabIsol, 2),
    (_arabNone, _arabFin2, 5),
    (_arabNone, _arabIsol, 6),
  ],
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabInit, _arabFina, 1),
    (_arabInit, _arabFina, 3),
    (_arabInit, _arabFina, 4),
    (_arabInit, _arabFina, 6),
  ],
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabMedi, _arabFina, 1),
    (_arabMedi, _arabFina, 3),
    (_arabMedi, _arabFina, 4),
    (_arabMedi, _arabFina, 6),
  ],
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabMed2, _arabIsol, 1),
    (_arabMed2, _arabIsol, 2),
    (_arabMed2, _arabFin2, 5),
    (_arabMed2, _arabIsol, 6),
  ],
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabIsol, _arabIsol, 1),
    (_arabIsol, _arabIsol, 2),
    (_arabIsol, _arabFin2, 5),
    (_arabIsol, _arabIsol, 6),
  ],
  [
    (_arabNone, _arabNone, 0),
    (_arabNone, _arabIsol, 2),
    (_arabNone, _arabIsol, 1),
    (_arabNone, _arabIsol, 2),
    (_arabNone, _arabFin3, 5),
    (_arabNone, _arabIsol, 6),
  ],
];

/// Joining, contextual forms and stretching for cursive scripts.
final class ComplexShaperArabic extends OtComplexShaper {
  _ArabicShapePlan? _plan;

  /// Zeros mark advances after positioning.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.byGdefLate;

  /// Enables geometric mark placement when GPOS is absent.
  @override
  bool get fallbackPosition => true;

  /// Collects contextual forms in their prescribed substitution order.
  @override
  void collectFeatures(OtMapBuilder builder) {
    builder.enableFeature('stch');
    builder.addGSUBPause(_recordStch);
    builder.enableFeature('ccmp', ffGlobal | ffManualZwj);
    builder.enableFeature('locl', ffGlobal | ffManualZwj);
    builder.addGSUBPause(null);
    for (final feature in _arabicFeatures) {
      final fallback = builder.script == 'Arab' && !_featureIsSyriac(feature);
      builder.addFeatureExt(
        feature,
        ffManualZwj | (fallback ? ffHasFallback : 0),
        1,
      );
      builder.addGSUBPause(null);
    }
    builder.enableFeature('rlig', ffGlobal | ffManualZwj | ffHasFallback);
    if (builder.script == 'Arab') builder.addGSUBPause(_arabicFallbackShape);
    builder.enableFeature('calt', ffGlobal | ffManualZwj);
    if (!builder.hasFeature('rclt')) builder.addGSUBPause(null);
    builder.enableFeature('liga', ffGlobal | ffManualZwj);
    builder.enableFeature('clig', ffGlobal | ffManualZwj);
    builder.enableFeature('mset', ffGlobal | ffManualZwj);
  }

  /// Stores feature masks and fallback requirements.
  @override
  void dataCreate(OtShapePlan plan) => _plan = _ArabicShapePlan(plan);

  /// Assigns contextual forms before substitution.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {
    _applyArabicJoining(buffer);
    if (plan.script == 'Mong') _mongolianVariationSelectors(buffer);
    for (final info in buffer.info) {
      info.mask |= _plan!.maskArray[info.complexAux];
    }
  }

  /// Expands repeating stretch components to span the preceding word.
  @override
  void postprocessGlyphs(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) {
    if (buffer.scratchFlags & _flagArabicHasStch == 0) return;
    final rtl = buffer.direction == ShapingDirection.rtl;
    if (!rtl) buffer.reverse();
    final sign = font.xScale < 0 ? -1 : 1;
    final originalCount = buffer.info.length;
    var extraGlyphsNeeded = 0;
    for (var step = 0; step < 2; step++) {
      final info = buffer.info;
      final pos = buffer.pos;
      var j = info.length;
      for (var i = originalCount; i != 0; i--) {
        if (!_isStch(info[i - 1].complexAux)) {
          if (step == 1) {
            --j;
            info[j] = info[i - 1].copy();
            pos[j] = pos[i - 1].copy();
          }
          continue;
        }
        var wTotal = 0, wFixed = 0, wRepeating = 0;
        var nFixed = 0, nRepeating = 0;
        final end = i;
        while (i != 0 && _isStch(info[i - 1].complexAux)) {
          --i;
          final width = font.glyphHAdvance(info[i].glyph);
          if (info[i].complexAux == _arabStchFixed) {
            wFixed = _saturatePosition(wFixed + width);
            nFixed++;
          } else {
            wRepeating = _saturatePosition(wRepeating + width);
            nRepeating++;
          }
        }
        final start = i;
        var context = i;
        while (context != 0 &&
            !_isStch(info[context - 1].complexAux) &&
            (info[context - 1].isDefaultIgnorable ||
                _isWord(info[context - 1].generalCategory))) {
          --context;
          wTotal = _saturatePosition(wTotal + pos[context].xAdvance);
        }
        i++;
        var nCopies = 0;
        final wRemainingSigned = sign * (wTotal - wFixed);
        final wRepeatingSigned = sign * wRepeating;
        var wRemaining = _saturatePosition(wTotal - wFixed);
        if (wRemainingSigned > wRepeatingSigned && wRepeatingSigned > 0) {
          nCopies = wRemainingSigned ~/ wRepeatingSigned - 1;
        }
        var extraRepeatOverlap = 0;
        final shortfall = wRemainingSigned - wRepeatingSigned * (nCopies + 1);
        if (shortfall > 0 && nRepeating > 0) {
          nCopies++;
          final excess = (nCopies + 1) * wRepeatingSigned - wRemainingSigned;
          if (excess > 0) {
            extraRepeatOverlap = _saturatePosition(
              excess ~/ (nCopies * nRepeating),
            );
            wRemaining = 0;
          }
        }
        const stchMaxGlyphs = 256;
        var maxCopies = 0;
        if (nRepeating > 0) {
          final baseGlyphs = nFixed + nRepeating;
          if (baseGlyphs < stchMaxGlyphs) {
            maxCopies = (stchMaxGlyphs - baseGlyphs) ~/ nRepeating;
          }
        }
        nCopies = math.min(nCopies, maxCopies);
        if (step == 0) {
          extraGlyphsNeeded += nCopies * nRepeating;
        } else {
          buffer.unsafeToBreak(context, end);
          var xOffset = wRemaining ~/ 2;
          for (var k = end; k > start; k--) {
            final sourceInfo = info[k - 1].copy();
            final sourcePos = pos[k - 1].copy()..xAdvance = 0;
            final width = font.glyphHAdvance(sourceInfo.glyph);
            final repeat =
                1 + (sourceInfo.complexAux == _arabStchRepeating ? nCopies : 0);
            for (var n = 0; n < repeat; n++) {
              if (rtl) {
                xOffset = _saturatePosition(xOffset - width);
                if (n > 0) {
                  xOffset = _saturatePosition(xOffset + extraRepeatOverlap);
                }
              }
              --j;
              info[j] = sourceInfo.copy();
              pos[j] = sourcePos.copy()..xOffset = xOffset;
              if (!rtl) {
                xOffset = _saturatePosition(xOffset + width);
                if (n > 0) {
                  xOffset = _saturatePosition(xOffset - extraRepeatOverlap);
                }
              }
            }
          }
        }
      }
      if (step == 0) {
        if (originalCount + extraGlyphsNeeded > buffer.maxLen) break;
        buffer.info.addAll(
          List.generate(extraGlyphsNeeded, (_) => GlyphInfo(0)),
        );
        buffer.pos.addAll(
          List.generate(extraGlyphsNeeded, (_) => GlyphPosition()),
        );
      }
    }
    if (!rtl) buffer.reverse();
  }

  /// Places modifier combining marks before vowel marks of their class.
  @override
  void reorderMarks(
    OtShapePlan plan,
    ShapingBuffer buffer,
    int start,
    int end,
  ) {
    final info = buffer.info;
    var i = start;
    for (var cc = 220; cc <= 230; cc += 10) {
      while (i < end && info[i].modifiedCombiningClass < cc) {
        i++;
      }
      if (i == end) break;
      if (info[i].modifiedCombiningClass > cc) continue;
      var j = i;
      while (j < end &&
          info[j].modifiedCombiningClass == cc &&
          _modifierCombiningMarks.contains(info[j].codepoint)) {
        j++;
      }
      if (i == j) continue;
      buffer.mergeClusters(start, j);
      final reordered = [...info.getRange(i, j), ...info.getRange(start, i)];
      info.setRange(start, j, reordered);
      final newStart = start + j - i;
      final newCc = cc == 220 ? 25 : 26;
      while (start < newStart) {
        info[start++].modifiedCombiningClass = newCc;
      }
      i = j;
    }
  }
}

final class _ArabicShapePlan {
  _ArabicShapePlan(OtShapePlan plan) {
    doFallback = plan.script == 'Arab';
    hasStch = plan.otMap.getMask1('stch') != 0;
    for (var i = 0; i < _arabicFeatures.length; i++) {
      final feature = _arabicFeatures[i];
      maskArray[i] = plan.otMap.getMask1(feature);
      doFallback =
          doFallback &&
          (_featureIsSyriac(feature) || plan.otMap.needsFallback(feature));
    }
  }
  _ArabicFallbackPlan? fallbackPlan;
  final maskArray = List<int>.filled(_arabicFeatures.length + 1, 0);
  bool doFallback = false;
  bool hasStch = false;
}

void _applyArabicJoining(ShapingBuffer buffer) {
  final info = buffer.info;
  var prev = -1, state = 0;
  for (final u in buffer.context[0]) {
    final type = _getJoiningType(u);
    if (type == _joiningTypeT) continue;
    state = _arabicStateTable[state][type].$3;
    break;
  }
  for (var i = 0; i < info.length; i++) {
    final type = _getJoiningType(info[i].codepoint);
    if (type == _joiningTypeT) {
      info[i].complexAux = _arabNone;
      continue;
    }
    final entry = _arabicStateTable[state][type];
    if (entry.$1 != _arabNone && prev != -1) {
      info[prev].complexAux = entry.$1;
      buffer.safeToInsertTatweel(prev, i + 1);
    } else if (prev == -1) {
      if (type >= _joiningTypeR) buffer.unsafeToConcatFromOutbuffer(0, i + 1);
    } else if (type >= _joiningTypeR || (2 <= state && state <= 5)) {
      buffer.unsafeToConcat(prev, i + 1);
    }
    info[i].complexAux = entry.$2;
    prev = i;
    state = entry.$3;
  }
  for (final u in buffer.context[1]) {
    final type = _getJoiningType(u);
    if (type == _joiningTypeT) continue;
    final entry = _arabicStateTable[state][type];
    if (entry.$1 != _arabNone && prev != -1) {
      info[prev].complexAux = entry.$1;
      buffer.safeToInsertTatweel(prev, info.length);
    } else if (2 <= state && state <= 5) {
      buffer.unsafeToConcat(prev, info.length);
    }
    break;
  }
}

void _mongolianVariationSelectors(ShapingBuffer buffer) {
  final info = buffer.info;
  for (var i = 1; i < info.length; i++) {
    final cp = info[i].codepoint;
    if ((0x180b <= cp && cp <= 0x180d) || cp == 0x180f) {
      info[i].complexAux = info[i - 1].complexAux;
    }
  }
}

bool _arabicFallbackShape(
  OtShapePlan plan,
  ShapingFont font,
  ShapingBuffer buffer,
) {
  final arabicPlan = (plan.shaper as ComplexShaperArabic)._plan!;
  if (!arabicPlan.doFallback) return false;
  final fallback = arabicPlan.fallbackPlan ??= _ArabicFallbackPlan(plan, font);
  fallback.shape(font, buffer);
  return true;
}

bool _recordStch(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer) {
  if (!(plan.shaper as ComplexShaperArabic)._plan!.hasStch) return false;
  for (final info in buffer.info) {
    if (!info.multiplied) continue;
    info.complexAux = info.ligComp.isOdd ? _arabStchRepeating : _arabStchFixed;
    buffer.scratchFlags |= _flagArabicHasStch;
  }
  return false;
}

bool _isStch(int aux) => _arabStchFixed <= aux && aux <= _arabStchRepeating;

int _saturatePosition(int value) => value.clamp(-0x80000000, 0x7fffffff);

bool _isWord(GeneralCategory category) => switch (category) {
  GeneralCategory.unassigned ||
  GeneralCategory.privateUse ||
  GeneralCategory.modifierLetter ||
  GeneralCategory.otherLetter ||
  GeneralCategory.spacingMark ||
  GeneralCategory.enclosingMark ||
  GeneralCategory.nonspacingMark ||
  GeneralCategory.decimalNumber ||
  GeneralCategory.letterNumber ||
  GeneralCategory.otherNumber ||
  GeneralCategory.currencySymbol ||
  GeneralCategory.modifierSymbol ||
  GeneralCategory.mathSymbol ||
  GeneralCategory.otherSymbol => true,
  _ => false,
};

const _modifierCombiningMarks = {
  0x0654,
  0x0655,
  0x0658,
  0x06dc,
  0x06e3,
  0x06e7,
  0x06e8,
  0x08ca,
  0x08cb,
  0x08cd,
  0x08ce,
  0x08cf,
  0x08d3,
  0x08f3,
};
