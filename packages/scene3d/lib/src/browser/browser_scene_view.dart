import 'dart:js_interop';
import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/browser/canvas_presenter.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/view/scene_view_modes.dart';
import 'package:web/web.dart' as web;

/// Draws a [Scene] on a canvas element, on a page with no Flutter.
///
/// The scene fills the canvas's CSS box at the display's pixel density.
/// Install a host first (`installBrowserHost`), and style the canvas with a
/// size, since a frame sets only its backing store.
///
/// The view draws from [camera], else [cameraBuilder], else the scene's
/// primary camera (a node with a `CameraComponent`). `BrowserCameraInput`
/// sends the canvas's input to that camera's controller, and
/// `BrowserScenePicker` reports what the pointer is over. Each is a class of
/// its own, so a page that uses neither does not carry its code.
///
/// Frames stop while the canvas is scrolled out of view or its tab is
/// hidden, and with [SceneRenderMode.onDemand] also while nothing changes.
/// Call [dispose] when the canvas leaves the page.
/// {@category Widgets}
final class BrowserSceneView {
  /// Shows [scene] on [canvas]. Call [start] to begin drawing.
  BrowserSceneView({
    required this.canvas,
    required this.scene,
    this.camera,
    this.cameraBuilder,
    this.onFrame,
    this.onFrameShown,
    this.pixelRatio,
    this.renderMode = SceneRenderMode.continuous,
    this.settleFrames = 1,
    this.maxFrameRate,
    this.reducedMotionPolicy = ReducedMotionPolicy.respectPlatform,
    this.onReducedMotionChanged,
  }) : _presenter = CanvasPresenter(canvas);

  /// The element the scene is shown on.
  final web.HTMLCanvasElement canvas;

  /// The scene drawn.
  final Scene scene;

  /// The camera drawn from, or null for [cameraBuilder] or the scene's own.
  Camera? camera;

  /// Builds the camera for each frame from the time the view has run, when
  /// [camera] is null.
  Camera Function(Duration elapsed)? cameraBuilder;

  /// Called before each frame with the seconds since the last one, the place
  /// to move things.
  void Function(double deltaSeconds)? onFrame;

  /// Called after a frame reaches the canvas.
  void Function()? onFrameShown;

  /// Physical pixels per CSS pixel, or null for the display's own.
  double? pixelRatio;

  /// Whether frames are drawn every display frame or only on change.
  SceneRenderMode renderMode;

  /// How many frames an on-demand view draws after a change.
  int settleFrames;

  /// The most frames to draw each second, or null for the display's rate.
  double? maxFrameRate;

  /// Whether [reducedMotion] follows the platform.
  ReducedMotionPolicy reducedMotionPolicy;

  /// Called when [reducedMotion] changes.
  void Function(bool reducedMotion)? onReducedMotionChanged;

  static final Camera _defaultCamera = PerspectiveCamera();

  final CanvasPresenter _presenter;
  final List<(web.EventTarget, String, JSFunction)> _listeners = [];
  final List<void Function()> _frameHooks = [];
  web.IntersectionObserver? _visibility;
  web.ResizeObserver? _resizes;
  web.MediaQueryList? _motionQuery;
  JSFunction? _motionListener;

  bool _started = false;
  bool _disposed = false;
  bool _onScreen = true;
  bool _updating = false;
  int _request = 0;
  int _framesLeft = 1;
  double? _lastTime;
  double? _nextFrameTime;
  Duration _elapsed = Duration.zero;
  Camera? _lastCamera;

  /// How long the view has been drawing. It stands still while frames stop.
  Duration get elapsed => _elapsed;

  /// How many frames have been shown. A frame held while the scene waits on
  /// something it draws with is not counted, so this stays at zero until the
  /// first real frame is on the canvas.
  int get frameCount => _presenter.framesShown;

  /// Whether [start] has been called without a [stop] since.
  bool get isRunning => _started;

  /// Whether the platform asks for less motion, per [reducedMotionPolicy].
  bool get reducedMotion =>
      reducedMotionPolicy == ReducedMotionPolicy.respectPlatform &&
      (_motionQuery?.matches ?? false);

  /// The canvas's CSS size.
  Size2D get viewSize =>
      Size2D(canvas.clientWidth.toDouble(), canvas.clientHeight.toDouble());

  /// The camera the last frame drew from, or the one the next will.
  Camera get activeCamera => _lastCamera ?? _resolveCamera();

  /// Starts drawing. Frames begin once the engine's shaders have loaded.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    _lastTime = null;
    _attach();
    requestFrame();
  }

  /// Stops drawing. The canvas keeps its last frame.
  void stop() {
    if (!_started) return;
    _started = false;
    if (_request != 0) web.window.cancelAnimationFrame(_request);
    _request = 0;
  }

  /// Stops drawing and lets go of the canvas's listeners. The scene is the
  /// caller's to dispose.
  void dispose() {
    if (_disposed) return;
    stop();
    _disposed = true;
    for (final (target, type, listener) in _listeners) {
      target.removeEventListener(type, listener);
    }
    _listeners.clear();
    _visibility?.disconnect();
    _resizes?.disconnect();
    final listener = _motionListener;
    if (listener != null) _motionQuery?.removeEventListener('change', listener);
    scene.repaintRequested.removeListener(requestFrame);
  }

  /// Asks an on-demand view for [settleFrames] more frames (the view's own
  /// count when null). Does nothing a continuous view is not already doing.
  void requestFrame({int? settleFrames}) {
    // The frame being built already shows what changes during its update.
    if (_updating) return;
    _framesLeft = math.max(
      _framesLeft,
      math.max(settleFrames ?? this.settleFrames, 1),
    );
    _schedule();
  }

  /// Runs [hook] at the start of every frame, before the scene updates.
  @internal
  void addFrameHook(void Function() hook) => _frameHooks.add(hook);

  /// Stops running [hook].
  @internal
  void removeFrameHook(void Function() hook) => _frameHooks.remove(hook);

  void _attach() {
    if (_listeners.isNotEmpty) return;
    scene.repaintRequested.addListener(requestFrame);
    _visibility = web.IntersectionObserver(
      ((JSArray<web.IntersectionObserverEntry> entries, JSAny _) {
        final all = entries.toDart;
        if (all.isEmpty) return;
        _onScreen = all.last.isIntersecting;
        if (_onScreen) requestFrame();
      }).toJS,
      // A little early, so the scene is drawn before it scrolls into view.
      web.IntersectionObserverInit(rootMargin: '100px'),
    )..observe(canvas);
    // A frame is drawn at the canvas's size, so a new size needs a new one.
    _resizes = web.ResizeObserver(
      ((JSArray<web.ResizeObserverEntry> _, JSAny _) => requestFrame()).toJS,
    )..observe(canvas);
    final query = _motionQuery = web.window.matchMedia(
      '(prefers-reduced-motion: reduce)',
    );
    final onMotion = _motionListener = ((web.Event _) {
      onReducedMotionChanged?.call(reducedMotion);
    }).toJS;
    query.addEventListener('change', onMotion);
    _listen<web.Event>(web.document, 'visibilitychange', (_) {
      if (web.document.visibilityState == 'visible') requestFrame();
    });
  }

  void _listen<E extends web.Event>(
    web.EventTarget target,
    String type,
    void Function(E event) handler, {
    bool passive = true,
  }) {
    final listener = ((web.Event event) => handler(event as E)).toJS;
    target.addEventListener(
      type,
      listener,
      web.AddEventListenerOptions(passive: passive),
    );
    _listeners.add((target, type, listener));
  }

  // ----- Frames -----

  void _schedule() {
    if (_request != 0 || !_started || !_onScreen) return;
    if (web.document.visibilityState != 'visible') return;
    _request = web.window.requestAnimationFrame(_frame.toJS);
  }

  void _frame(JSNumber time) {
    _request = 0;
    if (!_started) return;
    final now = time.toDartDouble;
    if (_skipsFrameAt(now)) {
      _schedule();
      return;
    }
    // After a pause the view continues from where it stopped.
    final last = _lastTime;
    final delta = last == null ? 0.0 : ((now - last) / 1000).clamp(0.0, 0.25);
    _lastTime = now;

    final drawable =
        Scene.isReadyToRender &&
        canvas.clientWidth > 0 &&
        canvas.clientHeight > 0;
    if (drawable) {
      if (_framesLeft > 0) _framesLeft--;
      final shownBefore = _presenter.framesShown;
      final Camera camera;
      _updating = true;
      try {
        _elapsed += Duration(microseconds: (delta * 1e6).round());
        onFrame?.call(delta);
        for (final hook in _frameHooks) {
          hook();
        }
        // Advanced by the view's own time, so the scene stands still while
        // nothing is drawn.
        scene.update(delta);
        camera = _lastCamera = _resolveCamera();
      } finally {
        _updating = false;
      }
      scene.presentView(camera, _presenter, pixelRatio: pixelRatio);
      if (_presenter.framesShown != shownBefore) onFrameShown?.call();
    }

    // Until the first frame is up the scene may still be waiting on shaders.
    final animating =
        renderMode == SceneRenderMode.continuous || scene.needsContinuousTick;
    if (_framesLeft > 0 || frameCount == 0 || animating) {
      _schedule();
    } else {
      _lastTime = null;
      _nextFrameTime = null;
    }
  }

  bool _skipsFrameAt(double time) {
    final rate = maxFrameRate;
    if (rate == null || rate <= 0) return false;
    final period = 1000 / rate;
    final next = _nextFrameTime;
    // Takes the display refresh nearest to when the frame is due.
    if (next != null && time < next - period / 4) return true;
    // Whole periods hold the average rate, unless a frame came very late.
    _nextFrameTime = next == null || time - next > period
        ? time + period
        : next + period;
    return false;
  }

  Camera _resolveCamera() =>
      camera ?? cameraBuilder?.call(_elapsed) ?? scene.camera ?? _defaultCamera;
}
