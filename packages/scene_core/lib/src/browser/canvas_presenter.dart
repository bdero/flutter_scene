import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/view_presenter.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:web/web.dart' as web;

/// Shows a scene's view on a canvas element in the page.
///
/// The canvas shows one view, stretched over its whole CSS box. Its backing
/// store takes the size of the frame it is given.
/// {@category Rendering}
final class CanvasPresenter implements PageCanvasPresenter {
  CanvasPresenter(this.canvas);

  /// The element frames are shown on.
  final web.HTMLCanvasElement canvas;

  @override
  Rect2D get bounds => Rect2D.fromLTWH(
    0,
    0,
    canvas.clientWidth.toDouble(),
    canvas.clientHeight.toDouble(),
  );

  // TODO(browser-multi-view): a frame with several screen views shows only
  // its first. Composite them, or give each view its own canvas.
  @override
  void present(
    gpu.Texture texture,
    int viewIndex,
    Rect2D source,
    Rect2D destination,
    SamplingQuality quality,
  ) {
    if (viewIndex != 0) return;
    // A scene waiting on something it draws with shows its last frame again,
    // which is the same texture.
    if (!identical(texture, _shown)) {
      _shown = texture;
      _framesShown++;
    }
    gpu.gpuHost.presentToCanvas(texture, canvas);
  }

  /// How many new frames have been shown. A frame shown again while a scene
  /// waits on a resource is not counted.
  int get framesShown => _framesShown;
  int _framesShown = 0;
  gpu.Texture? _shown;
}
