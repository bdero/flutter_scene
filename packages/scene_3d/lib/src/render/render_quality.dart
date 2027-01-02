import 'dart:async';
import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/listenable.dart';
import 'package:scene_3d/src/render/upscale_pass.dart';

/// A coarse rendering budget the scene resolves its automatic settings
/// against: which anti-aliasing `auto` picks, how many scene color captures
/// a frame may open, and how lit surfaces read the irradiance field. Settings
/// given explicitly are never changed by the tier.
/// {@category Rendering}
enum RenderQualityTier {
  /// No anti-aliasing and one shared scene color capture. The cheapest frame
  /// the renderer can produce for the same content.
  low,

  /// FXAA and two scene color captures, for GLES-class and integrated GPUs.
  medium,

  /// MSAA where the backend supports it and the full capture budget.
  high;

  /// The value given for this tier, so an app can write its own budgets as a
  /// table (`tier.pick(low: 40, medium: 120, high: 400)`).
  T pick<T>({required T low, required T medium, required T high}) =>
      switch (this) {
        RenderQualityTier.low => low,
        RenderQualityTier.medium => medium,
        RenderQualityTier.high => high,
      };
}

/// What the adaptive controller last did. See [RenderQualityDecision].
/// {@category Rendering}
enum RenderQualityDecisionReason {
  /// It has not changed anything yet.
  none,

  /// Frames ran long, so it lowered the render scale or cheapened global
  /// illumination.
  overrun,

  /// Frames kept their budget, so it raised the render scale or restored
  /// global illumination.
  recovered,

  /// Frames kept their budget at full scale, so it raised the tier.
  promoted,

  /// Frames ran long, so it lowered the tier, along with the render scale
  /// when they ran far over.
  demotedTier,
}

/// The last change the adaptive controller made and the measurement behind
/// it. See [RenderQualitySettings.lastDecision].
/// {@category Rendering}
@immutable
final class RenderQualityDecision {
  /// Records a change made for [reason].
  const RenderQualityDecision(
    this.reason, {
    this.meanFrameSeconds = 0.0,
    this.targetFrameSeconds = 0.0,
  });

  final RenderQualityDecisionReason reason;

  /// The mean frame period of the window that led to the change, without its
  /// single slowest frame.
  final double meanFrameSeconds;

  /// The frame period the controller was holding to.
  final double targetFrameSeconds;

  /// The decision as JSON values.
  Map<String, Object?> toJson() => {
    'reason': reason.name,
    'meanFrameSeconds': meanFrameSeconds,
    'targetFrameSeconds': targetFrameSeconds,
  };

  @override
  String toString() =>
      'RenderQualityDecision(${reason.name}, '
      '${(meanFrameSeconds * 1000).toStringAsFixed(2)} ms against '
      '${(targetFrameSeconds * 1000).toStringAsFixed(2)} ms)';
}

/// How a view rendered below the display's resolution is brought up to it.
/// {@category Rendering}
enum UpscaleFilter {
  /// The view is shown at its render size and the display's compositor
  /// stretches it, with `Scene.filterQuality`. Costs nothing.
  display,

  /// A pass of its own reconstructs the image at the display's resolution
  /// with an edge-preserving filter and sharpening, so a low render scale
  /// keeps crisp edges. Costs nine texture reads a display pixel.
  spatial,
}

/// Where the scene's automatic settings sit on the quality ladder, and
/// whether the renderer may move them itself when frames run long.
///
/// [tier] left null resolves by platform (web and Linux desktop render
/// through OpenGL ES class backends and start at [RenderQualityTier.medium],
/// everything else at [RenderQualityTier.high]). Android keeps the high tier
/// but reads the irradiance field through its cheap receiver unless [tier]
/// is set.
///
/// With [adaptive] on, the scene measures its own frame period and, when
/// frames overrun [targetFrameRate], first cheapens global illumination (if
/// [adaptiveGlobalIllumination] allows), then lowers the render scale to
/// [tierStepRenderScale], then, if [adaptiveTiers] allows, steps the tier
/// down, then lowers the scale on to [minRenderScale] and steps the tier
/// again. An overrun that stays far past the target lowers the scale and
/// the tier together. All of it recovers while frames keep their budget. A
/// [tier] left null is where the controller starts, and it may climb past it
/// to [RenderQualityTier.high]. A [tier] set explicitly is the ceiling.
///
/// The adaptive scale multiplies `Scene.renderScale`, so an explicit scale
/// stays the ceiling. Each scale change reallocates the render targets, so
/// the controller steps sparingly.
///
/// An app that scales its own content listens to [changes] and reads
/// [effectiveTier], usually through [RenderQualityTier.pick].
///
/// The controller never steps down in the first two seconds or so of steady
/// frames, or on returning from the background, a warm-up or a load, since an
/// app settling in runs slow on any device.
///
/// Frame period is measured on the UI thread, which a GPU-bound frame stalls
/// the same way, so no GPU timer is needed; it cannot see headroom below the
/// display refresh, so recovery only climbs while frames keep their budget.
/// {@category Rendering}
class RenderQualitySettings {
  RenderQualitySettings({
    RenderQualityTier? tier,
    bool adaptive = false,
    this.targetFrameRate = 60.0,
    this.minRenderScale = 0.5,
    this.maxRenderScale = 1.0,
    this.tierStepRenderScale = 0.75,
    this.adaptiveTiers = true,
    this.adaptiveGlobalIllumination = true,
    double? maxPixelRatio,
  }) : _tier = tier,
       _adaptive = adaptive {
    this.maxPixelRatio = maxPixelRatio;
    _controller = AdaptiveQualityController(this)..reset();
    _publishedTier = effectiveTier;
    _publishedScale = renderScale;
  }

  late final AdaptiveQualityController _controller;

  /// The tier automatic settings resolve against, or null for the platform
  /// default (see the class docs). Setting it restarts the adaptive tier
  /// from there.
  RenderQualityTier? get tier => _tier;
  RenderQualityTier? _tier;
  set tier(RenderQualityTier? value) {
    if (value == _tier) return;
    _tier = value;
    _controller.restartTier();
    _publish();
  }

  /// Whether the renderer adjusts the render scale (and tier) from measured
  /// frame periods.
  bool get adaptive => _adaptive;
  bool _adaptive;
  set adaptive(bool value) {
    if (value == _adaptive) return;
    _adaptive = value;
    _controller.reset();
    _publish();
  }

  /// Frames per second the adaptive controller tries to hold. A slower
  /// `SceneView.maxFrameRate` takes its place.
  double targetFrameRate;

  /// Lowest render scale the adaptive controller may apply.
  double minRenderScale;

  /// Highest render scale the adaptive controller may apply (its resting
  /// value while frames keep their budget).
  double maxRenderScale;

  /// The render scale at which the adaptive controller first steps the tier
  /// down, so an app that sheds effects by tier does so before the image
  /// gets much softer. At or below [minRenderScale], resolution bottoms out
  /// first.
  double tierStepRenderScale;

  /// Whether the adaptive controller may change the tier.
  bool adaptiveTiers;

  /// Whether the adaptive controller may cheapen an enabled irradiance field
  /// before it lowers the render scale: an automatic receiver drops to
  /// spherical harmonics, then the probes refresh over two and then four
  /// frames. A partial refresh shows as an update wave under moving light.
  bool adaptiveGlobalIllumination;

  /// Most physical pixels per logical pixel a view draws at, or null for the
  /// display's own density.
  ///
  /// A dense phone display has nine times the pixels of its logical size, so
  /// a cap of 2 can more than halve the fragment work with little visible
  /// loss. It bounds the display's ratio only. A pixel ratio passed
  /// explicitly, such as `SceneView.pixelRatio`, is used as given, and the
  /// render scales multiply either one.
  double? get maxPixelRatio => _maxPixelRatio;
  double? _maxPixelRatio;
  set maxPixelRatio(double? value) {
    if (value != null && (!(value > 0) || !value.isFinite)) {
      throw ArgumentError.value(
        value,
        'maxPixelRatio',
        'Must be positive and finite, or null',
      );
    }
    _maxPixelRatio = value;
  }

  /// [devicePixelRatio] held to [maxPixelRatio].
  @internal
  double capPixelRatio(double devicePixelRatio) {
    final cap = _maxPixelRatio;
    return cap == null ? devicePixelRatio : math.min(devicePixelRatio, cap);
  }

  /// The rate the view showing the scene is held to, or null when it draws
  /// every refresh.
  @internal
  double? frameRateCap;

  /// The frame period the adaptive controller holds to, in seconds.
  @internal
  double get targetFrameSeconds {
    final cap = frameRateCap;
    if (cap == null || !(cap > 0)) return 1.0 / targetFrameRate;
    return 1.0 / math.min(targetFrameRate, cap);
  }

  /// Notifies when [effectiveTier] or [renderScale] changes. A change the
  /// adaptive controller makes is announced once the frame that made it has
  /// finished, so a listener may change the scene or rebuild widgets.
  SceneListenable get changes => _changes;
  final _QualityChanges _changes = _QualityChanges();

  /// The tier in effect, [tier] or the platform default as the adaptive
  /// controller has moved it.
  RenderQualityTier get effectiveTier =>
      _adaptive ? _controller.tier : _tier ?? platformDefaultTier;

  /// The multiplier the adaptive controller applies on top of
  /// `Scene.renderScale`, 1.0 while [adaptive] is off.
  double get renderScale => _adaptive ? _controller.scale : 1.0;

  /// The last change the adaptive controller made, and why.
  RenderQualityDecision get lastDecision => _controller.lastDecision;

  /// How many global illumination steps are in effect.
  @internal
  int get globalIlluminationSteps =>
      _adaptive ? _controller.globalIlluminationSteps : 0;

  /// Feeds the adaptive controller one frame period, or null for a frame
  /// whose period was not measured. [builtPipelines] is whether a pipeline
  /// was built during the period.
  @internal
  void frameRendered(
    double? frameSeconds, {
    int globalIlluminationSteps = 0,
    bool builtPipelines = false,
  }) {
    if (_adaptive && frameSeconds != null) {
      _controller.update(
        frameSeconds,
        globalIlluminationSteps: globalIlluminationSteps,
        builtPipelines: builtPipelines,
      );
    }
    if (!_unpublished || _publishScheduled) return;
    _publishScheduled = true;
    scheduleMicrotask(() {
      _publishScheduled = false;
      _publish();
    });
  }

  /// Drops the frames measured so far in the controller's current window and
  /// starts its grace period over.
  @internal
  void restartMeasurement() => _controller.restartMeasurement();

  /// Ends the controller's grace period, for tests.
  @visibleForTesting
  void debugEndGrace() => _controller.debugEndGrace();

  late RenderQualityTier _publishedTier;
  late double _publishedScale;
  bool _publishScheduled = false;

  bool get _unpublished =>
      effectiveTier != _publishedTier || renderScale != _publishedScale;

  void _publish() {
    if (!_unpublished) return;
    _publishedTier = effectiveTier;
    _publishedScale = renderScale;
    _changes.notify();
  }

  /// How a screen view whose render scale is below 1 reaches the display's
  /// resolution. [UpscaleFilter.display] by default.
  ///
  /// [UpscaleFilter.spatial] pairs with [adaptive] or a fixed low
  /// `Scene.renderScale` on GPUs that cannot fill a dense display, a phone
  /// browser above all, and does nothing at a scale of 1 or more.
  ///
  /// ```dart
  /// scene.renderQuality
  ///   ..adaptive = true
  ///   ..upscaling = UpscaleFilter.spatial;
  /// ```
  UpscaleFilter get upscaling =>
      _upscaler == null ? UpscaleFilter.display : UpscaleFilter.spatial;

  set upscaling(UpscaleFilter value) {
    if (value == upscaling) return;
    _upscaler?.source.dispose();
    _upscaler = value == UpscaleFilter.spatial ? SpatialUpscaler() : null;
  }

  // Made by the setter alone, so a build that never asks for the filter
  // carries none of it.
  SpatialUpscaler? _upscaler;

  /// The upscaler for [UpscaleFilter.spatial], else null.
  @internal
  SpatialUpscaler? get upscaler => _upscaler;

  /// How much [UpscaleFilter.spatial] sharpens, 0 to 1.
  double upscaleSharpness = 0.5;

  /// The tier the platform starts at when [tier] is null.
  static RenderQualityTier get platformDefaultTier {
    if (kIsWeb) return RenderQualityTier.medium;
    return hostPlatform == HostPlatform.linux
        ? RenderQualityTier.medium
        : RenderQualityTier.high;
  }
}

class _QualityChanges extends SceneNotifier {
  void notify() => notifyListeners();
}

/// Whether an automatic irradiance field receiver reads spherical harmonics
/// at [tier]. [platformDefault] is whether [tier] came from
/// [RenderQualitySettings.platformDefaultTier], under which Android does too.
// TODO(gi-tiers): seed this, and the platform default tier, from the GPU
// family once Flutter GPU reports the adapter; Android covers devices from
// well under to well over the field's full receiver budget.
bool automaticReceiverUsesSh(
  RenderQualityTier tier, {
  required bool platformDefault,
}) {
  if (tier != RenderQualityTier.high) return true;
  return platformDefault && !kIsWeb && hostPlatform == HostPlatform.android;
}

/// A frame period this long, in seconds, may be a pause.
const double _pauseSeconds = 0.5;

/// Whether a frame period of [seconds], after one of [previous] seconds, is
/// the app pausing and not the device being slow. A pause is one long gap,
/// and long frames in a row are a slow device.
// TODO(adaptive-quality): a display that is off still delivers a few frames a
// second with no lifecycle change, which reads as a slow device and steps
// quality down until it wakes. Tell the two apart, perhaps from the raster
// thread's own frame time.
@internal
bool isPauseGap(double seconds, {required double previous}) =>
    seconds >= _pauseSeconds && previous < seconds / 2;

/// Frame-period feedback for [RenderQualitySettings.adaptive]: a windowed
/// mean of frame periods steps quality down when frames overrun the target
/// and back up when they keep it. A cooldown follows every step down, and
/// doubles each time a step up overruns at once, so a load that sits between
/// two settings settles instead of alternating.
///
/// Public for tests; not exported.
class AdaptiveQualityController {
  /// Drives [settings]. [platformTier] replaces the platform's own default
  /// tier, for tests.
  AdaptiveQualityController(this.settings, {RenderQualityTier? platformTier})
    : _platformTier = platformTier;

  final RenderQualitySettings settings;
  final RenderQualityTier? _platformTier;

  /// Frames per evaluation window.
  static const int windowFrames = 30;

  /// How long a window lasts, in seconds, when it has not filled by then, so
  /// the slowest devices are not the slowest to get relief.
  static const double windowSeconds = 1.0;

  /// Fewest frames a window holds. One is dropped as a possible hitch, which
  /// leaves two to agree.
  static const int minWindowFrames = 3;

  /// Windows to wait after a step down before stepping up again.
  static const int cooldownWindows = 4;

  /// The longest wait the cooldown backs off to.
  static const int maxCooldownWindows = 64;

  /// Windows a step up must hold before its headroom counts as real. One
  /// that overruns sooner is undone and doubles the cooldown, up to
  /// [maxCooldownWindows].
  static const int probeWindows = 2;

  /// Consecutive fast windows at the top scale before a tier steps back up.
  static const int tierRecoveryWindows = 6;

  /// Seconds of running after measurement starts over in which an overrun
  /// changes nothing. Any shorter and a launch's one-time work is read as a
  /// load.
  static const double graceSeconds = 2.0;

  // Absorbs rounding where frame periods should sum to a limit exactly.
  static const double _epsilon = 1e-6;

  /// How many times the target period counts as far over.
  static const double farOverrun = 1.5;

  /// Consecutive windows far over the target before the tier steps down
  /// together with the scale.
  static const int farWindows = 2;

  static const double _overrun = 1.1;
  static const double _stepUp = 1 / 0.85;

  double _scale = 1.0;
  int _tierOffset = 0;
  int _giSteps = 0;
  double _windowSeconds = 0;
  double _windowWorst = 0;
  int _windowFrames = 0;
  bool _windowBuiltPipelines = false;
  double _lastFrameSeconds = 0;
  double _grace = graceSeconds;
  int _cooldown = 0;
  int _fastStreak = 0;
  int _farStreak = 0;
  int _backoff = cooldownWindows;

  /// Windows since the last step up, or -1 once it has held.
  int _sinceStepUp = -1;

  /// What the last step up raised, and the scale it started from.
  _StepUp _lastStepUp = _StepUp.scale;
  double _scaleBeforeStepUp = 1.0;

  RenderQualityDecision _lastDecision = const RenderQualityDecision(
    RenderQualityDecisionReason.none,
  );

  /// The last change made.
  RenderQualityDecision get lastDecision => _lastDecision;

  /// The render scale multiplier currently applied.
  double get scale => _clampScale(_scale);

  /// How many tiers above (or, negative, below) the starting tier the
  /// controller has stepped.
  int get tierOffset => _tierOffset;

  /// How many global illumination steps the controller has taken. The scene
  /// maps them to a receiver and probe budget.
  int get globalIlluminationSteps => _giSteps;

  /// The tier to render with.
  RenderQualityTier get tier =>
      RenderQualityTier.values[(_startTier.index + _tierOffset).clamp(
        0,
        _topTier.index,
      )];

  RenderQualityTier get _startTier =>
      settings.tier ??
      _platformTier ??
      RenderQualitySettings.platformDefaultTier;

  // The platform's tier is a guess to calibrate from. A chosen one is a limit.
  RenderQualityTier get _topTier => settings.tier ?? RenderQualityTier.high;

  bool get _canDemote =>
      settings.adaptiveTiers && tier != RenderQualityTier.low;

  bool get _canPromote => settings.adaptiveTiers && tier != _topTier;

  double _clampScale(double value) => math.max(
    settings.minRenderScale,
    math.min(value, settings.maxRenderScale),
  );

  /// Forgets every adjustment and measurement.
  void reset() {
    _scale = settings.maxRenderScale;
    _giSteps = 0;
    _lastDecision = const RenderQualityDecision(
      RenderQualityDecisionReason.none,
    );
    restartTier();
    restartMeasurement();
  }

  /// Returns to the starting tier and measures afresh, keeping the scale.
  void restartTier() {
    _tierOffset = 0;
    _cooldown = 0;
    _fastStreak = 0;
    _backoff = cooldownWindows;
    _sinceStepUp = -1;
    _discardWindow();
  }

  /// Drops the current window's frames and starts the grace period over, for
  /// a time the app was not really running.
  void restartMeasurement() {
    _discardWindow();
    _lastFrameSeconds = 0;
    _grace = graceSeconds;
  }

  /// Ends the grace period, for tests.
  @visibleForTesting
  void debugEndGrace() => _grace = 0;

  void _discardWindow() {
    _clearWindow();
    // The windows on either side of the gap are not consecutive.
    _farStreak = 0;
  }

  void _clearWindow() {
    _windowSeconds = 0;
    _windowWorst = 0;
    _windowFrames = 0;
    _windowBuiltPipelines = false;
  }

  /// Feeds one frame period. [globalIlluminationSteps] is how many global
  /// illumination steps the last frame could take, 0 without a field.
  /// [builtPipelines] is whether a pipeline was built during the period.
  /// Returns true when the scale, tier, or global illumination changed.
  bool update(
    double frameSeconds, {
    int globalIlluminationSteps = 0,
    bool builtPipelines = false,
  }) {
    final giLimit = settings.adaptiveGlobalIllumination
        ? globalIlluminationSteps
        : 0;
    if (_giSteps > giLimit) _giSteps = giLimit;
    final previous = _lastFrameSeconds;
    _lastFrameSeconds = frameSeconds;
    if (frameSeconds <= 0 || isPauseGap(frameSeconds, previous: previous)) {
      _discardWindow();
      return false;
    }
    _windowSeconds += frameSeconds;
    _windowWorst = math.max(_windowWorst, frameSeconds);
    _windowFrames++;
    _windowBuiltPipelines |= builtPipelines;
    if (_windowFrames < windowFrames &&
        (_windowFrames < minWindowFrames ||
            _windowSeconds < windowSeconds - _epsilon)) {
      return false;
    }
    // Without the slowest frame, so one hitch is not read as a load.
    final mean = (_windowSeconds - _windowWorst) / (_windowFrames - 1);
    // Building a pipeline is a cost that does not recur.
    final settling = _grace > _epsilon || _windowBuiltPipelines;
    _grace = math.max(0, _grace - _windowSeconds);
    _clearWindow();
    final target = settings.targetFrameSeconds;
    if (settling && mean > target * _overrun) {
      // Not evidence either way, so a step up on trial stays on trial.
      _fastStreak = 0;
      _farStreak = 0;
      return false;
    }
    final reason = _decide(mean, target, giLimit);
    if (reason == null) return false;
    _lastDecision = RenderQualityDecision(
      reason,
      meanFrameSeconds: mean,
      targetFrameSeconds: target,
    );
    return true;
  }

  // Takes at most one decision for a window, or returns null.
  RenderQualityDecisionReason? _decide(
    double mean,
    double target,
    int giLimit,
  ) {
    if (_sinceStepUp >= 0 && ++_sinceStepUp > probeWindows) {
      // The last step up held, so the headroom was real.
      _sinceStepUp = -1;
      _backoff = cooldownWindows;
    }
    if (mean > target * _overrun) return _degrade(mean / target, giLimit);
    _farStreak = 0;
    if (_cooldown > 0) {
      _cooldown--;
      return null;
    }
    // A UI-thread period cannot drop below the display refresh, so keeping
    // the budget is the only sign of headroom; a step up is a probe.
    if (mean > target * 1.05) {
      _fastStreak = 0;
      return null;
    }
    return _recover();
  }

  RenderQualityDecisionReason? _degrade(double overrun, int giLimit) {
    _fastStreak = 0;
    final failedProbe = _sinceStepUp >= 0;
    if (failedProbe) {
      // A step up that overran at once found no headroom; probe less often.
      _backoff = math.min(_backoff * 2, maxCooldownWindows);
      _sinceStepUp = -1;
    }
    // A display turns a small miss into a doubled period, which reads as far
    // over. One such window takes a single step, and a second in a row is a
    // device that is truly that slow. A failed step up is undone, so it says
    // nothing about the settings that follow.
    _farStreak = !failedProbe && overrun > farOverrun ? _farStreak + 1 : 0;
    _cooldown = _backoff;
    // The settings before a failed step up fit, so go back to them.
    if (failedProbe && _lastStepUp == _StepUp.tier) {
      _tierOffset--;
      return RenderQualityDecisionReason.demotedTier;
    }
    if (failedProbe && _lastStepUp == _StepUp.scale) {
      _scale = _scaleBeforeStepUp;
      return RenderQualityDecisionReason.overrun;
    }
    // On the GPUs that overrun, the field costs more than a scale step
    // saves, and cheapening it keeps the output size.
    if (_giSteps < giLimit) {
      _giSteps++;
      return RenderQualityDecisionReason.overrun;
    }
    // Fill cost goes with the square of the scale, so the root of the
    // overrun is the step that would absorb it. While it stays far over, the
    // tier steps in the same window so a weak device settles in a few.
    final canDemote = _canDemote;
    final far = canDemote && _farStreak >= farWindows;
    final floor = canDemote && !far && _tierOffset >= 0
        ? _clampScale(settings.tierStepRenderScale)
        : settings.minRenderScale;
    final scaleDown = math.sqrt(1 / overrun).clamp(0.6, 0.95);
    final scaled = scale > floor;
    if (scaled) _scale = math.max(floor, scale * scaleDown);
    if (far || (canDemote && !scaled)) {
      _tierOffset--;
      return RenderQualityDecisionReason.demotedTier;
    }
    return scaled ? RenderQualityDecisionReason.overrun : null;
  }

  RenderQualityDecisionReason? _recover() {
    if (scale < settings.maxRenderScale) {
      _scaleBeforeStepUp = scale;
      _scale = _clampScale(scale * _stepUp);
      _stepped(_StepUp.scale);
      return RenderQualityDecisionReason.recovered;
    }
    if (_tierOffset >= 0 && _giSteps == 0 && !_canPromote) return null;
    if (++_fastStreak < tierRecoveryWindows) return null;
    _fastStreak = 0;
    // Tiers the controller took come back first, then global illumination,
    // then tiers above the start.
    if (_tierOffset >= 0 && _giSteps > 0) {
      _giSteps--;
      _stepped(_StepUp.globalIllumination);
      return RenderQualityDecisionReason.recovered;
    }
    _tierOffset++;
    _stepped(_StepUp.tier);
    return RenderQualityDecisionReason.promoted;
  }

  void _stepped(_StepUp what) {
    _lastStepUp = what;
    _sinceStepUp = 0;
  }
}

enum _StepUp { scale, tier, globalIllumination }
