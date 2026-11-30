import 'dart:ui' as ui;

import 'package:flutter_scene/canvas.dart';

import 'svg_drawing.dart';

/// Shows an [SvgDrawing] in its canvas layer, recorded once and replayed
/// until the drawing or its placement changes.
///
/// The drawing is [width] by [height] pixels at [pixelsPerUnit] (its own
/// size where one is null, keeping its aspect ratio where only one is
/// given), and the point at ([anchorX], [anchorY]), fractions from its top
/// left, sits at the node's origin.
///
/// {@category SVG}
class Svg2D extends DrawList2DComponent {
  /// Creates a drawable showing [drawing].
  Svg2D(
    this._drawing, {
    this._width,
    this._height,
    this._anchorX = 0.5,
    this._anchorY = 0.5,
    super.pixelsPerUnit,
  }) : super(retained: true);

  /// The drawing shown.
  SvgDrawing get drawing => _drawing;
  SvgDrawing _drawing;
  set drawing(SvgDrawing value) {
    _drawing = value;
    invalidate();
  }

  /// The width in pixels, or null for the drawing's own.
  double? get width => _width;
  double? _width;
  set width(double? value) {
    _width = value;
    invalidate();
  }

  /// The height in pixels, or null for the drawing's own.
  double? get height => _height;
  double? _height;
  set height(double? value) {
    _height = value;
    invalidate();
  }

  /// The horizontal anchor, from the drawing's left (0) to its right (1).
  double get anchorX => _anchorX;
  double _anchorX;
  set anchorX(double value) {
    _anchorX = value;
    invalidate();
  }

  /// The vertical anchor, from the drawing's top (0) to its bottom (1).
  double get anchorY => _anchorY;
  double _anchorY;
  set anchorY(double value) {
    _anchorY = value;
    invalidate();
  }

  /// The size the drawing is shown at, in pixels.
  ui.Size get displaySize {
    final own = _drawing.size;
    final w = _width, h = _height;
    if (own.isEmpty) return ui.Size(w ?? 0, h ?? 0);
    if (w != null && h != null) return ui.Size(w, h);
    if (w != null) return ui.Size(w, w * own.height / own.width);
    if (h != null) return ui.Size(h * own.width / own.height, h);
    return own;
  }

  @override
  void draw(DrawList2D list) {
    final own = _drawing.size;
    if (own.isEmpty) return;
    final shown = displaySize;
    list
      ..translate(-shown.width * _anchorX, -shown.height * _anchorY)
      ..scale(shown.width / own.width, shown.height / own.height);
    _drawing.draw(list);
  }
}
