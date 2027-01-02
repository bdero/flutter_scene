import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:scene_3d/src/animation.dart' show AnimationClip;
import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/components/camera_component.dart';
import 'package:scene_3d/src/components/materials_variants_component.dart';
import 'package:scene_3d/src/material/environment.dart';
import 'package:scene_3d/src/material/physical_material_variant.dart'
    show retryFailedPhysicalMaterialResources;
import 'package:scene_3d/src/math_extensions.dart' show smoothingWeight;
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render_view.dart';
import 'package:scene_3d/src/scene.dart';
import 'package:scene_3d/src/tone_mapping.dart';
import 'package:vector_math/vector_math.dart' show Aabb3;

import 'package:scene_3d/src/camera_controllers/orbit_camera_controller.dart';
import 'package:scene_3d/src/declarative/scene_model_binding.dart';
import 'package:scene_3d/src/view/scene_view_modes.dart';
import 'package:flutter_scene/src/widgets/camera_controls.dart';
import 'package:flutter_scene/src/widgets/declarative.dart';
import 'package:flutter_scene/src/widgets/model_viewer/ground_shadow.dart';
import 'package:flutter_scene/src/widgets/model_viewer/model_framing.dart';
import 'package:flutter_scene/src/widgets/model_viewer/model_hotspot.dart';
import 'package:flutter_scene/src/widgets/model_viewer/model_view.dart';
import 'package:flutter_scene/src/widgets/model_viewer/model_viewer_visibility.dart';
import 'package:flutter_scene/src/widgets/model_viewer/network_model_source.dart';
import 'package:flutter_scene/src/widgets/scene_view.dart';

/// Builds what a [ModelViewer] shows until its model has drawn.
///
/// [progress] is the fraction of the model loaded so far, from 0 to 1, or
/// null when the source does not say.
/// {@category Widgets}
typedef ModelViewerPlaceholderBuilder =
    Widget Function(BuildContext context, double? progress);

/// Where a [ModelViewer] is in loading its model.
/// {@category Widgets}
enum ModelViewerStatus {
  /// The model is loading.
  loading,

  /// The model is loaded and framed.
  ready,

  /// The load failed. [ModelViewerController.error] holds the cause, and
  /// [ModelViewerController.retry] tries again.
  failed,
}

/// How a [ModelViewer] responds to input.
/// {@category Widgets}
@immutable
class ModelViewerInteraction {
  /// Orbit and zoom, tuned for a viewer inside a scrolling page.
  const ModelViewerInteraction({
    this.orbit = true,
    this.zoom = true,
    this.pan = false,
    this.keyboard = true,
    this.wheelZoom = WheelZoom.withModifier,
    this.yieldToScrollable = true,
    this.minPolar = -_polarLimit,
    this.maxPolar = _polarLimit,
    this.minAzimuth,
    this.maxAzimuth,
  });

  /// A viewer that takes no input.
  static const ModelViewerInteraction none = ModelViewerInteraction(
    orbit: false,
    zoom: false,
    keyboard: false,
  );

  static const double _polarLimit = math.pi / 2 - 0.02;

  /// Whether a drag orbits the model.
  final bool orbit;

  /// Whether a pinch, the wheel (see [wheelZoom]) and the plus and minus keys
  /// zoom.
  final bool zoom;

  /// Whether a two-finger drag moves the point the camera orbits. Off by
  /// default, since a panned model can leave the frame.
  final bool pan;

  /// Whether the arrow keys orbit and plus and minus zoom while the viewer
  /// has focus.
  final bool keyboard;

  /// When the mouse wheel zooms. The default needs Control or Command held,
  /// so a wheel over the viewer keeps scrolling the page.
  final WheelZoom wheelZoom;

  /// Whether a drag along the axis of the enclosing scrollable scrolls it
  /// (see [CameraControls.yieldToScrollable]). A drag across that axis
  /// orbits, and with no enclosing scrollable every drag does.
  final bool yieldToScrollable;

  /// The lowest and highest elevation of the orbit, radians.
  final double minPolar;
  final double maxPolar;

  /// The limits of the angle around world up, radians. Null leaves a side
  /// free, and both null lets the orbit turn all the way around.
  final double? minAzimuth;
  final double? maxAzimuth;

  /// Whether any pointer input moves the camera.
  bool get isInteractive => orbit || zoom || pan;

  @override
  bool operator ==(Object other) =>
      other is ModelViewerInteraction &&
      other.orbit == orbit &&
      other.zoom == zoom &&
      other.pan == pan &&
      other.keyboard == keyboard &&
      other.wheelZoom == wheelZoom &&
      other.yieldToScrollable == yieldToScrollable &&
      other.minPolar == minPolar &&
      other.maxPolar == maxPolar &&
      other.minAzimuth == minAzimuth &&
      other.maxAzimuth == maxAzimuth;

  @override
  int get hashCode => Object.hash(
    orbit,
    zoom,
    pan,
    keyboard,
    wheelZoom,
    yieldToScrollable,
    minPolar,
    maxPolar,
    minAzimuth,
    maxAzimuth,
  );
}

/// Shows one model, framed and lit with no setup, and lets the user orbit it.
///
/// The model loads from a [SceneModelSource], is framed once so all of it
/// fits the view, and is lit by the engine's built-in studio environment over
/// a transparent background. A drag orbits and a pinch zooms. Inside a
/// scrolling page a drag along the scroll axis still scrolls, and the mouse
/// wheel scrolls too unless Control or Command is held (see [interaction]).
///
/// The viewer draws only when something changes, while the user interacts,
/// while the camera settles, while [autoRotate] turns it and while an
/// animation plays. It draws nothing once scrolled out of view.
///
/// ```dart
/// SizedBox(
///   height: 320,
///   child: ModelViewer.asset('models/chair.glb', autoRotate: true),
/// )
/// ```
///
/// Give it bounded constraints. A [ModelViewerController] reads its state
/// and drives it from code.
/// {@category Widgets}
class ModelViewer extends StatefulWidget {
  /// Shows the model [source] loads.
  const ModelViewer({
    super.key,
    required this.source,
    this.controller,
    this.initialView,
    this.interaction = const ModelViewerInteraction(),
    this.autoRotate = false,
    this.autoRotateDelay = const Duration(seconds: 3),
    this.autoRotateSpeed = defaultAutoRotateSpeed,
    this.environment,
    this.exposure = 1.0,
    this.toneMapping = ToneMappingMode.pbrNeutral,
    this.backgroundColor = const Color(0x00000000),
    this.groundShadow = false,
    this.variant,
    this.animation,
    this.autoplay = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.hotspots = const [],
    this.semanticLabel,
    this.onLoaded,
  });

  /// Shows the `.glb` model at [path] in the asset bundle.
  ModelViewer.asset(
    String path, {
    super.key,
    this.controller,
    this.initialView,
    this.interaction = const ModelViewerInteraction(),
    this.autoRotate = false,
    this.autoRotateDelay = const Duration(seconds: 3),
    this.autoRotateSpeed = defaultAutoRotateSpeed,
    this.environment,
    this.exposure = 1.0,
    this.toneMapping = ToneMappingMode.pbrNeutral,
    this.backgroundColor = const Color(0x00000000),
    this.groundShadow = false,
    this.variant,
    this.animation,
    this.autoplay = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.hotspots = const [],
    this.semanticLabel,
    this.onLoaded,
  }) : source = AssetModelSource(path);

  /// Downloads and shows the `.glb` model at [url], sending [headers] with
  /// the request. See [NetworkModelSource].
  ModelViewer.network(
    String url, {
    Map<String, String>? headers,
    super.key,
    this.controller,
    this.initialView,
    this.interaction = const ModelViewerInteraction(),
    this.autoRotate = false,
    this.autoRotateDelay = const Duration(seconds: 3),
    this.autoRotateSpeed = defaultAutoRotateSpeed,
    this.environment,
    this.exposure = 1.0,
    this.toneMapping = ToneMappingMode.pbrNeutral,
    this.backgroundColor = const Color(0x00000000),
    this.groundShadow = false,
    this.variant,
    this.animation,
    this.autoplay = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.hotspots = const [],
    this.semanticLabel,
    this.onLoaded,
  }) : source = NetworkModelSource(url, headers: headers);

  /// Shows the `.glb` model in [bytes]. [cacheKey] names the bytes, and the
  /// viewer reloads when it changes, not when the buffer does.
  ModelViewer.memory(
    Uint8List bytes, {
    required String cacheKey,
    super.key,
    this.controller,
    this.initialView,
    this.interaction = const ModelViewerInteraction(),
    this.autoRotate = false,
    this.autoRotateDelay = const Duration(seconds: 3),
    this.autoRotateSpeed = defaultAutoRotateSpeed,
    this.environment,
    this.exposure = 1.0,
    this.toneMapping = ToneMappingMode.pbrNeutral,
    this.backgroundColor = const Color(0x00000000),
    this.groundShadow = false,
    this.variant,
    this.animation,
    this.autoplay = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.hotspots = const [],
    this.semanticLabel,
    this.onLoaded,
  }) : source = MemoryModelSource(bytes, key: cacheKey);

  /// The vertical field of view of the viewer's lens, 30 degrees, used by
  /// every [ModelView] that names none.
  static const double defaultFovRadiansY = math.pi / 6;

  /// The default [autoRotateSpeed], a full turn in 12 seconds.
  static const double defaultAutoRotateSpeed = 2 * math.pi / 12;

  /// Stands in for the waits on the engine's shaders, so a widget test can
  /// drive the viewer with no GPU.
  @visibleForTesting
  static Future<void> Function()? debugEngineWait;

  /// Where the model loads from. A source with a new
  /// [SceneModelSource.cacheKey] loads a new model and frames it afresh.
  final SceneModelSource source;

  /// Reads and drives the viewer from code.
  final ModelViewerController? controller;

  /// The camera the model first shows from. Null is the default [ModelView],
  /// a three-quarter view from the distance that frames the model.
  final ModelView? initialView;

  /// What input does. The default orbits and zooms and leaves the page its
  /// scroll.
  final ModelViewerInteraction interaction;

  /// Whether the camera turns around the model while the user is idle. Off by
  /// default, and off whenever the platform asks for reduced motion.
  final bool autoRotate;

  /// How long the user must be idle before [autoRotate] turns the camera,
  /// 3 seconds by default.
  final Duration autoRotateDelay;

  /// The speed of [autoRotate], in radians per second.
  final double autoRotateSpeed;

  /// The environment that lights the model. Null is the engine's built-in
  /// studio environment, which needs no asset.
  final EnvironmentMap? environment;

  /// The scene's exposure multiplier.
  final double exposure;

  /// The scene's tone mapping.
  final ToneMappingMode toneMapping;

  /// The color behind the model. Transparent by default, so the viewer sits
  /// on whatever is behind it.
  final Color backgroundColor;

  /// Whether the model casts a soft shadow on an unseen ground under it.
  ///
  /// The ground sits at the bottom of the model's bounds and is sized to
  /// them. Its light casts the shadow only and adds no lighting.
  final bool groundShadow;

  /// The material variant to show, by name, or null for the model's own
  /// materials. An unknown name keeps them.
  final String? variant;

  /// The animation [autoplay] plays, by name. Null is the model's first.
  final String? animation;

  /// Whether [animation] plays, looping, as soon as the model loads.
  final bool autoplay;

  /// Builds what shows until the first frame with the model has drawn. Null
  /// leaves the space empty.
  final ModelViewerPlaceholderBuilder? placeholderBuilder;

  /// Builds what shows when the model fails to load. Its `retry` loads it
  /// again. When null the failure is reported to [FlutterError.onError] and
  /// the placeholder stays.
  final SceneErrorBuilder? errorBuilder;

  /// Widgets pinned to points on the model.
  final List<ModelHotspot> hotspots;

  /// Describes the model to assistive technology.
  final String? semanticLabel;

  /// Called with the model's root node each time a model has loaded and
  /// been framed.
  final ValueChanged<Node>? onLoaded;

  @override
  State<ModelViewer> createState() => _ModelViewerState();
}

/// Reads and drives a [ModelViewer].
///
/// Notifies its listeners when the load state changes and when the camera
/// moves. Pass it to one viewer at a time. Before it is attached to a viewer
/// the getters return their empty values and the methods do nothing.
/// {@category Widgets}
class ModelViewerController extends ChangeNotifier {
  _ModelViewerState? _state;
  bool _disposed = false;

  /// Whether a mounted [ModelViewer] holds this controller.
  bool get isAttached => _state != null;

  /// Where the viewer is in loading its model.
  ModelViewerStatus get status => _state?._status ?? ModelViewerStatus.loading;

  /// Why the load failed, while [status] is [ModelViewerStatus.failed].
  Object? get error => _state?._error;

  /// The fraction of the model loaded so far, from 0 to 1, or null when the
  /// source does not say.
  double? get progress => _state?._progress;

  /// The loaded model's root node, for anything the controller does not
  /// cover. Null until [status] is [ModelViewerStatus.ready].
  Node? get model => _state?._readyModel;

  /// The names of the material variants the loaded model declares.
  List<String> get variants => _state?._variantNames ?? const [];

  /// The names of the loaded model's animations.
  List<String> get animations => _state?._animationNames ?? const [];

  /// The selected material variant, or null for the model's own materials.
  String? get variant => _state?._variant;

  /// The animation that is playing, or null when none is.
  String? get animation => _state?._playingName;

  /// The camera as it is now.
  ModelView get view => _state?._currentView ?? const ModelView();

  /// Shows the material variant [name], or the model's own materials for
  /// null. An unknown name keeps them.
  void selectVariant(String? name) => _state?._selectVariant(name);

  /// Plays the animation [name] from its start, replacing the one playing.
  /// [loop] false plays it once. An unknown name plays nothing.
  void play(String name, {bool loop = true}) => _state?._play(name, loop);

  /// Stops the animation that is playing, leaving the model in its pose.
  void stopAnimation() => _state?._stopAnimation();

  /// Eases the camera to [view], the short way around.
  ///
  /// [duration] is how long the move takes to settle, the camera's usual
  /// damping when null. A touch from the user cancels the move. With reduced
  /// motion requested the camera jumps.
  void animateTo(ModelView view, {Duration? duration}) =>
      _state?._animateTo(view, duration);

  /// Moves the camera to [view] at once.
  void jumpTo(ModelView view) => _state?._jumpTo(view);

  /// Fits the model again from its current bounds, easing the camera back
  /// to the framed distance and center. The orbit angles are kept.
  void reframe() => _state?._reframe();

  /// Loads the model again after a failure. Does nothing otherwise.
  void retry() => _state?._retry();

  /// Captures the viewer as an image, the model over the background color
  /// exactly as the viewer shows it, without the hotspots.
  ///
  /// [pixelRatio] is image pixels per logical pixel and defaults to the
  /// display's. Fails with a [StateError] before the model has drawn and
  /// while the viewer is not painted, scrolled out of view say.
  Future<ui.Image> capture({double? pixelRatio}) async {
    final state = _state;
    if (state == null) {
      throw StateError('ModelViewerController is not attached to a viewer.');
    }
    return state._capture(pixelRatio);
  }

  // The latest viewer to take the controller holds it.
  void _attach(_ModelViewerState state) => _state = state;

  void _detach(_ModelViewerState state) {
    if (identical(_state, state)) _state = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Detaches from the viewer, which keeps working without the controller.
  @override
  void dispose() {
    _disposed = true;
    _state = null;
    super.dispose();
  }
}

class _ModelViewerState extends State<ModelViewer> {
  // Frames drawn after each wake, so a shadow refreshed over a few frames
  // lands before the view sleeps.
  static const int _settleFrames = 3;

  ModelViewerController? _ownController;
  ModelViewerController get _controller =>
      widget.controller ?? (_ownController ??= ModelViewerController());

  Scene? _scene;
  final Node _cameraNode = Node(name: 'ModelViewer camera');
  final PerspectiveProjection _projection = PerspectiveProjection(
    fovRadiansY: ModelViewer.defaultFovRadiansY,
  );
  late final CameraComponent _cameraComponent = CameraComponent(
    projection: _projection,
  );
  final OrbitCameraController _orbit = OrbitCameraController();
  final SceneViewController _frames = SceneViewController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'ModelViewer');
  final GlobalKey _viewKey = GlobalKey();
  final GlobalKey _boundaryKey = GlobalKey();
  final ModelHotspotPlacements _placements = ModelHotspotPlacements();

  ModelViewerStatus _status = ModelViewerStatus.loading;
  Object? _error;
  // Bumps on every load, so stale async work and the old model widget drop.
  int _attempt = 0;
  // Whether initState has run, after which a change needs setState.
  bool _initialized = false;
  bool _engineReady = false;
  bool _settingUp = false;
  // The model as soon as it is mounted, before it is framed.
  Node? _model;
  Aabb3? _bounds;
  ModelFraming? _framing;
  GroundShadow? _groundShadow;
  final Map<String, Node> _hotspotNodes = {};

  // Whether the scene view is mounted, and whether its first frame is out.
  bool _surfaceMounted = false;
  bool _presented = false;
  Widget? _sceneView;

  ValueListenable<double?>? _sourceProgress;
  double? _progress;

  Size _size = Size.zero;
  bool _resizeScheduled = false;
  bool _tickerModeEnabled = true;
  bool _reducedMotion = false;
  bool _visible = true;
  bool _watchingVisibility = false;
  bool _inTick = false;
  bool _frameRequestDeferred = false;
  // Mutes the orbit listener while this state changes the orbit itself.
  bool _quiet = false;

  String? _variant;
  ({String? name, bool loop})? _clipRequest;
  AnimationClip? _clip;
  String? _playingName;

  double _fovGoal = ModelViewer.defaultFovRadiansY;
  double _fovSettle = 0.0;
  Timer? _autoRotateTimer;

  Node? get _readyModel => _status == ModelViewerStatus.ready ? _model : null;

  List<String> get _variantNames {
    final model = _readyModel;
    if (model == null) return const [];
    return {
      for (final component in MaterialsVariantsComponent.allOf(model))
        ...component.variants,
    }.toList();
  }

  List<String> get _animationNames {
    final model = _readyModel;
    if (model == null) return const [];
    return [for (final animation in model.parsedAnimations) animation.name];
  }

  ModelView get _currentView => ModelView(
    azimuth: _orbit.azimuth,
    polar: _orbit.polar,
    distance: _orbit.distance,
    target: _orbit.target,
    fovRadiansY: _projection.fovRadiansY,
  );

  NodeCamera get _camera => _cameraComponent.toCamera();

  // ----- lifecycle -----

  @override
  void initState() {
    super.initState();
    _controller._attach(this);
    _variant = widget.variant;
    _clipRequest = widget.autoplay
        ? (name: widget.animation, loop: true)
        : null;
    _cameraNode
      ..addComponent(_cameraComponent)
      ..addComponent(_orbit);
    _applyInteraction();
    _orbit
      ..autoRotateSpeed = widget.autoRotateSpeed
      ..autoRotateDelay = widget.autoRotateDelay
      ..changes.addListener(_onOrbitChanged);
    _createScene();
    _watchSourceProgress();
    _initialized = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _quietly(_syncAutoRotate);
    _armAutoRotate();
    if (_tickerModeEnabled && !_visible) _watchVisibility();
  }

  @override
  void didUpdateWidget(ModelViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller)) {
      (oldWidget.controller ?? _ownController)?._detach(this);
      _controller._attach(this);
    }
    if (widget.source.cacheKey != oldWidget.source.cacheKey) {
      _beginLoad();
      _watchSourceProgress();
      _notifyAfterBuild();
    }
    if (widget.variant != oldWidget.variant) {
      _variant = widget.variant;
      _notifyAfterBuild();
    }
    if (widget.animation != oldWidget.animation ||
        widget.autoplay != oldWidget.autoplay) {
      _clipRequest = widget.autoplay
          ? (name: widget.animation, loop: true)
          : null;
      _applyClip();
      _notifyAfterBuild();
    }
    _quietly(() {
      _applyInteraction();
      _orbit
        ..autoRotateSpeed = widget.autoRotateSpeed
        ..autoRotateDelay = widget.autoRotateDelay;
      _syncAutoRotate();
    });
    _armAutoRotate();
    final scene = _scene;
    if (scene != null) _applySceneSettings(scene);
    if (widget.groundShadow != oldWidget.groundShadow) _syncGroundShadow();
    if (!identical(widget.hotspots, oldWidget.hotspots)) _hotspotNodes.clear();
    if (_drawnSettingsChanged(oldWidget)) _requestFrame();
  }

  // Tells the controller's listeners once the frame being built is done,
  // since a listener may rebuild.
  void _notifyAfterBuild() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _controller._notify();
    });
  }

  bool _drawnSettingsChanged(ModelViewer oldWidget) =>
      !identical(widget.environment, oldWidget.environment) ||
      widget.exposure != oldWidget.exposure ||
      widget.toneMapping != oldWidget.toneMapping ||
      widget.groundShadow != oldWidget.groundShadow ||
      widget.variant != oldWidget.variant ||
      widget.interaction != oldWidget.interaction ||
      widget.autoRotate != oldWidget.autoRotate ||
      !identical(widget.hotspots, oldWidget.hotspots);

  @override
  void dispose() {
    _autoRotateTimer?.cancel();
    _sourceProgress?.removeListener(_onSourceProgress);
    _orbit.changes.removeListener(_onOrbitChanged);
    (widget.controller ?? _ownController)?._detach(this);
    _ownController?.dispose();
    _focusNode.dispose();
    _placements.dispose();
    _scene?.dispose();
    super.dispose();
  }

  // ----- loading -----

  void _createScene() {
    final Scene scene;
    try {
      scene = Scene();
    } catch (error, stack) {
      // Reported after the build that may be creating this state.
      final attempt = _attempt;
      scheduleMicrotask(() {
        if (mounted && attempt == _attempt) _fail(error, stack);
      });
      return;
    }
    _scene = scene;
    _applySceneSettings(scene);
    scene.add(_cameraNode);
    _awaitEngine();
  }

  void _applySceneSettings(Scene scene) {
    if (!identical(scene.environment, widget.environment)) {
      scene.environment = widget.environment;
    }
    if (scene.exposure != widget.exposure) scene.exposure = widget.exposure;
    if (scene.toneMapping != widget.toneMapping) {
      scene.toneMapping = widget.toneMapping;
    }
  }

  Future<void> _awaitEngine() async {
    final attempt = _attempt;
    try {
      await (ModelViewer.debugEngineWait ?? Scene.initializeStaticResources)();
    } catch (error, stack) {
      if (mounted && attempt == _attempt) _fail(error, stack);
      return;
    }
    if (!mounted || attempt != _attempt) return;
    if (_engineReady) return;
    // Mounts the model widget, which starts the load.
    if (_initialized) {
      setState(() => _engineReady = true);
      _watchSourceProgress();
    } else {
      _engineReady = true;
    }
  }

  // Starts a load from scratch, for a new source or a retry.
  void _beginLoad() {
    _attempt++;
    _stopClip();
    _detachGroundShadow();
    _quietly(() => _orbit.autoRotate = false);
    _autoRotateTimer?.cancel();
    _model = null;
    _bounds = null;
    _framing = null;
    _hotspotNodes.clear();
    _settingUp = false;
    _status = ModelViewerStatus.loading;
    _error = null;
    _progress = null;
    _surfaceMounted = false;
    _presented = false;
    _sceneView = null;
  }

  void _onModelMounted(Node model) {
    final reloaded = _status == ModelViewerStatus.ready;
    _model = model;
    if (!reloaded) return _maybeSetUp();
    // A hot reload swapped the model in place. Its nodes and clips are new.
    _clip = null;
    _playingName = null;
    _hotspotNodes.clear();
    _applyClip();
    _reframe();
    _controller._notify();
  }

  void _maybeSetUp() {
    if (!_engineReady || _model == null || _size.isEmpty) return;
    if (_settingUp || _status != ModelViewerStatus.loading) return;
    _setUp();
  }

  Future<void> _setUp() async {
    _settingUp = true;
    final attempt = _attempt;
    final scene = _scene!;
    try {
      _quietly(() => _frame(resetView: true));
      _syncGroundShadow();
      _applyClip();
      if (ModelViewer.debugEngineWait == null) {
        await scene.deferredResourcesSettled([RenderView(camera: _camera)]);
      }
    } catch (error, stack) {
      if (mounted && attempt == _attempt) _fail(error, stack);
      return;
    }
    if (!mounted || attempt != _attempt) return;
    _settingUp = false;
    setState(() {
      _status = ModelViewerStatus.ready;
      _surfaceMounted = true;
    });
    _quietly(_syncAutoRotate);
    _armAutoRotate();
    _controller._notify();
    widget.onLoaded?.call(_model!);
    // The frame that mounts the scene view also draws the model.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || attempt != _attempt) return;
      setState(() => _presented = true);
    });
  }

  void _fail(Object error, StackTrace stack) {
    _settingUp = false;
    _status = ModelViewerStatus.failed;
    _error = error;
    _surfaceMounted = false;
    _sceneView = null;
    if (mounted) setState(() {});
    _controller._notify();
    if (widget.errorBuilder != null) return;
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'flutter_scene',
        context: ErrorDescription('while a ModelViewer loaded its model'),
      ),
    );
  }

  void _retry() {
    if (_status != ModelViewerStatus.failed) return;
    setState(_beginLoad);
    _controller._notify();
    _watchSourceProgress();
    if (_scene == null) {
      _createScene();
    } else if (!_engineReady) {
      retryFailedPhysicalMaterialResources();
      _awaitEngine();
    }
  }

  // Follows the source's progress once the model widget has started its
  // load, which is when the source has a load in flight to report on.
  void _watchSourceProgress() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _sourceProgress?.removeListener(_onSourceProgress);
      final source = widget.source;
      _sourceProgress = source is ModelLoadProgress
          ? (source as ModelLoadProgress).loadProgress
          : null;
      _sourceProgress?.addListener(_onSourceProgress);
      _onSourceProgress();
    });
  }

  void _onSourceProgress() {
    final progress = _sourceProgress?.value;
    if (progress == _progress || _status != ModelViewerStatus.loading) return;
    setState(() => _progress = progress);
    _controller._notify();
  }

  // ----- framing -----

  void _applyFraming(ModelFraming framing) {
    _framing = framing;
    _orbit
      ..minDistance = framing.minDistance
      ..maxDistance = framing.maxDistance;
    _projection
      ..near = framing.near
      ..far = framing.far;
    final bounds = _bounds;
    if (bounds == null) return;
    // The farthest zoom moved, and the shadow must still reach it.
    _groundShadow?.light.shadowMaxDistance = GroundShadowLayout(
      bounds,
      framing,
    ).shadowMaxDistance;
  }

  ModelFraming _fit(double fovRadiansY) => ModelFraming.fit(
    _bounds!,
    fovRadiansY: fovRadiansY,
    aspectRatio: _size.aspectRatio,
  );

  // Fits the model's bounds as they are now. [resetView] also puts the
  // camera at the initial view.
  void _frame({required bool resetView}) {
    _bounds = ModelFraming.boundsOf(_model!) ?? ModelFraming.fallbackBounds;
    if (!resetView) {
      final framing = _fit(_fovGoal);
      _applyFraming(framing);
      _orbit.moveTo(distance: framing.distance, target: framing.center);
      return;
    }
    final view = _resolve(widget.initialView ?? const ModelView());
    _projection.fovRadiansY = _fovGoal;
    _orbit.jumpTo(
      azimuth: view.azimuth,
      polar: view.polar,
      distance: view.distance,
      target: view.target,
    );
  }

  // [view] with its nulls filled from the framing, which is refit when the
  // view changes the lens.
  ModelView _resolve(ModelView view) {
    final fov = view.fovRadiansY ?? ModelViewer.defaultFovRadiansY;
    final framing = _framing != null && fov == _fovGoal ? _framing! : _fit(fov);
    _fovGoal = fov;
    _applyFraming(framing);
    return ModelView(
      azimuth: view.azimuth,
      polar: view.polar,
      distance: view.distance ?? framing.distance,
      target: view.target ?? framing.center,
      fovRadiansY: fov,
    );
  }

  void _reframe() {
    if (_readyModel == null) return;
    _frame(resetView: false);
    _syncGroundShadow();
  }

  void _animateTo(ModelView view, Duration? duration) {
    if (_readyModel == null) return;
    if (_reducedMotion) return _jumpTo(view);
    final resolved = _resolve(view);
    _fovSettle = duration == null
        ? _orbit.smoothing
        : duration.inMicroseconds / 1e6;
    _orbit.moveTo(
      azimuth: resolved.azimuth,
      polar: resolved.polar,
      distance: resolved.distance,
      target: resolved.target,
      duration: duration,
    );
  }

  void _jumpTo(ModelView view) {
    if (_readyModel == null) return;
    final resolved = _resolve(view);
    _projection.fovRadiansY = _fovGoal;
    _orbit.jumpTo(
      azimuth: resolved.azimuth,
      polar: resolved.polar,
      distance: resolved.distance,
      target: resolved.target,
    );
  }

  void _onSizeChanged(Size size) {
    _resizeScheduled = false;
    if (!mounted || size == _size) return;
    _size = size;
    final previous = _framing;
    if (previous == null || size.isEmpty) return _maybeSetUp();
    // The new aspect ratio moves the framed distance. The orbit keeps its
    // angles, its target, and its zoom as a share of that distance.
    final framing = _fit(_fovGoal);
    final zoom = _orbit.distanceGoal / previous.distance;
    _quietly(() {
      _applyFraming(framing);
      _orbit.jumpTo(distance: framing.distance * zoom);
    });
    _requestFrame();
  }

  // ----- variants, animation, ground shadow -----

  void _selectVariant(String? name) {
    if (name == _variant) return;
    setState(() => _variant = name);
    _requestFrame();
    _controller._notify();
  }

  // TODO(viewer): Clear the playing name when a clip played once
  // ends. AnimationClip has no completion signal, so the name stays until
  // another clip plays or stopAnimation is called.
  void _play(String name, bool loop) {
    _clipRequest = (name: name, loop: loop);
    _applyClip();
    _controller._notify();
  }

  void _stopAnimation() {
    _clipRequest = null;
    _stopClip();
    _controller._notify();
  }

  void _applyClip() {
    final model = _model;
    if (model == null) return;
    _stopClip();
    final request = _clipRequest;
    if (request == null) return;
    final name = request.name;
    final animation = name == null
        ? model.parsedAnimations.firstOrNull
        : model.findAnimationByName(name);
    if (animation == null) return;
    _clip = model.createAnimationClip(animation)
      ..loop = request.loop
      ..play();
    _playingName = animation.name;
    _requestFrame();
  }

  void _stopClip() {
    final clip = _clip;
    if (clip == null) return;
    clip.stop();
    _model?.removeAnimationClip(clip);
    _clip = null;
    _playingName = null;
  }

  void _detachGroundShadow() {
    final scene = _scene;
    if (scene != null) _groundShadow?.detach(scene);
    _groundShadow = null;
  }

  void _syncGroundShadow() {
    _detachGroundShadow();
    final scene = _scene;
    final bounds = _bounds;
    final framing = _framing;
    if (!widget.groundShadow || scene == null) return;
    if (bounds == null || framing == null) return;
    _groundShadow = GroundShadow(GroundShadowLayout(bounds, framing))
      ..attach(scene);
  }

  // ----- camera and frames -----

  void _applyInteraction() {
    final interaction = widget.interaction;
    _orbit
      ..orbitEnabled = interaction.orbit
      ..zoomEnabled = interaction.zoom
      ..panEnabled = interaction.pan
      ..keyboardEnabled = interaction.keyboard
      ..minPolar = interaction.minPolar
      ..maxPolar = interaction.maxPolar
      ..minAzimuth = interaction.minAzimuth
      ..maxAzimuth = interaction.maxAzimuth;
  }

  void _syncAutoRotate() {
    _orbit.autoRotate =
        widget.autoRotate &&
        !_reducedMotion &&
        _status == ModelViewerStatus.ready;
  }

  void _quietly(VoidCallback change) {
    final wasQuiet = _quiet;
    _quiet = true;
    try {
      change();
    } finally {
      _quiet = wasQuiet;
    }
  }

  void _onOrbitChanged() {
    if (_quiet) return;
    // A tick that moved the camera is followed by another while the orbit
    // asks for one, so only changes from outside a tick wake the view.
    if (!_inTick) {
      _requestFrame();
      _armAutoRotate();
    }
    _controller._notify();
  }

  // Wakes the sleeping view when the idle delay runs out.
  void _armAutoRotate({bool restart = true}) {
    if (!restart && (_autoRotateTimer?.isActive ?? false)) return;
    _autoRotateTimer?.cancel();
    _autoRotateTimer = null;
    final wait = _orbit.autoRotateResumesIn;
    if (wait == null) return;
    _autoRotateTimer = Timer(wait, _requestFrame);
  }

  bool _isOnScreen() {
    if (!_tickerModeEnabled) return false;
    final box = context.findRenderObject();
    return box is RenderBox && renderBoxIsOnScreen(box);
  }

  void _setVisible(bool visible) {
    if (visible == _visible) return;
    setState(() {
      _visible = visible;
      _sceneView = null;
    });
    if (!visible) _watchVisibility();
  }

  // While hidden, looks again after each frame the app draws. Becoming
  // visible takes a frame (a scroll, a route change), so this costs nothing
  // while the app is still and needs no timer.
  void _watchVisibility() {
    if (_watchingVisibility) return;
    _watchingVisibility = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _watchingVisibility = false;
      if (!mounted || _visible) return;
      if (!_isOnScreen()) return _watchVisibility();
      _setVisible(true);
      _armAutoRotate();
    });
  }

  void _requestFrame() {
    if (!_surfaceMounted || !mounted) return;
    // Layout cannot be read while a frame is being built, so a request made
    // then waits for the frame to finish.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_frameRequestDeferred) return;
      _frameRequestDeferred = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _frameRequestDeferred = false;
        _requestFrame();
      });
      return;
    }
    if (!_isOnScreen()) return _setVisible(false);
    if (!_visible) return _setVisible(true);
    _frames.requestFrame();
  }

  void _onTick(Duration elapsed, double deltaSeconds) {
    final scene = _scene;
    if (scene == null) return;
    if (!_isOnScreen()) return _setVisible(false);
    _inTick = true;
    try {
      // Stepping the scene here, with the view's own frame delta, moves the
      // camera before the hotspots are placed and the frame is drawn.
      scene.update(deltaSeconds);
      _easeFieldOfView(deltaSeconds);
    } finally {
      _inTick = false;
    }
    _placeHotspots();
    _armAutoRotate(restart: false);
  }

  void _easeFieldOfView(double deltaSeconds) {
    final current = _projection.fovRadiansY;
    if (current == _fovGoal) return;
    final weight = _fovSettle <= 0.0
        ? 1.0
        : smoothingWeight(deltaSeconds, rate: 4.605170185988091 / _fovSettle);
    var next = current + (_fovGoal - current) * weight;
    if ((_fovGoal - next).abs() < 1e-4) next = _fovGoal;
    _projection.fovRadiansY = next;
    // Enough frames that the view outlasts this tick's own countdown.
    if (next != _fovGoal) _frames.requestFrame(settleFrames: _settleFrames);
    _controller._notify();
  }

  void _placeHotspots() {
    final model = _readyModel;
    if (model == null || widget.hotspots.isEmpty || _size.isEmpty) {
      _placements.value = const [];
      return;
    }
    final camera = _camera;
    _placements.value = [
      for (final hotspot in widget.hotspots) _place(hotspot, model, camera),
    ];
  }

  ModelHotspotPlacement _place(
    ModelHotspot hotspot,
    Node model,
    Camera camera,
  ) {
    final name = hotspot.nodeName;
    final node = name == null
        ? model
        : _hotspotNodes[name] ??= model.getChildByName(name) ?? model;
    final transform = node.globalTransform;
    final normal = hotspot.normal;
    return ModelHotspotPlacement.project(
      camera: camera,
      viewSize: _size,
      worldPosition: transform.transformed3(hotspot.position),
      worldNormal: normal == null ? null : transform.rotated3(normal),
    );
  }

  void _onHotspotActivated(ModelHotspot hotspot) {
    final view = hotspot.view;
    if (view != null) _animateTo(view, null);
    hotspot.onTap?.call();
  }

  // TODO(viewer): Offer ScenePresentation.domCanvas on the web. The
  // layer tree cannot read a DOM canvas back, so capture would then have to
  // render the scene into a picture of its own with Scene.render, or throw
  // an UnsupportedError for that presentation.
  Future<ui.Image> _capture(double? pixelRatio) async {
    if (_readyModel == null) {
      throw StateError('ModelViewer has no model to capture yet.');
    }
    final scene = _scene!;
    if (ModelViewer.debugEngineWait == null) {
      // Materials still waiting on their shaders would hold the last frame.
      await scene.deferredResourcesSettled([RenderView(camera: _camera)]);
    }
    if (!mounted) throw StateError('ModelViewer was removed during capture.');
    _requestFrame();
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) throw StateError('ModelViewer was removed during capture.');
    final boundary = _boundaryKey.currentContext?.findRenderObject();
    if (!_presented || !_isOnScreen() || boundary is! RenderRepaintBoundary) {
      throw StateError(
        'ModelViewer is not painted, so there is nothing to capture. Capture '
        'while it is on screen.',
      );
    }
    return boundary.toImage(
      pixelRatio: pixelRatio ?? View.of(context).devicePixelRatio,
    );
  }

  // ----- build -----

  Widget _buildSceneView(Scene scene) => _sceneView ??= SceneView(
    scene,
    camera: _camera,
    renderMode: SceneRenderMode.onDemand,
    settleFrames: _settleFrames,
    controller: _frames,
    // Off while hidden, which stops even a playing animation's frames.
    autoTick: _visible,
    onTick: _onTick,
  );

  Widget? _buildOverlay(BuildContext context) {
    final errorBuilder = widget.errorBuilder;
    if (_status == ModelViewerStatus.failed && errorBuilder != null) {
      return errorBuilder(context, _error!, _retry);
    }
    if (_presented) return null;
    return widget.placeholderBuilder?.call(context, _progress);
  }

  Widget _buildView(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    if (size != _size && !_resizeScheduled) {
      // Applied after the frame, since refitting notifies listeners.
      _resizeScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _onSizeChanged(_latestSize),
      );
    }
    _latestSize = size;
    final scene = _scene;
    final overlay = _buildOverlay(context);
    Widget surface = _surfaceMounted && scene != null
        ? _buildSceneView(scene)
        : const SizedBox.expand();
    if (widget.backgroundColor.a > 0.0) {
      surface = ColoredBox(color: widget.backgroundColor, child: surface);
    }
    return Stack(
      alignment: Alignment.topLeft,
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _boundaryKey, child: surface),
        // Mounted once the engine's shaders are in, which a model's
        // materials and geometry need to exist.
        // TODO(viewer): Download while the shaders load. The wait
        // holds back the whole load, since SceneModelSource imports in the
        // same call that fetches. Split the two, then gate only the import.
        if (scene != null &&
            _engineReady &&
            _status != ModelViewerStatus.failed)
          Positioned(
            left: 0,
            top: 0,
            width: 0,
            height: 0,
            child: SceneSubtree(
              parent: scene.root,
              children: [
                SceneModel.from(
                  widget.source,
                  key: ValueKey(_attempt),
                  variant: _variant,
                  onLoaded: _onModelMounted,
                  error: (context, error) => _ModelLoadFailure(
                    error: error,
                    onFailure: (error) => _fail(error, StackTrace.current),
                  ),
                ),
              ],
            ),
          ),
        if (_surfaceMounted && widget.hotspots.isNotEmpty)
          ModelHotspotLayer(
            hotspots: widget.hotspots,
            placements: _placements,
            onActivate: _onHotspotActivated,
          ),
        ?overlay,
      ],
    );
  }

  Size _latestSize = Size.zero;

  @override
  Widget build(BuildContext context) {
    final interaction = widget.interaction;
    final interactive = interaction.isInteractive;
    Widget view = LayoutBuilder(key: _viewKey, builder: _buildView);
    if (interactive) {
      view = Listener(
        onPointerDown: (_) => _focusNode.requestFocus(),
        child: CameraControls(
          controller: _orbit,
          enabled: _status == ModelViewerStatus.ready,
          autofocus: false,
          focusNode: _focusNode,
          wheelZoom: interaction.zoom ? interaction.wheelZoom : WheelZoom.never,
          yieldToScrollable: interaction.yieldToScrollable,
          child: view,
        ),
      );
    }
    return Semantics(
      container: true,
      label: widget.semanticLabel,
      image: !interactive,
      child: view,
    );
  }
}

/// Reports a model's load failure to the viewer once it has been built.
// TODO(viewer): Replace with an onError callback on SceneModel, which
// reports a failed load only by building its error widget.
class _ModelLoadFailure extends StatefulWidget {
  const _ModelLoadFailure({required this.error, required this.onFailure});

  final Object error;
  final ValueChanged<Object> onFailure;

  @override
  State<_ModelLoadFailure> createState() => _ModelLoadFailureState();
}

class _ModelLoadFailureState extends State<_ModelLoadFailure> {
  @override
  void initState() {
    super.initState();
    // After the build, since the viewer rebuilds to show the failure.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFailure(widget.error);
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
