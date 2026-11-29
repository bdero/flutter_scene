import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal, listEquals;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// A linear or radial color gradient that fills [DrawList2D] shapes in
/// place of a solid color, in the list's coordinates at the time of the draw,
/// as a `dart:ui` gradient shader is in a canvas's.
///
/// Colors interpolate between [stops] (evenly spread when null) in straight
/// alpha, and [tileMode] says what lies beyond the ends.
///
/// {@category 2D}
final class CanvasGradient {
  /// A gradient along the line from [from] to [to].
  CanvasGradient.linear(
    ui.Offset from,
    ui.Offset to,
    List<ui.Color> colors, {
    List<double>? stops,
    this.tileMode = ui.TileMode.clamp,
  }) : radial = false,
       a = from,
       b = to,
       radius = 0,
       colors = List.unmodifiable(colors),
       stops = stops == null ? null : List.unmodifiable(stops) {
    _check();
  }

  /// A gradient out from [center] to [radius].
  CanvasGradient.radial(
    ui.Offset center,
    this.radius,
    List<ui.Color> colors, {
    List<double>? stops,
    this.tileMode = ui.TileMode.clamp,
  }) : radial = true,
       a = center,
       b = center,
       colors = List.unmodifiable(colors),
       stops = stops == null ? null : List.unmodifiable(stops) {
    _check();
  }

  /// Whether the gradient runs out from a center rather than along a line.
  final bool radial;

  /// The line's start, or the center.
  final ui.Offset a;

  /// The line's end; the center again for a radial gradient.
  final ui.Offset b;

  /// A radial gradient's radius.
  final double radius;

  /// The colors, at least two.
  final List<ui.Color> colors;

  /// Where along the gradient each color sits, from 0 to 1, or null to space
  /// them evenly.
  final List<double>? stops;

  /// What lies beyond the gradient's ends.
  final ui.TileMode tileMode;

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
  ui.Color colorAt(double t) {
    final count = colors.length;
    double stopAt(int i) => stops?[i] ?? i / (count - 1);
    if (t <= stopAt(0)) return colors.first;
    for (var i = 1; i < count; i++) {
      final end = stopAt(i);
      if (t <= end) {
        final start = stopAt(i - 1);
        final f = end > start ? (t - start) / (end - start) : 1.0;
        return ui.Color.lerp(colors[i - 1], colors[i], f)!;
      }
    }
    return colors.last;
  }

  /// A key two gradients with the same ramp share.
  @internal
  bool sameRamp(CanvasGradient other) =>
      listEquals(colors, other.colors) && listEquals(stops, other.stops);
}

/// The texture every gradient's colors are baked into, one row of
/// [width] texels a ramp, shared by all shape draws so they batch.
@internal
final class GradientRamps {
  GradientRamps._();

  /// The ramps every list uses.
  static final GradientRamps instance = GradientRamps._();

  /// Texels across a ramp.
  static const int width = 256;

  /// Ramps the texture holds; past this it starts over.
  static const int rows = 256;

  final List<CanvasGradient> _ramps = [];
  final Uint8List _pixels = Uint8List(width * rows * 4);
  gpu.Texture? _texture;
  bool _dirty = false;

  /// The texture, once something baked a ramp into it.
  gpu.Texture? get texture => _texture;

  /// The row [gradient]'s ramp is in, baking it when new.
  int rowOf(CanvasGradient gradient) {
    for (var i = 0; i < _ramps.length; i++) {
      if (identical(_ramps[i], gradient) || _ramps[i].sameRamp(gradient)) {
        return i;
      }
    }
    // TODO(canvas-gradient-eviction): evict ramps not drawn lately instead
    // of starting over, which recolors the rows lists already hold.
    if (_ramps.length == rows) _ramps.clear();
    final row = _ramps.length;
    _ramps.add(gradient);
    for (var x = 0; x < width; x++) {
      // Texel centers span the ends exactly, as the shader samples them.
      final color = gradient.colorAt(x / (width - 1));
      final o = (row * width + x) * 4;
      _pixels[o] = (color.r * 255).round();
      _pixels[o + 1] = (color.g * 255).round();
      _pixels[o + 2] = (color.b * 255).round();
      _pixels[o + 3] = (color.a * 255).round();
    }
    _dirty = true;
    return row;
  }

  /// Uploads ramps baked since the last call. Call before opening a render
  /// pass that draws them.
  void flush() {
    if (!_dirty) return;
    _dirty = false;
    final texture = _texture ??= gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      rows,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
    );
    texture.overwrite(ByteData.sublistView(_pixels));
  }
}
