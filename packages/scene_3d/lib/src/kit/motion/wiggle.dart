import 'package:scene_3d/src/noise/fast_noise_lite.dart';

/// Smooth random drift around zero, for idle motion that never repeats.
///
/// The same [seed] always drifts the same way. Give each axis or object its
/// own seed to keep them out of step.
///
/// ```dart
/// final sway = Wiggle(seed: 3, frequency: 0.6, amplitude: 0.05);
/// lantern.rotation = Quaternion.axisAngle(forward, sway.update(deltaSeconds));
/// ```
/// {@category Gameplay kit}
final class Wiggle {
  /// Creates a drift within [amplitude] of zero.
  Wiggle({this.seed = 0, this.frequency = 1, this.amplitude = 1})
    : _noise = FastNoiseLite(seed: seed)
        ..noiseType = NoiseType.value
        ..frequency = 1;

  /// Picks which drift this is.
  final int seed;

  /// Changes of direction per second, roughly. Changing it never jumps.
  double frequency;

  /// The farthest the value strays from zero.
  double amplitude;

  final FastNoiseLite _noise;
  double _phase = 0;

  /// The current value.
  double get value => _noise.getNoise2(_phase, 0) * amplitude;

  /// Advances by [dt] seconds and returns the new [value].
  double update(double dt) {
    if (dt > 0) _phase += dt * frequency;
    return value;
  }
}
