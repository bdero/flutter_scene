import 'dart:math' as math;

/// Small random changes of pitch and volume, so a sound played again and
/// again (footsteps, impacts) does not sound mechanical.
///
/// Used by `ClipAudioSource` (its `pitchVariation` and `volumeVariation`)
/// and by `SoundManager`.
/// {@category Audio}
abstract final class AudioVariation {
  /// A play rate around `1.0`, at most [amount] above or below it: `0.05`
  /// gives a rate from 0.95 to 1.05. Zero gives `1.0`.
  static double pitch(math.Random random, double amount) {
    if (amount <= 0) return 1.0;
    return (1.0 + (random.nextDouble() * 2.0 - 1.0) * amount).clamp(0.5, 2.0);
  }

  /// A gain from `1.0` down to `1.0 - amount`: `0.2` gives a gain from 0.8
  /// to 1.0. A sound is only made quieter, so it never clips. Zero gives
  /// `1.0`.
  static double volume(math.Random random, double amount) {
    if (amount <= 0) return 1.0;
    return 1.0 - random.nextDouble() * amount.clamp(0.0, 1.0);
  }
}
