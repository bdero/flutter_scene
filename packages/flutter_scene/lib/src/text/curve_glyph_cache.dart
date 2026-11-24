import 'dart:typed_data';

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/text/glyph_curves.dart';
import 'package:scene_text/scene_text.dart';

/// A glyph's place in the curve lane's data texture.
final class CurveGlyph {
  const CurveGlyph(this.location, this.xMin, this.yMin, this.xMax, this.yMax);

  /// The glyph's first texel.
  final int location;

  /// The curve extents in font units.
  final double xMin, yMin, xMax, yMax;
}

/// The curve lane's glyph data: every glyph drawn so far, encoded once per
/// face and glyph into one RGBA float32 texture.
///
/// Encoding is lazy and append-only, so texels a frame in flight reads never
/// change. The texture is [kGlyphDataWidth] texels wide and grows in height
/// by doubling.
final class CurveGlyphCache {
  CurveGlyphCache._();

  /// The cache every canvas shares.
  static final CurveGlyphCache instance = CurveGlyphCache._();

  final Map<FontFace, Map<int, CurveGlyph?>> _faces = Map.identity();
  Float32List _data = Float32List(kGlyphDataWidth * 16 * 4);
  int _used = 0;
  bool _dirty = false;
  gpu.Texture? _texture;
  int _textureRows = 0;

  /// The number of texels in use.
  int get texelCount => _used;

  /// The number of glyphs encoded, empty ones included.
  int get glyphCount {
    var n = 0;
    for (final glyphs in _faces.values) {
      n += glyphs.length;
    }
    return n;
  }

  /// [glyph] of [face], encoded on first use, or null when it has no
  /// curves.
  CurveGlyph? glyph(FontFace face, int glyph) {
    final glyphs = _faces.putIfAbsent(face, () => {});
    if (glyphs.containsKey(glyph)) return glyphs[glyph];
    final encoded = encodeGlyphCurves(
      face.outline(glyph),
      unitsPerEm: face.unitsPerEm,
    );
    // TODO(text-overlap-union): summed crossings over-cover the few pixels
    // where overlapping contours' edges cross (the clamp keeps interiors
    // right). Union the curves themselves (resolveFill does it for flattened
    // rings) by splitting quadratics at their crossings, so the lane stays
    // exact; the atlas raster has the same gap.
    if (encoded == null) return glyphs[glyph] = null;
    final location = append(encoded.texels);
    return glyphs[glyph] = CurveGlyph(
      location,
      encoded.xMin,
      encoded.yMin,
      encoded.xMax,
      encoded.yMax,
    );
  }

  /// Appends a self-contained block of texels, whose offsets are relative to
  /// its first texel, and returns the texel it starts at.
  int append(Float32List texels) {
    final location = _used;
    final needed = (location * 4) + texels.length;
    if (needed > _data.length) {
      var size = _data.length;
      while (size < needed) {
        size *= 2;
      }
      _data = Float32List(size)..setRange(0, _used * 4, _data);
    }
    _data.setRange(location * 4, needed, texels);
    _used += texels.length ~/ 4;
    _dirty = true;
    return location;
  }

  /// The data texture with every glyph encoded so far uploaded.
  // TODO(text-region-upload): copy only new rows with
  // CommandBuffer.copyBufferToTexture once the web shims support regions,
  // rather than rewriting the whole texture.
  gpu.Texture texture() {
    final rows = _data.length ~/ (kGlyphDataWidth * 4);
    var texture = _texture;
    if (texture == null || rows != _textureRows) {
      texture = _texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        kGlyphDataWidth,
        rows,
        format: gpu.PixelFormat.r32g32b32a32Float,
      );
      _textureRows = rows;
      _dirty = true;
    }
    if (_dirty) {
      texture.overwrite(ByteData.sublistView(_data));
      _dirty = false;
    }
    return texture;
  }
}
