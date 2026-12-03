import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart' show Texture2D;
import 'package:vector_graphics_codec/vector_graphics_codec.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

import 'asset_keys.dart';

/// A vector drawing, as SVG compiles to it, that draws into a [DrawList2D]
/// on the GPU: filled and stroked paths, linear and radial gradients,
/// clips, group opacity, blend modes, luminance masks, patterns and
/// embedded images.
///
/// Drawings come in the compiled vector graphics format (`.vec`), which
/// `buildSvgs` writes in an app's build hook, so an app that loads them
/// carries no SVG parser. `parseSvg`, in
/// `package:flutter_scene_svg/svg_parser.dart`, compiles SVG source at
/// runtime instead.
///
/// It draws what Flutter's SVG rendering draws, from the same compiled
/// commands, with each path's geometry kept as compiled rather than read
/// back. Text is not drawn yet; [unsupported] names what a drawing skips.
///
/// {@category SVG}
final class SvgDrawing {
  SvgDrawing._(this._decoded, this._textures);

  /// Decodes [bytes] in the compiled vector graphics format, decoding its
  /// embedded images into textures.
  static Future<SvgDrawing> decode(Uint8List bytes) async {
    final decoded = _Decoded();
    final codec = const VectorGraphicsCodec();
    final data = ByteData.sublistView(bytes);
    var response = codec.decode(data, decoded);
    while (!response.complete) {
      response = codec.decode(data, decoded, response: response);
    }
    final textures = <int, gpu.Texture>{};
    for (final MapEntry(key: id, value: image) in decoded.images.entries) {
      try {
        final codec = await ui.instantiateImageCodec(image);
        final frame = await codec.getNextFrame();
        codec.dispose();
        final texture = await Texture2D.fromImage(frame.image);
        frame.image.dispose();
        textures[id] = texture.gpuTexture;
      } on Object {
        decoded.unsupported.add('undecodable image');
      }
    }
    return SvgDrawing._(decoded, textures);
  }

  /// Loads the drawing at asset [key] from [bundle] (the root bundle by
  /// default): a compiled `.vec` asset, or for a key ending in `.svg`, the
  /// drawing `buildSvgs` compiled from that source.
  static Future<SvgDrawing> loadAsset(String key, {AssetBundle? bundle}) async {
    final assetKey = key.endsWith('.svg') ? compiledSvgAssetKey(key) : key;
    final data = await (bundle ?? rootBundle).load(assetKey);
    return decode(Uint8List.sublistView(data));
  }

  final _Decoded _decoded;
  final Map<int, gpu.Texture> _textures;

  /// The drawing's size, its view box, in drawing units.
  ui.Size get size => ui.Size(_decoded.width, _decoded.height);

  /// What the drawing holds that it draws without, or draws approximately,
  /// for diagnostics.
  Set<String> get unsupported => _decoded.unsupported;

  /// Draws the drawing into [list] in the list's current space, one
  /// drawing unit to one list unit, clipped to its view box unless
  /// [clipToViewBox] is false.
  ///
  /// Curves flatten for the list's scale times [DrawList2D.curveScale], and
  /// group layers render at [DrawList2D.layerPixelRatio], so set both to the
  /// device pixels a list unit covers for edges as crisp as the display.
  void draw(DrawList2D list, {bool clipToViewBox = true}) {
    final saved = list.saveCount;
    list.save();
    if (clipToViewBox) {
      list.clipRect(Rect2D.fromLTWH(0, 0, _decoded.width, _decoded.height));
    }
    _replay(list, _decoded.commands);
    list.restoreToCount(saved);
  }

  void _replay(DrawList2D list, List<_Command> commands) {
    final d = _decoded;
    for (final command in commands) {
      switch (command) {
        case _DrawPath(:final path, :final paint, :final pattern):
          final p = paint == null ? _Paint.empty : d.paints[paint];
          if (pattern != null) {
            _drawPattern(list, d.paths[path], p, d.patterns[pattern]);
          } else {
            _drawPath(list, d.paths[path], p);
          }
        case _SaveLayer(:final paint):
          final p = d.paints[paint];
          list.saveLayer(
            opacity: p.color.a,
            blendMode: _supportedBlend(p.blendMode, 'layer blend mode'),
          );
        case _Clip(:final path):
          list
            ..save()
            ..clipCanvasPath(d.paths[path]);
        case _Restore():
          list.restore();
        case _Mask():
          list.saveLayer(
            blendMode: BlendMode2D.dstIn,
            alphaFromLuminance: true,
          );
        case _DrawImage(:final image, :final rect, :final transform):
          final texture = _textures[image];
          if (texture == null) continue;
          list.save();
          if (transform != null) _transform(list, transform);
          list.drawTextureRect(
            texture,
            Rect2D.fromLTWH(
              0,
              0,
              texture.width.toDouble(),
              texture.height.toDouble(),
            ),
            rect,
            // Flutter's SVG rendering draws images with a default paint,
            // which samples the nearest texel.
            filter: CanvasFilter.nearest,
          );
          list.restore();
      }
    }
  }

  void _drawPath(DrawList2D list, CanvasPath path, _Paint paint) {
    final mode = list.blendMode;
    list.blendMode = _supportedBlend(paint.blendMode, 'blend mode');
    list.drawCanvasPath(
      path,
      paint.color,
      strokeWidth: paint.stroke ? paint.strokeWidth : null,
      join: paint.join,
      cap: paint.cap,
      miterLimit: paint.miterLimit,
      gradient: paint.gradient == null
          ? null
          : _decoded.gradients[paint.gradient!],
    );
    list.blendMode = mode;
  }

  // Fills [path] with [pattern]'s tile repeated across it, each tile drawn
  // from its commands, as Flutter's SVG rendering fills with the tile's
  // image (which it rasterizes at one pixel per pattern unit, where this
  // stays sharp at any scale).
  void _drawPattern(
    DrawList2D list,
    CanvasPath path,
    _Paint paint,
    _Pattern? pattern,
  ) {
    if (pattern == null || pattern.width <= 0 || pattern.height <= 0) return;
    if (paint.stroke) {
      // TODO(svg-pattern-strokes): clip to the stroke's outline, which path
      // clips cannot yet take, to fill strokes with patterns.
      _decoded.unsupported.add('pattern strokes');
      return;
    }
    final saved = list.saveCount;
    list.save();
    if (!list.clipCanvasPath(path)) {
      list.restoreToCount(saved);
      return;
    }
    if (paint.color.a < 1) list.saveLayer(opacity: paint.color.a);
    final m = pattern.transform;
    // The pattern space box of the path's bounds, the tiles to cover.
    final a = m[0], b = m[1], c = m[4], dd = m[5], tx = m[12], ty = m[13];
    final det = a * dd - b * c;
    if (det == 0) {
      list.restoreToCount(saved);
      return;
    }
    final bounds = path.getBounds();
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (final (x, y) in [
      (bounds.left, bounds.top),
      (bounds.right, bounds.top),
      (bounds.left, bounds.bottom),
      (bounds.right, bounds.bottom),
    ]) {
      final px = (dd * (x - tx) - c * (y - ty)) / det;
      final py = (-b * (x - tx) + a * (y - ty)) / det;
      left = math.min(left, px);
      right = math.max(right, px);
      top = math.min(top, py);
      bottom = math.max(bottom, py);
    }
    final w = pattern.width, h = pattern.height;
    final i0 = (left / w).floor(), i1 = (right / w).ceil();
    final j0 = (top / h).floor(), j1 = (bottom / h).ceil();
    if ((i1 - i0) * (j1 - j0) > _maxPatternTiles) {
      // TODO(svg-pattern-tiles): fill very finely tiled patterns from one
      // rendered tile repeated by the sampler.
      _decoded.unsupported.add('patterns of more than $_maxPatternTiles tiles');
      list.restoreToCount(saved);
      return;
    }
    _transform(list, m);
    // The image Flutter's SVG rendering repeats covers the tile's first
    // period, drawn clipped to the pattern's rect.
    final tile = Rect2D.fromLTWH(
      pattern.x,
      pattern.y,
      w,
      h,
    ).intersect(Rect2D.fromLTWH(0, 0, w, h));
    for (var j = j0; j < j1; j++) {
      for (var i = i0; i < i1; i++) {
        list
          ..save()
          ..translate(i * w, j * h)
          ..clipRect(tile);
        _replay(list, pattern.commands);
        list.restore();
      }
    }
    list.restoreToCount(saved);
  }

  static const int _maxPatternTiles = 1024;

  BlendMode2D _supportedBlend(BlendMode2D mode, String what) {
    if (DrawList2D.supportsBlendMode(mode)) return mode;
    // TODO(svg-advanced-blend): draw the blend modes that read the
    // destination (multiply, screen, overlay and the rest).
    _decoded.unsupported.add('$what ${mode.name}');
    return BlendMode2D.srcOver;
  }

  static void _transform(DrawList2D list, Float64List m) =>
      list.transform(m[0], m[1], m[4], m[5], m[12], m[13]);
}

// A decoded paint.
final class _Paint {
  const _Paint({
    required this.color,
    this.stroke = false,
    this.strokeWidth = 0,
    this.cap = StrokeCap2D.butt,
    this.join = StrokeJoin2D.miter,
    this.miterLimit = 4,
    this.blendMode = BlendMode2D.srcOver,
    this.gradient,
  });

  // Flutter's default paint, opaque black.
  static const _Paint empty = _Paint(color: Rgba.fromArgb32(0xFF000000));

  final Rgba color;
  final bool stroke;
  final double strokeWidth;
  final StrokeCap2D cap;
  final StrokeJoin2D join;
  final double miterLimit;
  final BlendMode2D blendMode;
  final int? gradient;
}

sealed class _Command {
  const _Command();
}

final class _DrawPath extends _Command {
  const _DrawPath(this.path, this.paint, this.pattern);

  final int path;
  final int? paint;
  final int? pattern;
}

final class _SaveLayer extends _Command {
  const _SaveLayer(this.paint);

  final int paint;
}

final class _Clip extends _Command {
  const _Clip(this.path);

  final int path;
}

final class _Restore extends _Command {
  const _Restore();
}

final class _Mask extends _Command {
  const _Mask();
}

final class _DrawImage extends _Command {
  const _DrawImage(this.image, this.rect, this.transform);

  final int image;
  final Rect2D rect;
  final Float64List? transform;
}

// A pattern's tile, its rect and placement, and the commands drawing it.
final class _Pattern {
  _Pattern(this.x, this.y, this.width, this.height, this.transform);

  final double x;
  final double y;
  final double width;
  final double height;
  final Float64List transform;
  final List<_Command> commands = [];
}

// Everything a drawing holds, as the codec reports it.
final class _Decoded implements VectorGraphicsCodecListener {
  double width = 0;
  double height = 0;
  final List<_Paint> paints = [];
  final List<CanvasGradient> gradients = [];
  final List<CanvasPath> paths = [];
  final Map<int, Uint8List> images = {};
  final Map<int, _Pattern> patterns = {};
  final List<_Command> commands = [];
  final Set<String> unsupported = {};
  CanvasPath? _path;
  _Pattern? _pattern;

  // Commands go into the pattern being recorded, if any.
  List<_Command> get _commands => _pattern?.commands ?? commands;

  @override
  void onSize(double width, double height) {
    this.width = width;
    this.height = height;
  }

  @override
  void onPaintObject({
    required int color,
    required int? strokeCap,
    required int? strokeJoin,
    required int blendMode,
    required double? strokeMiterLimit,
    required double? strokeWidth,
    required int paintStyle,
    required int id,
    required int? shaderId,
  }) {
    final stroke = paintStyle == 1;
    paints.add(
      _Paint(
        color: Rgba.fromArgb32(color),
        stroke: stroke,
        // A missing or zero width is a hairline, as Flutter's default
        // stroke width.
        strokeWidth: stroke ? (strokeWidth ?? 0) : 0,
        cap: stroke && strokeCap != null
            ? StrokeCap2D.values[strokeCap]
            : StrokeCap2D.butt,
        join: stroke && strokeJoin != null
            ? StrokeJoin2D.values[strokeJoin]
            : StrokeJoin2D.miter,
        miterLimit: stroke ? (strokeMiterLimit ?? 4) : 4,
        // 0 is the format's unset blend mode.
        blendMode: blendMode == 0
            ? BlendMode2D.srcOver
            : BlendMode2D.values[blendMode],
        gradient: shaderId,
      ),
    );
  }

  @override
  void onPaintBlur(int paintId, double sigmaX, double sigmaY) {
    // TODO(svg-filters): blur layers with a Gaussian blur filter.
    if (sigmaX > 0 || sigmaY > 0) unsupported.add('blur filters');
  }

  @override
  void onLinearGradient(
    double fromX,
    double fromY,
    double toX,
    double toY,
    Int32List colors,
    Float32List? offsets,
    int tileMode,
    int id,
  ) {
    gradients.add(
      CanvasGradient.linear(
        Vector2(fromX, fromY),
        Vector2(toX, toY),
        [for (final c in colors) Rgba.fromArgb32(c)],
        stops: offsets?.toList(),
        tileMode: TileMode2D.values[tileMode],
      ),
    );
  }

  @override
  void onRadialGradient(
    double centerX,
    double centerY,
    double radius,
    double? focalX,
    double? focalY,
    Int32List colors,
    Float32List? offsets,
    Float64List? transform,
    int tileMode,
    int id,
  ) {
    final center = Vector2(centerX, centerY);
    final focal = focalX == null ? null : Vector2(focalX, focalY!);
    gradients.add(
      CanvasGradient.radial(
        center,
        radius,
        [for (final c in colors) Rgba.fromArgb32(c)],
        stops: offsets?.toList(),
        tileMode: TileMode2D.values[tileMode],
        focal: focal == center ? null : focal,
        transform: transform,
      ),
    );
  }

  @override
  void onPathStart(int id, int fillType) {
    final path = CanvasPath(fillType: PathFillType2D.values[fillType]);
    paths.add(path);
    _path = path;
  }

  @override
  void onPathMoveTo(double x, double y) => _path!.moveTo(x, y);

  @override
  void onPathLineTo(double x, double y) => _path!.lineTo(x, y);

  @override
  void onPathCubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) => _path!.cubicTo(x1, y1, x2, y2, x3, y3);

  @override
  void onPathClose() => _path!.close();

  @override
  void onPathFinished() => _path = null;

  @override
  void onDrawPath(int pathId, int? paintId, int? patternId) =>
      _commands.add(_DrawPath(pathId, paintId, patternId));

  @override
  void onDrawVertices(Float32List vertices, Uint16List? indices, int? paintId) {
    // Only the compiler's tessellating optimizer writes vertices, which the
    // build hook and runtime parser leave off.
    unsupported.add('vertices');
  }

  @override
  void onSaveLayer(int paintId) => _commands.add(_SaveLayer(paintId));

  @override
  void onClipPath(int pathId) => _commands.add(_Clip(pathId));

  @override
  void onRestoreLayer() {
    // A restore with a pattern open ends the pattern's tile.
    if (_pattern != null) {
      _pattern = null;
      return;
    }
    commands.add(const _Restore());
  }

  @override
  void onMask() => _commands.add(const _Mask());

  @override
  void onPatternStart(
    int patternId,
    double x,
    double y,
    double width,
    double height,
    Float64List transform,
  ) =>
      _pattern = patterns[patternId] = _Pattern(x, y, width, height, transform);

  @override
  void onTextConfig(
    String text,
    String? fontFamily,
    double xAnchorMultiplier,
    int fontWeight,
    double fontSize,
    int decoration,
    int decorationStyle,
    int decorationColor,
    int id,
  ) {}

  @override
  void onTextPosition(
    int textPositionId,
    double? x,
    double? y,
    double? dx,
    double? dy,
    bool reset,
    Float64List? transform,
  ) {}

  @override
  void onUpdateTextPosition(int textPositionId) {}

  @override
  void onDrawText(int textId, int? fillId, int? strokeId, int? patternId) {
    // TODO(svg-text): lay out and draw SVG text, through the 2D text lanes.
    unsupported.add('text');
  }

  @override
  void onImage(
    int imageId,
    int format,
    Uint8List data, {
    VectorGraphicsErrorListener? onError,
  }) => images[imageId] = data;

  @override
  void onDrawImage(
    int imageId,
    double x,
    double y,
    double width,
    double height,
    Float64List? transform,
  ) => _commands.add(
    _DrawImage(imageId, Rect2D.fromLTWH(x, y, width, height), transform),
  );
}
