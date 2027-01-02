import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_3d/src/audio/audio_bus.dart';

/// What a backend does with the parameters of an effect on one of its
/// buses. Returned by the backend's `AudioBus.onAttachEffect`.
/// {@category Audio}
abstract interface class AudioEffectBinding {
  /// Sets [parameter] to [value].
  void setParameter(AudioEffectParameter parameter, double value);

  /// Moves [parameter] to [to] over [duration].
  void fadeParameter(
    AudioEffectParameter parameter,
    double to,
    Duration duration,
  );
}

/// One value of an [AudioEffect], such as the cutoff of a low-pass.
///
/// It can be set and faded. A fade runs inside the audio engine, with no
/// per-frame call. Before the effect is added to a bus the value is only
/// kept, and applied when it is added.
/// {@category Audio}
final class AudioEffectParameter {
  AudioEffectParameter._(
    this._effect,
    this.name,
    this._value, {
    required this.min,
    required this.max,
  });

  final AudioEffect _effect;

  /// The effect this parameter belongs to.
  AudioEffect get effect => _effect;

  /// The name of the parameter within its effect, such as `cutoff`.
  final String name;

  /// The smallest value. A value below it is raised to it.
  final double min;

  /// The largest value. A value above it is lowered to it.
  final double max;

  double _value;

  /// The current value, or the target of the last [fade].
  double get value => _value;
  set value(double value) {
    _value = value.clamp(min, max);
    _effect._binding?.setParameter(this, _value);
  }

  /// Moves the value to [to] over [duration]: opening a low-pass as the
  /// player surfaces, or bringing a reverb in on entering a cave.
  ///
  /// A backend without effects changes the value at once.
  void fade(double to, Duration duration) {
    _value = to.clamp(min, max);
    _effect._binding?.fadeParameter(this, _value, duration);
  }

  // TODO(audio): add parameter modulation with the property modulation of
  // voices and buses, once a backend-neutral design exists. Until then an
  // oscillating parameter is backend API, such as
  // `SoloudAudioBus.oscillateEffectParameter`.
}

/// An effect on everything that plays through an `AudioBus`: add it with
/// `AudioBus.addEffect`.
///
/// Effects go on buses, not on single sounds: one reverb for the whole
/// effects bus costs the same whatever the number of sounds on it. An effect
/// belongs to one bus at a time.
///
/// The set is closed and small, so that every backend can offer it. A
/// backend's own effects are reached through the backend's bus type.
/// {@category Audio}
sealed class AudioEffect {
  // TODO(audio): add send and return buses (a reverb fed by several buses at
  // once) and a per-voice low-pass for occlusion; both need a backend that
  // can route one voice to two places or filter a single voice on the web.

  AudioEffect({double wet = 1.0}) {
    this.wet = _parameter('wet', wet, min: 0, max: 1);
  }

  /// How much of the output is the processed sound: `1.0` is the effect
  /// alone, `0.0` the untouched sound. Fading it brings the effect in and
  /// out without a click.
  late final AudioEffectParameter wet;

  final List<AudioEffectParameter> _parameters = [];

  /// Every parameter of this effect, [wet] first.
  List<AudioEffectParameter> get parameters => List.unmodifiable(_parameters);

  AudioEffectParameter _parameter(
    String name,
    double value, {
    required double min,
    required double max,
  }) {
    final parameter = AudioEffectParameter._(
      this,
      name,
      value.clamp(min, max),
      min: min,
      max: max,
    );
    _parameters.add(parameter);
    return parameter;
  }

  AudioBus? _bus;
  AudioEffectBinding? _binding;

  /// The bus this effect is on, or null.
  AudioBus? get bus => _bus;

  /// Called by `AudioBus.addEffect`.
  @internal
  void attach(AudioBus bus, AudioEffectBinding? binding) {
    _bus = bus;
    _binding = binding;
  }

  /// Called by `AudioBus.removeEffect`.
  @internal
  void detach() {
    _bus = null;
    _binding = null;
  }
}

/// Removes the high frequencies above [cutoff]: a muffled sound, for a pause
/// menu, under water or behind a wall.
/// {@category Audio}
final class LowPassEffect extends AudioEffect {
  LowPassEffect({double cutoff = 1000, double resonance = 2, super.wet}) {
    this.cutoff = _parameter('cutoff', cutoff, min: 10, max: 20000);
    this.resonance = _parameter('resonance', resonance, min: 0.1, max: 20);
  }

  /// The frequency, in Hz, above which the sound is cut. A backend may top
  /// out lower; fading [wet] to zero opens the filter fully on any of them.
  late final AudioEffectParameter cutoff;

  /// How much the frequencies around [cutoff] are emphasized.
  late final AudioEffectParameter resonance;
}

/// Removes the low frequencies below [cutoff]: a thin sound, for a radio or
/// a telephone.
/// {@category Audio}
final class HighPassEffect extends AudioEffect {
  HighPassEffect({double cutoff = 1000, double resonance = 2, super.wet}) {
    this.cutoff = _parameter('cutoff', cutoff, min: 10, max: 20000);
    this.resonance = _parameter('resonance', resonance, min: 0.1, max: 20);
  }

  /// The frequency, in Hz, below which the sound is cut.
  late final AudioEffectParameter cutoff;

  /// How much the frequencies around [cutoff] are emphasized.
  late final AudioEffectParameter resonance;
}

/// The reflections of a room: a hall, a cave, a corridor.
/// {@category Audio}
final class ReverbEffect extends AudioEffect {
  ReverbEffect({double roomSize = 0.5, double damping = 0.5, super.wet}) {
    this.roomSize = _parameter('roomSize', roomSize, min: 0, max: 1);
    this.damping = _parameter('damping', damping, min: 0, max: 1);
  }

  /// The size of the room, from `0.0` to `1.0`: a larger room rings longer.
  late final AudioEffectParameter roomSize;

  /// How fast the high frequencies die in the reflections, from `0.0`
  /// (bright, hard walls) to `1.0` (dull, soft walls).
  late final AudioEffectParameter damping;
}

/// Repeats of the sound, each quieter than the one before.
/// {@category Audio}
final class EchoEffect extends AudioEffect {
  EchoEffect({double delay = 0.3, double decay = 0.7, super.wet}) {
    this.delay = _parameter('delay', delay, min: 0.001, max: 3);
    this.decay = _parameter('decay', decay, min: 0.001, max: 1);
  }

  /// The time between two repeats, in seconds.
  late final AudioEffectParameter delay;

  /// How much of a repeat is left in the next one, from `0.0` to `1.0`.
  late final AudioEffectParameter decay;
}

/// Keeps the level under [ceiling], so that many sounds at once do not
/// clip: the last effect of a master bus.
///
/// A [threshold] below zero also makes everything louder by that much, so
/// pass `threshold: 0` for a limiter that only holds the peaks.
/// {@category Audio}
final class LimiterEffect extends AudioEffect {
  LimiterEffect({double threshold = -3, double ceiling = -1, super.wet}) {
    this.threshold = _parameter('threshold', threshold, min: -60, max: 0);
    this.ceiling = _parameter('ceiling', ceiling, min: -60, max: 0);
  }

  /// How far the sound is driven up into the [ceiling], in dB below zero.
  /// At `-3` everything is 3 dB louder and what would pass the ceiling is
  /// held under it. At `0` the level is left as it is.
  late final AudioEffectParameter threshold;

  /// The level, in dB, the output never exceeds.
  late final AudioEffectParameter ceiling;
}

/// Turns down what is louder than [threshold], which evens out a bus:
/// quiet and loud sounds end up closer.
/// {@category Audio}
final class CompressorEffect extends AudioEffect {
  CompressorEffect({
    double threshold = -6,
    double ratio = 3,
    double makeupGain = 0,
    super.wet,
  }) {
    this.threshold = _parameter('threshold', threshold, min: -80, max: 0);
    this.ratio = _parameter('ratio', ratio, min: 1, max: 10);
    this.makeupGain = _parameter('makeupGain', makeupGain, min: -40, max: 40);
  }

  /// The level, in dB, above which the sound is turned down.
  late final AudioEffectParameter threshold;

  /// By how much: at `3`, a sound 3 dB over the threshold comes out 1 dB
  /// over it.
  late final AudioEffectParameter ratio;

  /// Gain, in dB, applied after the compression, to bring the level back.
  late final AudioEffectParameter makeupGain;
}

/// Three bands of tone control. With every gain at `0` dB the sound is
/// unchanged.
/// {@category Audio}
final class EqEffect extends AudioEffect {
  EqEffect({double low = 0, double mid = 0, double high = 0, super.wet}) {
    this.low = _parameter('low', low, min: -30, max: 30);
    this.mid = _parameter('mid', mid, min: -30, max: 30);
    this.high = _parameter('high', high, min: -30, max: 30);
  }

  /// The gain of the low frequencies, in dB, `0` for no change. A backend
  /// may allow less boost than [AudioEffectParameter.max].
  late final AudioEffectParameter low;

  /// The gain of the middle frequencies, in dB.
  late final AudioEffectParameter mid;

  /// The gain of the high frequencies, in dB.
  late final AudioEffectParameter high;
}
