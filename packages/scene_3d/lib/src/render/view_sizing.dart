import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

/// The view-projection of the view being rendered, which geometry sized in
/// screen pixels measures its width against.
///
/// Every pass inside the view reads the same value, so a shadow or
/// reflection pass, which draws with its own camera, sizes a pixel-wide
/// line as the view shows it.
final Float32List currentViewSizingTransform = Float32List(16)
  ..[0] = 1.0
  ..[5] = 1.0
  ..[10] = 1.0
  ..[15] = 1.0;

/// The logical width and height of the view being rendered.
final Float32List currentViewSizingSize = Float32List(2)
  ..[0] = 1.0
  ..[1] = 1.0;

/// The render target pixels one logical pixel of the view being rendered
/// covers, its device pixel ratio times its render scale.
///
/// Geometry and effects sized in logical pixels multiply by it, so they
/// cover the same share of the view on every display.
double currentViewSizingPixelRatio = 1.0;

/// Sets [currentViewSizingTransform], [currentViewSizingSize] and
/// [currentViewSizingPixelRatio] for the passes of one view, whose render
/// target is [targetSize] pixels.
void setCurrentViewSizing(
  Matrix4 viewProjection,
  Size2D size, {
  Size2D? targetSize,
}) {
  currentViewSizingTransform.setAll(0, viewProjection.storage);
  currentViewSizingSize[0] = size.width;
  currentViewSizingSize[1] = size.height;
  currentViewSizingPixelRatio = targetSize != null && size.height > 0
      ? targetSize.height / size.height
      : 1.0;
}
