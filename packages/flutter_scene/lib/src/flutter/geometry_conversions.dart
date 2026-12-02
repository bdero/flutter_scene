import 'dart:ui' as ui;

import 'package:flutter_scene/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

/// The engine's size from a Flutter one.
/// {@category Widgets}
extension SizeToSize2D on ui.Size {
  /// This size as the engine's [Size2D].
  Size2D toSize2D() => Size2D(width, height);
}

/// A Flutter size from the engine's.
/// {@category Widgets}
extension Size2DToSize on Size2D {
  /// This size as a Flutter [ui.Size].
  ui.Size toSize() => ui.Size(width, height);
}

/// The engine's rectangle from a Flutter one.
/// {@category Widgets}
extension RectToRect2D on ui.Rect {
  /// This rectangle as the engine's [Rect2D].
  Rect2D toRect2D() => Rect2D.fromLTRB(left, top, right, bottom);
}

/// A Flutter rectangle from the engine's.
/// {@category Widgets}
extension Rect2DToRect on Rect2D {
  /// This rectangle as a Flutter [ui.Rect].
  ui.Rect toRect() => ui.Rect.fromLTRB(left, top, right, bottom);
}

/// A vector from a Flutter offset.
/// {@category Widgets}
extension OffsetToVector2 on ui.Offset {
  /// This offset as a [Vector2].
  Vector2 toVector2() => Vector2(dx, dy);
}

/// A Flutter offset from a vector.
/// {@category Widgets}
extension Vector2ToOffset on Vector2 {
  /// This vector as a Flutter [ui.Offset].
  ui.Offset toOffset() => ui.Offset(x, y);
}

/// Flutter's filter quality from the engine's sampling quality.
/// {@category Widgets}
extension SamplingQualityToFilterQuality on SamplingQuality {
  /// This quality as a Flutter [ui.FilterQuality].
  ui.FilterQuality toFilterQuality() => ui.FilterQuality.values[index];
}

/// The engine's sampling quality from Flutter's filter quality.
/// {@category Widgets}
extension FilterQualityToSamplingQuality on ui.FilterQuality {
  /// This quality as the engine's [SamplingQuality].
  SamplingQuality toSamplingQuality() => SamplingQuality.values[index];
}
