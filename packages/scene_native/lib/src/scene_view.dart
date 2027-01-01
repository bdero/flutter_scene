import 'dart:async';

import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'backend.dart';

/// Draws a [Scene] in a [SceneWindow] every display frame, with no Flutter.
///
/// The scene fills the window at its display's pixel density. The view
/// stops when the window closes.
final class NativeSceneView {
  NativeSceneView({
    required this.window,
    required this.scene,
    required this.camera,
    this.onFrame,
    this.pixelRatio,
    Vector4? background,
  }) : background = background ?? Vector4(0, 0, 0, 1);

  /// The window the scene is shown in.
  final SceneWindow window;

  /// The scene drawn.
  final Scene scene;

  /// The camera drawn from. Assign another to switch.
  Camera camera;

  /// Called before each frame with the seconds since the last one, the place
  /// to move things.
  void Function(double deltaSeconds)? onFrame;

  /// Physical pixels per logical pixel, or null for the display's own.
  double? pixelRatio;

  /// The color where the scene draws nothing, opaque black unless given. A
  /// window has nothing behind it to show through.
  Vector4 background;

  bool _running = false;
  Future<void>? _loop;

  /// How many frames have been shown. A frame held while the scene waits on
  /// something it draws with is not counted.
  int get frameCount => window.framesShown;

  /// Whether frames are being drawn.
  bool get isRunning => _running;

  /// Starts drawing. Frames begin once the engine's shaders have loaded.
  void start() {
    if (_running) return;
    _running = true;
    _loop = _run();
  }

  /// Stops drawing after the frame in flight. The window keeps its last
  /// frame.
  Future<void> stop() async {
    _running = false;
    await _loop;
  }

  /// Completes when the view stops, which a closed window also causes.
  Future<void> get done => _loop ?? Future<void>.value();

  Future<void> _run() async {
    final clock = Stopwatch()..start();
    double? last;
    while (_running && await window.nextFrame()) {
      if (!_running) break;
      final now = clock.elapsedMicroseconds / 1e6;
      final delta = (now - (last ?? now)).clamp(0.0, 0.25);
      last = now;
      final presents = window.presentCount;
      if (Scene.isReadyToRender && window.width > 0 && window.height > 0) {
        onFrame?.call(delta);
        scene.presentViews(
          [RenderView(camera: camera, clearColor: background)],
          window.presenter,
          pixelRatio: pixelRatio ?? window.pixelRatio,
        );
      }
      // The display paces a frame that was presented. One that was not
      // would spin, so it waits a moment.
      if (window.presentCount == presents) {
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
    }
    _running = false;
  }
}
