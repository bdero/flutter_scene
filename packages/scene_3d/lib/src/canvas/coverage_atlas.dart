// Paths rasterized on the GPU with exact area coverage into shared atlas
// pages: each flattened edge adds the signed area right of it in every pixel
// of its rows by additive blending into a half-float page, as the CPU
// accumulator does in a running sum (lib/src/text/glyph_raster.dart). Drawn
// as one quad whose shader applies the fill rule.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_3d/src/canvas/canvas_shaders.dart'
    show loadedCanvasShaderLibrary;
import 'package:scene_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_core/src/base/geometry.dart';

/// Pixels along each side of a coverage atlas page.
const int kCoverageAtlasPageSize = 1024;

/// A path accumulated into a coverage atlas page: its pixels there, where
/// they land in the path's coordinates, and its fill rule.
@internal
final class CoveragePath {
  CoveragePath(
    this.page,
    this.x,
    this.y,
    this.width,
    this.height,
    this.bounds, {
    required this.evenOdd,
  });

  /// The page holding it.
  final CoverageAtlasPage page;

  /// Its pixels in the page.
  final int x, y, width, height;

  /// The rect its pixels cover, in the path's coordinates.
  final Rect2D bounds;

  /// Whether it fills even-odd rather than non-zero.
  final bool evenOdd;
}

/// One page of accumulated coverage: winding-weighted area in red.
@internal
final class CoverageAtlasPage {
  CoverageAtlasPage._();

  final List<(int, int, int)> _shelves = []; // (y, height, next x)
  int _shelfTop = 0;
  int _lastUsed = 0;
  bool _cleared = false;
  // Edges waiting to accumulate: from (2), to (2), the region's right side,
  // and padding to a vec4 pair.
  final List<double> _edges = [];

  /// The page's texture, a half-float render target created on first use.
  late final gpu.Texture texture = gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    kCoverageAtlasPageSize,
    kCoverageAtlasPageSize,
    format: gpu.PixelFormat.r16g16b16a16Float,
    enableRenderTargetUsage: true,
    enableShaderReadUsage: true,
  );

  (int, int)? _place(int width, int height) {
    for (var i = 0; i < _shelves.length; i++) {
      final (y, h, x) = _shelves[i];
      if (height <= h &&
          height * 4 >= h * 3 &&
          x + width <= kCoverageAtlasPageSize) {
        _shelves[i] = (y, h, x + width);
        return (x, y);
      }
    }
    if (_shelfTop + height > kCoverageAtlasPageSize ||
        width > kCoverageAtlasPageSize) {
      return null;
    }
    final y = _shelfTop;
    _shelves.add((y, height, width));
    _shelfTop += height;
    return (0, y);
  }
}

/// Paths accumulated on the GPU at a scale, cached by path, scale and what
/// else decides their coverage. Pages not drawn from for a few frames give
/// way to new ones once [maxPages] are full.
// TODO(coverage-atlas-tiling): bin edges into tiles with each tile's
// backdrop winding (on the CPU, then in compute on Metal, Vulkan and
// WebGPU), so a wide path stops drawing every edge's span out to its
// region's right side, and strokes accumulate their outline rather than
// overlapping strip triangles that add half-float rounding.
@internal
final class CoverageAtlas {
  CoverageAtlas._();

  /// The atlas every list draws from.
  static final CoverageAtlas instance = CoverageAtlas._();

  /// The most pages the atlas holds.
  static int maxPages = 4;

  static const int _evictAfterFrames = 3;

  int _frame = 0;
  final List<CoverageAtlasPage> _pages = [];
  final Expando<Map<Object, CoveragePath?>> _paths = Expando('CoverageAtlas');

  /// [path] accumulated for [scale] device pixels per path unit, cached
  /// under [key], from the polygons [outline] gives in path units, filled
  /// under [evenOdd] or non-zero. Null when it does not fit a page. It
  /// accumulates at the next [flush].
  CoveragePath? lookup(
    Object path,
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
    return cache[fullKey] = _queue(outline(), scale, evenOdd);
  }

  CoveragePath? _queue(List<Float64List> polygons, double scale, bool evenOdd) {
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
    if (width > kCoverageAtlasPageSize || height > kCoverageAtlasPageSize) {
      return null;
    }
    final placed = _allocate(width, height);
    if (placed == null) return null;
    final (page, px, py) = placed;
    final edges = page._edges;
    final ox = px - x0.toDouble(), oy = py - y0.toDouble();
    final regionRight = (px + width).toDouble();
    for (final p in polygons) {
      final n = p.length ~/ 2;
      if (n < 3) continue;
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        final ay = p[i * 2 + 1] * scale + oy, by = p[j * 2 + 1] * scale + oy;
        if (ay == by) continue;
        edges
          ..add(p[i * 2] * scale + ox)
          ..add(ay)
          ..add(p[j * 2] * scale + ox)
          ..add(by)
          ..add(regionRight)
          ..add(0)
          ..add(0)
          ..add(0);
      }
    }
    page._lastUsed = _frame;
    return CoveragePath(
      page,
      px,
      py,
      width,
      height,
      Rect2D.fromLTRB(x0 / scale, y0 / scale, x1 / scale, y1 / scale),
      evenOdd: evenOdd,
    );
  }

  (CoverageAtlasPage, int, int)? _allocate(int width, int height) {
    for (final page in _pages) {
      final at = page._place(width, height);
      if (at != null) return (page, at.$1, at.$2);
    }
    if (_pages.length >= maxPages) {
      // The least recently drawn page, when nothing has drawn from it for a
      // few frames, gives way to a new one.
      final oldest = _pages.reduce(
        (a, b) => a._lastUsed <= b._lastUsed ? a : b,
      );
      if (_frame - oldest._lastUsed < _evictAfterFrames) return null;
      _pages.remove(oldest);
    }
    final page = CoverageAtlasPage._();
    _pages.add(page);
    // Dropped, so each path on it accumulates again at its next lookup.
    page.texture.restoreContents = () => _pages.remove(page);
    final at = page._place(width, height)!;
    return (page, at.$1, at.$2);
  }

  static gpu.BufferView? _quad;
  static final Float32List _info = Float32List(4);
  static final gpu.ColorBlendEquation _add = gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: gpu.BlendFactor.one,
    destinationColorBlendFactor: gpu.BlendFactor.one,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: gpu.BlendFactor.one,
    destinationAlphaBlendFactor: gpu.BlendFactor.one,
  );

  static final VertexLayoutDescriptor _layout = VertexLayoutDescriptor(
    buffers: [
      const VertexBufferDescriptor(
        strideInBytes: 8,
        attributes: [
          VertexAttributeDescriptor(
            name: 'corner',
            format: gpu.VertexFormat.float32x2,
          ),
        ],
      ),
      const VertexBufferDescriptor(
        strideInBytes: 32,
        stepMode: gpu.VertexStepMode.instance,
        attributes: [
          VertexAttributeDescriptor(
            name: 'i_edge',
            format: gpu.VertexFormat.float32x4,
          ),
          VertexAttributeDescriptor(
            name: 'i_region',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 16,
          ),
        ],
      ),
    ],
  );

  /// Starts a new frame and accumulates the paths queued since the last
  /// call. Call before opening a render pass that draws them.
  /// With [newFrame] false, it stays within the current frame.
  void flush({bool newFrame = true}) {
    if (newFrame) _frame++;
    final library = loadedCanvasShaderLibrary;
    if (library == null) return;
    for (final page in _pages) {
      if (page._edges.isEmpty) continue;
      final vertex = library['CanvasCoverageVertex']!;
      final fragment = library['CanvasCoverageFragment']!;
      final commandBuffer = gpu.gpuContext.createCommandBuffer();
      final pass = commandBuffer.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: page.texture,
            loadAction: page._cleared
                ? gpu.LoadAction.load
                : gpu.LoadAction.clear,
          ),
        ),
      );
      page._cleared = true;
      pass
        ..bindPipeline(resolvePipeline(vertex, fragment, vertexLayout: _layout))
        ..setCullMode(gpu.CullMode.none)
        ..setColorBlendEnable(true)
        ..setColorBlendEquation(_add);
      bindVertexBufferCompat(pass, _unitQuad(), 6);
      final edges = Float32List.fromList(page._edges);
      final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
        ByteData.sublistView(edges),
      );
      pass.bindVertexBuffer(
        gpu.BufferView(
          buffer,
          offsetInBytes: 0,
          lengthInBytes: edges.lengthInBytes,
        ),
        slot: 1,
      );
      _info
        ..[0] = kCoverageAtlasPageSize.toDouble()
        ..[1] = kCoverageAtlasPageSize.toDouble();
      final info = gpu.gpuContext.createDeviceBufferWithCopy(
        ByteData.sublistView(_info),
      );
      pass.bindUniform(
        vertex.cachedUniformSlot('CoverageInfo'),
        gpu.BufferView(info, offsetInBytes: 0, lengthInBytes: 16),
      );
      drawCompat(pass, 6, instanceCount: edges.length ~/ 8);
      rendererSubmissions.submit(commandBuffer);
      page._edges.clear();
    }
  }

  static gpu.BufferView _unitQuad() {
    final cached = _quad;
    if (cached != null) return cached;
    final corners = Float32List.fromList(const <double>[
      0, 0, 1, 0, 0, 1, //
      0, 1, 1, 0, 1, 1, //
    ]);
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(corners),
    );
    return _quad = gpu.BufferView(
      buffer,
      offsetInBytes: 0,
      lengthInBytes: corners.lengthInBytes,
    );
  }
}
