import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/texture/page_upload.dart';
import 'package:scene_3d/src/text/glyph_raster.dart';
import 'package:scene_text/scene_text.dart';

/// Horizontal subpixel positions per pixel the atlas rasterizes.
const int kAtlasPhases = 4;

/// The size of an atlas page in pixels.
const int kAtlasPageSize = 1024;

/// A glyph rasterized into an atlas page: where it sits in the page, and
/// where its pixels go relative to the glyph origin snapped to the pixel
/// grid.
final class AtlasGlyph {
  const AtlasGlyph(
    this.page,
    this.x,
    this.y,
    this.width,
    this.height,
    this.left,
    this.top,
  );

  final AtlasPage page;

  /// The glyph's pixel rect in the page.
  final int x, y, width, height;

  /// The offset of the rect's top left from the snapped origin, in pixels,
  /// y down.
  final int left, top;
}

/// One atlas texture, its glyphs packed on shelves.
final class AtlasPage {
  AtlasPage._();

  // One coverage byte per pixel, which the text atlas pipeline reads.
  final Uint8List _pixels = Uint8List(kAtlasPageSize * kAtlasPageSize);
  final List<(int, int, int)> _shelves = []; // (y, height, next x)
  int _shelfTop = 0;

  // The last frame a glyph on the page was drawn.
  int _lastUsed = 0;

  // Empties the page for reuse.
  void _clear() {
    _shelves.clear();
    _shelfTop = 0;
    _pixels.fillRange(0, _pixels.length, 0);
    _upload.resend();
  }

  final PageUpload _upload = PageUpload(kAtlasPageSize, kAtlasPageSize, 1);
  gpu.Texture? _texture;

  /// Where a [width] by [height] rect fits, or null when the page is full.
  (int, int)? _place(int width, int height) {
    for (var i = 0; i < _shelves.length; i++) {
      final (y, h, x) = _shelves[i];
      if (height <= h && height * 4 >= h * 3 && x + width <= kAtlasPageSize) {
        _shelves[i] = (y, h, x + width);
        return (x, y);
      }
    }
    if (_shelfTop + height > kAtlasPageSize || width > kAtlasPageSize) {
      return null;
    }
    final y = _shelfTop;
    _shelves.add((y, height, width));
    _shelfTop += height;
    return (0, y);
  }

  /// The page's texture, uploaded by [GlyphAtlas.flush].
  gpu.Texture get texture => _texture ??= gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    kAtlasPageSize,
    kAtlasPageSize,
    format: gpu.PixelFormat.r8UNormInt,
    enableRenderTargetUsage: false,
  )..restoreContents = _upload.resend;
}

/// Glyphs rasterized with exact area coverage at fixed pixel sizes and
/// [kAtlasPhases] horizontal subpixel phases, for small screen-aligned text.
///
/// Entries are keyed by face, glyph, size in pixels per em (to a quarter
/// pixel) and phase. Sizes must not follow an animated scale, or every frame
/// mints new entries; the router sends such text to the curve lane.
///
/// Pages grow to [maxPages]; past that, the page drawn from least recently
/// (and not within the frames a GPU may still be reading) is emptied and its
/// glyphs rasterized again on next use.
final class GlyphAtlas {
  GlyphAtlas._();

  /// The most pages before the least recently used is reused.
  static int maxPages = 4;

  /// Frames a page must go undrawn before it is reused, covering the frames
  /// in flight.
  static const int _evictAfterFrames = 3;

  int _frame = 0;

  /// The number of pages emptied for reuse so far.
  int get evictions => _evictions;
  int _evictions = 0;

  /// The atlas every canvas shares.
  static final GlyphAtlas instance = GlyphAtlas._();

  final List<AtlasPage> _pages = [];
  final Map<FontFace, Map<int, AtlasGlyph?>> _faces = Map.identity();

  /// The pages so far.
  List<AtlasPage> get pages => _pages;

  /// Uploads every page changed since the last flush. Call before encoding
  /// records that draw from the atlas.
  /// With [newFrame] false, it stays within the current frame.
  void flush({bool newFrame = true}) {
    if (newFrame) _frame++;
    uploadPages([
      for (final page in _pages) (page._upload, page._pixels, page.texture),
    ]);
  }

  /// The number of entries, empty glyphs included.
  int get entryCount {
    var n = 0;
    for (final glyphs in _faces.values) {
      n += glyphs.length;
    }
    return n;
  }

  /// [glyph] of [face] at [ppem] pixels per em and subpixel [phase], or null
  /// when it has no ink.
  AtlasGlyph? glyph(FontFace face, int glyph, double ppem, int phase) {
    final quarter = (ppem * 4).round();
    // Glyph ids fit 16 bits and quarter pixel sizes 14, leaving 2 for the
    // phase, all inside 32 bits for the web.
    final key = (glyph * 16384 + quarter.clamp(0, 16383)) * 4 + phase;
    final glyphs = _faces.putIfAbsent(face, () => {});
    if (glyphs.containsKey(key)) {
      final entry = glyphs[key];
      entry?.page._lastUsed = _frame;
      return entry;
    }
    final entry = glyphs[key] = _rasterize(face, glyph, quarter / 4, phase);
    entry?.page._lastUsed = _frame;
    return entry;
  }

  // The least recently drawn page old enough to reuse, emptied and with its
  // entries forgotten, or null when every page is in recent use.
  AtlasPage? _evict() {
    AtlasPage? oldest;
    for (final page in _pages) {
      if (_frame - page._lastUsed < _evictAfterFrames) continue;
      if (oldest == null || page._lastUsed < oldest._lastUsed) oldest = page;
    }
    if (oldest == null) return null;
    for (final glyphs in _faces.values) {
      glyphs.removeWhere((_, entry) => identical(entry?.page, oldest));
    }
    oldest._clear();
    _evictions++;
    return oldest;
  }

  AtlasGlyph? _rasterize(FontFace face, int glyph, double ppem, int phase) {
    final outline = face.outline(glyph);
    if (outline.isEmpty) return null;
    final scale = ppem / face.unitsPerEm;
    final shift = phase / kAtlasPhases;
    final b = outline.controlBounds;
    // Pixels relative to the snapped origin, padded by one so coverage at
    // the edges is not cut.
    final left = (b.left * scale + shift).floor() - 1;
    final right = (b.right * scale + shift).ceil() + 1;
    final top = (-b.top * scale).floor() - 1;
    final bottom = (-b.bottom * scale).ceil() + 1;
    final width = right - left, height = bottom - top;
    if (width <= 0 || height <= 0) return null;
    if (width > kAtlasPageSize || height > kAtlasPageSize) return null;
    final raster = CoverageRaster(
      width,
      height,
      scale: scale,
      offsetX: shift - left,
      offsetY: -top.toDouble(),
      // A chord a tenth of a pixel off its curve moves an edge pixel's
      // coverage by up to a tenth, so flatten to well under a level.
      tolerance: 1 / 256,
    );
    outline.replay(raster);
    final coverage = raster.coverage();

    (int, int)? at;
    AtlasPage? page;
    for (final p in _pages) {
      at = p._place(width, height);
      if (at != null) {
        page = p;
        break;
      }
    }
    if (page == null) {
      page = _pages.length >= maxPages ? _evict() : null;
      if (page == null) {
        page = AtlasPage._();
        _pages.add(page);
      }
      at = page._place(width, height)!;
    }
    final (x, y) = at!;
    final pixels = page._pixels;
    for (var row = 0; row < height; row++) {
      final o = (y + row) * kAtlasPageSize + x;
      for (var col = 0; col < width; col++) {
        pixels[o + col] = math.min(
          255,
          (coverage[row * width + col] * 255).round(),
        );
      }
    }
    page._upload.mark(x, y, width, height);
    return AtlasGlyph(page, x, y, width, height, left, top);
  }
}
