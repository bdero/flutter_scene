import 'package:flutter_scene/src/base/foundation.dart';
import 'package:flutter_scene/src/audio/audio_effect.dart';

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

  /// Adds [effect] after the ones already on this bus: everything routed
  /// through the bus, and the buses inside it, is processed by it.
  ///
  /// On a backend without effects the effect is kept, with its parameters,
  /// and changes nothing. Throws [StateError] if [effect] is already on a
  /// bus; a backend may also refuse an effect it has no room for.
  void addEffect(AudioEffect effect) {
    // TODO(audio): add an insert position and a move, so an effect can go
    // before others already on the bus (a limiter kept last on the master).
    if (effect.bus != null) {
      throw StateError('The effect is already on a bus.');
    }
    final binding = onAttachEffect(effect);
    _effects.add(effect);
    effect.attach(this, binding);
  }

  /// Removes [effect] from this bus. Does nothing if it is not on it.
  void removeEffect(AudioEffect effect) {
    if (!_effects.remove(effect)) return;
    onDetachEffect(effect);
    effect.detach();
  }

  /// Backend hook starting [effect] on this bus, with the values its
  /// parameters have. Returns what applies later changes of them, or null
  /// when the backend has no effects.
  @protected
  AudioEffectBinding? onAttachEffect(AudioEffect effect) => null;

  /// Backend hook ending [effect] on this bus.
  @protected
  void onDetachEffect(AudioEffect effect) {}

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
