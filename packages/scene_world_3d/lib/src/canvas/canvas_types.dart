/// Value types of the 2D API.
///
/// Each enum lists its values in the order `dart:ui` lists the matching one,
/// so a Flutter host converts by index.
library;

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
