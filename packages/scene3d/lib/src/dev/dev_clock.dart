import 'package:scene_core/src/base/foundation.dart';

/// Pauses, scales and single-steps the time a scene ticks with. Debug builds
/// only.
///
/// A scene asks [takeFrameDelta] for each implicit tick's delta, so
/// animation, physics, particles and tick listeners all follow. An explicit
/// `Scene.update` is not routed through it.
@internal
final class SceneDevClock {
  /// Whether ticks advance by zero. A pending step still advances.
  bool paused = false;

  /// The multiplier on wall time while running.
  double get scale => _scale;
  double _scale = 1.0;
  set scale(double value) {
    if (!(value > 0) || !value.isFinite) {
      throw ArgumentError.value(value, 'scale', 'Must be positive and finite');
    }
    _scale = value;
  }

  int _pendingSteps = 0;
  double _stepDelta = 1 / 60;

  /// Frames still to advance by the fixed step delta.
  int get pendingSteps => _pendingSteps;

  /// Whether wall time passes through unchanged.
  bool get isIdle => !paused && _scale == 1.0 && _pendingSteps == 0;

  /// Queues [frames] ticks of exactly [delta] seconds each.
  void queueSteps(int frames, double delta) {
    if (frames < 1) {
      throw ArgumentError.value(frames, 'frames', 'Must be at least 1');
    }
    if (!(delta >= 0) || !delta.isFinite) {
      throw ArgumentError.value(delta, 'delta', 'Must be finite and >= 0');
    }
    _pendingSteps += frames;
    _stepDelta = delta;
  }

  /// Drops the steps not yet taken.
  void cancelSteps() => _pendingSteps = 0;

  /// The delta this frame's tick advances by, given [wallDelta] seconds of
  /// wall time. Takes one pending step.
  double takeFrameDelta(double wallDelta) {
    final double delta;
    if (_pendingSteps > 0) {
      _pendingSteps--;
      delta = _stepDelta;
    } else {
      delta = _running(wallDelta);
    }
    _lagSeconds += wallDelta - delta;
    return delta;
  }

  /// How far the time this clock has handed out trails wall time, in
  /// seconds. Negative when it has run ahead. Zero while it has only ever
  /// passed wall time through.
  double get lagSeconds => _lagSeconds;
  double _lagSeconds = 0.0;

  /// What [takeFrameDelta] would return, without taking a step. For code
  /// that runs ahead of the scene tick in the same frame.
  double peekFrameDelta(double wallDelta) =>
      _pendingSteps > 0 ? _stepDelta : _running(wallDelta);

  double _running(double wallDelta) {
    if (paused) return 0.0;
    if (_scale == 1.0) return wallDelta;
    return wallDelta * _scale;
  }
}
