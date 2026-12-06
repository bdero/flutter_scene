import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_world_3d/src/audio/audio_analyzer.dart';
import 'package:scene_world_3d/src/audio/audio_effect.dart';

/// A named mix group owned by an `AudioEngine`.
///
/// Sources route into a bus (or the engine's master bus by default), and
/// bus volumes multiply down the chain, so a `music` bus can be faded
/// without touching individual sources. Create buses with
/// `AudioEngine.createBus`.
///
/// Backends extend this class instead of implementing it, so a member added
/// to the contract later, with a default here, does not break them.
/// {@category Audio}
abstract class AudioBus {
  /// The name the bus was created with.
  String get name;

  /// The parent bus, or null for the master bus.
  AudioBus? get parent;

  /// Gain applied to everything routed through this bus, multiplied with
  /// ancestor bus volumes. `1.0` is unity gain.
  double get volume;
  set volume(double value);

  final List<AudioEffect> _effects = [];

  /// The effects on this bus, in the order they process the sound.
  List<AudioEffect> get effects => List.unmodifiable(_effects);

  /// Adds [effect] to this bus: everything routed through the bus, and the
  /// buses inside it, is processed by it.
  ///
  /// The effects process the sound in the order of [effects]. [index] is
  /// the position of [effect] there, from `0` (first) to `effects.length`;
  /// left out, the effect goes last. A limiter kept last on the master bus
  /// stays last when an equalizer goes in front of it:
  ///
  /// ```dart
  /// engine.masterBus.addEffect(LimiterEffect());
  /// // Later:
  /// engine.masterBus.addEffect(EqEffect(low: 6), index: 0);
  /// ```
  ///
  /// On a backend without effects the effect is kept, with its parameters,
  /// and changes nothing. Throws [StateError] if [effect] is already on a
  /// bus, and [RangeError] for an [index] out of range; a backend may also
  /// refuse an effect it has no room for, and the bus is then left as it
  /// was.
  void addEffect(AudioEffect effect, {int? index}) {
    if (effect.bus != null) {
      throw StateError('The effect is already on a bus.');
    }
    final at = index ?? _effects.length;
    RangeError.checkValueInInterval(at, 0, _effects.length, 'index');
    _effects.insert(at, effect);
    final AudioEffectBinding? binding;
    try {
      binding = onAttachEffect(effect);
    } on Object {
      _effects.removeAt(at);
      rethrow;
    }
    effect.attach(this, binding);
  }

  /// Moves [effect], already on this bus, to [index] in [effects], from `0`
  /// (first) to `effects.length - 1` (last). Its parameters keep their
  /// values, and a fade running on one goes on.
  ///
  /// Throws [StateError] if [effect] is not on this bus, and [RangeError]
  /// for an [index] out of range.
  void moveEffect(AudioEffect effect, int index) {
    final from = _effects.indexOf(effect);
    if (from < 0) {
      throw StateError('The effect is not on the bus "$name".');
    }
    RangeError.checkValidIndex(index, _effects, 'index');
    if (index == from) return;
    _effects
      ..removeAt(from)
      ..insert(index, effect);
    try {
      onMoveEffect(effect);
    } on Object {
      _effects
        ..removeAt(index)
        ..insert(from, effect);
      rethrow;
    }
  }

  /// Removes [effect] from this bus. Does nothing if it is not on it.
  void removeEffect(AudioEffect effect) {
    if (!_effects.remove(effect)) return;
    onDetachEffect(effect);
    effect.detach();
  }

  /// Backend hook starting [effect] on this bus, with the values its
  /// parameters have. [effect] is already in [effects], at the position it
  /// takes in the chain. Returns what applies later changes of them, or
  /// null when the backend has no effects.
  @protected
  AudioEffectBinding? onAttachEffect(AudioEffect effect) => null;

  /// Backend hook moving [effect] in the chain to its new position in
  /// [effects], which is already updated.
  ///
  /// The default does nothing, for a backend without effects.
  @protected
  void onMoveEffect(AudioEffect effect) {}

  /// Backend hook ending [effect] on this bus.
  @protected
  void onDetachEffect(AudioEffect effect) {}

  /// Creates an analyzer of the sound leaving this bus, after its effects
  /// and volume: its waveform, spectrum, peak and RMS level, read once per
  /// frame (see [AudioAnalyzer]). On the master bus that is everything the
  /// engine plays through its buses.
  ///
  /// [windowSize] is the number of samples analyzed at a time, a power of
  /// two from 128 to 8192 (1024 by default): a larger window tells close frequencies apart,
  /// a smaller one follows quick changes. With [fft] false only the
  /// waveform, the peak and the RMS level are analyzed, which costs less.
  ///
  /// [attack] and [release] smooth the levels over time (see
  /// [AudioAnalyzer.attack]), by default a rise at once and a 100 ms fall;
  /// they can be changed on the analyzer later.
  ///
  /// The analysis runs until [AudioAnalyzer.dispose]. A backend without
  /// analysis returns an analyzer that reads silence. Throws
  /// [ArgumentError] for a [windowSize] that is not a power of two in
  /// range, or a negative [attack] or [release]; a backend may refuse other
  /// settings while an analyzer of this bus is running.
  AudioAnalyzer createAnalyzer({
    int windowSize = 1024,
    bool fft = true,
    Duration attack = Duration.zero,
    Duration release = const Duration(milliseconds: 100),
  }) {
    if (windowSize < 128 ||
        windowSize > 8192 ||
        windowSize & (windowSize - 1) != 0) {
      throw ArgumentError.value(
        windowSize,
        'windowSize',
        'Must be a power of two from 128 to 8192.',
      );
    }
    if (attack.isNegative) {
      throw ArgumentError.value(attack, 'attack', 'Must not be negative.');
    }
    if (release.isNegative) {
      throw ArgumentError.value(release, 'release', 'Must not be negative.');
    }
    return onCreateAnalyzer(windowSize: windowSize, fft: fft)
      ..attack = attack
      ..release = release;
  }

  /// Backend hook creating the analyzer for [createAnalyzer], with
  /// arguments already checked.
  ///
  /// The default returns an analyzer that reads silence, for a backend
  /// without analysis.
  @protected
  AudioAnalyzer onCreateAnalyzer({
    required int windowSize,
    required bool fft,
  }) => AudioAnalyzer(windowSize: windowSize, sampleRate: 48000, fft: fft);

  /// Pauses everything routed through this bus and the buses inside it,
  /// until [resume]: a pause menu pauses the effects bus and keeps the
  /// interface bus playing. The voices keep their own pause state.
  ///
  /// The default does nothing, for a backend that cannot pause a bus.
  void pause() {}

  /// Ends a [pause].
  void resume() {}

  /// Whether the bus is paused by [pause]. A bus inside a paused bus is
  /// silent too, without reading as paused.
  bool get isPaused => false;

  /// Moves [volume] to [to] over [duration], inside the audio engine.
  /// Ducking the music under dialogue is a fade of its bus.
  ///
  /// The default sets the volume at once, for a backend without fades.
  void fadeVolume(double to, Duration duration) => volume = to;
}
