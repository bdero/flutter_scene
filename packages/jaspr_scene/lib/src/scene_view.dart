import 'dart:async';

import 'package:jaspr/dom.dart' show Styles;
import 'package:jaspr/jaspr.dart';
import 'package:scene3d/scene.dart'
    hide Component, ReducedMotionPolicy, SceneRenderMode;
import 'package:scene3d/view.dart';
import 'package:universal_web/web.dart' as web;
import 'package:vector_math/vector_math.dart' show Vector2, Vector3;

import 'driver/driver_stub.dart'
    if (dart.library.js_interop) 'driver/driver_web.dart'
    as driver;
import 'engine.dart';
import 'scene_nodes.dart';
import 'scene_scope.dart';
import 'scene_view_element.dart';

export 'package:scene3d/scene.dart' show ScenePointerCallback;

/// Builds what a [SceneView] draws, as scene components.
typedef SceneContentBuilder = List<Component> Function(BuildContext context);

/// Called with a [SceneView]'s scene once it exists.
typedef SceneCreatedCallback = FutureOr<void> Function(Scene scene);

/// Builds the camera for a frame from the time the view has run.
typedef SceneCameraBuilder = Camera Function(Duration elapsed);

/// Called before each frame, with the time the view has run and the seconds
/// since the last frame.
typedef SceneTickCallback =
    void Function(Duration elapsed, double deltaSeconds);

/// Builds what a [SceneView] shows over its canvas while it loads.
/// [progress] runs from 0 to 1 over the models the scene declares.
typedef SceneLoadingBuilder =
    Component Function(BuildContext context, double progress);

/// Builds what a [SceneView] shows when the engine or the scene fails to
/// start. [retry] starts over.
typedef SceneErrorBuilder =
    Component Function(BuildContext context, Object error, VoidCallback retry);

/// Reaches a [SceneView] from outside its builder.
class SceneViewController {
  _SceneViewState? _state;

  /// Whether a view is using this controller.
  bool get isAttached => _state != null;

  /// The view's scene, or null until the engine has started.
  Scene? get scene => _state?._scene;

  /// Asks an on-demand view to draw, [settleFrames] times or its own count.
  /// Call it after changing the scene from outside a component.
  void requestFrame({int? settleFrames}) {
    _state?._driver?.requestFrame(settleFrames: settleFrames);
  }
}

/// A canvas that draws a 3D scene, described by the components [builder]
/// returns.
///
/// ```dart
/// SceneView(
///   styles: Styles(height: 400.px),
///   loadingBuilder: (_, _) => const p([.text('Loading')]),
///   builder: (context) => [const ShoeScene()],
/// )
/// ```
///
/// The view owns a [Scene], and [builder] fills it with scene components
/// (`SceneNode`, `SceneMesh`, `SceneModel`) from
/// `package:jaspr_scene/scene.dart`. It runs only in the browser, and only
/// once the engine has started, so it may make geometry and materials
/// freely. Where the page is rendered on the server, the view writes an
/// empty canvas and its [loadingBuilder], and the scene appears once the
/// page hydrates. So in static and server mode a view belongs in a
/// `@client` component.
///
/// The scene is drawn from its own camera, a node carrying a
/// `CameraComponent`. Put a camera controller on the same node and the
/// canvas's pointer, wheel and key input drives it.
///
/// The view needs a height, from [styles], [classes] or its parent.
class SceneView extends StatefulComponent {
  const SceneView({
    this.builder,
    this.onCreated,
    this.cameraBuilder,
    this.cameraInput = true,
    this.controller,
    this.environmentIntensity = 1.0,
    this.exposure = 1.0,
    this.renderMode = SceneRenderMode.continuous,
    this.settleFrames = 1,
    this.maxFrameRate,
    this.reducedMotion = ReducedMotionPolicy.respectPlatform,
    this.pixelRatio,
    this.onTick,
    this.onClick,
    this.onPointerMove,
    this.loadingBuilder,
    this.errorBuilder,
    this.revealMinDuration = Duration.zero,
    this.warmUp = false,
    this.onWarmUpProgress,
    this.label,
    this.id,
    this.classes,
    this.styles,
    this.attributes,
    super.key,
  });

  /// Builds the scene's content. Runs in the browser only, after the
  /// engine has started, and again whenever the view rebuilds.
  final SceneContentBuilder? builder;

  /// Called once with the new scene, before [builder] first runs. The place
  /// to set an environment or tone mapping, or to add nodes in code. The
  /// view waits for a returned future before it shows the scene.
  final SceneCreatedCallback? onCreated;

  /// Builds the camera each frame, in place of the scene's own.
  final SceneCameraBuilder? cameraBuilder;

  /// Whether input on the canvas drives the camera controller on the
  /// scene's camera node.
  final bool cameraInput;

  /// Reaches the view from outside its builder.
  final SceneViewController? controller;

  /// Scales the light the scene's environment gives.
  final double environmentIntensity;

  /// Scales the scene's brightness before tone mapping.
  final double exposure;

  /// Whether the view draws every display frame or only on change.
  final SceneRenderMode renderMode;

  /// How many frames an on-demand view draws after a change.
  final int settleFrames;

  /// The most frames to draw each second, or null for the display's rate.
  final double? maxFrameRate;

  /// Whether `SceneScope.reducedMotion` follows the visitor's preference.
  final ReducedMotionPolicy reducedMotion;

  /// Physical pixels per CSS pixel, or null for the display's own. A
  /// smaller value trades sharpness for speed.
  final double? pixelRatio;

  /// Called before each frame.
  final SceneTickCallback? onTick;

  /// Called when the canvas is clicked or tapped, with the node under the
  /// pointer.
  final ScenePointerCallback? onClick;

  /// Called when the pointer moves over the canvas. Each call casts a ray
  /// into the scene, so leave it null when nothing reads it.
  final ScenePointerCallback? onPointerMove;

  /// Builds what shows over the canvas until the first frame is drawn. It
  /// is in the page the server renders.
  final SceneLoadingBuilder? loadingBuilder;

  /// Builds what shows when the engine or the scene fails to start. Without
  /// it the error goes to the zone.
  final SceneErrorBuilder? errorBuilder;

  /// The least time [loadingBuilder] stays up, so it does not flash by.
  final Duration revealMinDuration;

  /// Whether the scene's shaders compile before it is revealed, so the
  /// first frames do not stall.
  final bool warmUp;

  /// Called as [warmUp] compiles.
  final void Function(WarmUpProgress progress)? onWarmUpProgress;

  /// Describes the scene to assistive technology.
  final String? label;

  /// The id of the element around the canvas.
  final String? id;

  /// The classes of the element around the canvas.
  final String? classes;

  /// The styles of the element around the canvas.
  final Styles? styles;

  /// The attributes of the element around the canvas.
  final Map<String, String>? attributes;

  @override
  State<SceneView> createState() => _SceneViewState();
}

class _SceneViewState extends State<SceneView> {
  final _canvasKey = GlobalNodeKey<web.HTMLCanvasElement>();
  final ResourceGroup _childLoads = ResourceGroup();
  final ValueNotifier<Duration> _elapsed = ValueNotifier(Duration.zero);
  final _FrameNotifier _frame = _FrameNotifier();
  final Stopwatch _loadingTime = Stopwatch();

  Scene? _scene;
  Object? _error;
  driver.SceneViewDriver? _driver;
  bool _revealed = false;
  bool _reducedMotion = false;
  bool _takesInput = false;
  // Counts starts, so a start a retry or disposal overtook gives up.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    component.controller?._state = this;
    if (!kIsWeb) return;
    _childLoads.progress.addListener(_onLoadProgress);
    unawaited(_load());
  }

  // Models register their loads while the view builds, so the rebuild that
  // shows the new progress waits for the build to finish.
  void _onLoadProgress() {
    if (_revealed || component.loadingBuilder == null) return;
    scheduleMicrotask(() {
      if (mounted && !_revealed) setState(() {});
    });
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _loadingTime
      ..reset()
      ..start();
    Scene? scene;
    try {
      await SceneEngine.ensureInitialized();
      if (!mounted || generation != _generation) return;
      scene = Scene();
      _applySettings(scene);
      await component.onCreated?.call(scene);
    } catch (error, stackTrace) {
      scene?.dispose();
      if (!mounted || generation != _generation) return;
      setState(() => _error = error);
      // With no builder to show it, the error still has to reach someone.
      if (component.errorBuilder == null) {
        Zone.current.handleUncaughtError(error, stackTrace);
      }
      return;
    }
    if (!mounted || generation != _generation) {
      scene.dispose();
      return;
    }
    setState(() {
      _error = null;
      _scene = scene;
    });
    // The scene's components mount in the build this schedules.
    context.binding.addPostFrameCallback(() => _start(generation));
  }

  void _retry() {
    if (_error == null) return;
    // What the failed start left behind goes first. The scene's components
    // unmount with this rebuild, and the scene after them.
    _driver?.dispose();
    _driver = null;
    final scene = _scene;
    if (scene != null) scheduleMicrotask(scene.dispose);
    setState(() {
      _error = null;
      _scene = null;
      _revealed = false;
      _takesInput = false;
    });
    unawaited(_load());
  }

  void _start(int generation) {
    final scene = _scene;
    if (!mounted || generation != _generation || scene == null) return;
    final canvas = _canvasKey.currentNode;
    if (canvas == null) return;
    final view = _driver = driver.createDriver(canvas, scene)
      ..onFrame = _onFrame
      ..onFrameShown = _onFrameShown
      ..onReducedMotionChanged = _onReducedMotionChanged
      ..onTakesInputChanged = _onTakesInputChanged;
    _applyOptions(view);
    unawaited(_prepare(generation, scene, view));
  }

  Future<void> _prepare(
    int generation,
    Scene scene,
    driver.SceneViewDriver view,
  ) async {
    bool stale() => !mounted || generation != _generation;
    try {
      await _childLoads.ready;
      if (stale()) return;
      if (component.warmUp) {
        // In slices, so the page stays responsive while shaders compile.
        await scene.warmUp(
          [RenderView(camera: view.activeCamera)],
          sliceBudget: const Duration(milliseconds: 50),
          onProgress: component.onWarmUpProgress,
        );
        if (stale()) return;
      }
      final remaining = component.revealMinDuration - _loadingTime.elapsed;
      if (remaining > Duration.zero) {
        await Future<void>.delayed(remaining);
        if (stale()) return;
      }
    } catch (error, stackTrace) {
      if (stale()) return;
      setState(() => _error = error);
      if (component.errorBuilder == null) {
        Zone.current.handleUncaughtError(error, stackTrace);
      }
      return;
    }
    view.start();
    final reducedMotion = view.reducedMotion;
    if (reducedMotion != _reducedMotion) {
      setState(() => _reducedMotion = reducedMotion);
    }
  }

  void _applySettings(Scene scene) {
    scene
      ..environmentIntensity = component.environmentIntensity
      ..exposure = component.exposure;
  }

  void _applyOptions(driver.SceneViewDriver view) {
    view
      ..cameraBuilder = component.cameraBuilder
      ..cameraInput = component.cameraInput
      ..pixelRatio = component.pixelRatio
      ..renderMode = component.renderMode
      ..settleFrames = component.settleFrames
      ..maxFrameRate = component.maxFrameRate
      ..reducedMotionPolicy = component.reducedMotion
      ..setPointerCallbacks(
        onClick: component.onClick,
        onPointerMove: component.onPointerMove,
      );
  }

  void _onFrame(double deltaSeconds) {
    _elapsed.value = _driver!.elapsed;
    component.onTick?.call(_elapsed.value, deltaSeconds);
  }

  void _onFrameShown() {
    _frame.notify();
    if (!_revealed && mounted) setState(() => _revealed = true);
  }

  // Written into the canvas's markup, since a rebuild rewrites its
  // attributes and would drop what the driver set by hand.
  void _onTakesInputChanged(bool takesInput) {
    if (mounted && takesInput != _takesInput) {
      setState(() => _takesInput = takesInput);
    }
  }

  void _onReducedMotionChanged(bool reducedMotion) {
    if (mounted) setState(() => _reducedMotion = reducedMotion);
  }

  Vector2? _worldToView(Vector3 worldPoint) {
    final view = _driver;
    if (view == null) return null;
    return view.activeCamera.worldToScreen(worldPoint, view.viewSize);
  }

  @override
  void didUpdateComponent(SceneView oldComponent) {
    super.didUpdateComponent(oldComponent);
    if (!identical(component.controller, oldComponent.controller)) {
      if (identical(oldComponent.controller?._state, this)) {
        oldComponent.controller?._state = null;
      }
      component.controller?._state = this;
    }
    final scene = _scene;
    if (scene != null) _applySettings(scene);
    final view = _driver;
    if (view == null) return;
    _applyOptions(view);
    final reducedMotion = view.reducedMotion;
    if (reducedMotion != _reducedMotion) _reducedMotion = reducedMotion;
    // The builder may have changed what the scene holds.
    view.requestFrame();
  }

  @override
  void dispose() {
    _generation++;
    if (identical(component.controller?._state, this)) {
      component.controller?._state = null;
    }
    _childLoads.progress.removeListener(_onLoadProgress);
    _driver?.dispose();
    // After the scene's components, which unmount before this state does.
    final scene = _scene;
    if (scene != null) scheduleMicrotask(scene.dispose);
    _elapsed.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    final scene = _scene;
    final error = _error;
    Component? overlay;
    if (error != null) {
      overlay = component.errorBuilder?.call(context, error, _retry);
    } else if (!_revealed) {
      final progress = kIsWeb ? _childLoads.progress.value : 0.0;
      overlay = component.loadingBuilder?.call(context, progress);
    }
    return SceneViewElement(
      canvasKey: _canvasKey,
      label: component.label,
      id: component.id,
      classes: component.classes,
      styles: component.styles,
      attributes: component.attributes,
      takesInput: _takesInput,
      overlay: overlay,
      children: [
        if (scene != null)
          SceneScope(
            scene: scene,
            elapsed: _elapsed,
            frame: _frame,
            reducedMotion: _reducedMotion,
            internalChildLoads: _childLoads,
            worldToView: _worldToView,
            internalCamera: () => _driver?.activeCamera,
            internalViewSize: () => _driver?.viewSize ?? Size2D.zero,
            child: SceneSubtree(
              parent: scene.root,
              children: [
                if (component.builder case final builder?)
                  Builder(builder: (context) => .fragment(builder(context))),
              ],
            ),
          ),
      ],
    );
  }
}

class _FrameNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}
