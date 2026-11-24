import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';

/// Maximum combining run sorted by insertion sort.
const shapeComplexMaxCombiningMarks = 32;

bool _variationSelector(int cp) =>
    cp >= 0xfe00 && cp <= 0xfe0f || cp >= 0xe0100 && cp <= 0xe01ef;

int _spaceType(int cp) => switch (cp) {
  0x20 || 0xa0 => 18,
  0x2000 || 0x2002 => 2,
  0x2001 || 0x2003 || 0x3000 => 1,
  0x2004 => 3,
  0x2005 => 4,
  0x2006 => 6,
  0x2007 => 19,
  0x2008 => 20,
  0x2009 => 5,
  0x200a => 16,
  0x202f => 21,
  0x205f => 17,
  _ => 0,
};

/// Font-supported canonical decomposition and recomposition.
final class OtNormalizeContext {
  /// Creates a normalization context.
  OtNormalizeContext(this.plan, this.font, this.buffer);

  /// The script normalization behavior.
  final OtShapePlan plan;

  /// Font supplying supported characters.
  final ShapingFont font;

  /// Input and output glyphs.
  final ShapingBuffer buffer;

  List<GlyphInfo>? _decompose(
    GlyphInfo source,
    int cp,
    bool shortest, [
    int depth = 0,
  ]) {
    if (depth > 32) return null;
    final pair = plan.shaper.decompose(this, cp);
    if (pair == null) return null;
    final (a, b) = pair;
    final bGlyph = b == 0 ? 0 : font.glyphOf(b);
    if (b != 0 && bGlyph == 0) return null;
    final aGlyph = font.glyphOf(a);
    GlyphInfo make(int codepoint, int glyph) => source.copy()
      ..codepoint = codepoint
      ..glyph = glyph
      ..setUnicodeProps();
    if (shortest && aGlyph != 0) {
      return [make(a, aGlyph), if (b != 0) make(b, bGlyph)];
    }
    final recursive = _decompose(source, a, shortest, depth + 1);
    if (recursive != null) {
      return [...recursive, if (b != 0) make(b, bGlyph)];
    }
    if (aGlyph != 0) return [make(a, aGlyph), if (b != 0) make(b, bGlyph)];
    return null;
  }

  void _decomposeCurrentCharacter(
    GlyphInfo info,
    bool shortest,
    List<GlyphInfo> out,
  ) {
    var glyph = font.glyphOf(info.codepoint);
    if (shortest && glyph != 0) {
      out.add(info..glyph = glyph);
      return;
    }
    final decomposed = _decompose(info, info.codepoint, shortest);
    if (decomposed != null) {
      out.addAll(decomposed);
      return;
    }
    if (glyph == 0) {
      final type = _spaceType(info.codepoint);
      if (type != 0) {
        glyph = font.glyphOf(0x20);
        if (glyph == 0) glyph = buffer.invisibleGlyph;
        if (glyph != 0) info.unicodeSpaceFallbackType = type;
      }
      if (glyph == 0 && info.codepoint == 0x2011) {
        glyph = font.glyphOf(0x2010);
      }
      if (glyph == 0) glyph = buffer.notFoundGlyph;
    }
    out.add(info..glyph = glyph);
  }

  void _handleVariationSelectorCluster(
    List<GlyphInfo> input,
    int start,
    int end,
    List<GlyphInfo> out,
  ) {
    var i = start;
    while (i < end) {
      final info = input[i];
      if (i + 1 < end && _variationSelector(input[i + 1].codepoint)) {
        final variation = font.face.variationGlyphOf(
          info.codepoint,
          input[i + 1].codepoint,
        );
        if (variation != null) {
          buffer.mergeClusters(i, i + 2);
          out.add(info..glyph = variation);
          i += 2;
        } else {
          out.add(info..glyph = font.glyphOf(info.codepoint));
          final selector = input[++i];
          selector.setVariationSelector(true);
          if (buffer.notFoundVariationSelectorGlyph != -1) {
            selector.clearDefaultIgnorable();
          }
          out.add(selector..glyph = font.glyphOf(selector.codepoint));
          i++;
        }
        while (i < end && _variationSelector(input[i].codepoint)) {
          out.add(input[i]..glyph = font.glyphOf(input[i].codepoint));
          i++;
        }
      } else {
        out.add(info..glyph = font.glyphOf(info.codepoint));
        i++;
      }
    }
  }

  /// Decomposes, orders combining marks and recomposes supported composites.
  void normalize() {
    if (buffer.info.isEmpty) return;
    final alwaysShortCircuit =
        plan.shaper.normalizationPreference == NormalizationMode.none;
    final mightShortCircuit =
        plan.shaper.normalizationPreference !=
        NormalizationMode.composedDiacriticsNoShortCircuit;
    final input = buffer.info;
    if (mightShortCircuit) {
      var i = 0;
      for (; i < input.length; i++) {
        final info = input[i];
        if (info.isUnicodeMark) break;
        final glyph = font.glyphOf(info.codepoint);
        if (glyph == 0) break;
        info.glyph = glyph;
      }
      if (i == input.length) return;
    }
    final out = <GlyphInfo>[];
    var allSimple = true;
    for (var i = 0; i < input.length;) {
      var end = i + 1;
      while (end < input.length && !input[end].isUnicodeMark) {
        end++;
      }
      if (end < input.length) end--;
      while (i < end) {
        _decomposeCurrentCharacter(input[i++], mightShortCircuit, out);
      }
      if (i == input.length) break;
      allSimple = false;
      end = i + 1;
      while (end < input.length && input[end].isUnicodeMark) {
        end++;
      }
      var hasSelector = false;
      for (var j = i; j < end; j++) {
        if (_variationSelector(input[j].codepoint)) {
          hasSelector = true;
          break;
        }
      }
      if (hasSelector) {
        _handleVariationSelectorCluster(input, i, end, out);
        i = end;
      } else {
        while (i < end) {
          _decomposeCurrentCharacter(input[i++], alwaysShortCircuit, out);
        }
      }
    }
    buffer.info = out;
    if (allSimple) return;
    for (var i = 0; i < out.length; i++) {
      if (out[i].modifiedCombiningClass == 0) continue;
      var end = i + 1;
      while (end < out.length && out[end].modifiedCombiningClass != 0) {
        end++;
      }
      if (end - i <= shapeComplexMaxCombiningMarks) {
        for (var j = i + 1; j < end; j++) {
          final current = out[j];
          var k = j;
          while (k > i &&
              out[k - 1].modifiedCombiningClass >
                  current.modifiedCombiningClass) {
            k--;
          }
          if (k != j) {
            buffer.mergeClusters(k, j + 1);
            for (var p = j; p > k; p--) {
              out[p] = out[p - 1];
            }
            out[k] = current;
          }
        }
        plan.shaper.reorderMarks(plan, buffer, i, end);
      }
      i = end - 1;
    }
    for (var i = 1; i + 1 < out.length; i++) {
      if (out[i].codepoint == 0x034f &&
          (out[i + 1].modifiedCombiningClass == 0 ||
              out[i - 1].modifiedCombiningClass <=
                  out[i + 1].modifiedCombiningClass)) {
        out[i].unhide();
      }
    }
    if (alwaysShortCircuit) return;
    var starter = 0;
    for (var i = 1; i < out.length;) {
      final current = out[i];
      if (current.isUnicodeMark &&
          (starter == i - 1 ||
              out[i - 1].modifiedCombiningClass <
                  current.modifiedCombiningClass)) {
        final composed = plan.shaper.compose(
          this,
          out[starter].codepoint,
          current.codepoint,
        );
        final glyph = composed == null ? 0 : font.glyphOf(composed);
        if (glyph != 0) {
          buffer.mergeClusters(starter, i + 1);
          out.removeAt(i);
          out[starter]
            ..codepoint = composed!
            ..glyph = glyph
            ..setUnicodeProps();
          continue;
        }
      }
      if (current.modifiedCombiningClass == 0) starter = i;
      i++;
    }
  }
}

/// Normalizes a default-shaper run using the selected font.
void otShapeNormalize(
  OtShapePlan plan,
  ShapingFont font,
  ShapingBuffer buffer,
) => OtNormalizeContext(plan, font, buffer).normalize();
