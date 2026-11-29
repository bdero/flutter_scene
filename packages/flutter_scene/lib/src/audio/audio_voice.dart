import 'package:flutter_scene/src/audio/audio_attenuation.dart';
import 'package:flutter_scene/src/audio/audio_bus.dart';
import 'package:vector_math/vector_math.dart';

/// What a voice gives up when the engine has more voices than it can play,
/// or when the voice cannot be heard.
/// {@category Audio}
enum AudioPriority {
  /// Expendable: ended when it cannot be heard, and may give way at the
  /// voice limit. For short sounds that are not missed, such as a distant
  /// impact.
  low,

  /// Waits while it cannot be heard and goes on when it can, and may give
  /// way at the voice limit. For looping emitters, such as a torch.
  normal,

  /// Always plays, and never gives way. For music, dialogue and interface
  /// sounds.
  high,
}

/// One playback of an `AudioClip`, created by `AudioEngine.createVoice`.
///
/// A voice is single-use. It is created paused so the caller can
/// configure volume, routing, and 3D state without an audible pop, then
/// begins with [start]. Once stopped (or finished naturally, for
/// non-looping clips) it cannot be restarted; create a new voice
/// instead. Backends release finished voices themselves, and every
/// operation on a finished voice is a safe no-op.
///
/// Most code never touches voices directly. `ClipAudioSource` manages
/// one per playback, and `AudioEngine.playOneShot` returns one for
/// fire-and-forget control.
///
/// Backends extend this class instead of implementing it, so a member added
/// to the contract later, with a default here, does not break them.
/// {@category Audio}
abstract class AudioVoice {
  /// Whether the voice is still live (audible or paused). `false` once
  /// stopped or finished.
  bool get isPlaying;

  /// Whether playback is currently paused (including the initial
  /// pre-[start] pause).
  bool get isPaused;

  /// Begins playback. Calling it again after the voice started is a
  /// no-op.
  void start();

  void pause();

  void resume();

  /// Ends this playback permanently.
  void stop();

  /// Gain for this voice. `1.0` is unity. Multiplied with the routed
  /// bus chain.
  double get volume;
  set volume(double value);

  /// Playback rate multiplier. `1.0` is the clip's natural rate.
  double get pitch;
  set pitch(double value);

  /// Left-right position of a flat (not positional) voice, from `-1.0`
  /// (left) to `1.0` (right). A positional voice is panned by its position.
  ///
  /// The default reads `0.0` and ignores a new value, for a backend without
  /// panning.
  double get pan => 0.0;
  set pan(double value) {}

  /// Moves [volume] to [to] over [duration], inside the audio engine: no
  /// per-frame call is needed, and the change is smooth whatever the frame
  /// rate. Setting [volume] ends the fade.
  ///
  /// The default sets the volume at once, for a backend without fades.
  void fadeVolume(double to, Duration duration) => volume = to;

  /// Moves [pitch] to [to] over [duration], as [fadeVolume] does for the
  /// volume.
  void fadePitch(double to, Duration duration) => pitch = to;

  /// Moves [pan] to [to] over [duration], as [fadeVolume] does for the
  /// volume.
  void fadePan(double to, Duration duration) => pan = to;

  /// Fades the voice to silence over [duration], then stops it, or pauses
  /// it with [thenPause]. Until then the voice is still playing.
  ///
  /// A voice paused this way gets its [volume] back when it is resumed.
  /// The default stops or pauses at once.
  void fadeOut(Duration duration, {bool thenPause = false}) =>
      thenPause ? pause() : stop();

  /// Swings [volume] between [from] and [to] and back once every [period],
  /// until [volume] is set or faded: a tremolo.
  ///
  /// The default does nothing, for a backend without oscillators.
  void oscillateVolume(double from, double to, Duration period) {}

  /// Swings [pan] between [from] and [to], as [oscillateVolume] does for
  /// the volume: an auto-pan.
  void oscillatePan(double from, double to, Duration period) {}

  /// Swings [pitch] between [from] and [to], as [oscillateVolume] does for
  /// the volume: a vibrato or a siren.
  void oscillatePitch(double from, double to, Duration period) {}

  /// What this voice gives up under load (see [AudioPriority]), or null to
  /// let the backend choose from what the voice is: positional or flat,
  /// looping or not.
  ///
  /// The default ignores it, for a backend without voice priorities.
  set priority(AudioPriority? value) {}

  /// Whether the clip repeats until stopped.
  set looping(bool value);

  /// Limits the part of the clip a looping voice repeats: on reaching [end]
  /// (the end of the clip when null) it continues from [start], so music
  /// can have an intro that plays once.
  ///
  /// The default does nothing: a backend without loop regions repeats the
  /// whole clip.
  void setLoopRegion({Duration start = Duration.zero, Duration? end}) {}

  /// How far into the clip the playback is.
  ///
  /// The default is [Duration.zero], for a backend that cannot tell.
  Duration get position => Duration.zero;

  /// Moves the playback to [position] in the clip.
  ///
  /// Seeking a streamed clip can be slow, as its data is decoded up to the
  /// new position. The default does nothing.
  void seek(Duration position) {}

  /// Routes this voice through [bus], or the master bus when null.
  /// Must be set before [start]; rerouting a started voice is
  /// backend-dependent.
  void setBus(AudioBus? bus);

  /// Selects 3D or 2D playback. Must be set before [start].
  void setPositional(bool positional);

  /// Pushes this frame's 3D state. Called every frame for positional
  /// voices while the owning source is mounted.
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  );
}
