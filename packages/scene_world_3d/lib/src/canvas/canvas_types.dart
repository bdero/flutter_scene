/// Value types of the 2D API.
///
/// Each enum lists its values in the order `dart:ui` lists the matching one,
/// so a Flutter host converts by index.
library;

import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart' show immutable;
import 'package:scene_core/src/base/geometry.dart' show Rect2D;

/// Distances in from the edges of a rectangle.
/// {@category 2D}
@immutable
final class EdgeInsets2D {
  /// Insets from each edge.
  const EdgeInsets2D.fromLTRB(this.left, this.top, this.right, this.bottom);

  /// The same inset from every edge.
  const EdgeInsets2D.all(double value)
    : left = value,
      top = value,
      right = value,
      bottom = value;

  /// No insets.
  static const EdgeInsets2D zero = EdgeInsets2D.fromLTRB(0, 0, 0, 0);

  final double left;
  final double top;
  final double right;
  final double bottom;

  @override
  bool operator ==(Object other) =>
      other is EdgeInsets2D &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'EdgeInsets2D($left, $top, $right, $bottom)';
}

/// A rectangle with rounded corners, y growing downward. Each corner has an
/// x and a y radius.
/// {@category 2D}
@immutable
final class RRect2D {
  /// A rounded rectangle from its edges and each corner's radii.
  const RRect2D.fromLTRBAndCorners(
    this.left,
    this.top,
    this.right,
    this.bottom, {
    this.tlRadiusX = 0,
    this.tlRadiusY = 0,
    this.trRadiusX = 0,
    this.trRadiusY = 0,
    this.brRadiusX = 0,
    this.brRadiusY = 0,
    this.blRadiusX = 0,
    this.blRadiusY = 0,
  });

  /// A rounded rectangle from its edges, every corner a circle of [radius].
  const RRect2D.fromLTRBR(
    this.left,
    this.top,
    this.right,
    this.bottom,
    double radius,
  ) : tlRadiusX = radius,
      tlRadiusY = radius,
      trRadiusX = radius,
      trRadiusY = radius,
      brRadiusX = radius,
      brRadiusY = radius,
      blRadiusX = radius,
      blRadiusY = radius;

  /// [rect] with every corner a circle of [radius].
  RRect2D.fromRectAndRadius(Rect2D rect, double radius)
    : this.fromLTRBR(rect.left, rect.top, rect.right, rect.bottom, radius);

  final double left;
  final double top;
  final double right;
  final double bottom;

  /// The top left corner's radii.
  final double tlRadiusX, tlRadiusY;

  /// The top right corner's radii.
  final double trRadiusX, trRadiusY;

  /// The bottom right corner's radii.
  final double brRadiusX, brRadiusY;

  /// The bottom left corner's radii.
  final double blRadiusX, blRadiusY;

  double get width => right - left;
  double get height => bottom - top;

  /// The middle of the rectangle.
  double get centerX => left + width / 2;
  double get centerY => top + height / 2;

  /// The rectangle without its rounding.
  Rect2D get outerRect => Rect2D.fromLTRB(left, top, right, bottom);

  /// This rounded rectangle with its radii scaled down together until
  /// neighboring corners fit the side between them.
  RRect2D scaleRadii() {
    var scale = 1.0;
    void fit(double a, double b, double limit) {
      final sum = a + b;
      if (sum > limit && sum != 0) scale = math.min(scale, limit / sum);
    }

    final w = width.abs(), h = height.abs();
    fit(blRadiusY, tlRadiusY, h);
    fit(tlRadiusX, trRadiusX, w);
    fit(trRadiusY, brRadiusY, h);
    fit(brRadiusX, blRadiusX, w);
    if (scale >= 1) return this;
    return RRect2D.fromLTRBAndCorners(
      left,
      top,
      right,
      bottom,
      tlRadiusX: tlRadiusX * scale,
      tlRadiusY: tlRadiusY * scale,
      trRadiusX: trRadiusX * scale,
      trRadiusY: trRadiusY * scale,
      brRadiusX: brRadiusX * scale,
      brRadiusY: brRadiusY * scale,
      blRadiusX: blRadiusX * scale,
      blRadiusY: blRadiusY * scale,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RRect2D &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom &&
      other.tlRadiusX == tlRadiusX &&
      other.tlRadiusY == tlRadiusY &&
      other.trRadiusX == trRadiusX &&
      other.trRadiusY == trRadiusY &&
      other.brRadiusX == brRadiusX &&
      other.brRadiusY == brRadiusY &&
      other.blRadiusX == blRadiusX &&
      other.blRadiusY == blRadiusY;

  @override
  int get hashCode => Object.hash(
    left,
    top,
    right,
    bottom,
    tlRadiusX,
    tlRadiusY,
    trRadiusX,
    trRadiusY,
    brRadiusX,
    brRadiusY,
    blRadiusX,
    blRadiusY,
  );

  @override
  String toString() =>
      'RRect2D($left, $top, $right, $bottom, '
      'tl: ($tlRadiusX, $tlRadiusY), tr: ($trRadiusX, $trRadiusY), '
      'br: ($brRadiusX, $brRadiusY), bl: ($blRadiusX, $blRadiusY))';
}

/// How a 2D draw combines with what is already drawn behind it.
/// {@category 2D}
enum BlendMode2D {
  /// Drops both the source and the destination.
  clear,

  /// Replaces the destination.
  src,

  /// Keeps the destination.
  dst,

  /// Draws the source over the destination, the default.
  srcOver,

  /// Draws the source under the destination.
  dstOver,

  /// Keeps the source where the destination has coverage.
  srcIn,

  /// Keeps the destination where the source has coverage.
  dstIn,

  /// Keeps the source where the destination has none.
  srcOut,

  /// Keeps the destination where the source has none.
  dstOut,

  /// Draws the source over the destination, inside the destination.
  srcATop,

  /// Draws the destination over the source, inside the source.
  dstATop,

  /// Keeps each where the other has no coverage.
  xor,

  /// Adds the source to the destination.
  plus,

  /// Multiplies the color channels, alpha included.
  modulate,

  /// Multiplies the inverses, which brightens.
  screen,

  /// Multiplies or screens by the destination's lightness.
  overlay,

  /// Keeps the darker of the two per channel.
  darken,

  /// Keeps the lighter of the two per channel.
  lighten,

  /// Divides the destination by the inverse of the source.
  colorDodge,

  /// Divides the inverse of the destination by the source.
  colorBurn,

  /// Multiplies or screens by the source's lightness.
  hardLight,

  /// A softer [hardLight].
  softLight,

  /// Subtracts the darker from the lighter per channel.
  difference,

  /// A lower contrast [difference].
  exclusion,

  /// Multiplies the color channels, which darkens.
  multiply,

  /// The source's hue with the destination's saturation and luminosity.
  hue,

  /// The source's saturation with the destination's hue and luminosity.
  saturation,

  /// The source's hue and saturation with the destination's luminosity.
  color,

  /// The source's luminosity with the destination's hue and saturation.
  luminosity,
}

/// The shape at the ends of a stroked line.
/// {@category 2D}
enum StrokeCap2D {
  /// Ends flat at the end point.
  butt,

  /// Ends in a half circle past the end point.
  round,

  /// Ends flat, half the stroke width past the end point.
  square,
}

/// The shape where two stroked segments meet.
/// {@category 2D}
enum StrokeJoin2D {
  /// A sharp corner.
  miter,

  /// A rounded corner.
  round,

  /// A cut off corner.
  bevel,
}

/// Which parts of a self-overlapping path are inside it.
/// {@category 2D}
enum PathFillType2D {
  /// Inside where the winding number is not zero.
  nonZero,

  /// Inside where the path is crossed an odd number of times.
  evenOdd,
}

/// What a gradient draws outside its range.
/// {@category 2D}
enum TileMode2D {
  /// Extends the edge color.
  clamp,

  /// Repeats the gradient.
  repeated,

  /// Repeats the gradient, mirrored every other time.
  mirror,

  /// Draws nothing.
  decal,
}
