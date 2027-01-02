import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/texture/page_upload.dart';
import 'package:scene_text/scene_text.dart';

/// The size of a bitmap glyph page in pixels.
const int kBitmapPageSize = 1024;

/// A bitmap color glyph (sbix, CBDT) at one level of detail in an RGBA
/// page: its texel rect, and the font-unit box the image covers.
final class BitmapGlyph {
  const BitmapGlyph(
    this.page,
    this.x,
    this.y,
    this.width,
    this.height,
    this.box,
  );

  final BitmapPage page;

  /// The image's texel rect in the page.
  final int x, y, width, height;

  /// Where the image goes in font units, y up: its top left corner and its
  /// signed size (a negative height runs down).
  final ({double xBearing, double yBearing, double width, double height}) box;
}

/// One page of premultiplied RGBA bitmap glyphs, packed on shelves with a
/// transparent texel between neighbors so bilinear samples at an image's
/// edge read transparency.
final class BitmapPage {
  BitmapPage._();

  final Uint8List _pixels = Uint8List(kBitmapPageSize * kBitmapPageSize * 4);
  final List<(int, int, int)> _shelves = []; // (y, height, next x)
  int _shelfTop = 0;
  int _lastUsed = 0;
  final PageUpload _upload = PageUpload(kBitmapPageSize, kBitmapPageSize, 4);
  gpu.Texture? _texture;

  void _clear() {
    _shelves.clear();
    _shelfTop = 0;
    _pixels.fillRange(0, _pixels.length, 0);
    _upload.resend();
  }

  (int, int)? _place(int width, int height) {
    for (var i = 0; i < _shelves.length; i++) {
      final (y, h, x) = _shelves[i];
      if (height <= h && height * 4 >= h * 3 && x + width <= kBitmapPageSize) {
        _shelves[i] = (y, h, x + width);
        return (x, y);
      }
    }
    if (_shelfTop + height > kBitmapPageSize || width > kBitmapPageSize) {
      return null;
    }
    final y = _shelfTop;
    _shelves.add((y, height, width));
    _shelfTop += height;
    return (0, y);
  }

  /// The page's texture, uploaded by [BitmapGlyphCache.flush].
  gpu.Texture get texture => _texture ??= gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    kBitmapPageSize,
    kBitmapPageSize,
    format: gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: false,
  )..restoreContents = _upload.resend;
}

/// Bitmap color glyphs, decoded from the strike a draw's size selects and
/// reduced by halving to the level whose pixels are the fewest still at
/// least the draw's, so bilinear sampling never shrinks an image more than
/// twofold.
///
/// Pages grow to [maxPages]; past that, the page drawn from least recently
/// (and not within the frames a GPU may still be reading) is emptied and its
/// glyphs decoded again on next use.
final class BitmapGlyphCache {
  BitmapGlyphCache._();

  /// The cache every canvas shares.
  static final BitmapGlyphCache instance = BitmapGlyphCache._();

  /// The most pages before the least recently used is reused.
  static int maxPages = 4;

  /// Frames a page must go undrawn before it is reused, covering the frames
  /// in flight.
  static const int _evictAfterFrames = 3;

  int _frame = 0;
  final List<BitmapPage> _pages = [];
  final Map<FontFace, Map<int, BitmapGlyph?>> _faces = Map.identity();

  /// The pages so far.
  List<BitmapPage> get pages => _pages;

  /// Uploads every page changed since the last flush. Call before encoding
  /// records that draw bitmap glyphs.
  /// With [newFrame] false, it stays within the current frame.
  void flush({bool newFrame = true}) {
    if (newFrame) _frame++;
    uploadPages([
      for (final page in _pages) (page._upload, page._pixels, page.texture),
    ]);
  }

  /// [glyph] of [face] for a draw at [ppem] device pixels per em, or null
  /// when the glyph has no bitmap the cache can decode.
  BitmapGlyph? glyph(FontFace face, int glyph, double ppem) {
    final image = bitmapImageOf(face, glyph, ppem);
    if (image == null) return null;
    final level = bitmapLevelFor(image, face.unitsPerEm, ppem);
    // The strike is known by its image's pixel size. Glyph ids fit 16 bits,
    // sizes 14 and levels 4; arithmetic keeps the key exact on the web.
    final key =
        ((glyph * 16384 + image.width.clamp(0, 16383)) * 16384 +
                image.height.clamp(0, 16383)) *
            16 +
        level;
    final glyphs = _faces.putIfAbsent(face, () => {});
    if (glyphs.containsKey(key)) {
      final entry = glyphs[key];
      entry?.page._lastUsed = _frame;
      return entry;
    }
    final entry = glyphs[key] = _decode(image, level);
    entry?.page._lastUsed = _frame;
    return entry;
  }

  BitmapGlyph? _decode(GlyphImage image, int level) {
    final pixels = image.decode();
    if (pixels == null) return null;
    final (w, h, rgba) = bitmapLevel(pixels, level);
    if (w + 2 > kBitmapPageSize || h + 2 > kBitmapPageSize) return null;
    BitmapPage? page;
    (int, int)? at;
    for (final p in _pages) {
      at = p._place(w + 2, h + 2);
      if (at != null) {
        page = p;
        break;
      }
    }
    if (at == null) {
      page = _pages.length < maxPages ? BitmapPage._() : _evict();
      if (page == null) return null;
      if (!_pages.contains(page)) _pages.add(page);
      at = page._place(w + 2, h + 2);
      if (at == null) return null;
    }
    final x = at.$1 + 1, y = at.$2 + 1;
    for (var row = 0; row < h; row++) {
      page!._pixels.setRange(
        ((y + row) * kBitmapPageSize + x) * 4,
        ((y + row) * kBitmapPageSize + x + w) * 4,
        rgba,
        row * w * 4,
      );
    }
    page!._upload.mark(x, y, w, h);
    return BitmapGlyph(page, x, y, w, h, image.extents);
  }

  BitmapPage? _evict() {
    BitmapPage? oldest;
    for (final page in _pages) {
      if (_frame - page._lastUsed < _evictAfterFrames) continue;
      if (oldest == null || page._lastUsed < oldest._lastUsed) oldest = page;
    }
    if (oldest == null) return null;
    for (final glyphs in _faces.values) {
      glyphs.removeWhere((_, entry) => identical(entry?.page, oldest));
    }
    oldest._clear();
    return oldest;
  }
}

/// The bitmap [face] paints for [glyph] from the strike for [ppem] device
/// pixels per em, or null when the glyph paints none.
GlyphImage? bitmapImageOf(FontFace face, int glyph, double ppem) {
  final grab = _ImageGrabber();
  face.paintGlyph(glyph, grab, ppem: math.max(1, ppem.ceil()));
  return grab.image;
}

/// The level of [image] a draw at [ppem] device pixels per em samples: the
/// most halvings that keep the image at least as many pixels across as the
/// draw covers.
int bitmapLevelFor(GlyphImage image, int unitsPerEm, double ppem) {
  final drawn = image.extents.width.abs() * ppem / unitsPerEm;
  var level = 0;
  var size = image.width;
  while (level < 15 && size >= 2 && size / 2 >= drawn) {
    size = (size + 1) >> 1;
    level++;
  }
  return level;
}

/// [pixels] premultiplied and halved [level] times by box filtering, as
/// (width, height, RGBA). A halving averages the source pixels each output
/// pixel covers, so an odd edge keeps its own color.
(int, int, Uint8List) bitmapLevel(GlyphPixels pixels, int level) {
  var w = pixels.width, h = pixels.height;
  var rgba = Uint8List(w * h * 4);
  for (var p = 0; p < w * h * 4; p += 4) {
    final a = pixels.rgba[p + 3];
    rgba[p] = (pixels.rgba[p] * a + 127) ~/ 255;
    rgba[p + 1] = (pixels.rgba[p + 1] * a + 127) ~/ 255;
    rgba[p + 2] = (pixels.rgba[p + 2] * a + 127) ~/ 255;
    rgba[p + 3] = a;
  }
  for (var l = 0; l < level; l++) {
    final nw = (w + 1) >> 1, nh = (h + 1) >> 1;
    final out = Uint8List(nw * nh * 4);
    for (var y = 0; y < nh; y++) {
      final y1 = math.min(2 * y + 1, h - 1);
      for (var x = 0; x < nw; x++) {
        final x1 = math.min(2 * x + 1, w - 1);
        final n = (x1 - 2 * x + 1) * (y1 - 2 * y + 1);
        for (var c = 0; c < 4; c++) {
          var sum = 0;
          for (var sy = 2 * y; sy <= y1; sy++) {
            for (var sx = 2 * x; sx <= x1; sx++) {
              sum += rgba[(sy * w + sx) * 4 + c];
            }
          }
          out[(y * nw + x) * 4 + c] = (sum + n ~/ 2) ~/ n;
        }
      }
    }
    w = nw;
    h = nh;
    rgba = out;
  }
  return (w, h, rgba);
}

final class _ImageGrabber implements GlyphPainter {
  GlyphImage? image;

  @override
  void paintImage(GlyphImage image) => this.image ??= image;

  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) {}

  @override
  void popTransform() {}

  @override
  void pushClipGlyph(int glyph) {}

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {}

  @override
  void popClip() {}

  @override
  void paintColor(PaintColor color) {}

  @override
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {}

  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {}

  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {}

  @override
  void pushGroup() {}

  @override
  void popGroup(CompositeMode mode) {}
}
