import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart'
    show PipelineOwner, RenderCustomPaint, SemanticsBuilderCallback;
import 'package:clock/clock.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show SemanticsBinding;
import 'package:flutter/widgets.dart';

import 'package:flutter_scene/src/flutter/canvas_presenter.dart';
import 'package:flutter_scene/src/flutter/geometry_conversions.dart';
import 'package:flutter_scene/src/flutter/listenables.dart';
import 'package:flutter_scene/src/dev/flutter_dev_host.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/dev/dev_build.dart';
import 'package:scene3d/src/hot_reload/hot_reload_coordinator.dart';
import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/canvas/canvas_shaders.dart'
    show retryFailedCanvasShaderLibrary;
import 'package:scene3d/src/material/physical_material_variant.dart'
    show retryFailedPhysicalMaterialResources;
import 'package:scene3d/src/material/on_demand_shader_bundle.dart'
    show OnDemandShaderBundle;
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/tone_mapping.dart';
import 'package:flutter_scene/src/widgets/declarative.dart';
import 'package:scene3d/src/view/scene_view_modes.dart';
import 'package:scene3d/src/render_view.dart';
import 'package:flutter_scene/src/components/widget_component.dart';
import 'package:flutter/gestures.dart';
import 'package:scene3d/src/resource_group.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/warm_up_progress.dart';
import 'package:flutter_scene/src/scene_pointer.dart';
import 'package:flutter_scene/src/widgets/scene_anchor_layer.dart';
import 'package:flutter_scene/src/widgets/scene_view_dom_canvas.dart';
import 'package:flutter_scene/src/widgets/scene_view_pacing.dart';
import 'package:flutter_scene/src/widgets/scene_view_semantics.dart';
import 'package:flutter_scene/src/widgets/widget_component_host.dart';

/// Builds a [Camera] for the current frame from the [elapsed] time since the
/// view started ticking. Use this for time-based cameras (for example an
/// orbiting view); pass a fixed [SceneView.camera] instead when the camera does
/// not change over time.
/// {@category Widgets}
typedef SceneCameraBuilder = Camera Function(Duration elapsed);

/// Builds the list of [RenderView]s to render for the current frame from the
/// [elapsed] time since the view started ticking. Use this for multi-view
/// rendering (split-screen, picture-in-picture); pass a single
/// [SceneView.camera] or [SceneView.cameraBuilder] for one view.
typedef SceneViewsBuilder = List<RenderView> Function(Duration elapsed);

/// Called once per frame with the total [elapsed] time and the [deltaSeconds]
/// since the previous tick. Drive per-frame app logic here, or advance the
/// scene with a supplied timestep via [Scene.update] (after which [Scene.render]
/// skips its implicit wall-clock tick for that frame).
///
/// [deltaSeconds] measures wall time between ticks (see [SceneView.clock]),
/// not the ticker's frame-begin timestamps. Those timestamps alternate
/// between tiny and double-length deltas when GPU load pushes frames past a
/// vsync even though frames present at an even cadence, and motion
/// integrated against them staggers. [elapsed] stays timestamp-based (its
/// accumulation carries no such noise), so the deltas can drift from it by
/// a bounded frame's worth of skew.
///
/// [deltaSeconds] follows the scene's own tick, so [Scene.timeScale]
/// multiplies it and [Scene.maxTickDelta] bounds it. [elapsed] follows
/// neither.
/// {@category Widgets}
typedef SceneTickCallback =
    void Function(Duration elapsed, double deltaSeconds);

/// Builds the widget shown while a [SceneView] waits for its resources to load,
/// given the current load [progress] (0 to 1). See [SceneView.loadingBuilder].
/// {@category Widgets}
typedef SceneLoadingBuilder =
    Widget Function(BuildContext context, double progress);

/// Builds the widget shown when a [SceneView] cannot load the engine resources
/// it needs to draw, given the [error]. Calling [retry] loads them again. See
/// [SceneView.errorBuilder].
/// {@category Widgets}
typedef SceneErrorBuilder =
    Widget Function(BuildContext context, Object error, VoidCallback retry);

/// Where a [SceneView] on the web shows its frames. See
/// [SceneView.webPresentation].
/// {@category Widgets}
enum ScenePresentation {
  /// Each frame is drawn into Flutter's canvas as an image, composited with
  /// the rest of the widget tree like any other paint.
  flutterCanvas,

  /// Each frame is handed to a `<canvas>` element behind the view's Flutter
  /// content without a copy, skipping the per-frame upload into Flutter's
  /// renderer and its full-view draw.
  ///
  /// The scene is a platform view, so ancestor transforms, clips and opacity
  /// still apply but ancestor [ColorFiltered], [ImageFiltered], [ShaderMask]
  /// and [BackdropFilter] do not, `RenderObject` captures such as
  /// `RenderRepaintBoundary.toImage` and golden tests miss it, and widgets
  /// painting both behind and above it cost Flutter an extra full-size
  /// canvas. Views from [SceneView.viewsBuilder] still draw into Flutter's
  /// canvas.
  ///
  /// In Chrome it saves GPU process time with Skwasm or the WebGPU backend,
  /// most at high resolutions, but can cost more with CanvasKit on WebGL2,
  /// whose extra canvases are copied each frame. Measure before opting in.
  domCanvas,
}

/// Imperative handle for waking an on-demand [SceneView] or requesting extra
/// settle frames (for example after mutating scene state from outside the
/// widget tree).
/// {@category Widgets}
class SceneViewController {
  _SceneViewState? _state;

  /// Whether this controller is currently attached to a mounted [SceneView].
  bool get isAttached => _state != null;

  /// Requests one or more frames on the attached [SceneView].
  ///
  /// In [SceneRenderMode.onDemand], wakes the view's ticker for
  /// [settleFrames] frames (defaulting to [SceneView.settleFrames]) before
  /// sleeping again. When `autoTick` is false, triggers an immediate repaint.
  void requestFrame({int? settleFrames}) {
    _state?._handleControllerRequestFrame(settleFrames: settleFrames);
  }

  void _attach(_SceneViewState state) {
    _state = state;
  }

  void _detach(_SceneViewState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }
}

/// A widget that renders a [Scene] and drives its per-frame repaint.
///
/// This is the supported way to display a scene: it owns the frame ticker and
/// the [CustomPaint] that calls [Scene.render], so applications do not write
/// their own `CustomPainter`. The [scene] is app-owned and mutated imperatively
/// over time (attach and detach [Node]s, swap materials); [SceneView] is a view
/// onto it, not the owner of its contents.
///
/// Provide the camera either as a fixed [camera] or, for a camera that changes
/// over time, a [cameraBuilder] that receives the elapsed time each frame.
///
/// ```dart
/// SceneView(
///   scene,
///   cameraBuilder: (elapsed) {
///     final t = elapsed.inMicroseconds / 1e6;
///     return PerspectiveCamera(
///       position: Vector3(sin(t) * 5, 2, cos(t) * 5),
///       target: Vector3.zero(),
///     );
///   },
/// )
/// ```
///
/// Place [SceneView] where it receives bounded constraints (for example inside
/// a [SizedBox.expand] or an [Expanded]); it fills the space it is given.
///
/// The active [scene] is exposed to descendants through [SceneScope], so widgets
/// below can resolve the scene from their [BuildContext].
///
/// For a fully declarative scene, use [SceneView.declarative]: the view owns
/// an internal [Scene] and declarative scene widgets ([SceneNode],
/// [SceneMesh], [SceneModel]) describe its contents in [children]. Both
/// constructors accept [children], so declarative subtrees also compose over
/// an app-owned scene.
/// {@category Widgets}
class SceneView extends StatefulWidget {
  /// Renders [scene], driving a repaint each frame.
  ///
  /// At most one of [camera], [cameraBuilder], or [viewsBuilder] may be
  /// provided. When none is, the view renders through the scene's primary
  /// camera (`Scene.camera`), falling back to a default camera when the scene
  /// has none, so `SceneView(scene)` always renders something.
  const SceneView(
    Scene this.scene, {
    super.key,
    this.camera,
    this.cameraBuilder,
    this.viewsBuilder,
    this.autoTick = true,
    this.renderMode = SceneRenderMode.continuous,
    this.settleFrames = 1,
    this.controller,
    this.reducedMotion = ReducedMotionPolicy.respectPlatform,
    this.pixelRatio,
    this.onTick,
    this.clock,
    this.maxFrameRate,
    this.pauseWhenBackgrounded = true,
    this.loading,
    this.loadingBuilder,
    this.errorBuilder,
    this.revealMinDuration = Duration.zero,
    this.warmUp = false,
    this.warmUpAllShadingTiers = false,
    this.warmUpExtraNodes = const [],
    this.onWarmUpProgress,
    this.debugWidgetInput = false,
    this.webPresentation = ScenePresentation.flutterCanvas,
    this.children = const [],
  }) : environment = null,
       environmentIntensity = 1.0,
       exposure = 1.0,
       toneMapping = null,
       assert(
         (camera != null ? 1 : 0) +
                 (cameraBuilder != null ? 1 : 0) +
                 (viewsBuilder != null ? 1 : 0) <=
             1,
         'Provide at most one of camera, cameraBuilder, or viewsBuilder.',
       );

  /// Renders a view-owned [Scene] described declaratively by [children].
  ///
  /// The view constructs and owns an internal [Scene]; scene widgets in
  /// [children] populate it, and the scene-level props ([environment],
  /// [exposure], [toneMapping], ...) configure it. Omitted props mean the
  /// scene defaults; removing a prop on a later build restores its default.
  ///
  /// ```dart
  /// SceneView.declarative(
  ///   children: [
  ///     SceneMesh(geometry: geometry, material: material),
  ///   ],
  /// )
  /// ```
  const SceneView.declarative({
    super.key,
    this.environment,
    this.environmentIntensity = 1.0,
    this.exposure = 1.0,
    ToneMappingMode this.toneMapping = ToneMappingMode.pbrNeutral,
    this.camera,
    this.cameraBuilder,
    this.viewsBuilder,
    this.autoTick = true,
    this.renderMode = SceneRenderMode.continuous,
    this.settleFrames = 1,
    this.controller,
    this.reducedMotion = ReducedMotionPolicy.respectPlatform,
    this.pixelRatio,
    this.onTick,
    this.clock,
    this.maxFrameRate,
    this.pauseWhenBackgrounded = true,
    this.loading,
    this.loadingBuilder,
    this.errorBuilder,
    this.revealMinDuration = Duration.zero,
    this.warmUp = false,
    this.warmUpAllShadingTiers = false,
    this.warmUpExtraNodes = const [],
    this.onWarmUpProgress,
    this.debugWidgetInput = false,
    this.webPresentation = ScenePresentation.flutterCanvas,
    this.children = const [],
  }) : scene = null,
       assert(
         (camera != null ? 1 : 0) +
                 (cameraBuilder != null ? 1 : 0) +
                 (viewsBuilder != null ? 1 : 0) <=
             1,
         'Provide at most one of camera, cameraBuilder, or viewsBuilder.',
       );

  /// The scene to render, owned and mutated by the application. Null when
  /// the view owns its scene ([SceneView.declarative]), which it disposes
  /// when it is disposed. An app-owned scene is the app's to dispose.
  final Scene? scene;

  /// Declarative scene widgets mounted at the scene root (via [SceneScope]).
  ///
  /// With [SceneView.declarative] this is the whole scene description; with
  /// an app-owned [scene] it composes declarative subtrees over the
  /// imperative graph. The widgets stay mounted (and keep loading) while the
  /// view is gated behind [loading] or [warmUp].
  final List<Widget> children;

  /// The owned scene's environment map ([SceneView.declarative] only).
  /// Identity-diffed; null means the scene's default studio environment.
  final EnvironmentMap? environment;

  /// The owned scene's environment intensity ([SceneView.declarative] only).
  final double environmentIntensity;

  /// The owned scene's exposure ([SceneView.declarative] only).
  final double exposure;

  /// The owned scene's tone mapping ([SceneView.declarative] only). Null on
  /// the app-owned-scene constructor, which never writes scene properties.
  final ToneMappingMode? toneMapping;

  /// A fixed camera. Mutually exclusive with [cameraBuilder] and
  /// [viewsBuilder].
  final Camera? camera;

  /// Builds the camera each frame from the elapsed time. Mutually exclusive
  /// with [camera] and [viewsBuilder].
  final SceneCameraBuilder? cameraBuilder;

  /// Builds the list of views to render each frame (split-screen,
  /// picture-in-picture). Mutually exclusive with [camera] and
  /// [cameraBuilder].
  final SceneViewsBuilder? viewsBuilder;

  /// Whether to drive a repaint every frame with an internal [Ticker].
  ///
  /// Leave `true` (the default) for animated content. Set `false` for a static
  /// scene that only needs to repaint when the app rebuilds the view (for
  /// example with a new [camera]) or calls
  /// [SceneViewController.requestFrame].
  ///
  /// It can change over the view's life, to pause a view that is hidden, say.
  /// Turning it back on continues the view's elapsed time from where it
  /// stopped, and the first [onTick] after that reports a zero delta.
  ///
  /// The scene's own step is separate. [Scene.render] advances components and
  /// animations by the wall time since it last ran, up to
  /// [Scene.maxTickDelta], unless the app calls [Scene.update] itself.
  final bool autoTick;

  /// Whether the view ticks continuously or settles and sleeps when idle.
  /// Defaults to [SceneRenderMode.continuous].
  final SceneRenderMode renderMode;

  /// Number of frames rendered after each wake in [SceneRenderMode.onDemand]
  /// before the ticker stops. Increase (for example to `8`) when temporal
  /// anti-aliasing or ambient occlusion needs several frames to converge.
  final int settleFrames;

  /// Optional controller for waking an on-demand view from imperative code.
  final SceneViewController? controller;

  /// Whether [SceneScope.reducedMotion] reflects
  /// `MediaQuery.disableAnimationsOf(context)`.
  final ReducedMotionPolicy reducedMotion;

  /// Logical-to-physical pixel multiplier for the offscreen render target,
  /// forwarded to [Scene.render]. Defaults to the view's device pixel ratio,
  /// held to the scene's [RenderQualitySettings.maxPixelRatio]. A value given
  /// here is used as is, whatever that cap.
  final double? pixelRatio;

  /// Where the view shows its frames on the web. Ignored on other
  /// platforms, which always draw into Flutter's canvas without a copy.
  ///
  /// Defaults to [ScenePresentation.flutterCanvas], which composes with every
  /// widget effect. [ScenePresentation.domCanvas] saves a full-frame copy
  /// each frame, at the cost of the trade-offs it lists.
  final ScenePresentation webPresentation;

  /// Debug-only: overlays the automatic widget-input pointer's state (hit
  /// node, UV, distance, and a marker at the pointer position), the first
  /// tool to reach for when a widget surface does not respond to input.
  final bool debugWidgetInput;

  /// Called once per frame while ticking. See [SceneTickCallback].
  ///
  /// When the view is gated by [loading] or [loadingBuilder], it is not called
  /// while the loading widget is shown (per-frame app logic stays paused until
  /// the scene is revealed), and its first call after reveal carries a
  /// single-frame delta rather than the whole loading time.
  final SceneTickCallback? onTick;

  /// The wall clock behind [SceneTickCallback] deltas. Null reads the
  /// ambient `package:clock` [Clock] (the system clock in an app, the faked
  /// clock under `flutter_test`); pass one directly for a driver that
  /// controls time itself.
  final Clock? clock;

  /// Caps how often the view ticks and renders, in frames per second. Null
  /// renders every display frame.
  ///
  /// Each frame renders on the display refresh nearest its deadline, so a
  /// cap that divides the refresh rate gives an even cadence (60 on a 120 Hz
  /// display renders every other refresh), which suits screen recording and
  /// saves power. Skipped refreshes neither call [onTick] nor repaint. When
  /// the measured display cadence allows it, the ticker sleeps through
  /// skipped refreshes without requesting a Flutter frame.
  ///
  /// A change to the scene keeps the cap and shows on the next paced frame.
  /// To pace the view yourself, turn [autoTick] off and call
  /// [SceneViewController.requestFrame] for each frame.
  ///
  /// Adaptive quality ([Scene.renderQuality]) holds to this rate when it is
  /// slower than its own target.
  final double? maxFrameRate;

  /// Whether the view stops ticking and drawing while the app is in the
  /// background (hidden or paused, not merely unfocused). Defaults to true.
  ///
  /// On return the view goes on from where it stopped, and the time away is
  /// not counted as scene time.
  final bool pauseWhenBackgrounded;

  /// Resources this view waits for before it reveals the scene.
  ///
  /// While the group is loading (and while the engine's shared static
  /// resources are still initializing), the scene is held off-screen and
  /// [loadingBuilder] is shown in its place, so a half-built scene is never
  /// drawn. Once the group and static resources are ready, the fully assembled
  /// scene is revealed in one frame. Leave null to render as soon as static
  /// resources are ready (the historical behavior).
  final ResourceGroup? loading;

  /// Builds the widget shown while the view waits to reveal the scene.
  ///
  /// Called with the current load [progress] (the [loading] group's progress,
  /// or 0 until static resources are ready when there is no group). When null,
  /// the space is left blank until the scene is revealed.
  final SceneLoadingBuilder? loadingBuilder;

  /// Builds the widget shown in place of the loading widget when the engine's
  /// shared static resources fail to load ([Scene.initializeStaticResources]),
  /// for example when a web build cannot fetch its shader bundle.
  ///
  /// Its `retry` callback loads them again and, on success, reveals the scene
  /// as usual. The view never retries on its own; the app decides when.
  /// Providing it gates the view like [loadingBuilder], and the error it
  /// receives is not reported to [FlutterError.onError]. When null, the error
  /// is reported and the view stays on its loading widget.
  final SceneErrorBuilder? errorBuilder;

  /// The minimum time the loading widget stays up once shown, so a fast load
  /// does not flash it for a single frame. Defaults to [Duration.zero].
  final Duration revealMinDuration;

  /// Whether to compile the scene's render pipelines before revealing it, so
  /// the first visible frame does not stall while shaders compile.
  ///
  /// When true, the view calls [Scene.warmUp] with its own views once the
  /// [loading] group (if any) is ready, and reveals only after. This gates the
  /// view even without a [loading] group or [loadingBuilder]. Populate the
  /// scene before warm-up runs (loads tracked by [loading] are awaited first).
  final bool warmUp;

  /// With [warmUp], also compile the lit shader variants the scene is not
  /// using yet (see [Scene.warmUp]'s `allShadingTiers`), so turning ambient
  /// occlusion or another feature that switches variants on or off later
  /// does not stall a frame. Lengthens warm-up.
  final bool warmUpAllShadingTiers;

  /// With [warmUp], nodes the scene does not hold yet whose pipelines to
  /// compile too (see [Scene.warmUp]'s `extraNodes`), such as content the app
  /// adds after the reveal.
  final List<Node> warmUpExtraNodes;

  /// With [warmUp], called with how far the warm-up has got, for a loading
  /// screen that shows it (see [Scene.warmUp]'s `onProgress`).
  final void Function(WarmUpProgress progress)? onWarmUpProgress;

  /// The pixel ratio a view of [scene] draws at, [explicit] as given or else
  /// [devicePixelRatio] held to the scene's cap.
  @visibleForTesting
  static double resolvePixelRatio(
    Scene scene, {
    required double? explicit,
    required double devicePixelRatio,
  }) => explicit ?? scene.renderQuality.capPixelRatio(devicePixelRatio);

  /// Resolves the camera for a single-view frame.
  ///
  /// Precedence: the explicit [camera], then [cameraBuilder] evaluated at
  /// [elapsed], then [sceneCamera] (the scene's primary), then a default
  /// camera so a scene with no camera still renders. Pure given its inputs.
  @visibleForTesting
  static Camera resolveCamera(
    Duration elapsed, {
    Camera? camera,
    SceneCameraBuilder? cameraBuilder,
    Camera? sceneCamera,
  }) => camera ?? cameraBuilder?.call(elapsed) ?? sceneCamera ?? _defaultCamera;

  @override
  State<SceneView> createState() => _SceneViewState();
}

// Used when a scene has no camera set up at all, so a bare SceneView(scene)
// still renders. The PerspectiveCamera default sits on +Z looking toward the
// origin, which frames the front of imported glTF content (whose front faces
// +Z) and centers content placed near the origin.
final Camera _defaultCamera = PerspectiveCamera();

/// A [Listenable] that repaints the scene; its [notify] is called each frame so
/// only the painting layer repaints (not the whole widget subtree).
class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _SceneViewState extends State<SceneView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // The internal scene for SceneView.declarative, created once per state.
  // The default environment is captured so clearing the environment prop
  // restores it (the declarative contract: omitted prop means default).
  Scene? _ownedScene;
  EnvironmentMap? _ownedDefaultEnvironment;

  Scene get _scene => widget.scene ?? _ownedScene!;

  // Loads declared by declarative children (SceneModel), so a gated view's
  // reveal waits for them. Handed to descendants through SceneScope.
  final ResourceGroup _childLoads = ResourceGroup();

  final _Repaint _repaint = _Repaint();
  final ValueNotifier<Duration> _elapsed = ValueNotifier<Duration>(
    Duration.zero,
  );
  Ticker? _ticker;

  // The wall-clock instant of the previous tick, for [SceneTickCallback]
  // deltas; null until the first revealed tick.
  DateTime? _lastTickTime;

  // When the next frame is due under [SceneView.maxFrameRate], in scheduler
  // frame-timestamp time; null renders the next tick.
  Duration? _frameDue;
  final PacedTickerSleep _pace = PacedTickerSleep();

  Clock get _clock => widget.clock ?? clock;

  // Zero-based clock: the ticker's raw elapsed at the moment the scene is
  // revealed, subtracted from later ticks so the visible scene starts its time
  // (and its first frame delta) from zero rather than from app launch.
  Duration _tickOrigin = Duration.zero;

  // Set when `autoTick` turns the ticker back on. A restarted ticker counts
  // from zero, so the next tick moves the origin to continue the clock from
  // where it stopped, with no step for the time spent off.
  bool _resumed = false;

  // Whether the scene is being drawn yet. While gated (see `_gated`) it stays
  // false until static resources and the `loading` group are ready, and the
  // loading widget shows instead. Ungated views reveal immediately, so this is
  // true from the first frame and behavior matches a view with no loading args.
  bool _revealed = false;
  // The static resource failure an `errorBuilder` is showing, cleared on retry.
  Object? _loadError;
  // Bumps on each reveal watch so a stale async wait (after the loading group
  // is swapped) cannot reveal the wrong generation.
  int _revealGeneration = 0;

  // A view gates rendering only when it opts in with a `loading` group, a
  // `loadingBuilder`, an `errorBuilder`, or `warmUp`; otherwise it renders as
  // soon as it can, unchanged.
  bool get _gated => _isGated(widget);

  static bool _isGated(SceneView view) =>
      view.loading != null ||
      view.loadingBuilder != null ||
      view.errorBuilder != null ||
      view.warmUp;

  // Builds the semantics elements for the scene's SemanticsComponents and
  // widget surfaces; refreshed by the painter after each rendered frame.
  late SceneSemanticsCoordinator _sceneSemantics;

  // The anchors among the children, and the camera they are placed by.
  late final SceneAnchorRegistry _anchors = SceneAnchorRegistry(_scene);

  // Remaining frames to tick before sleeping in SceneRenderMode.onDemand.
  int _remainingSettleFrames = 0;

  bool get _isOnDemand => widget.renderMode == SceneRenderMode.onDemand;

  // Whether the app is hidden or paused.
  bool _appHidden = false;

  // Whether the view is stopped for it.
  bool get _backgrounded => _appHidden && widget.pauseWhenBackgrounded;

  static bool _isHidden(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden || state == AppLifecycleState.paused;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Detached comes after paused as the app goes away, and before the first
    // state of one starting up.
    if (state == AppLifecycleState.detached) return;
    final hidden = _isHidden(state);
    if (hidden == _appHidden) return;
    final wasBackgrounded = _backgrounded;
    _appHidden = hidden;
    // The first frames back are slow while the system settles.
    if (!hidden) _scene.discardFrameTiming();
    _applyBackgrounded(wasBackgrounded);
  }

  void _applyBackgrounded(bool wasBackgrounded) {
    if (_backgrounded == wasBackgrounded) return;
    if (_backgrounded) {
      _resetPacing(wakeIfSleeping: false);
      _ticker?.stop();
      return;
    }
    _scene.restartTickClock();
    if (!widget.autoTick) {
      _repaint.notify();
      return;
    }
    if (_isOnDemand && _revealed) {
      _wakeOnDemand();
      return;
    }
    _startTicker();
  }

  // Runs the ticker unless the app is in the background, where coming back
  // starts it.
  void _startTicker() {
    if (_backgrounded || (_ticker?.isActive ?? false)) return;
    (_ticker ??= createTicker(_onTick)).start();
    _resumed = true;
  }

  // Adaptive quality must not read a cap this view keeps as a slow frame.
  void _syncFrameRateCap() {
    _scene.renderQuality.frameRateCap = widget.autoTick
        ? widget.maxFrameRate
        : null;
  }

  void _wakeOnDemand({int? frames}) {
    if (!mounted || _backgrounded) return;
    if (!widget.autoTick) {
      _repaint.notify();
      return;
    }
    final count = (frames ?? widget.settleFrames).clamp(1, 1000000);
    if (_remainingSettleFrames < count) {
      _remainingSettleFrames = count;
    }
    if (_revealed) _startTicker();
  }

  // A tool asks for frames while the app is hidden, and only it sees them.
  void _handleDevRequestFrame() {
    if (!_backgrounded) {
      _handleControllerRequestFrame();
      return;
    }
    if (!widget.autoTick) {
      _repaint.notify();
      return;
    }
    if (_ticker?.isActive ?? false) return;
    // Its tick stops it again.
    _frameDue = null;
    (_ticker ??= createTicker(_onTick)).start();
    _resumed = true;
  }

  void _handleControllerRequestFrame({int? settleFrames}) {
    if (_backgrounded) return;
    if (_isOnDemand) {
      _wakeOnDemand(frames: settleFrames);
    } else if (!widget.autoTick) {
      _repaint.notify();
    } else if (_pace.isSleeping) {
      _pace.cancelTimer();
      _frameDue = null;
      _resumePacedTicker();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
    if (widget.scene == null) {
      _ensureOwnedScene();
    }
    _sceneSemantics = SceneSemanticsCoordinator(_scene);
    SemanticsBinding.instance.addSemanticsEnabledListener(_onSemanticsChanged);
    _scene.renderScene.semanticsComponentsChanged.addListener(
      _onSemanticsChanged,
    );
    _scene.repaintRequested.addListener(_onRepaintRequested);
    _appHidden = _isHidden(WidgetsBinding.instance.lifecycleState);
    WidgetsBinding.instance.addObserver(this);
    _syncFrameRateCap();
    if (widget.autoTick) {
      if (_isOnDemand) {
        _remainingSettleFrames = widget.settleFrames.clamp(1, 1000000);
      }
      if (!_backgrounded) _ticker = createTicker(_onTick)..start();
    }
    if (kDebugMode) {
      // Repaint after extension-driven asset refreshes (an editor's
      // ext.flutter_scene.reloadScene has no reassemble to trigger one).
      HotReloadCoordinator.instance.assetsRefreshed.addListener(
        _onAssetsRefreshed,
      );
    }
    if (kSceneDevService) {
      _devView = FlutterSceneDevHost.instance.mount(
        context: context,
        scene: () => _scene,
        camera: () => _lastBuiltCamera ?? widget.camera,
        presentsToDomCanvas: () => _domCanvas != null,
        requestFrame: _handleDevRequestFrame,
      );
    }
    _revealed = !_gated;
    if (_gated) {
      _startRevealWatch();
    }
  }

  // This view's entry in the dev service's view list.
  FlutterSceneDevView? _devView;

  void _onAssetsRefreshed() {
    if (_isOnDemand) {
      _wakeOnDemand();
    } else {
      _repaint.notify();
    }
  }

  void _resumePacedTicker() {
    _pace.wakeTimer = null;
    if (!mounted || !widget.autoTick || !_revealed || _backgrounded) return;
    if (!(_ticker?.isActive ?? false)) {
      _pace.lastVsyncElapsed = null;
      _startTicker();
      _pace.sleptBeforeFrame = true;
    }
  }

  void _resetPacing({required bool wakeIfSleeping}) {
    final wasSleeping = _pace.isSleeping;
    final sleepStart = _pace.sleepStartTimeStamp;
    _pace.reset();
    _frameDue = null;
    if (wakeIfSleeping && sleepStart != null && widget.autoTick && _revealed) {
      _pace.sleepStartTimeStamp = sleepStart;
      if (wasSleeping) _resumePacedTicker();
    }
  }

  void _afterFrameTick(
    double? rate,
    DateTime frameStartNow,
    Duration frameTimeStamp,
  ) {
    if (widget.clock != null ||
        rate == null ||
        rate <= 0 ||
        !widget.autoTick ||
        !_revealed ||
        !(_ticker?.isActive ?? false)) {
      return;
    }
    if (_pace.consumeReprobeDue()) return;
    final due = _frameDue;
    if (due == null) return;
    final period = Duration(microseconds: (1e6 / rate).round());
    final tickElapsed = _clock.now().difference(frameStartNow);
    // Skip sleeping if the wall clock stepped backward mid-tick.
    if (tickElapsed.isNegative) return;
    // TODO(paced-ticker-margins): Native platforms stay awake when a frame
    // skips one refresh (30 on 60 Hz, 60 on 120 Hz), where the midpoint wake
    // leaves a late timer half a refresh. Measure on each platform how late
    // the wake timer fires (p99 and max) and the delay from vsync to tick,
    // then turn the midpoint wake on, or shrink the margin, where both fit.
    // Windows does not sleep at all until then, since its timers can fire a
    // system timer tick late, which at 120 Hz is past the margin.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) return;
    final sleep = computePacedTickerSleep(
      targetPeriod: period,
      measuredVsyncInterval: _pace.vsyncInterval,
      sawSkippedVsync: _pace.sawSkippedVsync,
      remaining: due - frameTimeStamp,
      frameWork: tickElapsed,
      midpointWake: kIsWeb,
    );
    if (sleep == null) return;
    assert(!_pace.isSleeping);
    _pace.sleepStartTimeStamp = frameTimeStamp;
    _pace.sleptSinceReprobe++;
    _ticker?.stop();
    _pace.lastVsyncElapsed = null;
    _pace.wakeTimer = Timer(sleep, _resumePacedTicker);
  }

  // Whether the running ticker, or the timer of a paced sleep, brings the
  // next frame without a repaint request.
  bool get _nextFrameIsComing {
    final ticker = _ticker;
    if (ticker == null || !widget.autoTick || !_revealed) return false;
    return ticker.isTicking || (_pace.isSleeping && !ticker.muted);
  }

  // A paced frame's GPU work, or a deferred load, finished. A running or
  // sleeping ticker paints on its next vsync with a tick.
  void _onRepaintRequested() {
    if (_backgrounded) return;
    if (_isOnDemand) {
      _wakeOnDemand();
      return;
    }
    // A scene change waits for the next paced frame, which paints it.
    if (_scene.repaintRequestIsSceneChange && _nextFrameIsComing) return;
    if (widget.autoTick && _revealed) {
      if (_pace.isSleeping) {
        _pace.cancelTimer();
        _frameDue = null;
        _resumePacedTicker();
        if (_ticker?.isTicking ?? false) return;
      } else if (_ticker?.isTicking ?? false) {
        _frameDue = null;
        return;
      }
    }
    _repaint.notify();
  }

  // Creates the owned scene for the declarative form and applies every scene
  // prop, the single creation path for initState and constructor-form
  // switches.
  void _ensureOwnedScene() {
    _ownedScene = Scene();
    _ownedDefaultEnvironment = _ownedScene!.environment;
    _applySceneProps(null);
  }

  // Applies the declarative constructor's scene-level props to the owned
  // scene, writing only what changed. Pass null to apply everything (initial
  // apply, or right after the owned scene is created).
  void _applySceneProps(SceneView? oldWidget) {
    final scene = _ownedScene!;
    if (oldWidget == null ||
        !identical(widget.environment, oldWidget.environment)) {
      scene.environment = widget.environment ?? _ownedDefaultEnvironment;
    }
    if (oldWidget == null ||
        widget.environmentIntensity != oldWidget.environmentIntensity) {
      scene.environmentIntensity = widget.environmentIntensity;
    }
    if (oldWidget == null || widget.exposure != oldWidget.exposure) {
      scene.exposure = widget.exposure;
    }
    final toneMapping = widget.toneMapping;
    if (toneMapping != null &&
        (oldWidget == null || toneMapping != oldWidget.toneMapping)) {
      scene.toneMapping = toneMapping;
    }
  }

  // Repaints so the next frame's semantics refresh sees the change (a
  // screen reader toggling on/off, or semantics components mounting and
  // unmounting), even when the view is not ticking.
  void _onSemanticsChanged() => _repaint.notify();

  @override
  void didUpdateWidget(SceneView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (widget.maxFrameRate != oldWidget.maxFrameRate ||
        (widget.clock != null && _pace.isSleeping)) {
      _resetPacing(wakeIfSleeping: true);
    }
    if (widget.autoTick != oldWidget.autoTick) {
      // One ticker for the state's life, stopped and restarted: the
      // single-ticker mixin rejects a second.
      _resetPacing(wakeIfSleeping: false);
      if (widget.autoTick) {
        if (_isOnDemand) {
          _remainingSettleFrames = widget.settleFrames.clamp(1, 1000000);
        }
        _startTicker();
      } else {
        _ticker?.stop();
      }
    } else if (widget.renderMode != oldWidget.renderMode && widget.autoTick) {
      _resetPacing(wakeIfSleeping: false);
      if (_isOnDemand) {
        _remainingSettleFrames = widget.settleFrames.clamp(1, 1000000);
        if (_revealed) _startTicker();
      } else {
        _startTicker();
      }
    }
    final oldScene = oldWidget.scene ?? _ownedScene;
    if (widget.scene == null) {
      if (oldWidget.scene != null || _ownedScene == null) {
        // Switched from an app-owned scene to the declarative form. A stale
        // owned scene from an earlier declarative phase is discarded so
        // leftover imperative state cannot resurface.
        _ensureOwnedScene();
      } else {
        _applySceneProps(oldWidget);
      }
    } else if (_ownedScene != null) {
      // Switched from the declarative form to an app-owned scene; drop the
      // owned scene so a later switch back starts fresh.
      _ownedScene!.dispose();
      _ownedScene = null;
      _ownedDefaultEnvironment = null;
    }
    if (!identical(_scene, oldScene)) {
      oldScene?.renderScene.semanticsComponentsChanged.removeListener(
        _onSemanticsChanged,
      );
      oldScene?.repaintRequested.removeListener(_onRepaintRequested);
      _scene.renderScene.semanticsComponentsChanged.addListener(
        _onSemanticsChanged,
      );
      _scene.repaintRequested.addListener(_onRepaintRequested);
      _sceneSemantics = SceneSemanticsCoordinator(_scene);
      _anchors
        ..scene = _scene
        ..camera = null;
      for (final pointer in _presses.values) {
        pointer.cancel();
      }
      _presses.clear();
      _widgetPress = null;
      _tapPress = null;
      _pendingTap = null;
      _autoPointer = null;
      _cursor.value = MouseCursor.defer;
      if (oldScene != null && !oldScene.isDisposed) {
        oldScene.renderQuality.frameRateCap = null;
      }
    }
    _syncFrameRateCap();
    if (widget.pauseWhenBackgrounded != oldWidget.pauseWhenBackgrounded) {
      _applyBackgrounded(_appHidden && oldWidget.pauseWhenBackgrounded);
    }
    // A new set of resources to wait for, a newly gated view, or a different
    // scene: hold the scene again until its loads and warm-up complete.
    if (widget.loading != oldWidget.loading ||
        _gated != _isGated(oldWidget) ||
        !identical(_scene, oldScene)) {
      _revealed = !_gated;
      if (_gated) {
        // Nothing is drawn to pin an anchor to.
        _anchors.camera = null;
        final wasSleeping = _pace.isSleeping;
        _resetPacing(wakeIfSleeping: false);
        if (wasSleeping && widget.autoTick) _startTicker();
        _startRevealWatch();
      } else if (!identical(_scene, oldScene) && _pace.isSleeping) {
        _resetPacing(wakeIfSleeping: true);
      }
    }
    // Repaint immediately so a changed camera / scene is reflected even when
    // not auto-ticking or sleeping on demand.
    if (_isOnDemand && widget.autoTick) {
      _wakeOnDemand();
    } else {
      _repaint.notify();
    }
  }

  // Waits for the engine's shared static resources and the `loading` group,
  // then reveals the scene (after `revealMinDuration`), so a half-built scene
  // is never drawn.
  Future<void> _startRevealWatch() async {
    final generation = ++_revealGeneration;
    _loadError = null;
    final start = DateTime.now();
    try {
      await Scene.initializeStaticResources();
    } catch (error, stack) {
      // No frame can be drawn without the static resources. An errorBuilder
      // takes the failure and offers a retry; otherwise the view stays on its
      // loading widget and reports the cause.
      if (widget.errorBuilder != null) {
        if (mounted && generation == _revealGeneration) {
          setState(() => _loadError = error);
        }
        return;
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_scene',
          context: ErrorDescription(
            'while initializing the engine resources a SceneView needs to '
            'draw its first frame. The view stays on its loading widget.',
          ),
        ),
      );
      return;
    }
    if (!mounted || generation != _revealGeneration) return;
    await widget.loading?.ready;
    if (!mounted || generation != _revealGeneration) return;
    // Wait a frame so declarative children have built and registered their
    // loads, then wait for those loads, so gated views (and warm-up) cover
    // SceneModel content too.
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted || generation != _revealGeneration) return;
    await _childLoads.ready;
    if (!mounted || generation != _revealGeneration) return;
    // Shaders the content started loading on first use (the physical
    // materials) decide which pipelines warm-up compiles.
    await _scene.deferredResourcesSettled(_warmUpViews());
    if (!mounted || generation != _revealGeneration) return;
    // Compile the pipelines the first frame needs while the loading widget is
    // still up, so the reveal frame does not stall.
    if (widget.warmUp) {
      // In slices, so a slow device keeps answering input while it compiles.
      await _scene.warmUp(
        _warmUpViews(),
        sliceBudget: const Duration(milliseconds: 50),
        allShadingTiers: widget.warmUpAllShadingTiers,
        extraNodes: widget.warmUpExtraNodes,
        onProgress: widget.onWarmUpProgress,
      );
      if (!mounted || generation != _revealGeneration) return;
    }
    final remaining =
        widget.revealMinDuration - DateTime.now().difference(start);
    if (remaining > Duration.zero) {
      await Future<void>.delayed(remaining);
    }
    if (!mounted || generation != _revealGeneration) return;
    setState(() => _revealed = true);
    if (_isOnDemand && widget.autoTick) {
      _wakeOnDemand();
    }
  }

  // The errorBuilder's retry. A failed physical bundle loads again too, so
  // the retried reveal waits for it rather than keeping the fallback shader.
  void _retry() {
    if (!mounted || _loadError == null) return;
    setState(() => _loadError = null);
    retryFailedPhysicalMaterialResources();
    OnDemandShaderBundle.retryFailed();
    retryFailedCanvasShaderLibrary();
    _startRevealWatch();
  }

  // The views to warm up, matching what the first rendered frame will use.
  List<RenderView> _warmUpViews() => widget.viewsBuilder != null
      ? _viewsForFrame()
      : [RenderView(camera: _cameraForFrame())];

  void _onTick(Duration elapsed) {
    final now = _clock.now();
    final frameTimeStamp = SchedulerBinding.instance.currentFrameTimeStamp;
    if (!_revealed) {
      // Hold the origin at the latest tick so the first revealed frame's delta
      // is a single frame, not the whole time spent on the loading screen.
      _tickOrigin = elapsed;
      _lastTickTime = now;
      _resumed = false;
      if (_backgrounded) _ticker?.stop();
      return;
    }
    if (_resumed) {
      _resumed = false;
      final sleepStart = _pace.sleepStartTimeStamp;
      _pace.sleepStartTimeStamp = null;
      final fromPaceSleep = sleepStart != null;
      var resumedElapsed = _elapsed.value;
      // Preserve monotonic timestamp-based elapsed across adaptive sleeps.
      if (fromPaceSleep) {
        final slept = frameTimeStamp - sleepStart;
        if (!slept.isNegative) resumedElapsed += slept;
      }
      _tickOrigin = elapsed - resumedElapsed;
      if (!fromPaceSleep) {
        _lastTickTime = now;
        _scene.breakFrameTiming();
      }
      _pace.lastVsyncElapsed = elapsed;
    } else {
      _pace.recordVsync(elapsed);
    }
    final rate = widget.maxFrameRate;
    Duration? nextFrameDue;
    if (rate != null && rate > 0) {
      final period = Duration(microseconds: (1e6 / rate).round());
      final due = _frameDue;
      // A quarter period of slack picks the refresh nearest the deadline.
      if (due != null && frameTimeStamp < due - pacedFrameSlack(period)) {
        _pace.noteSkip();
        return;
      }
      // Deadlines advance by whole periods to hold the average rate; one
      // missed by more than a period restarts from this frame.
      nextFrameDue = due == null || frameTimeStamp - due > period
          ? frameTimeStamp + period
          : due + period;
      _pace.noteFrameStarted();
    }
    _syncFrameRateCap();
    final revealElapsed = elapsed - _tickOrigin;
    final deltaSeconds = _lastTickTime == null
        ? revealElapsed.inMicroseconds / 1e6
        : now.difference(_lastTickTime!).inMicroseconds / 1e6;
    _lastTickTime = now;
    // TODO(time-scale): elapsed is the ticker's wall time, so a camera or
    // view builder driven by it ignores Scene.timeScale and the dev clock's
    // pause and step. Sum the tick deltas and report that.
    _elapsed.value = revealElapsed;
    // What the scene's own tick will advance by, so game code driven from
    // here keeps step with it.
    widget.onTick?.call(revealElapsed, _scene.tickDeltaFor(deltaSeconds));
    // A scene mutation in onTick can request a repaint. This frame already
    // paints that mutation, so keep the next deadline it just computed.
    _frameDue = nextFrameDue;
    _repaint.notify();
    if (_backgrounded) {
      _ticker?.stop();
      return;
    }
    if (_isOnDemand) {
      if (_scene.needsContinuousTick) {
        if (_remainingSettleFrames < 1) {
          _remainingSettleFrames = 1;
        }
      } else {
        if (_remainingSettleFrames > 0) {
          _remainingSettleFrames--;
        }
        if (_remainingSettleFrames <= 0) {
          _resetPacing(wakeIfSleeping: false);
          _ticker?.stop();
          return;
        }
      }
    }
    _afterFrameTick(rate, now, frameTimeStamp);
  }

  Camera? _lastBuiltCamera;

  Camera _cameraForFrame() => _lastBuiltCamera = SceneView.resolveCamera(
    _elapsed.value,
    camera: widget.camera,
    cameraBuilder: widget.cameraBuilder,
    sceneCamera: _scene.camera,
  );

  List<RenderView> _viewsForFrame() => widget.viewsBuilder!(_elapsed.value);

  // ----- automatic widget input -----

  // The mouse, which hovers, and the last finger to touch a widget surface.
  ScenePointer? _autoPointer;
  // What each platform pointer holds, a widget surface or a node.
  final Map<int, ScenePointer> _presses = {};
  int? _widgetPress;

  // Node taps are entered in the gesture arena, so a drag that turns the
  // camera is no tap, and a tap a node takes is not also the view's parent's.
  late final TapGestureRecognizer _tapRecognizer =
      TapGestureRecognizer(debugOwner: this)
        ..onTap = (() {
          final tap = _pendingTap;
          _pendingTap = null;
          tap?.call();
        })
        ..onTapCancel = (() {
          _tapPress = null;
          _pendingTap = null;
        });
  int? _tapPress;
  VoidCallback? _pendingTap;

  // Wins the arena at once for a press a node claimed.
  late final EagerGestureRecognizer _claimRecognizer = EagerGestureRecognizer();

  final ValueNotifier<MouseCursor> _cursor = ValueNotifier(MouseCursor.defer);

  // The canvas frames present to with ScenePresentation.domCanvas.
  SceneDomCanvas? _domCanvas;

  SceneDomCanvas? _resolveDomCanvas() {
    if (!sceneDomCanvasSupported ||
        widget.webPresentation != ScenePresentation.domCanvas ||
        widget.viewsBuilder != null) {
      return _domCanvas = null;
    }
    return _domCanvas ??= SceneDomCanvas();
  }

  Size _viewSize = Size.zero;
  Offset? _debugPosition;

  ScenePointer get _pointer => _autoPointer ??= ScenePointer(_scene);

  // TODO(multi-view-input): Find the view under the pointer and cast from its
  // camera, so viewsBuilder views take widget and node input too.
  bool get _autoInputAvailable =>
      widget.viewsBuilder == null &&
      _scene.renderScene.widgetComponents.isNotEmpty;

  // Semantics components count, since a pointer taps them too.
  bool get _nodeInputAvailable =>
      widget.viewsBuilder == null &&
      (_scene.renderScene.pointerNodeCount > 0 ||
          _scene.renderScene.semanticsComponents.isNotEmpty);

  bool _pointAt(ScenePointer pointer, Offset position, {bool moved = true}) {
    final camera = _lastBuiltCamera;
    if (camera == null || _viewSize.isEmpty) return false;
    pointer
      ..internalMoves = moved
      ..pointAt(position, camera: camera, viewSize: _viewSize);
    if (widget.debugWidgetInput) {
      setState(() => _debugPosition = position);
    }
    return true;
  }

  bool _autoPoint(Offset position) => _pointAt(_pointer, position);

  // What the callbacks changed shows on the next frame.
  void _onNodesHeard() {
    final cursor = _autoPointer?.internalRouter.cursor;
    _cursor.value = cursor is MouseCursor ? cursor : MouseCursor.defer;
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
  }

  static bool _hovers(PointerEvent event) =>
      event.kind != PointerDeviceKind.touch;

  void _onPointerHover(PointerHoverEvent event) {
    if (widget.viewsBuilder != null || _presses.isNotEmpty) return;
    // Looked at once more after the last callback goes, to drop its cursor.
    if (_scene.renderScene.hoverNodeCount == 0 &&
        _cursor.value == MouseCursor.defer) {
      return;
    }
    if (_autoPoint(event.localPosition) && _pointer.internalHeard) {
      _onNodesHeard();
    }
  }

  void _onPointerExit(PointerExitEvent event) {
    final pointer = _autoPointer;
    if (pointer == null || pointer.isPressed) return;
    if (pointer.internalRouter.exit()) _onNodesHeard();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    final widgets = _autoInputAvailable && _widgetPress == null;
    final nodes = _nodeInputAvailable;
    if (!widgets && !nodes) return;
    // A finger has a pointer of its own, so several can press at once and
    // none of them hovers.
    final pointer = _hovers(event) ? _pointer : ScenePointer(_scene)
      ..internalHovers = _hovers(event)
      ..internalEventId = event.pointer;
    if (pointer.isPressed) return;
    if (!_pointAt(pointer, event.localPosition, moved: false)) return;
    final hovered = pointer.hoveredWidget;
    if (hovered != null && hovered.input == WidgetInput.automatic) {
      if (!widgets) return;
      _autoPointer = pointer;
      _widgetPress = event.pointer;
      _presses[event.pointer] = pointer;
      pointer.internalPressWidget();
      return;
    }
    if (!nodes || !pointer.internalPressNodes(event.buttons)) return;
    _presses[event.pointer] = pointer;
    final router = pointer.internalRouter;
    if (router.isClaimed) {
      _claimRecognizer.addPointer(event);
    } else if (router.canTap && _tapPress == null) {
      _tapPress = event.pointer;
      _pendingTap = null;
      _tapRecognizer.addPointer(event);
    }
    _onNodesHeard();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    final pointer = _presses[event.pointer];
    if (pointer == null) return;
    _pointAt(pointer, event.localPosition);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    final pointer = _presses.remove(event.pointer);
    if (pointer == null) return;
    if (_widgetPress == event.pointer) _widgetPress = null;
    _pointAt(pointer, event.localPosition, moved: false);
    final tap = pointer.internalRelease();
    // The mouse left the view while it was held, which went unsaid.
    if (!(Offset.zero & _viewSize).contains(event.localPosition)) {
      pointer.internalRouter.exit();
    }
    if (_tapPress == event.pointer) {
      _tapPress = null;
      _pendingTap = tap;
    }
    _onNodesHeard();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    final pointer = _presses.remove(event.pointer);
    if (pointer == null) return;
    if (_widgetPress == event.pointer) _widgetPress = null;
    if (_tapPress == event.pointer) _tapPress = null;
    pointer.cancel();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    if (!_autoInputAvailable || event is! PointerScrollEvent) return;
    _autoPoint(event.localPosition);
    final hovered = _pointer.hoveredWidget;
    if (hovered != null && hovered.input == WidgetInput.automatic) {
      _pointer.scroll(event.scrollDelta);
    }
  }

  // Trackpads report scrolling as pan-zoom gestures (not scroll signals);
  // forward the pan as scroll deltas so trackpad scrolling drives widget
  // surfaces too.
  Offset _panZoomLastPan = Offset.zero;

  void _onPointerPanZoomStart(PointerPanZoomStartEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    if (!_autoInputAvailable) return;
    _panZoomLastPan = Offset.zero;
    _autoPoint(event.localPosition);
  }

  void _onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    if (_isOnDemand && widget.autoTick) _wakeOnDemand();
    if (!_autoInputAvailable) return;
    _autoPoint(event.localPosition);
    final hovered = _pointer.hoveredWidget;
    final delta = event.pan - _panZoomLastPan;
    _panZoomLastPan = event.pan;
    if (hovered != null && hovered.input == WidgetInput.automatic) {
      _pointer.scroll(-delta);
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    // Debug-only hot reload: refresh changed .fmat materials in place, then
    // repaint so the change shows without restarting or app-side wiring.
    HotReloadCoordinator.instance.onReassemble();
    _repaint.notify();
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    if (kDebugMode) {
      HotReloadCoordinator.instance.assetsRefreshed.removeListener(
        _onAssetsRefreshed,
      );
    }
    if (kSceneDevService) {
      final devView = _devView;
      if (devView != null) FlutterSceneDevHost.instance.unmount(devView);
    }
    WidgetsBinding.instance.removeObserver(this);
    if (!_scene.isDisposed) _scene.renderQuality.frameRateCap = null;
    SemanticsBinding.instance.removeSemanticsEnabledListener(
      _onSemanticsChanged,
    );
    _scene.renderScene.semanticsComponentsChanged.removeListener(
      _onSemanticsChanged,
    );
    _scene.repaintRequested.removeListener(_onRepaintRequested);
    _pace.cancelTimer();
    _ticker?.dispose();
    _tapRecognizer.dispose();
    _claimRecognizer.dispose();
    _cursor.dispose();
    _repaint.dispose();
    _elapsed.dispose();
    _ownedScene?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _sceneSemantics.ambientTextDirection = Directionality.maybeOf(context);
    Widget view = LayoutBuilder(
      builder: (context, constraints) {
        _viewSize = constraints.biggest;
        return _buildView(context);
      },
    );
    if (widget.children.isNotEmpty) {
      // The declarative children mount outside the reveal gate so their
      // content populates (and loads) while a loading widget is up. The host
      // occupies no space and paints nothing.
      view = Stack(
        alignment: Alignment.topLeft,
        fit: StackFit.passthrough,
        children: [
          view,
          // The explicit parent pins children to THIS view's scene; resolving
          // through context could find an outer declarative tree's parent
          // scope when views nest.
          SceneAnchorLayer(
            registry: _anchors,
            child: SceneSubtree(parent: _scene.root, children: widget.children),
          ),
        ],
      );
    }
    final reducedMotion =
        widget.reducedMotion == ReducedMotionPolicy.respectPlatform &&
        MediaQuery.disableAnimationsOf(context);
    return SceneScope(
      scene: _scene,
      elapsed: _elapsed,
      reducedMotion: reducedMotion,
      internalChildLoads: _childLoads,
      internalAnchors: _anchors,
      child: view,
    );
  }

  Widget _buildView(BuildContext context) {
    if (!_revealed) {
      final error = _loadError;
      final errorBuilder = widget.errorBuilder;
      if (error != null && errorBuilder != null) {
        return errorBuilder(context, error, _retry);
      }
      return _buildLoading(context);
    }
    final domCanvas = _resolveDomCanvas();
    final view = Listener(
      // Translucent: forwarded events still reach the app's own gesture
      // handlers. The scene enters a gesture arena only for a node that can
      // be tapped or that claimed the press.
      behavior: HitTestBehavior.translucent,
      onPointerHover: _onPointerHover,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      onPointerSignal: _onPointerSignal,
      onPointerPanZoomStart: _onPointerPanZoomStart,
      onPointerPanZoomUpdate: _onPointerPanZoomUpdate,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (domCanvas != null) Positioned.fill(child: domCanvas.build()),
          _SceneCustomPaint(
            semantics: _sceneSemantics,
            painter: _ScenePainter(
              scene: _scene,
              domCanvas: domCanvas,
              cameraForFrame: widget.viewsBuilder == null
                  ? _cameraForFrame
                  : null,
              viewsForFrame: widget.viewsBuilder == null
                  ? null
                  : _viewsForFrame,
              // Resolve against the hosting view, not the implicit
              // view (Scene.render's fallback), which does not exist
              // in multi-window apps whose windows are all created
              // through the windowing API.
              pixelRatio: widget.pixelRatio,
              devicePixelRatio: View.of(context).devicePixelRatio,
              semantics: _sceneSemantics,
              anchors: _anchors,
              repaint: _repaint,
            ),
            // Invisible hosts for the scene's WidgetComponents (see
            // WidgetComponentHosts). Riding as the paint widget's child puts
            // each subtree's semantics under the scene's semantics boundary,
            // beside the nodes synthesized for SemanticsComponents.
            child: SizedBox.expand(
              child: WidgetComponentHosts(renderScene: _scene.renderScene),
            ),
          ),
          if (widget.debugWidgetInput) _buildDebugOverlay(),
        ],
      ),
    );
    return ValueListenableBuilder<MouseCursor>(
      valueListenable: _cursor,
      builder: (context, cursor, child) =>
          MouseRegion(cursor: cursor, onExit: _onPointerExit, child: child),
      child: view,
    );
  }

  // The placeholder shown before the scene is revealed. Rebuilds as the
  // loading group's progress advances so a progress bar can animate.
  Widget _buildLoading(BuildContext context) {
    final builder = widget.loadingBuilder;
    if (builder == null) {
      return const SizedBox.expand();
    }
    final progress = widget.loading?.progress;
    if (progress == null) {
      // No group to measure: progress reads 0 until static resources flip the
      // view to revealed.
      return builder(context, 0.0);
    }
    return ValueListenableBuilder<double>(
      valueListenable: progress.valueListenable,
      builder: (context, value, _) => builder(context, value),
    );
  }

  Widget _buildDebugOverlay() {
    final hit = _autoPointer?.hit;
    final position = _debugPosition;
    final hovered = _autoPointer?.hoveredWidget;
    final label = hit == null
        ? 'no hit'
        : '${hit.node.name.isEmpty ? '(unnamed)' : hit.node.name}  '
              'd=${hit.distance.toStringAsFixed(2)}  '
              'uv=${hit.uv == null ? 'none' : '(${hit.uv!.x.toStringAsFixed(3)}, ${hit.uv!.y.toStringAsFixed(3)})'}'
              '${hovered != null ? '  [widget]' : ''}';
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: [
            if (position != null)
              Positioned(
                left: position.dx - 4,
                top: position.dy - 4,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: hovered != null
                        ? const Color(0xFF40FF80)
                        : const Color(0xFFFF8040),
                  ),
                ),
              ),
            Positioned(
              top: 8,
              left: 0,
              right: 0,
              child: Center(
                child: DecoratedBox(
                  decoration: const BoxDecoration(color: Color(0xAA000000)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      label,
                      style: const TextStyle(
                        color: Color(0xFFFFFFFF),
                        fontSize: 11,
                        decoration: TextDecoration.none,
                        fontWeight: FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScenePainter extends CustomPainter {
  _ScenePainter({
    required this.scene,
    required this.domCanvas,
    required this.cameraForFrame,
    required this.viewsForFrame,
    required this.pixelRatio,
    required this.devicePixelRatio,
    required this.semantics,
    required this.anchors,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final Scene scene;
  final SceneDomCanvas? domCanvas;
  final Camera Function()? cameraForFrame;
  final List<RenderView> Function()? viewsForFrame;
  final double? pixelRatio;
  final double devicePixelRatio;
  final SceneSemanticsCoordinator semantics;
  final SceneAnchorRegistry anchors;

  @override
  void paint(Canvas canvas, Size size) {
    // Resolved each paint, since the scene's cap can change with no rebuild.
    final pixelRatio = SceneView.resolvePixelRatio(
      scene,
      explicit: this.pixelRatio,
      devicePixelRatio: devicePixelRatio,
    );
    // Semantics refresh in a finally so assistive technology stays current
    // even on frames the engine skips or fails.
    final views = viewsForFrame;
    if (views != null) {
      final list = views();
      try {
        scene.renderViews(
          list,
          canvas,
          region: Offset.zero & size,
          pixelRatio: pixelRatio,
        );
      } finally {
        // Semantics follow the primary view: the first one rendering to the
        // screen. Views with an offscreen target contribute nothing.
        Camera? primary;
        var area = Offset.zero & size;
        for (final view in list) {
          if (view.target == null) {
            primary = view.camera;
            area = _viewArea(size, view.viewport?.toRect());
            break;
          }
        }
        semantics.refreshAfterRender(primary, area);
        anchors
          ..camera = primary
          ..area = area;
      }
    } else {
      final camera = cameraForFrame!();
      final dom = domCanvas;
      try {
        if (dom != null && dom.isAttached) {
          scene.renderToPresenter(
            camera,
            dom.present,
            viewport: (Offset.zero & size).toRect2D(),
            pixelRatio: pixelRatio,
            // The platform view's canvas can show extended range.
            pageCanvas: true,
          );
        } else {
          scene.render(
            camera,
            canvas,
            viewport: Offset.zero & size,
            pixelRatio: pixelRatio,
          );
        }
      } finally {
        semantics.refreshAfterRender(camera, Offset.zero & size);
        anchors
          ..camera = camera
          ..area = Offset.zero & size;
      }
    }
  }

  // Maps a view's normalized viewport rectangle (0..1) into the scene box,
  // matching how Scene.renderViews subdivides its region.
  static Rect _viewArea(Size size, Rect? viewport) {
    if (viewport == null) return Offset.zero & size;
    return Rect.fromLTWH(
      viewport.left * size.width,
      viewport.top * size.height,
      viewport.width * size.width,
      viewport.height * size.height,
    );
  }

  @override
  SemanticsBuilderCallback? get semanticsBuilder => semantics.buildSemantics;

  @override
  bool shouldRepaint(covariant _ScenePainter oldDelegate) =>
      scene != oldDelegate.scene ||
      domCanvas != oldDelegate.domCanvas ||
      cameraForFrame != oldDelegate.cameraForFrame ||
      viewsForFrame != oldDelegate.viewsForFrame ||
      pixelRatio != oldDelegate.pixelRatio ||
      devicePixelRatio != oldDelegate.devicePixelRatio ||
      semantics != oldDelegate.semantics;
}

/// The scene's [CustomPaint], with a render object the semantics
/// coordinator can schedule updates on. The widget-surface hosts ride as
/// its child so their semantics assemble under the same boundary as the
/// nodes synthesized for the scene's SemanticsComponents.
class _SceneCustomPaint extends CustomPaint {
  const _SceneCustomPaint({
    required this.semantics,
    required _ScenePainter super.painter,
    required Widget super.child,
    // Size.infinite fills the largest bounded constraints the view is given
    // (both tight constraints and a Stack's loose ones), so the scene is
    // never collapsed to zero size. See the class doc: place SceneView
    // where it receives bounded constraints. With a child present the
    // render object sizes to it, so the child is a SizedBox.expand.
  }) : super(size: Size.infinite);

  final SceneSemanticsCoordinator semantics;

  @override
  RenderCustomPaint createRenderObject(BuildContext context) =>
      _RenderSceneCustomPaint(
        semantics: semantics,
        painter: painter,
        preferredSize: size,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSceneCustomPaint renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.semantics = semantics;
  }
}

class _RenderSceneCustomPaint extends RenderCustomPaint {
  _RenderSceneCustomPaint({
    required SceneSemanticsCoordinator semantics,
    super.painter,
    required super.preferredSize,
  }) : _semantics = semantics;

  SceneSemanticsCoordinator _semantics;
  set semantics(SceneSemanticsCoordinator value) {
    if (identical(value, _semantics)) return;
    if (identical(_semantics.renderObject, this)) {
      _semantics.renderObject = null;
    }
    _semantics = value;
    if (attached) {
      _semantics.renderObject = this;
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _semantics.renderObject = this;
  }

  @override
  void detach() {
    if (identical(_semantics.renderObject, this)) {
      _semantics.renderObject = null;
    }
    super.detach();
  }
}

/// Exposes the active [Scene] (and the per-frame [elapsed] time) to descendants
/// of a [SceneView].
///
/// Resolve the scene from a descendant's [BuildContext] with [SceneScope.of].
/// Declarative scene widgets resolve their default attachment point through
/// it, and other descendants may read the scene for queries.
/// {@category Widgets}
class SceneScope extends InheritedWidget {
  const SceneScope({
    super.key,
    required this.scene,
    required this.elapsed,
    this.reducedMotion = false,
    this.internalChildLoads,
    this.internalAnchors,
    required super.child,
  });

  /// The scene being rendered by the enclosing [SceneView].
  final Scene scene;

  /// The total elapsed time since the enclosing [SceneView] started ticking.
  ///
  /// A [ValueListenable] (rather than a raw value) so descendants that care
  /// about per-frame time can listen without forcing every dependent to rebuild
  /// each frame.
  final ValueListenable<Duration> elapsed;

  /// Whether reduced motion is active for the enclosing [SceneView] (true when
  /// [SceneView.reducedMotion] is [ReducedMotionPolicy.respectPlatform] and
  /// `MediaQuery.disableAnimationsOf(context)` is true).
  final bool reducedMotion;

  /// The enclosing view's tracker for declarative child loads, so a gated
  /// view's reveal waits for them. Engine plumbing, not application surface.
  @internal
  final ResourceGroup? internalChildLoads;

  /// Where the anchors among the enclosing view's children are placed from.
  /// Engine plumbing, not application surface.
  @internal
  final SceneAnchorRegistry? internalAnchors;

  /// The nearest [SceneScope], or null if there is none.
  static SceneScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SceneScope>();

  /// Whether reduced motion is active in the nearest [SceneScope], or false if
  /// none is present.
  static bool reducedMotionOf(BuildContext context) =>
      maybeOf(context)?.reducedMotion ?? false;

  /// The [Scene] of the nearest enclosing [SceneView].
  ///
  /// Throws if there is no [SceneScope] ancestor.
  static Scene of(BuildContext context) {
    final scope = maybeOf(context);
    assert(scope != null, 'No SceneScope found in the widget tree.');
    return scope!.scene;
  }

  @override
  bool updateShouldNotify(SceneScope oldWidget) =>
      scene != oldWidget.scene ||
      elapsed != oldWidget.elapsed ||
      reducedMotion != oldWidget.reducedMotion;
}
