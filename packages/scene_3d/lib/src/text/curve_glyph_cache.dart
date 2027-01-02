import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/texture/page_upload.dart';
import 'package:scene_3d/src/text/glyph_curves.dart';
import 'package:scene_text/scene_text.dart';

/// The most rows of [kGlyphDataWidth] texels a glyph data page holds: 8 MB
/// of RGBA float, a height every device takes.
const int kGlyphDataPageRows = 512;

/// A glyph's place in the curve lane's data pages.
final class CurveGlyph {
  const CurveGlyph(
    this.page,
    this.location,
    this.xMin,
    this.yMin,
    this.xMax,
    this.yMax,
  );

  /// The page holding the glyph.
  final GlyphDataPage page;

  /// The glyph's first texel in [page].
  final int location;

  /// The curve extents in font units.
  final double xMin, yMin, xMax, yMax;
}

/// One RGBA float texture of glyph data blocks, [kGlyphDataWidth] texels
/// wide. It grows in height by doubling up to [kGlyphDataPageRows], and
/// blocks are appended, so texels a frame in flight reads never change.
final class GlyphDataPage {
  GlyphDataPage._();

  Float32List _data = Float32List(kGlyphDataWidth * 16 * 4);
  int _used = 0;
  int _lastUsed = 0;
  // The texels marked for upload, and what the texture of the current
  // height has yet to receive.
  int _marked = 0;
  PageUpload? _upload;
  gpu.Texture? _texture;

  /// The number of texels in use.
  int get texelCount => _used;

  bool _fits(int texels) =>
      _used + texels <= kGlyphDataWidth * kGlyphDataPageRows;

  int _append(Float32List texels) {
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
    return location;
  }

  void _clear() {
    _data = Float32List(kGlyphDataWidth * 16 * 4);
    _used = 0;
    _marked = 0;
  }

  /// The page's texture as of the last [CurveGlyphCache.flush].
  gpu.Texture get texture => _texture!;

  // What the next upload sends: the whole page into a new texture when its
  // height changed, else the rows holding texels appended since. Rows
  // already sent go again unchanged, so a frame in flight reads the same.
  (PageUpload, Uint8List, gpu.Texture) _pending() {
    final rows = _data.length ~/ (kGlyphDataWidth * 4);
    var upload = _upload;
    if (_texture == null || upload == null || upload.height != rows) {
      _texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        kGlyphDataWidth,
        rows,
        format: gpu.PixelFormat.r32g32b32a32Float,
        enableRenderTargetUsage: false,
      );
      upload = _upload = PageUpload(kGlyphDataWidth, rows, 16);
      _texture!.restoreContents = upload.resend;
    } else if (_used > _marked) {
      final first = _marked ~/ kGlyphDataWidth;
      final end = (_used + kGlyphDataWidth - 1) ~/ kGlyphDataWidth;
      upload.mark(0, first, kGlyphDataWidth, end - first);
    }
    _marked = _used;
    return (upload, Uint8List.sublistView(_data), _texture!);
  }
}

/// The curve lane's glyph data: every glyph drawn recently, encoded once per
/// face and glyph into pages of RGBA float texels.
///
/// Pages grow to [maxPages]; past that, the page drawn from least recently
/// (and not within the frames a GPU may still be reading) is emptied and the
/// glyphs on it encoded again on next use.
final class CurveGlyphCache {
  CurveGlyphCache._();

  /// The cache every canvas shares.
  static final CurveGlyphCache instance = CurveGlyphCache._();

  /// The most pages before the least recently used is reused. A frame that
  /// needs more takes more.
  static int maxPages = 4;

  /// Frames a page must go undrawn before it is reused, covering the frames
  /// in flight.
  static const int _evictAfterFrames = 3;

  int _frame = 0;
  final List<GlyphDataPage> _pages = [];
  final Map<FontFace, Map<int, CurveGlyph?>> _faces = Map.identity();
  final List<void Function(GlyphDataPage)> _evictionListeners = [];

  /// The pages so far.
  List<GlyphDataPage> get pages => _pages;

  /// The number of texels in use across pages.
  int get texelCount {
    var n = 0;
    for (final page in _pages) {
      n += page._used;
    }
    return n;
  }

  /// The number of glyphs encoded, empty ones included.
  int get glyphCount {
    var n = 0;
    for (final glyphs in _faces.values) {
      n += glyphs.length;
    }
    return n;
  }

  /// Calls [listener] with each page emptied for reuse, so caches of blocks
  /// on it forget them.
  void addEvictionListener(void Function(GlyphDataPage) listener) =>
      _evictionListeners.add(listener);

  /// Uploads every page changed since the last flush. Call before opening
  /// the render pass that encodes records drawing glyph data.
  /// With [newFrame] false, it stays within the current frame.
  void flush({bool newFrame = true}) {
    if (newFrame) _frame++;
    upload();
  }

  /// Uploads every page changed since its last upload, without starting a
  /// new frame. For drawers outside the canvas (text in the scene), which
  /// prepare before a render pass opens but do not pace eviction.
  void upload() {
    uploadPages([for (final page in _pages) page._pending()]);
  }

  /// Marks [page] drawn this frame.
  void touch(GlyphDataPage page) => page._lastUsed = _frame;

  /// [glyph] of [face], encoded on first use, or null when it has no
  /// curves.
  CurveGlyph? glyph(FontFace face, int glyph) {
    final glyphs = _faces.putIfAbsent(face, () => {});
    if (glyphs.containsKey(glyph)) {
      final entry = glyphs[glyph];
      if (entry != null) touch(entry.page);
      return entry;
    }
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
    final placed = append(encoded.texels);
    if (placed == null) return glyphs[glyph] = null;
    return glyphs[glyph] = CurveGlyph(
      placed.$1,
      placed.$2,
      encoded.xMin,
      encoded.yMin,
      encoded.xMax,
      encoded.yMax,
    );
  }

  /// Appends a self-contained block of texels, whose offsets are relative to
  /// its first texel, and returns its page and first texel, or null when it
  /// is larger than a page.
  (GlyphDataPage, int)? append(Float32List texels) {
    final n = texels.length ~/ 4;
    if (n > kGlyphDataWidth * kGlyphDataPageRows) return null;
    GlyphDataPage? page;
    for (final p in _pages) {
      if (p._fits(n)) {
        page = p;
        break;
      }
    }
    if (page == null) {
      page = _pages.length < maxPages ? null : _evict();
      if (page == null) {
        page = GlyphDataPage._();
        _pages.add(page);
      }
    }
    touch(page);
    return (page, page._append(texels));
  }

  // The least recently drawn page old enough to reuse, emptied and with the
  // entries on it forgotten, or null when every page is in recent use.
  GlyphDataPage? _evict() {
    GlyphDataPage? oldest;
    for (final page in _pages) {
      if (_frame - page._lastUsed < _evictAfterFrames) continue;
      if (oldest == null || page._lastUsed < oldest._lastUsed) oldest = page;
    }
    if (oldest == null) return null;
    for (final glyphs in _faces.values) {
      glyphs.removeWhere((_, entry) => identical(entry?.page, oldest));
    }
    for (final listener in _evictionListeners) {
      listener(oldest);
    }
    oldest._clear();
    return oldest;
  }
}
