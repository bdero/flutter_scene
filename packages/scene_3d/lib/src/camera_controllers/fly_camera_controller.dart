import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/camera_controllers/camera_controller.dart';
import 'package:scene_3d/src/input/key_usage.dart';

/// A free-look flying camera: drag to look, WASD to move on the look plane
/// (strafing ignores pitch so looking down does not drift into the floor),
/// Q/E to move down/up, and shift to boost speed.
///
/// Yaw and a pitch clamped short of vertical drive the view, with roll pinned
/// level, so it never rolls or flips over the poles. Set [moveVertical] false
/// for a grounded first-person camera: Q/E are ignored and forward/back stays
/// horizontal.
///
/// Attach it to a node that also carries a [CameraComponent]. A view forwards
/// its input here, or call [look] and [setMoveInput] directly.
/// {@category Scene graph}
class FlyCameraController extends CameraController {
  /// Creates a fly controller starting at [position] with the given [yaw] and
  /// [pitch] (radians).
  FlyCameraController({
    Vector3? position,
    double yaw = 0.0,
    double pitch = 0.0,
    this.speed = 5.0,
    this.boostMultiplier = 4.0,
    this.lookSensitivity = 0.005,
    this.movementSmoothing = 0.0,
    this.moveVertical = true,
    this.pitchLimit = _defaultPitchLimit,
    super.smoothing = 0.0,
  }) : _position = (position ?? Vector3(0.0, 2.0, 5.0)).clone(),
       _yaw = yaw,
       _yawGoal = yaw,
       _pitch = pitch.clamp(-_defaultPitchLimit, _defaultPitchLimit),
       _pitchGoal = pitch.clamp(-_defaultPitchLimit, _defaultPitchLimit);

  static const double _defaultPitchLimit = 1.5; // ~86 degrees

  /// The movement keys this controller consumes, as [KeyUsage]s. They are
  /// physical positions, so the cluster stays in place on every layout.
  static const Set<int> moveKeys = {
    KeyUsage.keyW,
    KeyUsage.keyA,
    KeyUsage.keyS,
    KeyUsage.keyD,
    KeyUsage.keyQ,
    KeyUsage.keyE,
    KeyUsage.shiftLeft,
    KeyUsage.shiftRight,
  };

  /// Movement speed, world units per second.
  double speed;

  /// Speed multiplier while shift is held.
  double boostMultiplier;

  /// Radians of look per logical pixel of drag.
  double lookSensitivity;

  /// Settle time in seconds for the velocity easing (0 moves instantly).
  double movementSmoothing;

  /// Whether Q/E move vertically and forward/back follows pitch. When false the
  /// camera is grounded (first-person): Q/E ignored, forward/back stays level.
  bool moveVertical;

  /// Maximum pitch magnitude (radians), kept short of vertical.
  double pitchLimit;

  Vector3 _position;
  double _yaw;
  double _yawGoal;
  double _pitch;
  double _pitchGoal;
  final Set<int> _heldKeys = {};
  final Vector3 _velocity = Vector3.zero();

  // Held until changed, and summed with the held keys so either can drive the
  // camera without cancelling the other.
  final Vector2 _moveInput = Vector2.zero();
  double _elevateInput = 0.0;
  bool _boostInput = false;

  /// World-space eye position.
  Vector3 get position => _position.clone();
  set position(Vector3 value) => _position = value.clone();

  /// The unit look direction. At yaw 0, pitch 0 this is `(0, 0, -1)`.
  Vector3 get forward {
    final cp = math.cos(_pitch);
    return Vector3(
      -math.sin(_yaw) * cp,
      math.sin(_pitch),
      -math.cos(_yaw) * cp,
    );
  }

  /// Unit horizontal direction to the camera's right.
  Vector3 get right => Vector3(math.cos(_yaw), 0.0, -math.sin(_yaw));

  /// Sets movement intent from an input system, a gamepad, or touch controls.
  ///
  /// [move] is `-1..1` per axis with +X right and +Y forward, matching
  /// `ThirdPersonControllerComponent.setMoveInput`. [elevate] is `-1..1` with
  /// +1 up and is ignored when [moveVertical] is false. [boost] applies
  /// [boostMultiplier].
  ///
  /// The intent holds until changed and adds to the built-in key handling.
  /// A partial push moves at partial speed; the combined direction is only
  /// shortened when it exceeds unit length.
  void setMoveInput(Vector2 move, {double elevate = 0.0, bool boost = false}) {
    _moveInput.setFrom(move);
    _elevateInput = elevate;
    _boostInput = boost;
  }

  /// Rotates the view by a drag delta (logical pixels). Horizontal drags turn,
  /// vertical drags pitch (clamped short of vertical).
  void look(Vector2 delta) {
    _yawGoal -= delta.x * lookSensitivity;
    _pitchGoal = (_pitchGoal - delta.y * lookSensitivity).clamp(
      -pitchLimit,
      pitchLimit,
    );
  }

  @override
  void handleDragUpdate(Vector2 delta) => look(delta);

  @override
  bool handleKeyEvent(int usage, {required bool isDown}) {
    if (!moveKeys.contains(usage)) return false;
    if (isDown) {
      _heldKeys.add(usage);
    } else {
      _heldKeys.remove(usage);
    }
    return true;
  }

  @override
  void releaseInput() {
    _heldKeys.clear();
    _moveInput.setZero();
    _elevateInput = 0.0;
    _boostInput = false;
    _velocity.setZero();
  }

  @override
  bool get requiresContinuousTick =>
      _heldKeys.isNotEmpty ||
      _moveInput.length2 > 0 ||
      _elevateInput != 0 ||
      _velocity.length2 > 1e-8 ||
      isSettling(_yaw, _yawGoal) ||
      isSettling(_pitch, _pitchGoal);

  @override
  void update(double deltaSeconds) {
    final dt = clampDeltaSeconds(deltaSeconds);
    final lookR = smoothingResponse(dt);
    _yaw += (_yawGoal - _yaw) * lookR;
    _pitch += (_pitchGoal - _pitch) * lookR;

    final moveForward = moveVertical
        ? forward
        : (Vector3(forward.x, 0.0, forward.z)..normalize());
    var alongForward = _moveInput.y;
    var alongRight = _moveInput.x;
    var alongUp = moveVertical ? _elevateInput : 0.0;
    if (_heldKeys.contains(KeyUsage.keyW)) alongForward += 1.0;
    if (_heldKeys.contains(KeyUsage.keyS)) alongForward -= 1.0;
    if (_heldKeys.contains(KeyUsage.keyD)) alongRight += 1.0;
    if (_heldKeys.contains(KeyUsage.keyA)) alongRight -= 1.0;
    if (moveVertical) {
      if (_heldKeys.contains(KeyUsage.keyE)) alongUp += 1.0;
      if (_heldKeys.contains(KeyUsage.keyQ)) alongUp -= 1.0;
    }
    final targetVelocity = Vector3.zero()
      ..addScaled(moveForward, alongForward)
      ..addScaled(right, alongRight)
      ..addScaled(Vector3(0.0, 1.0, 0.0), alongUp);
    final boosted =
        _boostInput ||
        _heldKeys.contains(KeyUsage.shiftLeft) ||
        _heldKeys.contains(KeyUsage.shiftRight);
    // Clamp rather than normalize, so an analog push keeps its magnitude while
    // key combinations still top out at full speed.
    final length2 = targetVelocity.length2;
    if (length2 > 1.0) targetVelocity.scale(1.0 / math.sqrt(length2));
    targetVelocity.scale(speed * (boosted ? boostMultiplier : 1.0));
    final moveR = settleResponse(movementSmoothing, dt);
    _velocity.addScaled(targetVelocity - _velocity, moveR);
    if (_velocity.length2 > 1e-12) _position.addScaled(_velocity, dt);

    node.lookAtFrom(_position, _position + forward);
  }
}
