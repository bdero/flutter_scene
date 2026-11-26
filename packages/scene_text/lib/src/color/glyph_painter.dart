import 'dart:typed_data';

import 'png.dart';

/// Receives a color glyph's paint operations in font units, with y up.
abstract interface class GlyphPainter {
  /// Saves the transform and concatenates this affine transform.
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  );

  /// Restores the previous transform.
  void popTransform();

  /// Intersects the clip with the outline of [glyph].
  void pushClipGlyph(int glyph);

  /// Intersects the clip with this rectangle.
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax);

  /// Restores the previous clip.
  void popClip();

  /// Fills the current clip with [color].
  void paintColor(PaintColor color);

  /// Paints a bitmap at its reported extents.
  void paintImage(GlyphImage image);

  /// Fills the clip with a linear gradient defined by three points.
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  );

  /// Fills the clip with a gradient between two circles.
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  );

  /// Fills the clip with a sweep whose angles are in radians.
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  );

  /// Starts an isolated group with a transparent backdrop.
  void pushGroup();

  /// Composites the isolated group over its parent using [mode].
  void popGroup(CompositeMode mode);
}

/// A resolved color retaining its palette or foreground reference.
final class PaintColor {
  /// Creates a resolved color and its original paint opacity.
  const PaintColor({
    required this.argb,
    required this.foreground,
    required this.paletteIndex,
    required this.alpha,
  });

  /// Packed ARGB with the paint opacity multiplied into its alpha byte.
  final int argb;

  /// Whether this color references the supplied foreground.
  final bool foreground;

  /// The palette entry, or null for the foreground.
  final int? paletteIndex;

  /// The unrounded paint opacity after variation deltas.
  final double alpha;
}

/// A gradient's behavior outside its stop interval.
enum ExtendMode {
  /// Extends the endpoint colors.
  pad,

  /// Repeats the gradient.
  repeat,

  /// Repeats with alternating direction.
  reflect,
}

/// A gradient stop in the font's stored order.
final class ColorStop {
  /// Creates a stop at [offset].
  const ColorStop({required this.offset, required this.color});

  /// The stop's position along the gradient.
  final double offset;

  /// The resolved color and its source reference.
  final PaintColor color;
}

/// A gradient's extension rule and ordered stops.
final class ColorLine {
  /// Creates a color line, retaining the supplied stop order.
  ColorLine({required this.extend, required List<ColorStop> stops})
    : stops = List.unmodifiable(stops);

  /// How the gradient extends beyond its stop interval.
  final ExtendMode extend;

  /// Stops in their stored order, without sorting or clipping.
  final List<ColorStop> stops;
}

/// COLR compositing operators in their table order.
enum CompositeMode {
  /// Discards both source and destination.
  clear,

  /// Replaces the destination with the source.
  src,

  /// Preserves the destination.
  dest,

  /// Places the source over the destination.
  srcOver,

  /// Places the destination over the source.
  destOver,

  /// Keeps the source inside the destination.
  srcIn,

  /// Keeps the destination inside the source.
  destIn,

  /// Keeps the source outside the destination.
  srcOut,

  /// Keeps the destination outside the source.
  destOut,

  /// Places the source atop the destination.
  srcAtop,

  /// Places the destination atop the source.
  destAtop,

  /// Keeps nonoverlapping source and destination.
  xor,

  /// Adds source and destination.
  plus,

  /// Blends using screen.
  screen,

  /// Blends using overlay.
  overlay,

  /// Selects the darker color.
  darken,

  /// Selects the lighter color.
  lighten,

  /// Blends using color dodge.
  colorDodge,

  /// Blends using color burn.
  colorBurn,

  /// Blends using hard light.
  hardLight,

  /// Blends using soft light.
  softLight,

  /// Blends using difference.
  difference,

  /// Blends using exclusion.
  exclusion,

  /// Multiplies source and destination.
  multiply,

  /// Uses source hue and destination saturation and luminosity.
  hslHue,

  /// Uses source saturation and destination hue and luminosity.
  hslSaturation,

  /// Uses source hue and saturation and destination luminosity.
  hslColor,

  /// Uses source luminosity and destination hue and saturation.
  hslLuminosity,
}

/// An encoded bitmap glyph and its placement in font units.
final class GlyphImage {
  /// Creates an image with pixel dimensions and font-unit extents.
  const GlyphImage({
    required this.format,
    required this.width,
    required this.height,
    required this.bytes,
    required this.slant,
    required this.extents,
  });

  /// The four-character image format tag.
  final String format;

  /// The reported pixel width, zero when unspecified.
  final int width;

  /// The reported pixel height, zero when unspecified.
  final int height;

  /// The encoded image bytes.
  final Uint8List bytes;

  /// The synthetic slant ratio.
  final double slant;

  /// Bearings and signed dimensions in font units, with y up.
  final ({double xBearing, double yBearing, double width, double height})
  extents;

  /// The decoded pixels, or null for a format other than PNG or a malformed
  /// image.
  // TODO(text-bitmap-formats): decode sbix's 'jpg ' and 'tiff' images; no
  // shipping emoji font uses them.
  GlyphPixels? decode() => format == 'png ' ? decodePng(bytes) : null;
}

final _float = Float32List(1);

/// Rounds an intermediate paint value to IEEE 754 binary32.
double paintFloat(double value) => (_float[0] = value, _float[0]).$2;
