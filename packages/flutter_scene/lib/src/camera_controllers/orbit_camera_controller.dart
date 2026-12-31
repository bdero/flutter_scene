import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, Listenable;
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/camera.dart';
import 'package:flutter_scene/src/camera_controllers/camera_controller.dart';
import 'package:scene3d/src/components/camera_component.dart';
import 'package:scene3d/src/node.dart';

/// Orbits the camera around a fixed [target] point: drag rotates, scroll or
/// pinch dollies in and out, and a two-finger or secondary drag pans the
/// target across the view.
///
/// The camera rides a turntable, an [azimuth] around world up and a [polar]
/// elevation clamped just short of straight up/down, so the horizon stays
/// level and the view never flips over the poles. Distance-scaled dolly keeps
/// the zoom feeling constant whether the camera is close or far.
///
/// With an [OrthographicProjection], where moving the eye does not change the
/// image size, dolly scales the projection's [OrthographicProjection.zoom]
/// by the same ratio instead, so zoom set in code or an inspector is kept and
/// scaled from. The eye holds the distance it had when the controller started
/// driving that projection, so the clip planes stay where they were
/// authored.
///
/// Attach it to a node that also carries a [CameraComponent]. Drive it with a
/// [CameraControls] widget, or call [orbitBy] / [dollyBy] / [panBy] directly.
///
/// The eased pose is readable ([azimuth], [polar], [distance], [target]) and
/// so is where it is heading ([azimuthGoal] and the rest). [moveTo] eases to
/// a saved pose and [jumpTo] snaps to one. [changes] fires on every change,
/// and the controller keeps an on-demand view ticking until it has settled.
/// {@category Scene graph}
class OrbitCameraController extends CameraController {
  /// Creates an orbit controller framing [target] from [distance] at the given
  /// [azimuth] and [polar] angles (radians).
  ///
  /// [azimuth] 0 puts the eye on the target's `+Z` side, facing the front of a
  /// glTF model, and grows by the right-hand rule about `+Y` (toward `+X`
  /// first), so `pi` looks at the model from behind. [polar] 0 is level with
  /// the target; positive raises the eye.
  OrbitCameraController({
    Vector3? target,
    double distance = 6.0,
    double azimuth = 0.0,
    double polar = 0.3,
    this.minDistance = 0.1,
    this.maxDistance = double.infinity,
    this.minPolar = -_polarLimit,
    this.maxPolar = _polarLimit,
    this.minAzimuth,
    this.maxAzimuth,
    this.rotateSpeed = math.pi,
    this.dollySpeed = 0.15,
    this.panSpeed = 1.0,
    this.scrollSensitivity = 1 / 120,
    this.orbitEnabled = true,
    this.zoomEnabled = true,
    this.panEnabled = true,
    this.keyboardEnabled = false,
    this.keyOrbitStep = math.pi / 16,
    bool autoRotate = false,
    this.autoRotateSpeed = 2 * math.pi / 12,
    this.autoRotateDelay = const Duration(seconds: 3),
    super.smoothing,
  }) : _target = (target ?? Vector3.zero()).clone(),
       _targetGoal = (target ?? Vector3.zero()).clone(),
       _distance = distance,
       _distanceGoal = distance,
       _azimuth = azimuth,
       _azimuthGoal = azimuth,
       _polar = polar.clamp(minPolar, maxPolar),
       _polarGoal = polar.clamp(minPolar, maxPolar),
       _autoRotate = autoRotate,
       _idleSince = clock.now() {
    _azimuth = _azimuthGoal = _clampAzimuth(azimuth);
  }

  static const double _polarLimit = math.pi / 2 - 0.02;

  // Offsets below these count as arrived, so the exponential ease ends.
  static const double _angleEpsilon = 1e-4;
  static const double _distanceEpsilon = 1e-4;

  // Seconds auto-rotation takes to reach its speed.
  static const double _autoRotateRamp = 0.6;

  /// Closest and farthest the camera may dolly. [minDistance] must be > 0.
  double minDistance;
  double maxDistance;

  /// Elevation clamp (radians), kept just inside +-pi/2 so the view never
  /// flips over the poles.
  double minPolar;
  double maxPolar;

  /// Azimuth clamp (radians). Null on either side leaves that side free, and
  /// both null (the default) lets the orbit turn all the way around.
  double? minAzimuth;
  double? maxAzimuth;

  /// Whether a drag orbits. Off ignores drag and arrow key input, not
  /// [orbitBy].
  bool orbitEnabled;

  /// Whether scroll, pinch and the zoom keys dolly. Off ignores that input,
  /// not [dollyBy].
  bool zoomEnabled;

  /// Whether a two-finger or secondary drag pans. Off ignores that input, not
  /// [panBy].
  bool panEnabled;

  /// Whether keys drive the orbit. The arrow keys turn it by [keyOrbitStep]
  /// and plus and minus dolly one step. Off (the default) leaves every key
  /// to the rest of the app.
  bool keyboardEnabled;

  /// Radians one arrow key press turns the orbit.
  double keyOrbitStep;

  /// Radians per second the orbit turns about world up while [autoRotate] is
  /// on and the user is idle. Negative turns the other way. Between
  /// [minAzimuth] and [maxAzimuth] the turn reverses at each limit.
  double autoRotateSpeed;

  /// How long the user must be idle before [autoRotate] turns the orbit.
  Duration autoRotateDelay;

  /// Radians of orbit per view-height of drag.
  double rotateSpeed;

  /// Proportional dolly rate; the distance changes by `exp(-amount*dollySpeed)`
  /// so a step feels the same near or far.
  double dollySpeed;

  /// Pan distance as a multiple of the drag fraction times the orbit distance.
  double panSpeed;

  /// Dolly steps per unit of scroll delta.
  double scrollSensitivity;

  Vector3 _target;
  Vector3 _targetGoal;
  double _distance;
  double _distanceGoal;
  // The orthographic projection this controller drives, the eye distance it
  // holds for it, and the distance its zoom was last scaled at. Null for
  // perspective; replaced when a new projection is assigned.
  ({OrthographicProjection projection, double eyeDistance, double zoomedAt})?
  _orthographic;

  double _azimuth;
  double _azimuthGoal;
  double _polar;
  double _polarGoal;

  final _OrbitChanges _changes = _OrbitChanges();

  // The pose last written to the node, and the transform it produced.
  ({Node node, Vector3 eye, Vector3 target, Matrix4 transform})? _written;

  // The settle time of a [moveTo] in flight, in place of [smoothing].
  double? _moveSmoothing;
  // Whether a [moveTo] is still easing. User input cancels it.
  bool _moving = false;

  bool _autoRotate;
  bool _interacting = false;
  // When the user last gave input, a move last landed, or auto-rotation was
  // last switched on. The controller's creation at first.
  DateTime _idleSince;
  double _autoRotateRate = 0.0;
  double _autoRotateDirection = 1.0;

  /// Notifies when the pose or where it is heading changes, from input, from
  /// the methods here, and from each frame that eases the camera. An
  /// on-demand view listens to request a frame.
  Listenable get changes => _changes;

  /// The point the camera orbits (its eased, current value). Assigning it
  /// moves there at once.
  Vector3 get target => _target.clone();
  set target(Vector3 value) {
    _target = value.clone();
    _targetGoal = value.clone();
    _changes.notify();
  }

  /// The point [target] eases toward.
  Vector3 get targetGoal => _targetGoal.clone();
  set targetGoal(Vector3 value) {
    _targetGoal = value.clone();
    _changes.notify();
  }

  /// Distance from [target] to the camera.
  double get distance => _distance;

  /// The distance [distance] eases toward, kept inside the distance limits.
  double get distanceGoal => _distanceGoal;
  set distanceGoal(double value) {
    _distanceGoal = value.clamp(minDistance, maxDistance);
    _changes.notify();
  }

  /// The eased angle around world up, radians.
  double get azimuth => _azimuth;

  /// The angle [azimuth] eases toward, kept inside the azimuth limits.
  double get azimuthGoal => _azimuthGoal;
  set azimuthGoal(double value) {
    _azimuthGoal = _clampAzimuth(value);
    _changes.notify();
  }

  /// The eased elevation, radians.
  double get polar => _polar;

  /// The elevation [polar] eases toward, kept inside the polar limits.
  double get polarGoal => _polarGoal;
  set polarGoal(double value) {
    _polarGoal = value.clamp(minPolar, maxPolar);
    _changes.notify();
  }

  /// Whether the eased pose has reached where it is heading.
  bool get isSettled =>
      (_azimuthGoal - _azimuth).abs() <= _angleEpsilon &&
      (_polarGoal - _polar).abs() <= _angleEpsilon &&
      (_distanceGoal - _distance).abs() <=
          _distanceEpsilon * _distanceGoal.abs() &&
      (_targetGoal - _target).length <= _distanceEpsilon * _distanceGoal.abs();

  /// Whether the orbit turns on its own once the user has been idle for
  /// [autoRotateDelay]. Any input stops the turn at once. Switching it on
  /// starts the delay.
  bool get autoRotate => _autoRotate;
  set autoRotate(bool value) {
    if (value == _autoRotate) return;
    _autoRotate = value;
    _idleSince = clock.now();
    _autoRotateRate = 0.0;
    _changes.notify();
  }

  /// Whether [autoRotate] is turning the orbit now.
  bool get isAutoRotating =>
      _autoRotateArmed && clock.now().difference(_idleSince) >= autoRotateDelay;

  /// How long until [autoRotate] starts turning the orbit, or null when it
  /// already is or will not. A view that sleeps between frames wakes itself
  /// after this long.
  Duration? get autoRotateResumesIn {
    if (!_autoRotateArmed) return null;
    final remaining = autoRotateDelay - clock.now().difference(_idleSince);
    return remaining > Duration.zero ? remaining : null;
  }

  bool get _autoRotateArmed =>
      _autoRotate && autoRotateSpeed != 0.0 && !_interacting && !_moving;

  /// True while the camera is easing or auto-rotating, so an on-demand view
  /// keeps drawing until the motion ends.
  @override
  bool get requiresContinuousTick => enabled && (!isSettled || isAutoRotating);

  /// Eases to the given pose, leaving what is omitted where it is heading.
  ///
  /// [azimuth] turns the short way around unless an azimuth limit is set.
  /// [duration] is the settle time of this move, in place of [smoothing].
  /// User input cancels the move where it is.
  void moveTo({
    double? azimuth,
    double? polar,
    double? distance,
    Vector3? target,
    Duration? duration,
  }) {
    if (azimuth != null) {
      _azimuthGoal = _clampAzimuth(
        _hasAzimuthLimits ? azimuth : _azimuth + _wrapAngle(azimuth - _azimuth),
      );
    }
    if (polar != null) _polarGoal = polar.clamp(minPolar, maxPolar);
    if (distance != null) {
      _distanceGoal = distance.clamp(minDistance, maxDistance);
    }
    if (target != null) _targetGoal = target.clone();
    _moveSmoothing = duration == null ? null : duration.inMicroseconds / 1e6;
    _moving = true;
    _changes.notify();
  }

  /// Snaps to the given pose with no easing, leaving what is omitted as it
  /// is.
  void jumpTo({
    double? azimuth,
    double? polar,
    double? distance,
    Vector3? target,
  }) {
    if (azimuth != null) _azimuth = _azimuthGoal = _clampAzimuth(azimuth);
    if (polar != null) _polar = _polarGoal = polar.clamp(minPolar, maxPolar);
    if (distance != null) {
      _distance = _distanceGoal = distance.clamp(minDistance, maxDistance);
    }
    if (target != null) {
      _target = target.clone();
      _targetGoal = target.clone();
    }
    _endMove();
    _changes.notify();
  }

  /// Rotates the orbit by [deltaAzimuth] (around world up) and [deltaPolar]
  /// (elevation), radians. Polar is clamped to [[minPolar], [maxPolar]] and
  /// azimuth to [[minAzimuth], [maxAzimuth]].
  void orbitBy(double deltaAzimuth, double deltaPolar) {
    _azimuthGoal = _clampAzimuth(_azimuthGoal + deltaAzimuth);
    _polarGoal = (_polarGoal + deltaPolar).clamp(minPolar, maxPolar);
    _changes.notify();
  }

  /// Dollies toward ([amount] > 0) or away from ([amount] < 0) the target,
  /// proportional to the current distance and clamped to the distance limits.
  void dollyBy(double amount) {
    _distanceGoal = (_distanceGoal * math.exp(-amount * dollySpeed)).clamp(
      minDistance,
      maxDistance,
    );
    _changes.notify();
  }

  /// Pans the target across the view by [fraction] of the viewport (its
  /// components in `[-1, 1]`), scaled by distance so the world tracks the drag.
  void panBy(Offset fraction) {
    final forward = (_targetGoal - _eyeFor(_targetGoal, _distance))
        .normalized();
    final right = forward.cross(Vector3(0.0, 1.0, 0.0))..normalize();
    final up = right.cross(forward)..normalize();
    final shift =
        (right * -fraction.dx + up * fraction.dy) * (_distance * panSpeed);
    _targetGoal += shift;
    _changes.notify();
  }

  /// Frames [bounds] by centering the target and dollying to twice its
  /// bounding sphere's radius times [margin], whatever the lens. [frameToFit]
  /// fits the view exactly.
  void frame(Aabb3 bounds, {double margin = 1.5}) {
    _targetGoal = bounds.center;
    final radius = math.max((bounds.max - bounds.min).length * 0.5, 1e-4);
    _distanceGoal = (radius * 2 * margin).clamp(minDistance, maxDistance);
    _changes.notify();
  }

  /// The distance from which a sphere of [radius] just fits a perspective
  /// view with vertical field of view [fovRadiansY] and width over height
  /// [aspectRatio], times [margin].
  ///
  /// The narrower of the two fields of view decides, so the sphere fits a
  /// portrait view as well as a landscape one.
  static double fitDistance({
    required double radius,
    required double fovRadiansY,
    required double aspectRatio,
    double margin = 1.0,
  }) {
    final halfVertical = fovRadiansY * 0.5;
    final halfHorizontal = math.atan(math.tan(halfVertical) * aspectRatio);
    return radius / math.sin(math.min(halfVertical, halfHorizontal)) * margin;
  }

  /// Frames [bounds] so its bounding sphere just fits the view, centering the
  /// target and dollying to the [fitDistance] of the node's perspective
  /// projection, with [margin] padding. Returns that distance before the
  /// distance limits clamp it.
  ///
  /// [aspectRatio] defaults to that of [viewportSize]. A controller with no
  /// camera yet fits the default perspective lens.
  // TODO(camera): fit an OrthographicProjection by its visible size and an
  // OffAxisProjection by its frustum edges. Both use the lens-blind rule of
  // [frame] today.
  double frameToFit(Aabb3 bounds, {double? aspectRatio, double margin = 1.05}) {
    final radius = math.max((bounds.max - bounds.min).length * 0.5, 1e-6);
    final projection = isAttached
        ? node.getComponent<CameraComponent>()?.projection
        : null;
    final double fit;
    if (projection == null || projection is PerspectiveProjection) {
      final lens = projection ?? PerspectiveProjection();
      fit = fitDistance(
        radius: radius,
        fovRadiansY: (lens as PerspectiveProjection).fovRadiansY,
        aspectRatio:
            aspectRatio ??
            (viewportSize.height > 0.0
                ? viewportSize.width / viewportSize.height
                : 1.0),
        margin: margin,
      );
    } else {
      fit = radius * 2 * margin;
    }
    _targetGoal = bounds.center;
    _distanceGoal = fit.clamp(minDistance, maxDistance);
    _changes.notify();
    return fit;
  }

  @override
  void handleInteractionStart() {
    _interacting = true;
    // A touch takes over from a move in flight, which stops where it is.
    if (_moving) {
      _azimuthGoal = _azimuth;
      _polarGoal = _polar;
      _distanceGoal = _distance;
      _targetGoal = _target.clone();
    }
    _noteInput();
    _changes.notify();
  }

  @override
  void handleInteractionEnd() {
    _interacting = false;
    _idleSince = clock.now();
    _changes.notify();
  }

  @override
  void handleDragUpdate(Offset delta) {
    if (!orbitEnabled) return;
    _noteInput();
    final k = rotateSpeed / viewportSize.height;
    orbitBy(-delta.dx * k, -delta.dy * k);
  }

  @override
  void handleSecondaryDragUpdate(Offset delta) {
    if (!panEnabled) return;
    _noteInput();
    panBy(
      Offset(delta.dx / viewportSize.height, delta.dy / viewportSize.height),
    );
  }

  @override
  void handleScaleUpdate(double scaleFactor, Offset focalDelta) {
    if (zoomEnabled && scaleFactor != 1.0) {
      _noteInput();
      dollyBy(scaleFactor - 1.0);
    }
    if (panEnabled && focalDelta != Offset.zero) {
      _noteInput();
      panBy(
        Offset(
          focalDelta.dx / viewportSize.height,
          focalDelta.dy / viewportSize.height,
        ),
      );
    }
  }

  @override
  void handleScroll(double scrollDelta) {
    if (!zoomEnabled) return;
    _noteInput();
    dollyBy(-scrollDelta * scrollSensitivity);
  }

  @override
  bool handleKeyEvent(KeyEvent event) {
    if (!keyboardEnabled) return false;
    final key = event.logicalKey;
    final orbit = switch (key) {
      LogicalKeyboardKey.arrowLeft => (-keyOrbitStep, 0.0),
      LogicalKeyboardKey.arrowRight => (keyOrbitStep, 0.0),
      LogicalKeyboardKey.arrowUp => (0.0, keyOrbitStep),
      LogicalKeyboardKey.arrowDown => (0.0, -keyOrbitStep),
      _ => null,
    };
    final dolly = switch (key) {
      LogicalKeyboardKey.add ||
      LogicalKeyboardKey.equal ||
      LogicalKeyboardKey.numpadAdd => 1.0,
      LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract => -1.0,
      _ => null,
    };
    if (orbit == null && dolly == null) return false;
    if (orbit != null && !orbitEnabled) return false;
    if (dolly != null && !zoomEnabled) return false;
    // Consumes the key up too, so nothing else acts on half a press.
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return true;
    _noteInput();
    if (orbit != null) orbitBy(orbit.$1, orbit.$2);
    if (dolly != null) dollyBy(dolly);
    return true;
  }

  // User input restarts the idle delay and takes over from [moveTo].
  void _noteInput() {
    if (_autoRotate) _idleSince = clock.now();
    _autoRotateRate = 0.0;
    _endMove();
  }

  void _endMove() {
    _moving = false;
    _moveSmoothing = null;
  }

  bool get _hasAzimuthLimits => minAzimuth != null || maxAzimuth != null;

  double _clampAzimuth(double value) {
    if (!_hasAzimuthLimits) return value;
    return value.clamp(
      minAzimuth ?? double.negativeInfinity,
      maxAzimuth ?? double.infinity,
    );
  }

  // [angle] wrapped into [-pi, pi).
  static double _wrapAngle(double angle) =>
      angle - 2 * math.pi * ((angle + math.pi) / (2 * math.pi)).floorToDouble();

  void _autoRotateBy(double deltaSeconds) {
    if (!isAutoRotating) {
      _autoRotateRate = 0.0;
      return;
    }
    _autoRotateRate +=
        (autoRotateSpeed - _autoRotateRate) *
        settleResponse(_autoRotateRamp, deltaSeconds);
    var step = _autoRotateRate * _autoRotateDirection * deltaSeconds;
    final next = _azimuthGoal + step;
    final clamped = _clampAzimuth(next);
    if (clamped != next) {
      _autoRotateDirection = -_autoRotateDirection;
      step = clamped - _azimuthGoal;
    }
    // Both move, so the turn holds its speed with no easing lag.
    _azimuthGoal += step;
    _azimuth += step;
  }

  @override
  void update(double deltaSeconds) {
    final dt = clampDeltaSeconds(deltaSeconds);
    final azimuthBefore = _azimuth;
    final polarBefore = _polar;
    final distanceBefore = _distance;
    final targetBefore = _target.clone();
    _autoRotateBy(dt);
    final r = settleResponse(_moveSmoothing ?? smoothing, dt);
    _azimuth += (_azimuthGoal - _azimuth) * r;
    _polar += (_polarGoal - _polar) * r;
    _distance += (_distanceGoal - _distance) * r;
    _target += (_targetGoal - _target) * r;
    var arrived = false;
    if (isSettled) {
      _azimuth = _azimuthGoal;
      _polar = _polarGoal;
      _distance = _distanceGoal;
      _target.setFrom(_targetGoal);
      if (_moving) {
        _endMove();
        _idleSince = clock.now();
        arrived = true;
      }
    }
    // A free turn stays near zero so hours of rotation keep their precision.
    if (!_hasAzimuthLimits && _azimuth.abs() > 4 * math.pi) {
      final turns = (_azimuth / (2 * math.pi)).truncateToDouble() * 2 * math.pi;
      _azimuth -= turns;
      _azimuthGoal -= turns;
    }
    final moved =
        _azimuth != azimuthBefore ||
        _polar != polarBefore ||
        _distance != distanceBefore ||
        _target != targetBefore;
    var eyeDistance = _distance;
    final projection = node.getComponent<CameraComponent>()?.projection;
    if (projection is OrthographicProjection) {
      var state = _orthographic;
      if (state == null || !identical(state.projection, projection)) {
        state = (
          projection: projection,
          eyeDistance: _distance,
          zoomedAt: _distance,
        );
      } else if (_distance != state.zoomedAt) {
        // Scale by this frame's dolly only, so zoom set elsewhere survives.
        projection.zoom *= state.zoomedAt / _distance;
        state = (
          projection: projection,
          eyeDistance: state.eyeDistance,
          zoomedAt: _distance,
        );
      }
      _orthographic = state;
      eyeDistance = state.eyeDistance;
    } else {
      _orthographic = null;
    }
    final eye = _eyeFor(_target, eyeDistance);
    final written = _written;
    // A settled camera leaves its node alone unless something else moved it,
    // so it raises no scene change and an on-demand view can sleep.
    if (written == null ||
        !identical(written.node, node) ||
        written.eye != eye ||
        written.target != _target ||
        written.transform != node.globalTransform) {
      node.lookAtFrom(eye, _target);
      _written = (
        node: node,
        eye: eye,
        target: _target.clone(),
        transform: node.globalTransform.clone(),
      );
    }
    if (moved || arrived) _changes.notify();
  }

  // The camera eye for a given pivot, from the current azimuth/polar and
  // [distance].
  Vector3 _eyeFor(Vector3 pivot, double distance) {
    final horizontal = math.cos(_polar) * distance;
    return pivot +
        Vector3(math.sin(_azimuth), 0.0, math.cos(_azimuth)) * horizontal +
        Vector3(0.0, math.sin(_polar) * distance, 0.0);
  }
}

class _OrbitChanges extends ChangeNotifier {
  void notify() => notifyListeners();
}
