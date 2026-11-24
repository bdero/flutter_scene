import 'buffer.dart';
import 'font.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';

const _ljmo = 1;
const _vjmo = 2;
const _tjmo = 3;
const _firstHangulFeature = _ljmo;
const _hangulFeatureCount = _tjmo + 1;
const _hangulFeatures = ['', 'ljmo', 'vjmo', 'tjmo'];

const _hangulLBase = 0x1100;
const _hangulVBase = 0x1161;
const _hangulTBase = 0x11a7;
const _hangulSBase = 0xac00;
const _hangulLCount = 19;
const _hangulVCount = 21;
const _hangulTCount = 28;
const _hangulNCount = _hangulVCount * _hangulTCount;
const _hangulSCount = _hangulLCount * _hangulNCount;

bool _isCombiningT(int u) =>
    _hangulTBase + 1 <= u && u < _hangulTBase + _hangulTCount;

bool _isL(int u) => 0x1100 <= u && u <= 0x115f || 0xa960 <= u && u <= 0xa97c;

bool _isV(int u) => 0x1160 <= u && u <= 0x11a7 || 0xd7b0 <= u && u <= 0xd7c6;

bool _isT(int u) => 0x11a8 <= u && u <= 0x11ff || 0xd7cb <= u && u <= 0xd7fb;

bool _isZeroWidthChar(ShapingFont font, int unicode) {
  final (glyph, found) = font.nominalGlyph(unicode);
  return found && font.glyphHAdvance(glyph) == 0;
}

/// Feature masks for decomposed syllables and contextual alternates.
final class HangulShapePlan {
  /// Reads the compiled feature masks.
  HangulShapePlan(OtMap map)
    : maskArray = [
        for (final feature in _hangulFeatures) map.getMask1(feature),
      ],
      caltMask = map.getMask1('calt');

  /// Masks indexed by each glyph's jamo role.
  final List<int> maskArray;

  /// Contextual-alternate mask cleared on jamo.
  final int caltMask;
}

/// Composes supported Hangul syllables and shapes remaining jamo sequences.
final class ComplexShaperHangul extends OtComplexShaper {
  late HangulShapePlan _plan;

  /// Enables the leading, vowel and trailing jamo forms.
  @override
  void collectFeatures(OtMapBuilder builder) {
    for (var i = _firstHangulFeature; i < _hangulFeatureCount; i++) {
      builder.addFeatureExt(_hangulFeatures[i], 0, 1);
    }
  }

  /// Allocates contextual alternates separately for non-jamo glyphs.
  @override
  void overrideFeatures(OtMapBuilder builder) {
    // Allocate a separate mask so only jamo exclude contextual alternates.
    builder.addFeatureExt('calt', 0, 1);
  }

  /// Stores the compiled jamo masks.
  @override
  void dataCreate(OtShapePlan plan) {
    _plan = HangulShapePlan(plan.otMap);
  }

  /// Composes supported syllables and reorders tone marks.
  @override
  void preprocessText(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) {
    buffer.clearOutput();
    var start = 0, end = 0;
    final count = buffer.info.length;
    while (buffer.idx < count) {
      final u = buffer.cur().codepoint;
      if (0x302e <= u && u <= 0x302f) {
        if (start < end && end == buffer.outInfo.length) {
          buffer.unsafeToBreakFromOutbuffer(start, buffer.idx);
          buffer.nextGlyph();
          if (!_isZeroWidthChar(font, u)) {
            buffer.mergeOutClusters(start, end + 1);
            final info = buffer.outInfo;
            final tone = info[end];
            for (var i = end; i > start; i--) {
              info[i] = info[i - 1];
            }
            info[start] = tone;
          }
        } else if (buffer.flags & ShapingBuffer.flagDoNotInsertDottedCircle ==
                0 &&
            font.hasGlyph(0x25cc)) {
          buffer.replaceGlyphs(
            1,
            _isZeroWidthChar(font, u) ? [0x25cc, u] : [u, 0x25cc],
            null,
          );
        } else {
          buffer.nextGlyph();
        }
        start = end = buffer.outInfo.length;
        continue;
      }

      start = buffer.outInfo.length;
      if (_isL(u) && buffer.idx + 1 < count) {
        final l = u, v = buffer.cur(1).codepoint;
        if (_isV(v)) {
          var t = 0, tindex = 0;
          if (buffer.idx + 2 < count) {
            t = buffer.cur(2).codepoint;
            if (_isT(t)) {
              tindex = t - _hangulTBase;
            } else {
              t = 0;
            }
          }
          final offset = t != 0 ? 3 : 2;
          buffer.unsafeToBreak(buffer.idx, buffer.idx + offset);
          if (_hangulLBase <= l &&
              l < _hangulLBase + _hangulLCount &&
              _hangulVBase <= v &&
              v < _hangulVBase + _hangulVCount &&
              (t == 0 || _isCombiningT(t))) {
            final s =
                _hangulSBase +
                (l - _hangulLBase) * _hangulNCount +
                (v - _hangulVBase) * _hangulTCount +
                tindex;
            if (font.hasGlyph(s)) {
              buffer.replaceGlyphs(offset, [s], null);
              end = start + 1;
              continue;
            }
          }

          buffer.cur().complexAux = _ljmo;
          buffer.nextGlyph();
          buffer.cur().complexAux = _vjmo;
          buffer.nextGlyph();
          if (t != 0) {
            buffer.cur().complexAux = _tjmo;
            buffer.nextGlyph();
          }
          end = start + offset;
          buffer.mergeOutGraphemeClusters(start, end);
          continue;
        }
      } else if (_hangulSBase <= u && u < _hangulSBase + _hangulSCount) {
        final s = u;
        final hasGlyph = font.hasGlyph(s);
        final lindex = (s - _hangulSBase) ~/ _hangulNCount;
        final nindex = (s - _hangulSBase) % _hangulNCount;
        final vindex = nindex ~/ _hangulTCount;
        final tindex = nindex % _hangulTCount;
        if (tindex == 0 &&
            buffer.idx + 1 < count &&
            _isCombiningT(buffer.cur(1).codepoint)) {
          final newTindex = buffer.cur(1).codepoint - _hangulTBase;
          final newS = s + newTindex;
          if (font.hasGlyph(newS)) {
            buffer.replaceGlyphs(2, [newS], null);
            end = start + 1;
            continue;
          }
          buffer.unsafeToBreak(buffer.idx, buffer.idx + 2);
        }

        if (!hasGlyph ||
            tindex == 0 &&
                buffer.idx + 1 < count &&
                _isT(buffer.cur(1).codepoint)) {
          final decomposed = [
            _hangulLBase + lindex,
            _hangulVBase + vindex,
            if (tindex != 0) _hangulTBase + tindex,
          ];
          if (decomposed.every(font.hasGlyph)) {
            var sLen = decomposed.length;
            buffer.replaceGlyphs(1, decomposed, null);
            // Retain a trailing jamo that forced a supported LV to decompose.
            if (hasGlyph && tindex == 0) {
              buffer.nextGlyph();
              sLen++;
            }
            final info = buffer.outInfo;
            end = start + sLen;
            info[start].complexAux = _ljmo;
            info[start + 1].complexAux = _vjmo;
            if (start + 2 < end) info[start + 2].complexAux = _tjmo;
            buffer.mergeOutGraphemeClusters(start, end);
            continue;
          } else if (tindex == 0 &&
              buffer.idx + 1 < count &&
              _isT(buffer.cur(1).codepoint)) {
            buffer.unsafeToBreak(buffer.idx, buffer.idx + 2);
          }
        }

        if (hasGlyph) {
          end = start + 1;
          buffer.nextGlyph();
          continue;
        }
      }
      buffer.nextGlyph();
    }
    buffer.swapBuffers();
  }

  /// Assigns jamo features and suppresses their contextual alternates.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) {
    for (final info in buffer.info) {
      info.mask |= _plan.maskArray[info.complexAux];
      final u = info.codepoint;
      if (_isL(u) || _isV(u) || _isT(u)) info.mask &= ~_plan.caltMask;
    }
  }

  /// Retains spacing tone-mark advances.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.none;

  /// Preserves the syllables selected during preprocessing.
  @override
  NormalizationMode get normalizationPreference => NormalizationMode.none;
}
