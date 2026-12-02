/// Plain 2D value types for sizes, rectangles and colors, with no dependency
/// on Flutter. Their names differ from `dart:ui`'s on purpose, so a file that
/// imports both never has one silently stand in for the other.
library;

import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import 'foundation.dart';

/// A width and a height.
/// {@category Rendering}
@immutable
class Size2D {
  /// A size of [width] by [height].
  const Size2D(this.width, this.height);

  /// A [dimension] by [dimension] size.
  const Size2D.square(double dimension) : width = dimension, height = dimension;

  /// Nothing by nothing.
  static const Size2D zero = Size2D(0, 0);

  final double width;
  final double height;

  /// Whether either side is zero or less.
  bool get isEmpty => width <= 0 || height <= 0;

  /// Width over height, or zero when the height is zero.
  double get aspectRatio => height == 0 ? 0 : width / height;

  /// The smaller side.
  double get shortestSide => width < height ? width : height;

  /// The larger side.
  double get longestSide => width > height ? width : height;

  /// This size with both sides multiplied by [factor].
  Size2D operator *(double factor) => Size2D(width * factor, height * factor);

  /// This size with both sides divided by [divisor].
  Size2D operator /(double divisor) =>
      Size2D(width / divisor, height / divisor);

  /// This size as a vector.
  Vector2 toVector2() => Vector2(width, height);

  /// The rectangle of this size with its top left corner at the origin.
  Rect2D asRect() => Rect2D.fromLTWH(0, 0, width, height);

  @override
  bool operator ==(Object other) =>
      other is Size2D && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() =>
      'Size2D(${width.toStringAsFixed(1)}, ${height.toStringAsFixed(1)})';
}

/// An axis-aligned rectangle, with y growing downward.
/// {@category Rendering}
@immutable
class Rect2D {
  /// A rectangle from its edges.
  const Rect2D.fromLTRB(this.left, this.top, this.right, this.bottom);

  /// A rectangle from its top left corner and its size.
  const Rect2D.fromLTWH(double left, double top, double width, double height)
    : this.fromLTRB(left, top, left + width, top + height);

  /// A zero-sized rectangle at the origin.
  static const Rect2D zero = Rect2D.fromLTRB(0, 0, 0, 0);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;

  /// The rectangle's extent.
  Size2D get size => Size2D(width, height);

  /// Whether every edge is a finite number.
  bool get isFinite =>
      left.isFinite && top.isFinite && right.isFinite && bottom.isFinite;

  /// This rectangle with every edge moved outward by [delta].
  Rect2D inflate(double delta) =>
      Rect2D.fromLTRB(left - delta, top - delta, right + delta, bottom + delta);

  /// Whether the rectangle encloses no area.
  bool get isEmpty => left >= right || top >= bottom;

  /// The top left corner.
  Vector2 get topLeft => Vector2(left, top);

  /// The middle of the rectangle.
  Vector2 get center => Vector2(left + width / 2, top + height / 2);

  /// Whether the point ([x], [y]) is inside, counting the left and top edges.
  bool containsPoint(double x, double y) =>
      x >= left && x < right && y >= top && y < bottom;

  /// This rectangle moved by ([dx], [dy]).
  Rect2D translate(double dx, double dy) =>
      Rect2D.fromLTRB(left + dx, top + dy, right + dx, bottom + dy);

  /// The area this rectangle and [other] share, which may be empty.
  Rect2D intersect(Rect2D other) => Rect2D.fromLTRB(
    left > other.left ? left : other.left,
    top > other.top ? top : other.top,
    right < other.right ? right : other.right,
    bottom < other.bottom ? bottom : other.bottom,
  );

  @override
  bool operator ==(Object other) =>
      other is Rect2D &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() =>
      'Rect2D.fromLTRB(${left.toStringAsFixed(1)}, '
      '${top.toStringAsFixed(1)}, ${right.toStringAsFixed(1)}, '
      '${bottom.toStringAsFixed(1)})';
}

/// An authored color, sRGB-encoded with straight alpha, each channel from 0
/// to 1.
///
/// This is the color a person picks. Lighting math uses linear `Vector3` and
/// `Vector4` values, which [toLinear] converts to.
/// {@category Rendering}
@immutable
class Rgba {
  /// A color from its channels.
  const Rgba(this.r, this.g, this.b, [this.a = 1.0]);

  /// A color from a packed `0xAARRGGBB` value.
  const Rgba.fromArgb32(int value)
    : a = ((value >> 24) & 0xFF) / 255,
      r = ((value >> 16) & 0xFF) / 255,
      g = ((value >> 8) & 0xFF) / 255,
      b = (value & 0xFF) / 255;

  static const Rgba white = Rgba(1, 1, 1);
  static const Rgba black = Rgba(0, 0, 0);
  static const Rgba transparent = Rgba(0, 0, 0, 0);

  final double r;
  final double g;
  final double b;
  final double a;

  /// This color with [alpha] in place of its own.
  Rgba withAlpha(double alpha) => Rgba(r, g, b, alpha);

  /// The packed `0xAARRGGBB` form, each channel rounded to 8 bits.
  int toArgb32() {
    int channel(double v) => (v.clamp(0.0, 1.0) * 255).round();
    return (channel(a) << 24) |
        (channel(r) << 16) |
        (channel(g) << 8) |
        channel(b);
  }

  /// The channels as stored, sRGB-encoded.
  Vector4 toVector4() => Vector4(r, g, b, a);

  /// This color as linear RGBA, the form material and light colors take.
  /// Alpha passes through unchanged, channels above 1 stay above 1, and
  /// negative channels clip to 0.
  Vector4 toLinearRgba() => Vector4(_decode(r), _decode(g), _decode(b), a);

  /// This color as linear RGB, ignoring alpha. See [toLinearRgba].
  Vector3 toLinearRgb() => Vector3(_decode(r), _decode(g), _decode(b));

  // The sRGB EOTF (IEC 61966-2-1), clipping negatives and extending past 1.
  static double _decode(double v) {
    if (v <= 0.0) return 0.0;
    if (v <= 0.04045) return v / 12.92;
    return math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  }

  @override
  bool operator ==(Object other) =>
      other is Rgba &&
      other.r == r &&
      other.g == g &&
      other.b == b &&
      other.a == a;

  @override
  int get hashCode => Object.hash(r, g, b, a);

  @override
  String toString() => 'Rgba($r, $g, $b, $a)';
}

/// How a texture is filtered when it is drawn at a different size, from
/// cheapest to best looking.
/// {@category Rendering}
enum SamplingQuality {
  /// Nearest neighbor, which keeps hard pixel edges.
  none,

  /// Bilinear.
  low,

  /// Bilinear with mipmaps.
  medium,

  /// The best the host offers, bicubic where it has one.
  high,
}
