// Paths rasterized once on the CPU with exact area coverage into shared
// atlas pages, for DrawList2D.drawPath's raster lane: complex vector art drawn
// as one textured quad, antialiased exactly without multisampling.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal, visibleForTesting;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:flutter_scene/src/text/glyph_raster.dart';

/// Pixels along each side of a path atlas page.
const int kPathAtlasPageSize = 1024;

/// A path rasterized into an atlas page: its pixels there, and where they
/// land in the path's own coordinates.
@internal
final class AtlasPath {
  AtlasPath(this.page, this.x, this.y, this.width, this.height, this.bounds);

  /// The page holding it.
  final PathAtlasPage page;

  /// Its pixels in the page.
  final int x, y, width, height;

  /// The rect its pixels cover, in the path's coordinates.
  final ui.Rect bounds;
}

/// One page of rasterized paths: white, premultiplied by coverage.
@internal
final class PathAtlasPage {
  PathAtlasPage._();

  final Uint8List _pixels = Uint8List(
    kPathAtlasPageSize * kPathAtlasPageSize * 4,
  );
  final List<(int, int, int)> _shelves = []; // (y, height, next x)
  int _shelfTop = 0;
  int _lastUsed = 0;
  // Rects rasterized since the last upload, as (x, y, width, height), and
  // whether the page has been uploaded whole once.
  final List<(int, int, int, int)> _dirty = [];
  bool _uploaded = false;
  gpu.Texture? _texture;

  /// The coverage at pixel ([x], [y]) of the page, from 0 to 255.
  @visibleForTesting
  int coverageAt(int x, int y) => _pixels[(y * kPathAtlasPageSize + x) * 4 + 3];

  /// The page's texture, created on first use.
  gpu.Texture get texture => _texture ??= gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    kPathAtlasPageSize,
    kPathAtlasPageSize,
    format: gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: false,
  );

  (int, int)? _place(int width, int height) {
    for (var i = 0; i < _shelves.length; i++) {
      final (y, h, x) = _shelves[i];
      if (height <= h &&
          height * 4 >= h * 3 &&
          x + width <= kPathAtlasPageSize) {
        _shelves[i] = (y, h, x + width);
        return (x, y);
      }
    }
    if (_shelfTop + height > kPathAtlasPageSize || width > kPathAtlasPageSize) {
      return null;
    }
    final y = _shelfTop;
    _shelves.add((y, height, width));
    _shelfTop += height;
    return (0, y);
  }

  /// The bytes the next upload sends: the whole page the first time, then
  /// only the rects rasterized since.
  @visibleForTesting
  int get pendingUploadBytes {
    if (!_uploaded) return _pixels.lengthInBytes;
    var bytes = 0;
    for (final (_, _, w, h) in _dirty) {
      bytes += w * h * 4;
    }
    return bytes;
  }

  /// Copies the page's new pixels into [staging] from [offset], each
  /// region's rows packed tight, and calls [copy] with where each region's
  /// bytes start in [staging] and where they land on the page; returns the
  /// offset past them. The whole page goes once, so the texels around each
  /// path (which linear filtering reads at its edges) start clear, then
  /// only the rects rasterized since.
  @visibleForTesting
  int stage(
    Uint8List staging,
    int offset,
    void Function(int offset, int length, int x, int y, int width, int height)
    copy,
  ) {
    if (!_uploaded) {
      staging.setRange(offset, offset + _pixels.lengthInBytes, _pixels);
      copy(
        offset,
        _pixels.lengthInBytes,
        0,
        0,
        kPathAtlasPageSize,
        kPathAtlasPageSize,
      );
      _uploaded = true;
      _dirty.clear();
      return offset + _pixels.lengthInBytes;
    }
    for (final (x, y, w, h) in _dirty) {
      final start = offset;
      for (var row = y; row < y + h; row++) {
        final from = (row * kPathAtlasPageSize + x) * 4;
        staging.setRange(offset, offset + w * 4, _pixels, from);
        offset += w * 4;
      }
      copy(start, offset - start, x, y, w, h);
    }
    _dirty.clear();
    return offset;
  }
}

/// Paths rasterized at a scale with exact area coverage, cached by path,
/// scale and fill rule. Pages not drawn from for a few frames are cleared
/// for reuse once [maxPages] are full.
@internal
final class PathAtlas {
  PathAtlas._();

  /// An atlas independent of [instance], for tests.
  @visibleForTesting
  PathAtlas.forTest();

  /// The atlas every list draws from.
  static final PathAtlas instance = PathAtlas._();

  /// The most pages the atlas holds.
  static int maxPages = 4;

  static const int _evictAfterFrames = 3;

  int _frame = 0;
  final List<PathAtlasPage> _pages = [];
  final Expando<Map<Object, AtlasPath?>> _paths = Expando('PathAtlas');

  /// The pages, for tests and diagnostics.
  List<PathAtlasPage> get pages => _pages;

  /// [path] rasterized for [scale] device pixels per path unit, cached
  /// under [key] (what else decides its coverage, such as the fill rule or
  /// stroke), from the polygons [outline] gives in path units, filled under
  /// [evenOdd] or non-zero. Null when it does not fit a page.
  AtlasPath? lookup(
    ui.Path path,
    Object key,
    double scale,
    List<Float64List> Function() outline, {
    required bool evenOdd,
  }) {
    final cache = _paths[path] ??= {};
    final fullKey = (key, scale, evenOdd);
    if (cache.containsKey(fullKey)) {
      final hit = cache[fullKey];
      if (hit == null || _pages.contains(hit.page)) {
        hit?.page._lastUsed = _frame;
        return hit;
      }
    }
    return cache[fullKey] = _rasterize(outline(), scale, evenOdd);
  }

  AtlasPath? _rasterize(
    List<Float64List> polygons,
    double scale,
    bool evenOdd,
  ) {
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (final p in polygons) {
      for (var i = 0; i < p.length; i += 2) {
        left = math.min(left, p[i]);
        right = math.max(right, p[i]);
        top = math.min(top, p[i + 1]);
        bottom = math.max(bottom, p[i + 1]);
      }
    }
    if (left > right) return null;
    // A pixel of margin past the bounds, on whole pixels of the scale.
    final x0 = (left * scale).floor() - 1, y0 = (top * scale).floor() - 1;
    final x1 = (right * scale).ceil() + 1, y1 = (bottom * scale).ceil() + 1;
    final width = x1 - x0, height = y1 - y0;
    if (width > kPathAtlasPageSize || height > kPathAtlasPageSize) {
      return null;
    }
    final (page, px, py) = _allocate(width, height) ?? (null, 0, 0);
    if (page == null) return null;
    // The raster flips y for outlines; feeding -y keeps y down.
    final raster = CoverageRaster(
      width,
      height,
      scale: scale,
      offsetX: -x0.toDouble(),
      offsetY: -y0.toDouble(),
    );
    for (final p in polygons) {
      if (p.length < 6) continue;
      raster.moveTo(p[0], -p[1]);
      for (var i = 2; i < p.length; i += 2) {
        raster.lineTo(p[i], -p[i + 1]);
      }
      raster.close();
    }
    final coverage = raster.coverage(evenOdd: evenOdd);
    final pixels = page._pixels;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final c = (coverage[y * width + x] * 255).round();
        final o = ((py + y) * kPathAtlasPageSize + px + x) * 4;
        pixels[o] = c;
        pixels[o + 1] = c;
        pixels[o + 2] = c;
        pixels[o + 3] = c;
      }
    }
    page
      .._dirty.add((px, py, width, height))
      .._lastUsed = _frame;
    return AtlasPath(
      page,
      px,
      py,
      width,
      height,
      ui.Rect.fromLTRB(x0 / scale, y0 / scale, x1 / scale, y1 / scale),
    );
  }

  (PathAtlasPage, int, int)? _allocate(int width, int height) {
    for (final page in _pages) {
      final at = page._place(width, height);
      if (at != null) return (page, at.$1, at.$2);
    }
    if (_pages.length < maxPages) {
      final page = PathAtlasPage._();
      _pages.add(page);
      final at = page._place(width, height)!;
      return (page, at.$1, at.$2);
    }
    // The least recently drawn page, when nothing has drawn from it for a
    // few frames, gives way to a new one; entries on it rasterize again on
    // next use.
    final oldest = _pages.reduce((a, b) => a._lastUsed <= b._lastUsed ? a : b);
    if (_frame - oldest._lastUsed < _evictAfterFrames) return null;
    _pages.remove(oldest);
    final page = PathAtlasPage._();
    _pages.add(page);
    final at = page._place(width, height)!;
    return (page, at.$1, at.$2);
  }

  /// Starts a new frame and uploads what was rasterized since the last
  /// call, in one submission. Call before opening a render pass that draws
  /// them.
  void flush() {
    _frame++;
    var total = 0;
    for (final page in _pages) {
      total += page.pendingUploadBytes;
    }
    if (total == 0) return;
    final staging = Uint8List(total);
    final buffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      total,
    );
    final commands = gpu.gpuContext.createCommandBuffer();
    var offset = 0;
    for (final page in _pages) {
      offset = page.stage(
        staging,
        offset,
        (start, length, x, y, width, height) => commands.copyBufferToTexture(
          gpu.BufferView(buffer, offsetInBytes: start, lengthInBytes: length),
          gpu.TextureRegion(
            page.texture,
            x: x,
            y: y,
            width: width,
            height: height,
          ),
        ),
      );
    }
    buffer
      ..overwrite(ByteData.sublistView(staging))
      ..flush();
    rendererSubmissions.submit(commands);
  }
}
