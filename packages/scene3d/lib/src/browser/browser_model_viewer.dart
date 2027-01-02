import 'dart:async';

import 'package:scene3d/src/browser/browser_camera_input.dart';
import 'package:scene3d/src/browser/browser_scene_view.dart';
import 'package:scene3d/src/camera_controllers/orbit_camera_controller.dart';
import 'package:scene3d/src/components/materials_variants_component.dart';
import 'package:scene3d/src/declarative/scene_model_binding.dart';
import 'package:scene3d/src/load_control.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/render_view.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/view/scene_view_modes.dart';
import 'package:scene3d/src/view/scene_view_options.dart';
import 'package:scene3d/src/view/view_placement.dart';
import 'package:scene3d/src/view/wheel_zoom.dart';
import 'package:scene3d/src/viewer/model_view.dart';
import 'package:scene3d/src/viewer/model_viewer_binding.dart';
import 'package:vector_math/vector_math.dart' show Vector2, Vector3;
import 'package:web/web.dart' as web;

/// Shows one model on a canvas element, framed and lit with no setup, and
/// lets the user orbit it.
///
/// [show] loads a model, frames it so all of it fits, and draws it under the
/// built-in studio environment over a transparent background. A drag orbits,
/// a pinch zooms, and so does the wheel with Control or Command held. A
/// vertical touch drag and a plain wheel are left to the page. Frames are
/// drawn only while something changes and the canvas is on screen.
///
/// Install a host and await `Scene.preload` first. Call [dispose] when the
/// canvas leaves the page.
/// {@category Widgets}
final class BrowserModelViewer {
  /// Shows models on [canvas], which has a CSS size of its own.
  BrowserModelViewer(
    web.HTMLCanvasElement canvas, {
    this.initialView = const ModelView(),
    this.onCameraChanged,
    this.onFrameShown,
    WheelZoom wheelZoom = WheelZoom.withModifier,
    String touchAction = 'pan-y',
  }) : view = BrowserSceneView(
         canvas: canvas,
         scene: Scene(),
         renderMode: SceneRenderMode.onDemand,
         // A shadow refreshes over a few frames.
         settleFrames: 3,
       ) {
    _viewer.scene = scene;
    // The model's own cameras never take the view.
    _viewer.cameraComponent.makeActive();
    input = BrowserCameraInput(
      view,
      wheelZoom: wheelZoom,
      touchAction: touchAction,
    )..enabled = false;
    view
      ..onFrame = _onFrame
      ..onFrameShown = _onFrameShown
      ..onReducedMotionChanged = (_) => _syncAutoRotate();
    orbit
      ..keyboardEnabled = true
      ..panEnabled = false
      ..changes.addListener(_onOrbitChanged);
  }

  /// The view that draws the model.
  final BrowserSceneView view;

  /// What sends the canvas's input to [orbit].
  late final BrowserCameraInput input;

  /// The camera a model first shows from.
  ModelView initialView;

  /// Called when the camera moves.
  void Function()? onCameraChanged;

  /// Called after each frame that reaches the canvas, the place to move what
  /// is laid over it (see [place]).
  void Function()? onFrameShown;

  final ModelViewerBinding _viewer = ModelViewerBinding();
  final Node _mount = Node(name: 'ModelViewer model');

  int _generation = 0;
  LoadCancelToken? _loading;
  Completer<void>? _firstFrame;
  bool _shown = false;
  bool _mounted = false;
  bool _disposed = false;
  Timer? _autoRotateTimer;
  bool _autoRotate = false;
  bool _groundShadow = false;
  String? _variant;

  /// The scene the model is in, for lighting and post effects.
  Scene get scene => view.scene;

  /// The camera controller, for its speeds and limits.
  OrbitCameraController get orbit => _viewer.orbit;

  /// The model shown, or null until [show] completes.
  Node? get model => _shown ? _viewer.model : null;

  /// Loads the model of [source] and completes once it is on the canvas.
  ///
  /// The model shown before stays until then. Throws what the load throws,
  /// and completes with false when another call to [show] or [dispose] took
  /// over. [onProgress] hears the fraction loaded, or null while the source
  /// cannot say.
  Future<bool> show(
    SceneModelSource source, {
    void Function(double? fraction)? onProgress,
  }) async {
    final generation = ++_generation;
    _loading?.cancel();
    final token = _loading = LoadCancelToken();
    bool isStale() => _disposed || generation != _generation;
    final Node model;
    try {
      model = await runWithLoadControl(
        source.createNode,
        cancelToken: token,
        onProgress: (progress) {
          if (!isStale()) onProgress?.call(progress.fraction);
        },
      );
    } catch (_) {
      if (isStale()) return false;
      rethrow;
    }
    if (isStale()) return false;
    await showNode(model);
    return !isStale();
  }

  /// Shows [model], a node with no parent, and completes once it is on the
  /// canvas.
  Future<void> showNode(Node model) async {
    final generation = _generation;
    final previous = _viewer.model;
    _shown = false;
    orbit.autoRotate = false;
    _viewer.model = null;
    if (previous != null) _mount.remove(previous);
    _mount.add(model);
    if (!_mounted) scene.add(_mount);
    _mounted = true;
    _viewer
      ..model = model
      ..resize(view.viewSize);
    _applyVariant();
    _viewer.frame(initialView);
    if (_groundShadow) _viewer.showGroundShadow();
    // The first frame then draws the whole model.
    await scene.deferredResourcesSettled([RenderView(camera: _viewer.camera)]);
    if (_disposed || generation != _generation) return;
    _shown = true;
    input.enabled = true;
    _syncAutoRotate();
    final firstFrame = _firstFrame = Completer<void>();
    view
      ..start()
      ..requestFrame();
    await firstFrame.future;
  }

  /// Stops drawing, cancels a load in flight and lets go of the canvas.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _loading?.cancel();
    _autoRotateTimer?.cancel();
    orbit.changes.removeListener(_onOrbitChanged);
    input.dispose();
    view.dispose();
    scene.dispose();
    final firstFrame = _firstFrame;
    if (firstFrame != null && !firstFrame.isCompleted) firstFrame.complete();
  }

  // ----- camera -----

  /// The camera as it is now.
  ModelView get camera => _viewer.view;

  /// Eases the camera to [target], the short way around, settling in
  /// [duration] or the orbit's usual damping. It jumps when the user asked
  /// for less motion.
  void animateTo(ModelView target, {Duration? duration}) {
    if (!_shown) return;
    if (view.reducedMotion) return jumpTo(target);
    _viewer.animateTo(target, duration: duration);
    view.requestFrame();
  }

  /// Moves the camera to [target] at once.
  void jumpTo(ModelView target) {
    if (!_shown) return;
    _viewer.jumpTo(target);
    view.requestFrame();
  }

  /// Fits the model again from its current bounds, keeping the angles.
  void reframe() {
    if (!_shown) return;
    _viewer.reframe();
    if (_groundShadow) _viewer.showGroundShadow();
  }

  /// Whether the camera turns around the model while the user is idle. It
  /// does not when the user asked for less motion.
  bool get autoRotate => _autoRotate;
  set autoRotate(bool value) {
    _autoRotate = value;
    _syncAutoRotate();
  }

  void _syncAutoRotate() {
    orbit.autoRotate = _autoRotate && _shown && !view.reducedMotion;
  }

  void _onOrbitChanged() {
    view.requestFrame();
    _armAutoRotate();
    if (_shown) onCameraChanged?.call();
  }

  // Wakes the sleeping view when the idle delay runs out. Input since then
  // has moved that on, and the frame this draws arms it again.
  void _armAutoRotate() {
    if (_autoRotateTimer?.isActive ?? false) return;
    final wait = orbit.autoRotateResumesIn;
    _autoRotateTimer = wait == null ? null : Timer(wait, view.requestFrame);
  }

  // ----- the model -----

  /// Whether the model casts a soft shadow on an unseen ground under it.
  bool get groundShadow => _groundShadow;
  set groundShadow(bool value) {
    if (value == _groundShadow) return;
    _groundShadow = value;
    if (value) {
      _viewer.showGroundShadow();
    } else {
      _viewer.hideGroundShadow();
    }
    view.requestFrame();
  }

  /// The names of the material variants the model declares.
  List<String> get variants => _shown ? _viewer.variants : const [];

  /// The material variant shown, or null for the model's own materials. An
  /// unknown name keeps them.
  String? get variant => _variant;
  set variant(String? value) {
    if (value == _variant) return;
    _variant = value;
    _applyVariant();
    view.requestFrame();
  }

  void _applyVariant() {
    final model = _viewer.model;
    if (model == null) return;
    for (final component in MaterialsVariantsComponent.allOf(model)) {
      final known = component.variants.contains(_variant);
      component.select(known ? _variant : null);
    }
  }

  /// The names of the model's animations.
  List<String> get animations => _shown ? _viewer.animations : const [];

  /// The animation that is playing, or null when none is.
  String? get playing => _viewer.playing;

  /// Plays the animation [name] from its start, or the model's first for
  /// null. An unknown name plays nothing. Returns whether one started.
  bool play({String? name, bool loop = true}) {
    final started = _viewer.play(name, loop: loop);
    view.requestFrame();
    return started;
  }

  /// Stops the animation that is playing, leaving the model in its pose.
  void stop() => _viewer.stop();

  // ----- points in the view -----

  /// Where [position] on the model sits on the canvas, for content laid over
  /// it. See [onFrameShown].
  ///
  /// [position] and [normal] are in the space of the model's root, or of its
  /// node [nodeName]. The placement fades as [normal] turns away from the
  /// camera, and is hidden off screen.
  ViewPlacement place(Vector3 position, {Vector3? normal, String? nodeName}) =>
      _shown
      ? _viewer.place(position, normal: normal, nodeName: nodeName)
      : ViewPlacement.hidden;

  /// What of the model is under [position], in CSS pixels from the canvas's
  /// top left.
  ScenePointerEvent pick(Vector2 position) {
    final ray = view.activeCamera.screenPointToRay(position, view.viewSize);
    return ScenePointerEvent(
      position: position,
      ray: ray,
      hit: scene.raycast(ray),
    );
  }

  void _onFrame(double deltaSeconds) {
    _viewer.resize(view.viewSize);
    if (_viewer.tick(deltaSeconds)) {
      // A request made during a frame is dropped, so it waits for the end.
      if (!_viewer.isLensSettled) scheduleMicrotask(view.requestFrame);
      onCameraChanged?.call();
    }
  }

  void _onFrameShown() {
    final firstFrame = _firstFrame;
    if (_shown && firstFrame != null) {
      _firstFrame = null;
      firstFrame.complete();
    }
    _armAutoRotate();
    onFrameShown?.call();
  }
}
