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

  /// Swings [volume] between [from] and [to] and back once every [period],
  /// until [volume] is set or faded.
  ///
  /// The default does nothing, for a backend without oscillators.
  void oscillateVolume(double from, double to, Duration period) {}
}
