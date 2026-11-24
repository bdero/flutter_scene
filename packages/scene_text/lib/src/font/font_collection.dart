import 'dart:typed_data';

import '../unicode/unicode_properties.dart';
import 'font_face.dart';

/// The fonts text can draw with: faces grouped by family, and an ordered
/// fallback list for code points a run's own face lacks.
final class FontCollection {
  final Map<String, List<FontFace>> _families = {};
  final List<FontFace> _fallbacks = [];

  /// Every face added, in order.
  List<FontFace> get faces => [for (final f in _families.values) ...f];

  /// Adds every face of a font file or collection, under [family] or each
  /// face's own family name. Unless [fallback] is false, the faces also join
  /// the fallback list, which is searched in the order faces were added.
  ///
  /// Returns the faces added.
  List<FontFace> add(Uint8List bytes, {String? family, bool fallback = true}) {
    final added = <FontFace>[];
    for (var i = 0; i < FontFace.countIn(bytes); i++) {
      final face = FontFace.parse(bytes, index: i);
      _families.putIfAbsent(family ?? face.familyName, () => []).add(face);
      if (fallback) _fallbacks.add(face);
      added.add(face);
    }
    return added;
  }

  /// The family names, in the order they were first added.
  Iterable<String> get families => _families.keys;

  /// The face of [family] nearest the requested [weight] and [italic], or
  /// the first fallback face when the family is unknown or null, or null
  /// when the collection is empty.
  ///
  /// Matching prefers the requested slant, then the nearest weight, breaking
  /// ties toward heavier faces above 500 and lighter ones below, as CSS
  /// does.
  FontFace? resolve(String? family, {int weight = 400, bool italic = false}) {
    final candidates = family == null ? null : _families[family];
    if (candidates == null || candidates.isEmpty) {
      return _fallbacks.isEmpty ? null : _fallbacks.first;
    }
    FontFace? best;
    var bestScore = double.infinity;
    for (final face in candidates) {
      var score = (face.weight - weight).abs().toDouble();
      if (face.weight != weight) {
        final heavier = face.weight > weight;
        score += (weight > 500) == heavier ? 0 : 0.5;
      }
      if (face.italic != italic) score += 10000;
      if (score < bestScore) {
        best = face;
        bestScore = score;
      }
    }
    return best;
  }

  /// [primary] when it has a glyph for [codePoint], else the first fallback
  /// face that does, else [primary] (which draws `.notdef`).
  FontFace faceFor(int codePoint, FontFace primary) {
    if (primary.glyphOf(codePoint) != 0) return primary;
    for (final face in _fallbacks) {
      if (face.glyphOf(codePoint) != 0) return face;
    }
    return primary;
  }

  /// The face to draw a cluster of [codePoints] with: [primary] when it has
  /// a glyph for every one of them, else the first fallback face that does,
  /// else [faceFor] the first code point.
  ///
  /// For an [emoji] presentation cluster, faces with color glyphs that cover
  /// it come first, [primary] included; otherwise they come after every
  /// other fallback. Default ignorable code points (joiners, variation
  /// selectors) need no glyph, since shaping hides them.
  FontFace faceForAll(
    List<int> codePoints,
    FontFace primary, {
    bool emoji = false,
  }) {
    bool covers(FontFace face) {
      for (final cp in codePoints) {
        if (face.glyphOf(cp) == 0 &&
            !UnicodeProperties.isDefaultIgnorable(cp)) {
          return false;
        }
      }
      return true;
    }

    if (emoji) {
      if (primary.hasColorGlyphs && covers(primary)) return primary;
      for (final face in _fallbacks) {
        if (face.hasColorGlyphs && covers(face)) return face;
      }
    }
    if (covers(primary)) return primary;
    for (final face in _fallbacks) {
      if (!face.hasColorGlyphs && covers(face)) return face;
    }
    for (final face in _fallbacks) {
      if (face.hasColorGlyphs && covers(face)) return face;
    }
    return codePoints.isEmpty ? primary : faceFor(codePoints.first, primary);
  }
}
