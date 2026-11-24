import 'dart:math' as math;

import '../../font/font_data.dart';
import '../../opentype/gpos.dart';
import '../../opentype/gsub.dart';
import '../../opentype/kern_table.dart';
import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'font_tracking.dart';
import 'glyph.dart';
import 'harfbuzz.dart';
import 'ot_kern.dart';
import 'ot_layout.dart';
import 'ot_map.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_indic.dart';
import 'ot_shape_khmer.dart';
import 'ot_shape_myanmar.dart';
import 'ot_shape_use.dart';
import 'ot_shape_arabic.dart';
import 'ot_shape_arabic_joining.dart';
import 'ot_shape_hebrew.dart';
import 'ot_shape_thai.dart';
import 'ot_shape_hangul.dart';
import 'ot_shape_fallback.dart';
import 'ot_shape_normalize.dart';

/// The default shaper's compiled feature and positioning choices.
final class OtShapePlan {
  /// Compiles one segment's layout requirements.
  OtShapePlan(
    ShapingFont font,
    ShapingBuffer buffer,
    List<ShapingFeature> features, {
    bool ignoreAat = false,
  }) : script = buffer.script {
    final builder = OtMapBuilder(font, buffer);
    final face = font.face;
    final gsub = gsubTableOf(face);
    final gpos = gposTableOf(face);
    bool nonemptyAat(String tag) {
      final bytes = face.tableBytes(tag);
      if (bytes == null) return false;
      try {
        return FontBytes(bytes).u32(4) != 0;
      } on FontFormatException {
        return false;
      }
    }

    final morx =
        !ignoreAat &&
        (nonemptyAat('morx') || nonemptyAat('mort')) &&
        (buffer.direction.isHorizontal || (gsub?.lookupCount ?? 0) == 0);
    if (morx) throw const ShapingNotSupported('aat');
    final shaperName = categorizeComplex(
      buffer.script,
      buffer.direction,
      builder.tables[0].chosenScript,
    );
    shaper = switch (shaperName) {
      'default' => const OtComplexShaper(),
      'arabic' => ComplexShaperArabic(),
      'arabic_joining' => ComplexShaperArabicJoining(),
      'hebrew' => ComplexShaperHebrew(),
      'thai' => ComplexShaperThai(),
      'hangul' => ComplexShaperHangul(),
      'indic' => ComplexShaperIndic(),
      'khmer' => ComplexShaperKhmer(),
      'myanmar' => ComplexShaperMyanmar(),
      'myanmar_zawgyi' => ComplexShaperMyanmarZawgyi(),
      'use' => ComplexShaperUSE(),
      _ => throw ShapingNotSupported('shaper $shaperName'),
    };
    builder.collectFeatures(buffer.direction, features, shaper);
    otMap = builder.compile();
    applyGpos =
        gpos != null &&
        (shaper.gposTag == null ||
            shaper.gposTag == builder.tables[1].chosenScript);
    hasGposMark = otMap.getMask1('mark') != 0;
    final kernTag = buffer.direction.isHorizontal ? 'kern' : 'vkrn';
    kernMask = otMap.getMask(kernTag);
    final hasGposKern = otMap.hasFeature(1, kernTag);
    if (!ignoreAat &&
        nonemptyAat('kerx') &&
        (!(gsub != null && applyGpos) || !hasGposKern)) {
      throw const ShapingNotSupported('aat');
    }
    if (!ignoreAat &&
        face.hasTable('STAT') &&
        trackingAdjustment(font, buffer.direction) != 0) {
      throw const ShapingNotSupported('aat');
    }
    applyKern =
        (!hasGposKern || !applyGpos) &&
        shaper.fallbackPosition &&
        kernTableOf(face) != null;
    fallbackMarkPositioning = !applyGpos && shaper.fallbackPosition;
    adjustMarkPositioningWhenZeroing = !applyGpos;
    shaper.dataCreate(this);
  }

  /// The requested Unicode script.
  final String? script;

  /// Script-specific behavior.
  late final OtComplexShaper shaper;

  /// Whether the compiled map supplies mark attachment.
  late final bool hasGposMark;

  /// Compiled feature masks and stages.
  late final OtMap otMap;

  /// Whether positioning comes from GPOS.
  late final bool applyGpos;

  /// Whether legacy kerning is applied.
  late final bool applyKern;

  /// Whether marks use geometric fallback attachment.
  late final bool fallbackMarkPositioning;

  /// Whether zeroing marks preserves their original relative origin.
  late final bool adjustMarkPositioningWhenZeroing;

  /// Requested kerning feature mask.
  late final int kernMask;
}

/// Executes the normalization, substitution and positioning phases.
final class OtContext {
  /// Creates a shaping execution context.
  OtContext(this.plan, this.font, this.buffer, this.userFeatures)
    : targetDirection = buffer.direction;

  /// Compiled plan.
  final OtShapePlan plan;

  /// Scaled face.
  final ShapingFont font;

  /// Mutable glyph run.
  final ShapingBuffer buffer;

  /// Per-cluster feature overrides.
  final List<ShapingFeature> userFeatures;

  /// Caller-requested direction.
  final ShapingDirection targetDirection;

  void _insertDottedCircle() {
    if (buffer.flags & ShapingBuffer.flagDoNotInsertDottedCircle != 0 ||
        buffer.flags & ShapingBuffer.flagBot == 0 ||
        buffer.context[0].isNotEmpty ||
        buffer.info.isEmpty ||
        !buffer.info.first.isUnicodeMark ||
        font.glyphOf(0x25cc) == 0) {
      return;
    }
    final first = buffer.info.first;
    buffer.info.insert(
      0,
      GlyphInfo(0x25cc, cluster: first.cluster, mask: first.mask)
        ..setUnicodeProps(),
    );
  }

  void _rotateChars() {
    if (targetDirection.isBackward) {
      final rtlm = plan.otMap.getMask1('rtlm');
      for (final info in buffer.info) {
        final cp = UnicodeProperties.mirroringGlyph(info.codepoint);
        if (cp != info.codepoint && font.glyphOf(cp) != 0) {
          info.codepoint = cp;
        } else {
          info.mask |= rtlm;
        }
      }
    }
    if (targetDirection.isVertical && plan.otMap.getMask1('vert') == 0) {
      for (final info in buffer.info) {
        final cp = vertCharFor(info.codepoint);
        if (cp != info.codepoint && font.glyphOf(cp) != 0) {
          info.codepoint = cp;
        }
      }
    }
  }

  void _setupMasksFraction() {
    final map = plan.otMap;
    final frac = map.getMask1('frac'),
        numr = map.getMask1('numr'),
        dnom = map.getMask1('dnom');
    if (frac == 0 && (numr == 0 || dnom == 0)) return;
    final preMask = frac | (buffer.direction.isForward ? numr : dnom);
    final postMask = frac | (buffer.direction.isForward ? dnom : numr);
    final info = buffer.info;
    for (var i = 0; i < info.length; i++) {
      if (info[i].codepoint != 0x2044) continue;
      var start = i, end = i + 1;
      while (start > 0 &&
          info[start - 1].generalCategory == GeneralCategory.decimalNumber) {
        start--;
      }
      while (end < info.length &&
          info[end].generalCategory == GeneralCategory.decimalNumber) {
        end++;
      }
      if (start == i || end == i + 1) {
        if (start == i) buffer.unsafeToConcat(start, start + 1);
        if (end == i + 1) buffer.unsafeToConcat(end - 1, end);
        continue;
      }
      buffer.unsafeToBreak(start, end);
      for (var j = start; j < i; j++) {
        info[j].mask |= preMask;
      }
      info[i].mask |= frac;
      for (var j = i + 1; j < end; j++) {
        info[j].mask |= postMask;
      }
      i = end - 1;
    }
  }

  void _setupMasks() {
    _setupMasksFraction();
    plan.shaper.setupMasks(plan, buffer, font);
    for (final feature in userFeatures) {
      if (feature.isGlobal) continue;
      final map = plan.otMap.features[feature.tag];
      if (map != null) {
        buffer.setMasks(
          (feature.value & (map.mask >> map.shift)) << map.shift,
          map.mask,
          feature.start,
          feature.end,
        );
      }
    }
  }

  void _positionDefault() {
    buffer.clearPositions();
    for (var i = 0; i < buffer.info.length; i++) {
      final glyph = buffer.info[i].glyph, pos = buffer.pos[i];
      if (buffer.direction.isHorizontal) {
        pos.xAdvance = font.glyphHAdvance(glyph);
      } else {
        pos.yAdvance = font.getGlyphVAdvance(glyph);
        final origin = font.getGlyphOriginForDirection(
          glyph,
          ShapingDirection.ttb,
        );
        pos.xOffset = -origin.$1;
        pos.yOffset = -origin.$2;
      }
    }
    fallbackSpaces(font, buffer);
  }

  void _zeroMarkWidths(bool adjustOffsets) {
    for (var i = 0; i < buffer.info.length; i++) {
      if (buffer.info[i].glyphProps & 8 == 0) continue;
      final pos = buffer.pos[i];
      if (adjustOffsets) {
        pos.xOffset -= pos.xAdvance;
        pos.yOffset -= pos.yAdvance;
      }
      pos.xAdvance = pos.yAdvance = 0;
    }
  }

  void _positionComplex() {
    final adjustOffsets =
        plan.adjustMarkPositioningWhenZeroing && buffer.direction.isForward;
    if (plan.shaper.zeroWidthMarks == ZeroWidthMarks.byGdefEarly) {
      _zeroMarkWidths(adjustOffsets);
    }
    if (plan.applyGpos) {
      for (final stage in plan.otMap.lookups[1]) {
        applyGpos(font, buffer, stage);
      }
    }
    if (plan.applyKern && plan.kernMask != 0) {
      positionKern(font, buffer, kernMask: plan.kernMask);
    }
    if (plan.shaper.zeroWidthMarks == ZeroWidthMarks.byGdefLate) {
      _zeroMarkWidths(adjustOffsets);
    }
    if (buffer.flags &
            (ShapingBuffer.flagPreserveDefaultIgnorables |
                ShapingBuffer.flagRemoveDefaultIgnorables) ==
        0) {
      for (var i = 0; i < buffer.info.length; i++) {
        if (!buffer.info[i].isDefaultIgnorable) continue;
        final pos = buffer.pos[i];
        pos.xAdvance = pos.yAdvance = 0;
        if (buffer.direction.isHorizontal) {
          pos.xOffset = 0;
        } else {
          pos.yOffset = 0;
        }
      }
    }
    positionFinish(font, buffer);
    if (plan.fallbackMarkPositioning) {
      positionFallback(font, buffer, adjustOffsetsWhenZeroing: adjustOffsets);
    }
  }

  void _substituteAfterPosition() {
    if (buffer.notFoundVariationSelectorGlyph != -1) {
      for (var i = 0; i < buffer.info.length; i++) {
        if (!buffer.info[i].isVariationSelector) continue;
        buffer.info[i]
          ..glyph = buffer.notFoundVariationSelectorGlyph
          ..setVariationSelector(false);
        buffer.pos[i] = GlyphPosition();
      }
    }
    if (buffer.flags & ShapingBuffer.flagPreserveDefaultIgnorables != 0) return;
    var invisible = buffer.invisibleGlyph;
    if (invisible == 0) invisible = font.glyphOf(0x20);
    if (invisible != 0 &&
        buffer.flags & ShapingBuffer.flagRemoveDefaultIgnorables == 0) {
      for (final info in buffer.info) {
        if (info.isDefaultIgnorable) info.glyph = invisible;
      }
    } else {
      buffer.deleteGlyphsInplace((info) => info.isDefaultIgnorable);
    }
  }

  /// Runs the default shaping pipeline.
  void shape() {
    buffer.maxOps = math.max(buffer.info.length * 1024, 16384);
    buffer.maxLen = math.max(buffer.info.length * 64, 16384);
    buffer.setUnicodeProps(plan.otMap.globalMask);
    _insertDottedCircle();
    buffer.formClusters();
    buffer.ensureNativeDirection();
    plan.shaper.preprocessText(plan, buffer, font);
    _rotateChars();
    otShapeNormalize(plan, font, buffer);
    _setupMasks();
    if (plan.fallbackMarkPositioning) {
      fallbackMarkPositionRecategorizeMarks(buffer);
    }
    layoutSubstituteStart(font, buffer);
    final stages = plan.otMap.lookups[0];
    for (var i = 0; i < stages.length; i++) {
      applyGsub(font, buffer, stages[i]);
      plan.otMap.gsubPauses[i]?.call(plan, font, buffer);
    }
    _positionDefault();
    _positionComplex();
    if (buffer.direction.isBackward) buffer.reverse();
    _substituteAfterPosition();
    plan.shaper.postprocessGlyphs(plan, buffer, font);
    propagateFlags(buffer);
    buffer.direction = targetDirection;
  }
}

/// Consolidates glyph flags across each output cluster.
void propagateFlags(ShapingBuffer buffer) {
  var andMask = ShapingBuffer.glyphFlagDefined;
  if (buffer.flags & ShapingBuffer.flagProduceUnsafeToConcat == 0) {
    andMask &= ~ShapingBuffer.glyphFlagUnsafeToConcat;
  }
  if (buffer.flags & ShapingBuffer.flagProduceSafeToInsertTatweel == 0) {
    andMask &= ~ShapingBuffer.glyphFlagSafeToInsertTatweel;
  }
  final info = buffer.info;
  for (var start = 0; start < info.length;) {
    var end = start + 1, mask = info[start].mask;
    while (end < info.length && info[end].cluster == info[start].cluster) {
      mask |= info[end++].mask;
    }
    if (mask & ShapingBuffer.glyphFlagUnsafeToBreak != 0) {
      mask &= ~ShapingBuffer.glyphFlagSafeToInsertTatweel;
    }
    if (mask & ShapingBuffer.glyphFlagSafeToInsertTatweel != 0) {
      mask |=
          ShapingBuffer.glyphFlagUnsafeToBreak |
          ShapingBuffer.glyphFlagUnsafeToConcat;
    }
    for (var i = start; i < end; i++) {
      info[i].mask = mask & andMask;
    }
    start = end;
  }
}

/// Vertical presentation counterpart, or the original code point.
int vertCharFor(int cp) => _verticalChars[cp] ?? cp;

const _verticalChars = <int, int>{
  0x2013: 0xfe32,
  0x2014: 0xfe31,
  0x2025: 0xfe30,
  0x2026: 0xfe19,
  0x3001: 0xfe11,
  0x3002: 0xfe12,
  0x3008: 0xfe3f,
  0x3009: 0xfe40,
  0x300a: 0xfe3d,
  0x300b: 0xfe3e,
  0x300c: 0xfe41,
  0x300d: 0xfe42,
  0x300e: 0xfe43,
  0x300f: 0xfe44,
  0x3010: 0xfe3b,
  0x3011: 0xfe3c,
  0x3014: 0xfe39,
  0x3015: 0xfe3a,
  0x3016: 0xfe17,
  0x3017: 0xfe18,
  0xfe4f: 0xfe34,
  0xff01: 0xfe15,
  0xff08: 0xfe35,
  0xff09: 0xfe36,
  0xff0c: 0xfe10,
  0xff1a: 0xfe13,
  0xff1b: 0xfe14,
  0xff1f: 0xfe16,
  0xff3b: 0xfe47,
  0xff3d: 0xfe48,
  0xff3f: 0xfe33,
  0xff5b: 0xfe37,
  0xff5d: 0xfe38,
};
