import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;

import 'package:flutter_scene/src/canvas/canvas_encoder.dart';
import 'package:flutter_scene/src/canvas/canvas_gradient.dart';
import 'package:flutter_scene/src/canvas/canvas_shaders.dart'
    show canvasShadersReady;
import 'package:flutter_scene/src/canvas/coverage_atlas.dart';
import 'package:flutter_scene/src/canvas/polygons.dart';
import 'package:flutter_scene/src/canvas/polygon_fill.dart';
import 'package:flutter_scene/src/canvas/path_atlas.dart';
import 'package:flutter_scene/src/canvas/path_contours.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/canvas/stroke_paths.dart';
import 'package:flutter_scene/src/canvas/superellipse.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/text/bitmap_glyphs.dart';
import 'package:flutter_scene/src/text/color_glyph_cache.dart';
import 'package:flutter_scene/src/text/curve_glyph_cache.dart';
import 'package:flutter_scene/src/text/glyph_atlas.dart';
import 'package:scene_text/scene_text.dart';

/// An immediate-mode 2D draw list: textured and solid quads with a transform
/// stack, a tint, a blend mode and rectangular clips.
///
/// Every call appends one 64-byte record, and consecutive records that share
/// a texture, filter, blend mode and clip draw as one instanced call. So the
/// cost of a list is visible in its shape, and [runCount] says how many draws
/// it will take. Paths, layers and filters are not part of this API.
///
/// Coordinates are in whatever space the renderer maps the list through, for
/// example logical pixels with y down for a list drawn over a widget.
/// Transforms compose like `dart:ui`'s `Canvas`, so `translate` then `rotate`
/// rotates about the translated origin.
/// [DrawList2D.textContrast]'s default. With [kDefaultTextGamma], fitted so
/// Roboto at 11 to 16 px, white on black and black on white, carries within
/// 6.4% of the ink Flutter's own text does on macOS (examples/text_lab,
/// TEXT_LAB_GAMMA).
// TODO(text-gamma-tuning): fit per platform (Android, Windows, Linux, web),
// whose native text weights differ, and consider emboldening for the part of
// macOS's weight that is dilation rather than gamma.
const double kDefaultTextContrast = 1.5;

/// [DrawList2D.textGamma]'s default.
const double kDefaultTextGamma = 2.6;

/// How [DrawList2D.drawText] draws glyphs.
///
/// {@category 2D}
enum TextLane {
  /// The atlas for small text under a stable, screen-aligned scale, curves
  /// otherwise.
  auto,

  /// Glyphs rasterized on the CPU at exact pixel sizes, snapped to the pixel
  /// grid with quarter-pixel horizontal positions. Needs a uniform,
  /// unrotated scale; other transforms draw with [curves].
  atlas,

  /// Coverage computed per pixel from the glyph outlines, exact at any
  /// scale, rotation or perspective.
  curves,
}

/// The routing state [DrawList2D.drawText] keeps per layout, so each run
/// keeps its lane across small changes and leaves the atlas while the
/// layout's scale animates.
final class _TextRoute {
  _TextRoute(int runs) : atlas = List.filled(runs, false);

  double? scale;
  int stableDraws = 0;

  /// Per run, whether it is on the atlas.
  final List<bool> atlas;
}

/// An immediate list of 2D draws: quads, sprites, shapes, polygons and
/// text under a transform stack, tint, blend mode and rect clips, each
/// call writing GPU records in painter order.
///
/// A list is drawn by a `DrawList2DComponent` in a canvas layer, by
/// [CanvasRenderer] into a `dart:ui` canvas, or by [SceneCanvas].
///
/// {@category 2D}
final class DrawList2D {
  DrawList2D({int initialCapacity = 256})
    : records = QuadRecordList(initialCapacity: initialCapacity) {
    reset();
  }

  /// The records this list writes, in painter order.
  @internal
  final QuadRecordList records;

  // The current transform (a, b, c, d, tx, ty), mapping (x, y) to
  // (a x + c y + tx, b x + d y + ty), then the saved stack after it.
  Float64List _stack = Float64List(_kStateFloats * 8);
  int _depth = 0;

  // Per state: the transform (6), the clip in layer units (4, left > right
  // when absent), the tint (4).
  static const int _kStateFloats = 14;

  ui.BlendMode _blendMode = ui.BlendMode.srcOver;
  final List<ui.BlendMode> _savedBlendModes = [];

  /// Whether [mode] draws exactly with fixed-function blending, and so is
  /// accepted by [blendMode].
  static bool supportsBlendMode(ui.BlendMode mode) =>
      canvasBlendEquation(mode) != null;

  /// The number of records.
  int get length => records.length;

  /// The number of instanced draws the list will take.
  int get runCount => records.runCount;

  /// The current save depth.
  int get saveCount => _depth + 1;

  /// Empties the list and resets its state, keeping its storage.
  void reset() {
    records.reset();
    _depth = 0;
    _setIdentity(0);
    _stack[6] = 1;
    _stack[7] = 1;
    _stack[8] = 0;
    _stack[9] = 0;
    _stack[10] = 1;
    _stack[11] = 1;
    _stack[12] = 1;
    _stack[13] = 1;
    _blendMode = ui.BlendMode.srcOver;
    _savedBlendModes.clear();
    _overdrawDepths = 0;
  }

  // Overdraw-prevented draws so far, each drawn at its own depth.
  int _overdrawDepths = 0;

  /// Whether another draw can prevent overdraw before the list is reset.
  /// Each takes a distinct depth, and there are [kMaxOverdrawDepths].
  bool get canPreventOverdraw => _overdrawDepths < kMaxOverdrawDepths;

  void _setIdentity(int o) {
    final s = _stack;
    s[o] = 1;
    s[o + 1] = 0;
    s[o + 2] = 0;
    s[o + 3] = 1;
    s[o + 4] = 0;
    s[o + 5] = 0;
  }

  int get _o => _depth * _kStateFloats;

  /// Pushes the transform, clip, tint and blend mode.
  void save() {
    final o = _o;
    if (o + 2 * _kStateFloats > _stack.length) {
      final next = Float64List(_stack.length * 2)..setAll(0, _stack);
      _stack = next;
    }
    _stack.setRange(o + _kStateFloats, o + 2 * _kStateFloats, _stack, o);
    _depth++;
    _savedBlendModes.add(_blendMode);
  }

  /// Pops the state pushed by the matching [save]. Does nothing at depth 0.
  void restore() {
    if (_depth == 0) return;
    _depth--;
    _blendMode = _savedBlendModes.removeLast();
  }

  /// Restores until [saveCount] equals [count].
  void restoreToCount(int count) {
    while (saveCount > math.max(count, 1)) {
      restore();
    }
  }

  /// The blend mode for subsequent draws. Throws for a mode
  /// [supportsBlendMode] rejects.
  ui.BlendMode get blendMode => _blendMode;
  set blendMode(ui.BlendMode mode) {
    if (!supportsBlendMode(mode)) {
      throw ArgumentError.value(
        mode,
        'mode',
        'is not expressible with fixed-function blending',
      );
    }
    _blendMode = mode;
  }

  /// Multiplies subsequent draws by [color] (straight alpha), on top of the
  /// tint already in effect.
  void tint(ui.Color color) {
    final s = _stack;
    final o = _o + 10;
    s[o] *= color.r;
    s[o + 1] *= color.g;
    s[o + 2] *= color.b;
    s[o + 3] *= color.a;
  }

  /// Multiplies subsequent draws' alpha by [opacity].
  void opacity(double opacity) => _stack[_o + 13] *= opacity;

  /// Prepends a translation to the current transform.
  void translate(double dx, double dy) {
    final s = _stack;
    final o = _o;
    s[o + 4] += s[o] * dx + s[o + 2] * dy;
    s[o + 5] += s[o + 1] * dx + s[o + 3] * dy;
  }

  /// Prepends a scale to the current transform.
  void scale(double sx, [double? sy]) {
    final y = sy ?? sx;
    final s = _stack;
    final o = _o;
    s[o] *= sx;
    s[o + 1] *= sx;
    s[o + 2] *= y;
    s[o + 3] *= y;
  }

  /// Prepends a rotation by [radians] to the current transform, clockwise on
  /// screen in a y-down space.
  void rotate(double radians) {
    final c = math.cos(radians);
    final sn = math.sin(radians);
    transform(c, sn, -sn, c, 0, 0);
  }

  /// Prepends the affine transform mapping (x, y) to
  /// (a x + c y + tx, b x + d y + ty).
  void transform(double a, double b, double c, double d, double tx, double ty) {
    final s = _stack;
    final o = _o;
    final a0 = s[o], b0 = s[o + 1], c0 = s[o + 2], d0 = s[o + 3];
    s[o] = a0 * a + c0 * b;
    s[o + 1] = b0 * a + d0 * b;
    s[o + 2] = a0 * c + c0 * d;
    s[o + 3] = b0 * c + d0 * d;
    s[o + 4] += a0 * tx + c0 * ty;
    s[o + 5] += b0 * tx + d0 * ty;
  }

  /// Replaces the current transform.
  void setTransform(
    double a,
    double b,
    double c,
    double d,
    double tx,
    double ty,
  ) {
    final s = _stack;
    final o = _o;
    s[o] = a;
    s[o + 1] = b;
    s[o + 2] = c;
    s[o + 3] = d;
    s[o + 4] = tx;
    s[o + 5] = ty;
  }

  /// The current transform as (a, b, c, d, tx, ty).
  List<double> get currentTransform {
    final o = _o;
    return List<double>.unmodifiable(_stack.sublist(o, o + 6));
  }

  /// Whether the current transform keeps rectangles axis-aligned, which a
  /// clip needs.
  bool get isAxisAligned {
    final o = _o;
    final s = _stack;
    return (s[o + 1] == 0 && s[o + 2] == 0) || (s[o] == 0 && s[o + 3] == 0);
  }

  /// Intersects the clip with [rect] in the current space. Returns false and
  /// leaves the clip unchanged when the transform rotates or skews, since
  /// only axis-aligned clips are supported.
  bool clipRect(ui.Rect rect) {
    if (!isAxisAligned) return false;
    final s = _stack;
    final o = _o;
    final x0 = s[o] * rect.left + s[o + 2] * rect.top + s[o + 4];
    final y0 = s[o + 1] * rect.left + s[o + 3] * rect.top + s[o + 5];
    final x1 = s[o] * rect.right + s[o + 2] * rect.bottom + s[o + 4];
    final y1 = s[o + 1] * rect.right + s[o + 3] * rect.bottom + s[o + 5];
    var left = math.min(x0, x1);
    var top = math.min(y0, y1);
    var right = math.max(x0, x1);
    var bottom = math.max(y0, y1);
    if (s[o + 6] <= s[o + 8]) {
      left = math.max(left, s[o + 6]);
      top = math.max(top, s[o + 7]);
      right = math.min(right, s[o + 8]);
      bottom = math.min(bottom, s[o + 9]);
      if (right < left) right = left;
      if (bottom < top) bottom = top;
    }
    s[o + 6] = left;
    s[o + 7] = top;
    s[o + 8] = right;
    s[o + 9] = bottom;
    return true;
  }

  /// Fills [rect] with [color], or strokes it when [strokeWidth] is given (0
  /// strokes a one-pixel hairline).
  ///
  /// By default a fill is one quad with hard edges, the cheapest way to draw
  /// a rect and exact when its edges land on pixel boundaries. With
  /// [antiAlias], or when stroking, it is an analytic shape with
  /// antialiased edges and the same coverage Flutter's canvas gives it,
  /// [join] shaping the stroke's corners ([miterLimit] below the square root
  /// of two turns a miter into a bevel, as on the canvas). A [gradient]
  /// fills it in place of [color], whose alpha it keeps as its opacity, and
  /// makes it an analytic shape.
  void drawRect(
    ui.Rect rect,
    ui.Color color, {
    bool antiAlias = false,
    double? strokeWidth,
    CanvasStrokeJoin join = CanvasStrokeJoin.miter,
    double miterLimit = 4,
    CanvasGradient? gradient,
  }) {
    if (antiAlias || strokeWidth != null || gradient != null) {
      _shape(
        type: CanvasShapeType.rect,
        centerX: rect.center.dx,
        centerY: rect.center.dy,
        halfWidth: rect.width / 2,
        halfHeight: rect.height / 2,
        strokeWidth: strokeWidth,
        join: join == CanvasStrokeJoin.miter && miterLimit < math.sqrt2
            ? CanvasStrokeJoin.bevel
            : join,
        pixelMinimum: strokeWidth == null
            ? CanvasPixelMinimum.scaleAlpha
            : CanvasPixelMinimum.none,
        color: color,
        gradient: gradient,
      );
      return;
    }
    _quad(
      texture: null,
      filter: CanvasFilter.linear,
      x: rect.left,
      y: rect.top,
      w: rect.width,
      h: rect.height,
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: color.r,
      g: color.g,
      b: color.b,
      a: color.a,
      flags: kQuadFlagSolid,
    );
  }

  /// Fills a circle, or strokes it when [strokeWidth] is given, with
  /// antialiased edges matching Flutter's canvas, in [gradient] when given
  /// (see [drawRect]).
  void drawCircle(
    ui.Offset center,
    double radius,
    ui.Color color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) {
    _shape(
      type: CanvasShapeType.circle,
      centerX: center.dx,
      centerY: center.dy,
      halfWidth: radius,
      halfHeight: radius,
      strokeWidth: strokeWidth,
      color: color,
      gradient: gradient,
    );
  }

  /// Fills a circle, or strokes it when [strokeWidth] is given, antialiased
  /// the way Flutter's canvas does where it draws no distance fields (see
  /// [CanvasShapeType.analyticCircle]).
  @internal
  void drawAnalyticCircle(
    ui.Offset center,
    double radius,
    ui.Color color, {
    double? strokeWidth,
  }) {
    _shape(
      type: CanvasShapeType.analyticCircle,
      centerX: center.dx,
      centerY: center.dy,
      halfWidth: radius,
      halfHeight: radius,
      strokeWidth: strokeWidth,
      color: color,
    );
  }

  /// Fills the oval inscribed in [rect], or strokes it when [strokeWidth] is
  /// given, with antialiased edges matching Flutter's canvas, in [gradient]
  /// when given (see [drawRect]).
  void drawOval(
    ui.Rect rect,
    ui.Color color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) {
    // A circle when it can be, as on the canvas.
    if (isSquareAsFloats(rect) &&
        (strokeWidth == null || strokeWidth < rect.width)) {
      drawCircle(
        rect.center,
        rect.width / 2,
        color,
        strokeWidth: strokeWidth,
        gradient: gradient,
      );
      return;
    }
    _shape(
      type: CanvasShapeType.oval,
      centerX: rect.center.dx,
      centerY: rect.center.dy,
      halfWidth: rect.width / 2,
      halfHeight: rect.height / 2,
      strokeWidth: strokeWidth,
      color: color,
      gradient: gradient,
    );
  }

  /// Whether [rse] has one circular radius at every corner, which
  /// [drawRSuperellipse] draws as one shape; others take one per quadrant,
  /// and their strokes follow their path.
  static bool supportsRSuperellipse(ui.RSuperellipse rse) {
    bool near(double a, double b) => (a - b).abs() <= 1e-3;
    final r = rse.tlRadiusX;
    return r > 1e-3 &&
        near(rse.tlRadiusY, r) &&
        near(rse.trRadiusX, r) &&
        near(rse.trRadiusY, r) &&
        near(rse.blRadiusX, r) &&
        near(rse.blRadiusY, r) &&
        near(rse.brRadiusX, r) &&
        near(rse.brRadiusY, r);
  }

  /// Fills [rse], or strokes it when [strokeWidth] is given, with
  /// antialiased edges matching Flutter's canvas.
  void drawRSuperellipse(
    ui.RSuperellipse rse,
    ui.Color color, {
    double? strokeWidth,
  }) {
    if (!supportsRSuperellipse(rse)) {
      _unevenRSuperellipse(rse, color, strokeWidth);
      return;
    }
    final rect = rse.outerRect;
    final w = rect.width.abs(), h = rect.height.abs();
    // Radii scale down together until adjacent ones fit the side between
    // them (RoundingRadii::Scaled).
    var radius = rse.tlRadiusX;
    if (2 * radius > w) radius = math.min(radius, w / 2);
    if (2 * radius > h) radius = math.min(radius, h / 2);
    final params = superellipseParameters(w / 2, h / 2, radius);
    final radii = params.radii;
    _shape(
      type: CanvasShapeType.roundSuperellipse,
      centerX: rect.center.dx,
      centerY: rect.center.dy,
      halfWidth: w / 2,
      halfHeight: h / 2,
      radiusBottomRight: radii[0],
      radiusTopRight: radii[1],
      radiusBottomLeft: radii[2],
      radiusTopLeft: radii[3],
      strokeWidth: strokeWidth,
      color: color,
      extra: params.rest,
    );
  }

  // A superellipse whose corners differ: filled a quadrant a shape, each
  // shading the pixels Flutter's canvas assigns it, and stroked along its
  // path as Flutter's canvas strokes one.
  void _unevenRSuperellipse(
    ui.RSuperellipse rse,
    ui.Color color,
    double? strokeWidth,
  ) {
    final rect = rse.outerRect;
    final w = rect.width.abs(), h = rect.height.abs();
    if (strokeWidth != null) {
      final s = _stack;
      final o = _o;
      final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
      final basis =
          math.sqrt(math.max(ta * ta + tb * tb, tc * tc + td * td)) *
          curveScale;
      if (basis == 0) return;
      final alpha = color.a * strokeAlphaCoverage(strokeWidth, basis);
      drawTriangleStripComponents(
        strokeContours(
          [superellipseContourOf(rse)],
          width: math.max(strokeWidth, kMinStrokePixels / basis),
          join: ui.StrokeJoin.miter,
          cap: ui.StrokeCap.butt,
          miterLimit: 4,
          scale: basis,
        ),
        color.r,
        color.g,
        color.b,
        alpha,
        preventOverdraw: alpha < 1 && canPreventOverdraw,
      );
      return;
    }
    if (w == 0 || h == 0) return;
    final quadrants = superellipseQuadrantParameters(rse);
    for (var i = 0; i < quadrants.length; i++) {
      final (:radii, :rest, :splits) = quadrants[i];
      _shape(
        type: CanvasShapeType.superellipseQuadrant,
        centerX: rect.center.dx,
        centerY: rect.center.dy,
        halfWidth: w / 2,
        halfHeight: h / 2,
        radiusBottomRight: radii[0],
        radiusTopRight: radii[1],
        radiusBottomLeft: radii[2],
        radiusTopLeft: radii[3],
        color: color,
        flags: i << kShapeFlagQuadrantShift,
        extra: rest,
        splits: splits,
      );
    }
  }

  /// Whether [rrect] has circular corners, which [drawRRect] requires.
  static bool supportsRRect(ui.RRect rrect) {
    bool near(double a, double b) => (a - b).abs() <= 1e-3;
    final r = rrect.scaleRadii();
    return near(r.tlRadiusX, r.tlRadiusY) &&
        near(r.trRadiusX, r.trRadiusY) &&
        near(r.blRadiusX, r.blRadiusY) &&
        near(r.brRadiusX, r.brRadiusY);
  }

  /// Fills [rrect], or strokes it when [strokeWidth] is given, with
  /// antialiased edges matching Flutter's canvas, in [gradient] when given
  /// (see [drawRect]). Its corners must be circular (see [supportsRRect]).
  void drawRRect(
    ui.RRect rrect,
    ui.Color color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) {
    assert(supportsRRect(rrect), 'elliptical corners are not supported');
    // Flutter scales radii that overlap down to fit.
    final r = rrect.scaleRadii();
    _shape(
      type: CanvasShapeType.roundRect,
      centerX: r.center.dx,
      centerY: r.center.dy,
      halfWidth: r.width / 2,
      halfHeight: r.height / 2,
      radiusBottomRight: r.brRadiusX,
      radiusTopRight: r.trRadiusX,
      radiusBottomLeft: r.blRadiusX,
      radiusTopLeft: r.tlRadiusX,
      strokeWidth: strokeWidth,
      pixelMinimum: strokeWidth == null
          ? CanvasPixelMinimum.scaleAlpha
          : CanvasPixelMinimum.none,
      color: color,
      gradient: gradient,
    );
  }

  /// Draws a line from [p0] to [p1] [width] wide (0 draws a one-pixel
  /// hairline) with antialiased edges matching Flutter's canvas.
  void drawLine(
    ui.Offset p0,
    ui.Offset p1,
    ui.Color color, {
    double width = 0,
    ui.StrokeCap cap = ui.StrokeCap.butt,
  }) {
    final length = (p1 - p0).distance;
    // A zero-length line with butt caps covers nothing.
    if (length == 0 && cap == ui.StrokeCap.butt) return;
    final halfWidth = width / 2;
    final halfLength = cap == ui.StrokeCap.butt
        ? length / 2
        : length / 2 + halfWidth;
    // The line is a rect along the segment, centered on its midpoint.
    final ux = length > 0 ? (p1.dx - p0.dx) / length : 1.0;
    final uy = length > 0 ? (p1.dy - p0.dy) / length : 0.0;
    final center = (p0 + p1) / 2;
    final round = cap == ui.StrokeCap.round;
    final radius = halfWidth;
    _shape(
      type: round ? CanvasShapeType.roundRect : CanvasShapeType.rect,
      centerX: 0,
      centerY: 0,
      halfWidth: halfLength,
      halfHeight: halfWidth,
      radiusBottomRight: round ? radius : 0,
      radiusTopRight: round ? radius : 0,
      radiusBottomLeft: round ? radius : 0,
      radiusTopLeft: round ? radius : 0,
      // A hairline stays one pixel at any scale, so it does not fade.
      pixelMinimum: width == 0
          ? CanvasPixelMinimum.keepAlpha
          : CanvasPixelMinimum.scaleAlpha,
      color: color,
      // Unit x along the line and y to its right, at the midpoint.
      shapeA: ux,
      shapeB: uy,
      shapeC: -uy,
      shapeD: ux,
      shapeX: center.dx,
      shapeY: center.dy,
      flags: round ? kShapeFlagCapRadius : 0,
    );
  }

  /// Whether [drawPath]'s raster lane accumulates coverage on the GPU, into
  /// half-float atlas pages, rather than on the CPU.
  static bool rasterizeOnGpu = true;

  /// Device pixels one list unit covers before the list's transform, which
  /// sets how finely [drawPath] flattens curves: the target's pixel ratio
  /// for a list in logical pixels, or a world layer's pixels per unit.
  double curveScale = 1;

  static final Expando<_DrawnPath> _drawnPaths = Expando('DrawList2D paths');

  /// Fills [path] with straight-alpha [color] under its fill type, or strokes
  /// it when [strokeWidth] is given with [join], [cap] and [miterLimit],
  /// tessellated as Flutter's canvas tessellates a path, so multisampled
  /// targets (the overlay, [CanvasRenderer]) antialias it as Flutter does.
  ///
  /// Curves flatten for the current transform's scale times [curveScale],
  /// rounded up to a power of two, so a path redrawn under a slowly changing
  /// zoom tessellates again only when that doubles or halves. A stroke
  /// thinner than a device pixel draws a pixel wide and fades, and a
  /// translucent one blends each sample once.
  ///
  /// With [raster], the path is instead rasterized once per scale with
  /// exact area coverage into a shared atlas and drawn as one textured quad,
  /// antialiased exactly on any target, for complex art redrawn often. It
  /// resamples between the scales it was rasterized at, and a path too large
  /// for an atlas page tessellates instead.
  ///
  /// The path's geometry is read back once and kept by identity: draw a new
  /// [ui.Path] after changing one. Returns false and draws nothing when its
  /// geometry cannot be read back.
  ///
  /// [smoothEdges] adds a ramp one device pixel wide outside a fill's edges,
  /// fading out, for a target without multisampling (a world layer in a
  /// scene without MSAA); edges then sit about half a pixel out.
  // TODO(draw-list-path-aa): ramp strokes' edges too, and inset fills by
  // half a pixel so smoothed edges sit where the path's do.
  bool drawPath(
    ui.Path path,
    ui.Color color, {
    double? strokeWidth,
    ui.StrokeJoin join = ui.StrokeJoin.miter,
    ui.StrokeCap cap = ui.StrokeCap.butt,
    double miterLimit = 4,
    bool raster = false,
    bool smoothEdges = false,
  }) {
    final drawn = _drawnPaths[path] ??= _DrawnPath(contoursOfPath(path));
    final contours = drawn.contours;
    if (contours == null) return false;
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final basis =
        math.sqrt(math.max(ta * ta + tb * tb, tc * tc + td * td)) * curveScale;
    if (basis == 0) return true;
    // The scale rounded up to a power of two.
    final bucket = math
        .pow(2, (math.log(basis) / math.ln2).ceilToDouble())
        .toDouble();
    if (raster &&
        _drawRasterPath(
          path,
          drawn,
          color,
          bucket,
          basis,
          strokeWidth,
          join,
          cap,
          miterLimit,
        )) {
      return true;
    }
    if (strokeWidth == null) {
      final evenOdd = path.fillType == ui.PathFillType.evenOdd;
      if (drawn.fillScale != bucket || drawn.fillEvenOdd != evenOdd) {
        drawn
          ..fillScale = bucket
          ..fillEvenOdd = evenOdd
          ..fill = fillTriangles([
            for (final c in contours) flattenContour(c, bucket),
          ], evenOdd: evenOdd);
      }
      final fill = drawn.fill;
      if (fill == null) return false;
      for (var i = 0; i < fill.vertices.length; i++) {
        drawTrianglesComponents(
          fill.vertices[i],
          fill.triangles[i],
          color.r,
          color.g,
          color.b,
          color.a,
        );
        if (smoothEdges) {
          _edgeRamps(fill.vertices[i], fill.rings[i], fill.resolved, color);
        }
      }
      return true;
    }
    final width = math.max(strokeWidth, kMinStrokePixels / basis);
    final key = (width, join, cap, miterLimit, bucket);
    if (drawn.strokeKey != key) {
      drawn
        ..strokeKey = key
        ..stroke = strokeContours(
          contours,
          width: width,
          join: join,
          cap: cap,
          miterLimit: miterLimit,
          scale: bucket,
        );
    }
    final alpha = color.a * strokeAlphaCoverage(strokeWidth, basis);
    final preventOverdraw = alpha < 1 && canPreventOverdraw;
    drawTriangleStripComponents(
      drawn.stroke!,
      color.r,
      color.g,
      color.b,
      alpha,
      preventOverdraw: preventOverdraw,
    );
    return true;
  }

  // Adds ramps outside each ring of [xy] starting at [starts]. Resolved rings
  // have the fill on their left (y up); other rings fill their inside.
  void _edgeRamps(
    Float64List xy,
    List<int> starts,
    bool resolved,
    ui.Color color,
  ) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final flips = ta * td - tb * tc < 0;
    final count = xy.length ~/ 2;
    for (var k = 0; k < starts.length; k++) {
      final start = starts[k];
      final end = k + 1 < starts.length ? starts[k + 1] : count;
      // The ring in layer space, repeated points dropped.
      final ring = <double>[];
      for (var i = start; i < end; i++) {
        final x = xy[i * 2], y = xy[i * 2 + 1];
        final lx = ta * x + tc * y + tx, ly = tb * x + td * y + ty;
        final n = ring.length;
        if (n >= 2 && ring[n - 2] == lx && ring[n - 1] == ly) continue;
        ring
          ..add(lx)
          ..add(ly);
      }
      while (ring.length >= 4 &&
          ring[0] == ring[ring.length - 2] &&
          ring[1] == ring[ring.length - 1]) {
        ring.length -= 2;
      }
      final points = ring.length ~/ 2;
      if (points < 3) continue;
      var area = 0.0;
      for (var i = 0; i < points; i++) {
        final j = (i + 1) % points;
        area += ring[i * 2] * ring[j * 2 + 1] - ring[j * 2] * ring[i * 2 + 1];
      }
      // Outward is right of travel (y up) when the fill is on the left.
      final right = resolved ? !flips : area > 0;
      final normals = Float64List(points * 2);
      for (var i = 0; i < points; i++) {
        final j = (i + 1) % points;
        var dx = ring[j * 2] - ring[i * 2],
            dy = ring[j * 2 + 1] - ring[i * 2 + 1];
        final length = math.sqrt(dx * dx + dy * dy);
        dx /= length;
        dy /= length;
        normals[i * 2] = right ? dy : -dy;
        normals[i * 2 + 1] = right ? -dx : dx;
      }
      // Mitered normals at each point, at most four times as long.
      final miters = Float64List(points * 2);
      for (var i = 0; i < points; i++) {
        final p = (i + points - 1) % points;
        final ax = normals[p * 2], ay = normals[p * 2 + 1];
        final bx = normals[i * 2], by = normals[i * 2 + 1];
        var mx = ax + bx, my = ay + by;
        final ml = math.sqrt(mx * mx + my * my);
        if (ml < 1e-6) {
          (mx, my) = (bx, by);
        } else {
          mx /= ml;
          my /= ml;
          final scale = 1 / math.max(mx * bx + my * by, 0.25);
          mx *= scale;
          my *= scale;
        }
        miters[i * 2] = mx;
        miters[i * 2 + 1] = my;
      }
      for (var i = 0; i < points; i++) {
        final j = (i + 1) % points;
        records.add(
          texture: null,
          filter: CanvasFilter.linear,
          blendMode: _blendMode,
          hasScissor: s[o + 6] <= s[o + 8],
          scissorLeft: s[o + 6],
          scissorTop: s[o + 7],
          scissorRight: s[o + 8],
          scissorBottom: s[o + 9],
          axX: ring[j * 2] - ring[i * 2],
          axY: ring[j * 2 + 1] - ring[i * 2 + 1],
          ayX: 0,
          ayY: 0,
          originX: ring[i * 2],
          originY: ring[i * 2 + 1],
          u0: miters[i * 2],
          v0: miters[i * 2 + 1],
          u1: miters[j * 2],
          v1: miters[j * 2 + 1],
          r: color.r * s[o + 10],
          g: color.g * s[o + 11],
          b: color.b * s[o + 12],
          a: color.a * s[o + 13],
          flags: kQuadFlagSolid | kQuadFlagEdgeRamp,
        );
      }
    }
  }

  // Draws [drawn]'s path from the raster atlas at [bucket], filled or
  // stroked. Returns false when it does not fit a page.
  bool _drawRasterPath(
    ui.Path path,
    _DrawnPath drawn,
    ui.Color color,
    double bucket,
    double basis,
    double? strokeWidth,
    ui.StrokeJoin join,
    ui.StrokeCap cap,
    double miterLimit,
  ) {
    final contours = drawn.contours!;
    final evenOdd =
        strokeWidth == null && path.fillType == ui.PathFillType.evenOdd;
    final width = strokeWidth == null
        ? 0.0
        : math.max(strokeWidth, kMinStrokePixels / basis);
    final key = strokeWidth == null ? 'fill' : (width, join, cap, miterLimit);
    List<Float64List> outline() => strokeWidth == null
        ? [for (final c in contours) flattenContour(c, bucket)]
        : _stripTriangles(
            strokeContours(
              contours,
              width: width,
              join: join,
              cap: cap,
              miterLimit: miterLimit,
              scale: bucket,
            ),
          );
    final alpha = strokeWidth == null
        ? color.a
        : color.a * strokeAlphaCoverage(strokeWidth, basis);
    final gpuEntry = rasterizeOnGpu && canvasShadersReady()
        ? CoverageAtlas.instance.lookup(
            path,
            key,
            bucket,
            outline,
            evenOdd: evenOdd,
          )
        : null;
    final gpu.Texture texture;
    final int x, y, w, h;
    final ui.Rect b;
    var flags = 0;
    if (gpuEntry != null) {
      texture = gpuEntry.page.texture;
      (x, y, w, h) = (gpuEntry.x, gpuEntry.y, gpuEntry.width, gpuEntry.height);
      b = gpuEntry.bounds;
      flags = kQuadFlagCoverage | (evenOdd ? kQuadFlagEvenOdd : 0);
    } else {
      final entry = PathAtlas.instance.lookup(
        path,
        key,
        bucket,
        outline,
        evenOdd: evenOdd,
      );
      if (entry == null) return false;
      texture = entry.page.texture;
      (x, y, w, h) = (entry.x, entry.y, entry.width, entry.height);
      b = entry.bounds;
    }
    drawTextureRectComponents(
      texture,
      x.toDouble(),
      y.toDouble(),
      (x + w).toDouble(),
      (y + h).toDouble(),
      b.left,
      b.top,
      b.right,
      b.bottom,
      r: color.r,
      g: color.g,
      b: color.b,
      a: alpha,
      premultiplied: true,
      extraFlags: flags,
    );
    return true;
  }

  /// Fills the simple polygon through [points] (closed implicitly) with
  /// [color], as solid triangles with hard edges, which multisampled targets
  /// antialias the way Flutter's canvas does a path fill. Returns false and
  /// draws nothing when the polygon's edges cross or touch, or it has more
  /// than [kMaxPolygonVertices] vertices.
  bool drawPolygon(List<ui.Offset> points, ui.Color color) {
    final xy = Float64List(points.length * 2);
    for (var i = 0; i < points.length; i++) {
      xy[i * 2] = points[i].dx;
      xy[i * 2 + 1] = points[i].dy;
    }
    final triangles = triangulateSimplePolygon(xy);
    if (triangles == null) return false;
    drawTrianglesComponents(xy, triangles, color.r, color.g, color.b, color.a);
    return true;
  }

  /// Fills the [triangles] (index triples into the (x, y) pairs [xy]) with a
  /// straight-alpha color. Each vertex is transformed once, so triangles
  /// sharing it meet without cracks or overlap.
  @internal
  void drawTrianglesComponents(
    Float64List xy,
    Int32List triangles,
    double r,
    double g,
    double b,
    double a,
  ) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final count = xy.length ~/ 2;
    if (_transformed.length < count * 2) {
      _transformed = Float64List(count * 2);
    }
    final t = _transformed;
    for (var i = 0; i < count; i++) {
      final x = xy[i * 2], y = xy[i * 2 + 1];
      t[i * 2] = ta * x + tc * y + tx;
      t[i * 2 + 1] = tb * x + td * y + ty;
    }
    final hasScissor = s[o + 6] <= s[o + 8];
    for (var i = 0; i + 2 < triangles.length; i += 3) {
      final p0 = triangles[i] * 2;
      final p1 = triangles[i + 1] * 2;
      final p2 = triangles[i + 2] * 2;
      records.add(
        texture: null,
        filter: CanvasFilter.linear,
        blendMode: _blendMode,
        hasScissor: hasScissor,
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: t[p1],
        axY: t[p1 + 1],
        ayX: t[p2],
        ayY: t[p2 + 1],
        originX: t[p0],
        originY: t[p0 + 1],
        u0: 0,
        v0: 0,
        u1: 0,
        v1: 0,
        r: r * s[o + 10],
        g: g * s[o + 11],
        b: b * s[o + 12],
        a: a * s[o + 13],
        flags: kQuadFlagSolid | kQuadFlagTriangle,
      );
    }
  }

  Float64List _transformed = Float64List(64);

  /// Fills the triangle strip through the (x, y) pairs [xy] (each vertex
  /// with the two before it) with a straight-alpha color. Triangles without
  /// area are skipped. With [preventOverdraw], each covered sample blends
  /// once however the strip overlaps itself, as a translucent stroke needs;
  /// see [canPreventOverdraw]. Returns the number of records written.
  @internal
  int drawTriangleStripComponents(
    Float64List xy,
    double r,
    double g,
    double b,
    double a, {
    bool preventOverdraw = false,
  }) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final count = xy.length ~/ 2;
    if (count < 3) return 0;
    var depth = 0.0;
    if (preventOverdraw) {
      assert(canPreventOverdraw);
      depth = ++_overdrawDepths * kOverdrawDepthStep;
    }
    if (_transformed.length < count * 2) {
      _transformed = Float64List(count * 2);
    }
    final t = _transformed;
    for (var i = 0; i < count; i++) {
      final x = xy[i * 2], y = xy[i * 2 + 1];
      t[i * 2] = ta * x + tc * y + tx;
      t[i * 2 + 1] = tb * x + td * y + ty;
    }
    final hasScissor = s[o + 6] <= s[o + 8];
    var written = 0;
    for (var i = 0; i + 2 < count; i++) {
      final p0 = i * 2, p1 = p0 + 2, p2 = p0 + 4;
      final area =
          (xy[p1] - xy[p0]) * (xy[p2 + 1] - xy[p0 + 1]) -
          (xy[p1 + 1] - xy[p0 + 1]) * (xy[p2] - xy[p0]);
      if (area == 0) continue;
      written++;
      records.add(
        texture: null,
        filter: CanvasFilter.linear,
        blendMode: _blendMode,
        hasScissor: hasScissor,
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: t[p1],
        axY: t[p1 + 1],
        ayX: t[p2],
        ayY: t[p2 + 1],
        originX: t[p0],
        originY: t[p0 + 1],
        u0: 0,
        v0: 0,
        u1: 0,
        v1: 0,
        r: r * s[o + 10],
        g: g * s[o + 11],
        b: b * s[o + 12],
        a: a * s[o + 13],
        flags: kQuadFlagSolid | kQuadFlagTriangle,
        depth: depth,
      );
    }
    return written;
  }

  /// Draws the [src] texel rectangle of [texture] into [dst], multiplied by
  /// [color].
  ///
  /// Set [premultiplied] when the texture stores premultiplied alpha, as a
  /// texture wrapping a `dart:ui` image does. Engine textures loaded from
  /// image bytes store straight alpha.
  /// Device pixels per layer unit. The text lanes size atlas glyphs and
  /// snap them to the pixel grid by it, so set it to the pixel ratio the list
  /// renders at.
  double devicePixelRatio = 1;

  /// The contrast and gamma that text coverage is corrected with for
  /// blending in display-encoded color (see shaders/text_gamma.glsl).
  /// Contrast 0 and gamma 1 leave coverage as exact area.
  double textContrast = kDefaultTextContrast;
  double textGamma = kDefaultTextGamma;

  /// Whether [TextLane.auto] may draw small screen-aligned text from the
  /// glyph atlas. Lists whose records are mapped again after recording, so
  /// their units are not device pixels, turn it off and draw text from
  /// curves at any scale.
  bool atlasText = true;

  /// On-screen pixels per em at or below which [TextLane.auto] uses the
  /// atlas. A layout already on the atlas stays until [atlasLeavePpem].
  static const double atlasEnterPpem = 28;

  /// On-screen pixels per em above which a layout leaves the atlas.
  static const double atlasLeavePpem = 36;

  /// Draws a scale must hold before [TextLane.auto] returns a layout to the
  /// atlas, so an animating scale stays on the curve lane instead of
  /// rasterizing every frame.
  static const int atlasSettleDraws = 8;

  static final Expando<_TextRoute> _routes = Expando('DrawList2D text route');

  /// The lane [TextLane.auto] last chose for run [run] of [layout], or null
  /// before it has drawn there.
  TextLane? routedLane(TextLayout layout, [int run = 0]) {
    final route = _routes[layout];
    if (route == null || run >= route.atlas.length) return null;
    return route.atlas[run] ? TextLane.atlas : TextLane.curves;
  }

  /// Draws [layout] with its top left at ([x], [y]) under the current
  /// transform, tint, blend mode and clip, each run in its style's color
  /// unless [color] is given. [lane] picks how glyphs draw.
  void drawText(
    TextLayout layout, {
    double x = 0,
    double y = 0,
    ui.Color? color,
    TextLane lane = TextLane.auto,
  }) {
    records
      ..textContrast = textContrast
      ..textGamma = textGamma;
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final screenAligned =
        tb == 0 && tc == 0 && ta > 0 && (ta - td).abs() <= 1e-9 * ta;
    // Per run, whether it draws from the atlas.
    var route = _routes[layout];
    if (screenAligned && lane == TextLane.auto && atlasText) {
      route ??= _routes[layout] = _TextRoute(layout.runs.length);
      final last = route.scale;
      if (last == null || (ta - last).abs() <= 1e-9 * ta) {
        route.stableDraws++;
      } else {
        route.stableDraws = 0;
      }
      route.scale = ta;
      final settled = last == null || route.stableDraws >= atlasSettleDraws;
      for (var r = 0; r < layout.runs.length; r++) {
        final ppem = layout.runs[r].style.size * ta * devicePixelRatio;
        final limit = route.atlas[r] ? atlasLeavePpem : atlasEnterPpem;
        route.atlas[r] = settled && ppem <= limit;
      }
    } else if (lane == TextLane.auto && route != null) {
      route.atlas.fillRange(0, route.atlas.length, false);
    }
    bool atlasFor(int run) => switch (lane) {
      TextLane.atlas => screenAligned,
      TextLane.curves => false,
      TextLane.auto => atlasText && screenAligned && route!.atlas[run],
    };

    final hasScissor = s[o + 6] <= s[o + 8];
    for (var runIndex = 0; runIndex < layout.runs.length; runIndex++) {
      final run = layout.runs[runIndex];
      final useAtlas = atlasFor(runIndex);
      final argb = run.style.color;
      final r = (color?.r ?? ((argb >> 16) & 0xff) / 255) * s[o + 10];
      final g = (color?.g ?? ((argb >> 8) & 0xff) / 255) * s[o + 11];
      final b = (color?.b ?? (argb & 0xff) / 255) * s[o + 12];
      final a = (color?.a ?? ((argb >> 24) & 0xff) / 255) * s[o + 13];
      final face = run.face;
      final scale = run.scale;
      final colorFace = face.hasColorGlyphs;
      for (var i = 0; i < run.length; i++) {
        final gx = x + run.positions[i * 2], gy = y + run.positions[i * 2 + 1];
        final ox = ta * gx + tc * gy + s[o + 4];
        final oy = tb * gx + td * gy + s[o + 5];
        if (colorFace && face.isColorGlyph(run.glyphs[i])) {
          final drawn = _colorGlyph(
            run,
            i,
            ox,
            oy,
            ta,
            tb,
            tc,
            td,
            argb,
            color,
            hasScissor,
          );
          if (drawn ||
              _bitmapGlyph(run, i, ox, oy, ta, tb, tc, td, hasScissor) ||
              face.outline(run.glyphs[i]).isEmpty) {
            continue;
          }
        }
        if (useAtlas) {
          _atlasGlyph(run, i, ox, oy, ta, r, g, b, a, hasScissor);
          continue;
        }
        final glyph = CurveGlyphCache.instance.glyph(face, run.glyphs[i]);
        if (glyph == null) continue;
        records.addGlyph(
          blendMode: _blendMode,
          hasScissor: hasScissor,
          scissorLeft: s[o + 6],
          scissorTop: s[o + 7],
          scissorRight: s[o + 8],
          scissorBottom: s[o + 9],
          // Font units are y up and layer units y down.
          axX: ta * scale,
          axY: tb * scale,
          ayX: -tc * scale,
          ayY: -td * scale,
          originX: ox,
          originY: oy,
          xMin: glyph.xMin,
          yMin: glyph.yMin,
          xMax: glyph.xMax,
          yMax: glyph.yMax,
          dataPage: glyph.page,
          location: glyph.location,
          unitsPerEm: face.unitsPerEm,
          r: r,
          g: g,
          b: b,
          a: a,
        );
      }
      final style = run.style;
      if (style.underline || style.strikethrough || style.overline) {
        // A line's thickness runs along the layout's y axis, so its minimum
        // follows that axis's length on screen, whatever the rotation.
        final yScale = math.sqrt(tc * tc + td * td);
        _decorations(run, x, y, color ?? ui.Color(argb), yScale);
      }
    }
  }

  // Draws glyph [i] of [run] as a color glyph (COLR) from its paint program
  // in the curve lane, its origin at layer ([ox], [oy]) under the linear
  // part (ta, tb, tc, td) of the current transform. Layers that take the
  // foreground use the run's color or [color]; the tint multiplies all.
  // Returns false when the glyph has no paint program, and true without
  // drawing when its paint draws nothing.
  bool _colorGlyph(
    GlyphRun run,
    int i,
    double ox,
    double oy,
    double ta,
    double tb,
    double tc,
    double td,
    int argb,
    ui.Color? color,
    bool hasScissor,
  ) {
    final glyph = ColorGlyphCache.instance.glyph(run.face, run.glyphs[i]);
    if (glyph == null) return false;
    if (glyph.isEmpty) return true;
    final s = _stack;
    final o = _o;
    final scale = run.scale;
    int channel(double? v, int shift) =>
        v == null ? (argb >> shift) & 0xff : (v * 255).round().clamp(0, 255);
    final fr = channel(color?.r, 16);
    final fg = channel(color?.g, 8);
    final fb = channel(color?.b, 0);
    final fa = color?.a ?? ((argb >> 24) & 0xff) / 255;
    records.addGlyph(
      blendMode: _blendMode,
      hasScissor: hasScissor,
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      // Font units are y up and layer units y down.
      axX: ta * scale,
      axY: tb * scale,
      ayX: -tc * scale,
      ayY: -td * scale,
      originX: ox,
      originY: oy,
      xMin: glyph.xMin,
      yMin: glyph.yMin,
      xMax: glyph.xMax,
      yMax: glyph.yMax,
      dataPage: glyph.page!,
      location: glyph.location,
      unitsPerEm: run.face.unitsPerEm,
      r: s[o + 10],
      g: s[o + 11],
      b: s[o + 12],
      a: s[o + 13],
      color: true,
      foregroundRgb: fr * 65536 + fg * 256 + fb,
      foregroundAlpha: fa,
    );
    return true;
  }

  // Draws glyph [i] of [run] as a bitmap color glyph (sbix, CBDT): its
  // image, from the strike and level of detail for its size on screen,
  // stretched over the image's font-unit box under the linear part (ta, tb,
  // tc, td) of the current transform, origin at layer ([ox], [oy]). The tint
  // multiplies it; the text color does not, as for color glyphs' own
  // colors. Returns false when the glyph has no bitmap.
  bool _bitmapGlyph(
    GlyphRun run,
    int i,
    double ox,
    double oy,
    double ta,
    double tb,
    double tc,
    double td,
    bool hasScissor,
  ) {
    final scale = run.scale;
    // The longer of the em's two axes on screen, in device pixels.
    final ppem =
        run.style.size *
        math.max(math.sqrt(ta * ta + tb * tb), math.sqrt(tc * tc + td * td)) *
        devicePixelRatio;
    final glyph = BitmapGlyphCache.instance.glyph(
      run.face,
      run.glyphs[i],
      ppem,
    );
    if (glyph == null) return false;
    final box = glyph.box;
    // Font units are y up and layer units y down.
    final axX = ta * scale, axY = tb * scale;
    final ayX = -tc * scale, ayY = -td * scale;
    final s = _stack;
    final o = _o;
    const page = kBitmapPageSize;
    records.add(
      texture: glyph.page.texture,
      filter: CanvasFilter.linear,
      blendMode: _blendMode,
      hasScissor: hasScissor,
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: axX * box.width,
      axY: axY * box.width,
      ayX: ayX * box.height,
      ayY: ayY * box.height,
      originX: ox + axX * box.xBearing + ayX * box.yBearing,
      originY: oy + axY * box.xBearing + ayY * box.yBearing,
      u0: glyph.x / page,
      v0: glyph.y / page,
      u1: (glyph.x + glyph.width) / page,
      v1: (glyph.y + glyph.height) / page,
      r: s[o + 10],
      g: s[o + 11],
      b: s[o + 12],
      a: s[o + 13],
    );
    return true;
  }

  // Draws [run]'s underline, strikethrough and overline from its font's
  // metrics, each at least a device pixel thick, under the current
  // transform, which stretches layout y by [yScale].
  void _decorations(
    GlyphRun run,
    double x,
    double y,
    ui.Color color,
    double yScale,
  ) {
    final m = run.face.metrics;
    final s = run.scale;
    final minimum = 1 / (math.max(yScale, 1e-9) * devicePixelRatio);
    // [top] is the line's top above the baseline in font units.
    void line(double top, double thickness) {
      final t = math.max(thickness * s, minimum);
      final y0 = y + run.baseline - top * s;
      drawRect(
        ui.Rect.fromLTRB(x + run.left, y0, x + run.right, y0 + t),
        color,
        antiAlias: true,
      );
    }

    final style = run.style;
    if (style.underline) line(m.underlinePosition, m.underlineThickness);
    if (style.strikethrough) line(m.strikeoutPosition, m.strikeoutThickness);
    if (style.overline) {
      line(m.ascender + m.underlineThickness, m.underlineThickness);
    }
  }

  // Draws glyph [i] of [run] from the atlas, its origin at layer ([ox],
  // [oy]) under a uniform scale [scale].
  void _atlasGlyph(
    GlyphRun run,
    int i,
    double ox,
    double oy,
    double scale,
    double r,
    double g,
    double b,
    double a,
    bool hasScissor,
  ) {
    final dpr = devicePixelRatio;
    final ppem = run.style.size * scale * dpr;
    // The origin snaps to a pixel row and to a quarter pixel along the row.
    final dx = ox * dpr, dy = oy * dpr;
    var ix = dx.floor();
    var phase = ((dx - ix) * kAtlasPhases).floor();
    if (phase >= kAtlasPhases) {
      ix++;
      phase = 0;
    }
    final iy = dy.round();
    final glyph = GlyphAtlas.instance.glyph(
      run.face,
      run.glyphs[i],
      ppem,
      phase,
    );
    if (glyph == null) return;
    final s = _stack;
    final o = _o;
    const page = kAtlasPageSize;
    records.add(
      texture: glyph.page.texture,
      filter: CanvasFilter.nearest,
      blendMode: _blendMode,
      hasScissor: hasScissor,
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: glyph.width / dpr,
      axY: 0,
      ayX: 0,
      ayY: glyph.height / dpr,
      originX: (ix + glyph.left) / dpr,
      originY: (iy + glyph.top) / dpr,
      u0: glyph.x / page,
      v0: glyph.y / page,
      u1: (glyph.x + glyph.width) / page,
      v1: (glyph.y + glyph.height) / page,
      r: r,
      g: g,
      b: b,
      a: a,
      kind: CanvasRecordKind.textAtlas,
    );
  }

  void drawTextureRect(
    gpu.Texture texture,
    ui.Rect src,
    ui.Rect dst, {
    ui.Color color = const ui.Color(0xFFFFFFFF),
    bool premultiplied = false,
    CanvasFilter filter = CanvasFilter.linear,
  }) {
    final iw = 1.0 / texture.width;
    final ih = 1.0 / texture.height;
    _quad(
      texture: texture,
      filter: filter,
      x: dst.left,
      y: dst.top,
      w: dst.width,
      h: dst.height,
      u0: src.left * iw,
      v0: src.top * ih,
      u1: src.right * iw,
      v1: src.bottom * ih,
      r: color.r,
      g: color.g,
      b: color.b,
      a: color.a,
      flags: _textureFlags(premultiplied, filter),
    );
  }

  /// Draws sprites from [texture] the way `Canvas.drawRawAtlas` does. Each
  /// sprite `i` takes the texel rectangle `rects[4i..4i+3]` (left, top,
  /// right, bottom) and places it with the rotation-scale transform
  /// `transforms[4i..4i+3]` (scos, ssin, tx, ty). [colors], when given,
  /// tints each sprite (ARGB ints, multiplied into the texel).
  void drawAtlas(
    gpu.Texture texture,
    Float32List transforms,
    Float32List rects, {
    Int32List? colors,
    bool premultiplied = false,
    CanvasFilter filter = CanvasFilter.linear,
  }) {
    final count = rects.length ~/ 4;
    assert(transforms.length >= count * 4);
    assert(colors == null || colors.length >= count);
    final iw = 1.0 / texture.width;
    final ih = 1.0 / texture.height;
    final s = _stack;
    final o = _o;
    final a = s[o], b = s[o + 1], c = s[o + 2], d = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final flags = _textureFlags(premultiplied, filter);
    for (var i = 0; i < count; i++) {
      final r = i * 4;
      final left = rects[r], top = rects[r + 1];
      final w = rects[r + 2] - left, h = rects[r + 3] - top;
      final scos = transforms[r], ssin = transforms[r + 1];
      // The sprite's local edges, then through the current transform.
      final lxX = scos * w, lxY = ssin * w;
      final lyX = -ssin * h, lyY = scos * h;
      final ox = transforms[r + 2], oy = transforms[r + 3];
      var cr = s[o + 10], cg = s[o + 11], cb = s[o + 12], ca = s[o + 13];
      if (colors != null) {
        final argb = colors[i];
        ca *= ((argb >> 24) & 0xFF) / 255.0;
        cr *= ((argb >> 16) & 0xFF) / 255.0;
        cg *= ((argb >> 8) & 0xFF) / 255.0;
        cb *= (argb & 0xFF) / 255.0;
      }
      records.add(
        texture: texture,
        filter: filter,
        blendMode: _blendMode,
        hasScissor: s[o + 6] <= s[o + 8],
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: a * lxX + c * lxY,
        axY: b * lxX + d * lxY,
        ayX: a * lyX + c * lyY,
        ayY: b * lyX + d * lyY,
        originX: a * ox + c * oy + tx,
        originY: b * ox + d * oy + ty,
        u0: left * iw,
        v0: top * ih,
        u1: rects[r + 2] * iw,
        v1: rects[r + 3] * ih,
        r: cr,
        g: cg,
        b: cb,
        a: ca,
        flags: flags,
      );
    }
  }

  /// Replaces the clip with the layer-space rectangle [left], [top],
  /// [right], [bottom], ignoring the transform, or removes it when [left] is
  /// greater than [right].
  @internal
  void setLayerClip(double left, double top, double right, double bottom) {
    final s = _stack;
    final o = _o;
    s[o + 6] = left;
    s[o + 7] = top;
    s[o + 8] = right;
    s[o + 9] = bottom;
  }

  /// [drawRect] with the color as straight-alpha components, which allocates
  /// nothing.
  @internal
  void drawRectComponents(
    double left,
    double top,
    double right,
    double bottom,
    double r,
    double g,
    double b,
    double a,
  ) {
    _quad(
      texture: null,
      filter: CanvasFilter.linear,
      x: left,
      y: top,
      w: right - left,
      h: bottom - top,
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: r,
      g: g,
      b: b,
      a: a,
      flags: kQuadFlagSolid,
    );
  }

  /// [drawTextureRect] with the rectangles and color as components, which
  /// allocates nothing. [strict] samples only inside the source rect (see
  /// [kQuadFlagStrict]).
  @internal
  void drawTextureRectComponents(
    gpu.Texture texture,
    double srcLeft,
    double srcTop,
    double srcRight,
    double srcBottom,
    double dstLeft,
    double dstTop,
    double dstRight,
    double dstBottom, {
    double r = 1,
    double g = 1,
    double b = 1,
    double a = 1,
    bool premultiplied = false,
    CanvasFilter filter = CanvasFilter.linear,
    bool strict = false,
    int extraFlags = 0,
  }) {
    final iw = 1.0 / texture.width;
    final ih = 1.0 / texture.height;
    _quad(
      texture: texture,
      filter: filter,
      x: dstLeft,
      y: dstTop,
      w: dstRight - dstLeft,
      h: dstBottom - dstTop,
      u0: srcLeft * iw,
      v0: srcTop * ih,
      u1: srcRight * iw,
      v1: srcBottom * ih,
      r: r,
      g: g,
      b: b,
      a: a,
      flags:
          _textureFlags(premultiplied, filter) |
          (strict ? kQuadFlagStrict : 0) |
          extraFlags,
    );
  }

  // Appends an analytic shape under the current transform, composed with an
  // optional shape transform (lines are rects rotated along the segment).
  void _shape({
    required CanvasShapeType type,
    required double centerX,
    required double centerY,
    required double halfWidth,
    required double halfHeight,
    double radiusBottomRight = 0,
    double radiusTopRight = 0,
    double radiusBottomLeft = 0,
    double radiusTopLeft = 0,
    double? strokeWidth,
    CanvasStrokeJoin join = CanvasStrokeJoin.miter,
    CanvasPixelMinimum pixelMinimum = CanvasPixelMinimum.none,
    required ui.Color color,
    double shapeA = 1,
    double shapeB = 0,
    double shapeC = 0,
    double shapeD = 1,
    double shapeX = 0,
    double shapeY = 0,
    int flags = 0,
    CanvasGradient? gradient,
    Float64List? extra,
    Float64List? splits,
  }) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    // Gradients come in the list's coordinates, which are the shape's local
    // ones for the shapes that take them.
    assert(
      gradient == null ||
          (shapeA == 1 && shapeB == 0 && shapeC == 0 && shapeD == 1),
    );
    records.addShape(
      flags: flags,
      gradient: gradient,
      extra: extra,
      splits: splits,
      type: type,
      blendMode: _blendMode,
      hasScissor: s[o + 6] <= s[o + 8],
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: ta * shapeA + tc * shapeB,
      axY: tb * shapeA + td * shapeB,
      ayX: ta * shapeC + tc * shapeD,
      ayY: tb * shapeC + td * shapeD,
      originX: ta * shapeX + tc * shapeY + s[o + 4],
      originY: tb * shapeX + td * shapeY + s[o + 5],
      centerX: centerX,
      centerY: centerY,
      halfWidth: halfWidth,
      halfHeight: halfHeight,
      radiusBottomRight: radiusBottomRight,
      radiusTopRight: radiusTopRight,
      radiusBottomLeft: radiusBottomLeft,
      radiusTopLeft: radiusTopLeft,
      strokeWidth: strokeWidth,
      join: join,
      pixelMinimum: pixelMinimum,
      r: color.r * s[o + 10],
      g: color.g * s[o + 11],
      b: color.b * s[o + 12],
      a: color.a * s[o + 13],
    );
  }

  static int _textureFlags(bool premultiplied, CanvasFilter filter) =>
      (premultiplied ? 0 : kQuadFlagStraightAlpha) |
      (filter == CanvasFilter.mipmapped ? kQuadFlagMipmapped : 0);

  void _quad({
    required gpu.Texture? texture,
    required CanvasFilter filter,
    required double x,
    required double y,
    required double w,
    required double h,
    required double u0,
    required double v0,
    required double u1,
    required double v1,
    required double r,
    required double g,
    required double b,
    required double a,
    required int flags,
  }) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    records.add(
      texture: texture,
      filter: filter,
      blendMode: _blendMode,
      hasScissor: s[o + 6] <= s[o + 8],
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: ta * w,
      axY: tb * w,
      ayX: tc * h,
      ayY: td * h,
      originX: ta * x + tc * y + s[o + 4],
      originY: tb * x + td * y + s[o + 5],
      u0: u0,
      v0: v0,
      u1: u1,
      v1: v1,
      r: r * s[o + 10],
      g: g * s[o + 11],
      b: b * s[o + 12],
      a: a * s[o + 13],
      flags: flags,
    );
  }
}

// Positively wound triangles of [strip], a triangle strip, as polygons whose
// windings add up to the strip's union.
List<Float64List> _stripTriangles(Float64List strip) {
  final out = <Float64List>[];
  for (var i = 4; i + 1 < strip.length; i += 2) {
    final ax = strip[i - 4], ay = strip[i - 3];
    final bx = strip[i - 2], by = strip[i - 1];
    final cx = strip[i], cy = strip[i + 1];
    final area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
    if (area == 0) continue;
    out.add(
      area > 0
          ? Float64List.fromList([ax, ay, bx, by, cx, cy])
          : Float64List.fromList([ax, ay, cx, cy, bx, by]),
    );
  }
  return out;
}

// A path's recovered geometry and its last tessellations, kept by identity.
final class _DrawnPath {
  _DrawnPath(this.contours);

  final List<PathContour>? contours;
  double fillScale = double.nan;
  bool fillEvenOdd = false;
  ({
    List<Float64List> vertices,
    List<Int32List> triangles,
    List<List<int>> rings,
    bool resolved,
  })?
  fill;
  Object? strokeKey;
  Float64List? stroke;
}
