import 'package:flutter_scene/src/base/geometry.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// Where a scene's rendered screen views are shown.
///
/// The scene renders each view into a texture and hands it here. A Flutter
/// host draws it on a canvas, and a browser host puts it on a canvas element.
abstract interface class ViewPresenter {
  /// The area views are laid out in when the caller names no region, in
  /// logical pixels.
  Rect2D get bounds;

  /// Shows the [source] pixels of [texture] over [destination], which is in
  /// the same logical pixels as [bounds]. [viewIndex] numbers the screen
  /// views of one frame from zero, and stays the same for a view from frame
  /// to frame.
  void present(
    gpu.Texture texture,
    int viewIndex,
    Rect2D source,
    Rect2D destination,
    SamplingQuality quality,
  );
}
