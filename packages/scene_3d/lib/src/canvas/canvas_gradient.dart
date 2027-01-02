import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart'
    show internal, listEquals, visibleForTesting;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

/// A linear or radial color gradient that fills [DrawList2D] shapes in
/// place of a solid color, in the list's coordinates at the time of the draw,
/// as a `dart:ui` gradient shader is in a canvas's.
///
/// Colors interpolate between [stops] (evenly spread when null) in straight
/// alpha, and [tileMode] says what lies beyond the ends.
///
/// {@category 2D}
final class CanvasGradient {
  /// A gradient along the line from [from] to [to], placed by [transform]
  /// when given (a column-major 4x4 matrix, as `dart:ui` gradients take).
  CanvasGradient.linear(
    Vector2 from,
    Vector2 to,
    List<Rgba> colors, {
    List<double>? stops,
    this.tileMode = TileMode2D.clamp,
    Float64List? transform,
  }) : radial = false,
       a = from.clone(),
       b = to.clone(),
       radius = 0,
       focal = null,
       transform = transform == null ? null : Float64List.fromList(transform),
       colors = List.unmodifiable(colors),
       stops = stops == null ? null : List.unmodifiable(stops) {
    _check();
  }

  /// A gradient out from [center] to [radius], placed by [transform] when
  /// given. With a [focal] point other than the center, it is the two-point
  /// conical gradient `dart:ui` draws: circles growing from nothing at the
  /// focal point to [radius] at the center.
  CanvasGradient.radial(
    Vector2 center,
    this.radius,
    List<Rgba> colors, {
    List<double>? stops,
    this.tileMode = TileMode2D.clamp,
    Vector2? focal,
    Float64List? transform,
  }) : radial = true,
       a = center.clone(),
       b = center.clone(),
       focal = focal?.clone(),
       transform = transform == null ? null : Float64List.fromList(transform),
       colors = List.unmodifiable(colors),
       stops = stops == null ? null : List.unmodifiable(stops) {
    _check();
  }

  /// Whether the gradient runs out from a center rather than along a line.
  final bool radial;

  /// The line's start, or the center.
  final Vector2 a;

  /// The line's end; the center again for a radial gradient.
  final Vector2 b;

  /// A radial gradient's radius.
  final double radius;

  /// The colors, at least two.
  final List<Rgba> colors;

  /// Where along the gradient each color sits, from 0 to 1, or null to space
  /// them evenly.
  final List<double>? stops;

  /// What lies beyond the gradient's ends.
  final TileMode2D tileMode;

  /// A radial gradient's focal point, or null for its center.
  final Vector2? focal;

  /// The column-major 4x4 matrix placing the gradient, or null.
  final Float64List? transform;

  /// The geometry the shaders read.
  @internal
  late final GradientGeometry geometry = GradientGeometry._of(this);

  void _check() {
    if (colors.length < 2) {
      throw ArgumentError.value(colors, 'colors', 'needs at least two');
    }
    if (stops != null && stops!.length != colors.length) {
      throw ArgumentError.value(stops, 'stops', 'needs one per color');
    }
  }

  /// The straight-alpha color at [t] from 0 to 1 along the stops, before the
  /// tile mode applies.
  @internal
  Rgba colorAt(double t) {
    final count = colors.length;
    double stopAt(int i) => stops?[i] ?? i / (count - 1);
    if (t <= stopAt(0)) return colors.first;
    for (var i = 1; i < count; i++) {
      final end = stopAt(i);
      if (t <= end) {
        final start = stopAt(i - 1);
        final f = end > start ? (t - start) / (end - start) : 1.0;
        return _lerp(colors[i - 1], colors[i], f);
      }
    }
    return colors.last;
  }

  /// Whether [other] bakes to the same ramp.
  @internal
  bool sameRamp(CanvasGradient other) =>
      listEquals(colors, other.colors) && listEquals(stops, other.stops);

  /// A hash gradients with the same ramp share.
  @internal
  late final int rampHash = Object.hash(
    Object.hashAll(colors),
    stops == null ? null : Object.hashAll(stops!),
  );

  // The row this gradient was last found in, and that row's bake stamp then,
  // so a gradient drawn every frame skips the lookup.
  int _row = -1;
  int _stamp = 0;
}

/// The texture every gradient's colors are baked into, one row of
/// [width] texels a ramp, shared by all shape draws so they batch.
///
/// Rows unused for a few frames are given to new ramps once the texture is
/// full, and it grows when every row is in use. A list holding a row that was
/// given away re-bakes it (see [QuadRecordList.refreshGradients]).
/// A gradient's geometry as the shaders take it: a kind and points in a
/// gradient space that [frame] maps to the list's coordinates.
///
/// A transform folds into the points where the result is the same
/// gradient (any transform of a linear one, and a radial one turned,
/// moved or scaled evenly), leaving no frame. Otherwise the points stay in
/// the gradient's own space and drawing maps through the frame.
@internal
final class GradientGeometry {
  GradientGeometry._(
    this.kind,
    this.x0,
    this.y0,
    this.x1,
    this.y1,
    this.focalX,
    this.focalY,
    this.frame,
  );

  factory GradientGeometry._of(CanvasGradient g) {
    final m = g.transform;
    // The affine part, x' = a x + c y + tx and y' = b x + d y + ty.
    final a = m?[0] ?? 1, b = m?[1] ?? 0, c = m?[4] ?? 0, d = m?[5] ?? 1;
    final tx = m?[12] ?? 0, ty = m?[13] ?? 0;
    (double, double) map(double x, double y) =>
        (a * x + c * y + tx, b * x + d * y + ty);
    final identity = a == 1 && b == 0 && c == 0 && d == 1 && tx == 0 && ty == 0;
    final det = a * d - b * c;
    final focal = g.focal;
    final focused = g.radial && focal != null && focal != g.a;
    final kind = !g.radial ? 1 : (focused ? 3 : 2);
    if (identity) {
      return GradientGeometry._(
        kind,
        g.a.x,
        g.a.y,
        g.radial ? g.radius : g.b.x,
        g.b.y,
        focal?.x ?? 0,
        focal?.y ?? 0,
        null,
      );
    }
    if (!g.radial && det != 0) {
      // The gradient's t is an affine function of the point, n . p + k, so
      // it is the linear gradient starting where t is 0 and running 1 / |n|
      // along n.
      final ex = g.b.x - g.a.x, ey = g.b.y - g.a.y;
      final e2 = ex * ex + ey * ey;
      if (e2 > 0) {
        // The inverse transform, p = M p' + v.
        final ia = d / det, ib = -b / det, ic = -c / det, id = a / det;
        final vx = -(ia * tx + ic * ty), vy = -(ib * tx + id * ty);
        final nx = (ia * ex + ib * ey) / e2, ny = (ic * ex + id * ey) / e2;
        final k = ((vx - g.a.x) * ex + (vy - g.a.y) * ey) / e2;
        final n2 = nx * nx + ny * ny;
        if (n2 > 0) {
          final sx = -k * nx / n2, sy = -k * ny / n2;
          return GradientGeometry._(
            1,
            sx,
            sy,
            sx + nx / n2,
            sy + ny / n2,
            0,
            0,
            null,
          );
        }
      }
    }
    // A turn, move and even scale, possibly mirrored, keeps circles round.
    final similar = (a == d && b == -c) || (a == -d && b == c);
    if (g.radial && similar && det != 0) {
      final (cx, cy) = map(g.a.x, g.a.y);
      final (fx, fy) = focal == null ? (cx, cy) : map(focal.x, focal.y);
      return GradientGeometry._(
        kind,
        cx,
        cy,
        g.radius * math.sqrt(a * a + b * b),
        cy,
        fx,
        fy,
        null,
      );
    }
    return GradientGeometry._(
      kind,
      g.a.x,
      g.a.y,
      g.radial ? g.radius : g.b.x,
      g.b.y,
      focal?.x ?? 0,
      focal?.y ?? 0,
      Float64List.fromList([a, b, c, d, tx, ty]),
    );
  }

  /// 1 linear, 2 radial, 3 radial with a focal point.
  final int kind;

  /// A linear gradient's start, or a radial one's center.
  final double x0, y0;

  /// A linear gradient's end x, or a radial one's radius.
  final double x1;

  /// A linear gradient's end y.
  final double y1;

  /// A focal gradient's focal point.
  final double focalX, focalY;

  /// The affine map (a, b, c, d, tx, ty) from gradient space to the list's
  /// coordinates, or null when the points are in the list's coordinates.
  final Float64List? frame;

  /// Whether an analytic shape can take the gradient, which it evaluates in
  /// its own coordinates and with no focal point.
  bool get fitsShapes => frame == null && kind != 3;
}

@internal
final class GradientRamps {
  GradientRamps._();

  /// Ramps independent of [instance], for tests.
  @visibleForTesting
  GradientRamps.forTest();

  /// The ramps every list uses.
  static final GradientRamps instance = GradientRamps._();

  /// Texels across a ramp.
  static const int width = 256;

  /// Rows the texture starts with.
  static const int initialRows = 256;

  /// Rows the texture grows to at most, past which a row in use is given
  /// away.
  static const int maxRows = 4096;

  // Frames a row stays reserved after its last use, well past the frames a
  // GPU holds in flight.
  static const int _keepFrames = 16;

  // Bake stamps, unique across instances.
  static int _stamps = 0;

  int _rows = initialRows;
  int _used = 0;
  int _clock = _keepFrames + 1;
  List<CanvasGradient?> _owners = List.filled(initialRows, null);
  Int32List _lastUse = Int32List(initialRows);
  Int32List _rowStamps = Int32List(initialRows);
  Uint8List _pixels = Uint8List(width * initialRows * 4);
  final HashMap<CanvasGradient, int> _byRamp = HashMap(
    equals: (a, b) => a.sameRamp(b),
    hashCode: (g) => g.rampHash,
  );
  gpu.Texture? _texture;
  bool _dirty = false;

  /// The texture, once something baked a ramp into it.
  gpu.Texture? get texture => _texture;

  /// Rows the texture holds now.
  int get rows => _rows;

  /// The row [gradient]'s ramp is in, baking it when new, and marks it used
  /// this frame.
  int rowOf(CanvasGradient gradient) {
    final cached = gradient._row;
    if (cached >= 0 &&
        cached < _used &&
        _rowStamps[cached] == gradient._stamp) {
      _lastUse[cached] = _clock;
      return cached;
    }
    var row = _byRamp[gradient];
    if (row == null) {
      row = _claimRow();
      _bake(row, gradient);
    }
    _lastUse[row] = _clock;
    gradient
      .._row = row
      .._stamp = _rowStamps[row];
    return row;
  }

  /// The gradient whose ramp [row] holds, if any.
  CanvasGradient? ownerOf(int row) => row < _used ? _owners[row] : null;

  /// Starts a new frame of row use. [flush] does this.
  @visibleForTesting
  void tick() => _clock++;

  int _claimRow() {
    if (_used < _rows) return _used++;
    // The least recently used row past the frames in flight.
    var oldest = -1;
    for (var row = 0; row < _rows; row++) {
      if (oldest < 0 || _lastUse[row] < _lastUse[oldest]) oldest = row;
    }
    if (_lastUse[oldest] >= _clock - _keepFrames && _rows < maxRows) {
      _grow();
      return _used++;
    }
    _byRamp.remove(_owners[oldest]);
    return oldest;
  }

  void _grow() {
    final rows = _rows * 2;
    _owners = [..._owners, ...List<CanvasGradient?>.filled(_rows, null)];
    _lastUse = Int32List(rows)..setAll(0, _lastUse);
    _rowStamps = Int32List(rows)..setAll(0, _rowStamps);
    _pixels = Uint8List(width * rows * 4)..setAll(0, _pixels);
    _rows = rows;
    _dirty = true;
  }

  // A byte store keeps the low bits, so a channel over 1 would wrap to
  // another hue.
  // TODO(canvas): Bake ramps to a float texture so stops brighter than 1
  // survive on a scene-referred layer.
  static int _byte(double channel) => (channel * 255).round().clamp(0, 255);

  /// The baked texel at column [x] of [row], as four bytes.
  @visibleForTesting
  List<int> debugTexel(int row, int x) {
    final o = (row * width + x) * 4;
    return _pixels.sublist(o, o + 4);
  }

  void _bake(int row, CanvasGradient gradient) {
    _owners[row] = gradient;
    _byRamp[gradient] = row;
    _rowStamps[row] = ++_stamps;
    for (var x = 0; x < width; x++) {
      // Texel centers span the ends exactly, as the shader samples them.
      final color = gradient.colorAt(x / (width - 1));
      final o = (row * width + x) * 4;
      _pixels[o] = _byte(color.r);
      _pixels[o + 1] = _byte(color.g);
      _pixels[o + 2] = _byte(color.b);
      _pixels[o + 3] = _byte(color.a);
    }
    _dirty = true;
  }

  /// Starts a new frame and uploads ramps baked since the last call. Call
  /// before opening a render pass that draws them.
  /// With [newFrame] false, it stays within the current frame.
  void flush({bool newFrame = true}) {
    if (newFrame) tick();
    if (!_dirty) return;
    _dirty = false;
    var texture = _texture;
    if (texture == null || texture.height != _rows) {
      texture = _texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        width,
        _rows,
        format: gpu.PixelFormat.r8g8b8a8UNormInt,
      )..restoreContents = () => _dirty = true;
    }
    texture.overwrite(ByteData.sublistView(_pixels));
  }
}

// Each channel on its own, alpha included, as `dart:ui` blends two colors.
Rgba _lerp(Rgba a, Rgba b, double t) => Rgba(
  a.r + (b.r - a.r) * t,
  a.g + (b.g - a.g) * t,
  a.b + (b.b - a.b) * t,
  a.a + (b.a - a.a) * t,
);
