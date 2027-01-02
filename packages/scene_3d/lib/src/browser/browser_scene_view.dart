import 'dart:js_interop';

import 'package:scene_core/src/browser/canvas_presenter.dart';
import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/scene.dart';
import 'package:web/web.dart' as web;

/// Draws a [Scene] on a canvas element every display frame, on a page with
/// no Flutter.
///
/// The scene fills the canvas's CSS box at the display's pixel density.
/// Install a host first (`installBrowserHost`), and style the canvas with a
/// size, since a frame sets only its backing store.
/// {@category Widgets}
final class BrowserSceneView {
  BrowserSceneView({
    required this.canvas,
    required this.scene,
    required this.camera,
    this.onFrame,
    this.pixelRatio,
  }) : _presenter = CanvasPresenter(canvas);

  /// The element the scene is shown on.
  final web.HTMLCanvasElement canvas;

  /// The scene drawn.
  final Scene scene;

  /// The camera drawn from. Assign another to switch.
  Camera camera;

  /// Called before each frame with the seconds since the last one, the place
  /// to move things.
  void Function(double deltaSeconds)? onFrame;

  /// Physical pixels per CSS pixel, or null for the display's own.
  double? pixelRatio;

  final CanvasPresenter _presenter;
  int _request = 0;
  double? _lastTime;

  /// How many frames have been shown. A frame held while the scene waits on
  /// something it draws with is not counted, so this stays at zero until the
  /// first real frame is on the canvas.
  int get frameCount => _presenter.framesShown;

  /// Whether frames are being drawn.
  bool get isRunning => _request != 0;

  /// Starts drawing. Frames begin once the engine's shaders have loaded.
  void start() {
    if (isRunning) return;
    _lastTime = null;
    _schedule();
  }

  /// Stops drawing. The canvas keeps its last frame.
  void stop() {
    if (!isRunning) return;
    web.window.cancelAnimationFrame(_request);
    _request = 0;
  }

  void _schedule() {
    _request = web.window.requestAnimationFrame(_frame.toJS);
  }

  void _frame(JSNumber time) {
    _schedule();
    final now = time.toDartDouble;
    final delta = ((now - (_lastTime ?? now)) / 1000).clamp(0.0, 0.25);
    _lastTime = now;
    if (!Scene.isReadyToRender) return;
    if (canvas.clientWidth == 0 || canvas.clientHeight == 0) return;
    onFrame?.call(delta);
    scene.presentView(camera, _presenter, pixelRatio: pixelRatio);
  }
}
