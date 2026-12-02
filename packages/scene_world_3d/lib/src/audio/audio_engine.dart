import 'dart:typed_data';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_world_3d/src/audio/audio_attenuation.dart';
import 'package:scene_world_3d/src/audio/audio_bus.dart';
import 'package:scene_world_3d/src/audio/audio_clip.dart';
import 'package:scene_world_3d/src/audio/audio_listener.dart';
import 'package:scene_world_3d/src/audio/audio_voice.dart';
import 'package:scene_world_3d/src/audio/repeating_voice.dart';
import 'package:scene_world_3d/src/audio/velocity_tracker.dart';
import 'package:scene_world_3d/src/camera.dart';
import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:vector_math/vector_math.dart';

/// The audio playback system for a subtree of the scene graph.
///
/// Attach a concrete [AudioEngine] subclass (from a backend package) to
/// a node, typically the scene root, before mounting sources.
/// Descendant `AudioSource` components and [AudioListener]s resolve the
/// nearest ancestor engine on mount; a source mounted with no ancestor
/// engine stays inert.
///
/// Each frame the scene driver syncs the listener and lets the backend
/// flush. The listener is the first mounted [AudioListener] in the
/// engine's subtree; with none mounted, the ears follow the scene's
/// primary camera, or the camera of the view it last rendered (such as a
/// `SceneView`'s) when none is set, so spatial audio works with no listener
/// setup.
///
/// Backends implement clip loading ([loadClip]), voice creation
/// ([createVoice]), bus creation ([onCreateBus]), and the per-frame
/// hooks ([onSyncListener], [onFrameCommit]). App-lifecycle policy
/// (pausing playback while backgrounded, platform audio-session setup)
/// is a backend concern; see the backend package's documentation.
/// {@category Audio}
abstract class AudioEngine extends Component {
  /// Identifier of the concrete backend, suitable for logging (for
  /// example `"soloud"`).
  String get backendName;

  /// The root of the bus hierarchy. Every voice not routed elsewhere
  /// plays through it.
  AudioBus get masterBus;

  /// Gain applied to all playback. Shorthand for the master bus volume.
  double get masterVolume => masterBus.volume;
  set masterVolume(double value) => masterBus.volume = value;

  /// Moves [masterVolume] to [to] over [duration] (see
  /// [AudioBus.fadeVolume]).
  void fadeMasterVolume(double to, Duration duration) =>
      masterBus.fadeVolume(to, duration);

  Duration _frameClock = Duration.zero;

  /// The time on the engine's own clock, which the scheduled calls
  /// ([AudioVoice.startAt], [AudioVoice.stopAt], [AudioVoice.fadeAt] and
  /// the `at` of [playOneShot]) are measured on.
  ///
  /// A backend with an audio clock reports that: it advances with the audio
  /// that is mixed, not with the frames, so a time on it is exact to the
  /// sample. The default adds up the frame times, for a backend without
  /// one.
  Duration get clock => _frameClock;

  /// The time, on [clock], of the sound that is reaching the output now:
  /// what the listener hears. It is behind [clock] by what the backend has
  /// mixed ahead. Compare it with the time a sound was scheduled at to draw
  /// something exactly when the sound is heard.
  Duration get playheadTime => clock;

  /// How long a sound takes from being mixed to reaching the listener's
  /// ears, as far as the backend knows, or [Duration.zero].
  Duration get outputLatency => Duration.zero;

  /// Whether the backend has an audio clock: [clock] advances with the
  /// audio that is mixed, and the scheduled calls ([AudioVoice.startAt],
  /// [AudioVoice.stopAt], [AudioVoice.fadeAt] and the `at` of
  /// [playOneShot]) act on it, to the sample.
  ///
  /// False by default: [clock] then adds up the frame times, and the
  /// scheduled calls throw [UnsupportedError].
  bool get hasAudioClock => false;

  double _soundSpeed = 343.0;

  /// The speed of sound in world units per second, which sets the strength
  /// of the Doppler shift. The default, 343, is for a world in meters; a
  /// world in centimeters needs 34300.
  ///
  /// It is also the limit of a believable motion: a listener or a source
  /// that covers more than this in a frame was teleported, and gets no
  /// velocity for that frame instead of a burst of Doppler shift.
  double get soundSpeed => _soundSpeed;
  set soundSpeed(double value) {
    if (!(value > 0) || !value.isFinite) {
      throw ArgumentError.value(value, 'soundSpeed', 'Must be positive.');
    }
    _soundSpeed = value;
    onSoundSpeedChanged(value);
  }

  /// Backend hook receiving a new [soundSpeed].
  @protected
  void onSoundSpeedChanged(double speed) {}

  final Map<String, AudioBus> _buses = {};

  /// Creates a named mix bus routed into [parent] (the master bus when
  /// null). Names must be unique; `"master"` is reserved.
  AudioBus createBus(String name, {AudioBus? parent}) {
    if (name == 'master' || _buses.containsKey(name)) {
      throw ArgumentError('An audio bus named "$name" already exists.');
    }
    final bus = onCreateBus(name, parent ?? masterBus);
    _buses[name] = bus;
    return bus;
  }

  /// Returns the bus created with [createBus] under [name], the master
  /// bus for `"master"`, or null.
  AudioBus? findBus(String name) => name == 'master' ? masterBus : _buses[name];

  /// Backend hook creating the concrete bus. Called by [createBus].
  @protected
  AudioBus onCreateBus(String name, AudioBus parent);

  /// Loads and decodes an audio asset (a Flutter asset key) into a
  /// playable clip. Completes after the engine finishes initializing.
  Future<AudioClip> loadClip(String assetKey);

  /// Loads an audio asset as a clip that is decoded while it plays, for
  /// music, ambience and dialogue.
  ///
  /// A clip from [loadClip] is held decoded in memory: it starts at once and
  /// costs the least to play, which suits short sounds played often. A long
  /// track held that way takes tens of megabytes; streamed, it takes a small
  /// buffer, at the cost of decoding while it plays.
  ///
  /// [AudioClip.isStreaming] tells which kind a clip is. The default loads
  /// the clip in memory, for a backend that does not stream.
  Future<AudioClip> loadStreamedClip(String assetKey) => loadClip(assetKey);

  /// Loads and decodes in-memory encoded audio [bytes] (any container
  /// the backend decodes, typically wav/ogg/mp3) into a playable clip,
  /// for downloaded or generated audio. [key] names the clip for
  /// backend bookkeeping and should be unique per logical clip.
  /// Completes after the engine finishes initializing.
  Future<AudioClip> loadClipFromBytes(String key, Uint8List bytes);

  /// Creates a paused single-use voice playing [clip]. See [AudioVoice]
  /// for the configure-then-[AudioVoice.start] flow. Throws when the
  /// engine is not ready or [clip] is disposed.
  AudioVoice createVoice(AudioClip clip);

  /// Plays [clip] once, fire and forget. With a [position] the sound is
  /// spatialized there (stationary); without one it plays flat. The
  /// returned voice can adjust or stop the playback. [priority] is what the
  /// voice gives up under load, or null for the backend's choice.
  ///
  /// With [at] the sound starts at that time on [clock], to the sample,
  /// instead of now (see [AudioVoice.startAt]):
  ///
  /// ```dart
  /// // Four notes, a quarter of a second apart, whatever the frame rate.
  /// final first = engine.clock + const Duration(milliseconds: 100);
  /// for (var i = 0; i < 4; i++) {
  ///   engine.playOneShot(note, at: first + beat * i);
  /// }
  /// ```
  AudioVoice playOneShot(
    AudioClip clip, {
    Vector3? position,
    double volume = 1.0,
    double pitch = 1.0,
    AudioBus? bus,
    AudioAttenuation? attenuation,
    AudioPriority? priority,
    Duration? at,
  }) {
    final voice = createVoice(clip);
    voice.volume = volume;
    voice.pitch = pitch;
    voice.priority = priority;
    voice.setBus(bus);
    voice.setPositional(position != null);
    if (position != null) {
      voice.update3d(
        position,
        Vector3.zero(),
        attenuation ?? _oneShotAttenuation,
      );
    }
    if (at == null) {
      voice.start();
      return voice;
    }
    try {
      voice.startAt(at);
    } on Object {
      // A backend without a clock refuses; do not keep its voice.
      voice.stop();
      rethrow;
    }
    return voice;
  }

  static final AudioAttenuation _oneShotAttenuation = AudioAttenuation();

  // The voices of playRepeating that hand their passes over frame by frame.
  final List<RepeatingVoice> _repeatingVoices = [];

  /// Plays [clip] again and again, a new pass starting [every] after the one
  /// before, until the returned voice is told to stop: automatic fire, a
  /// ticking clock, steady footsteps.
  ///
  /// One-shots played from the game loop start when the frame comes, so a
  /// fast cadence sounds uneven. Here the frame rate is out of the timing:
  ///
  /// ```dart
  /// // When the trigger is pressed:
  /// final burst = engine.playRepeating(
  ///   gunshot,
  ///   every: const Duration(milliseconds: 100),
  ///   position: muzzle,
  /// );
  /// // When it is released: no further shot, the last ones ring out.
  /// burst.stopRepeating();
  /// ```
  ///
  /// The first pass starts at once. A pass does not cut the ones that still
  /// sound, so a clip longer than [every] overlaps itself. The whole
  /// repetition is one voice: its volume, pitch, bus and position are those
  /// of the returned voice, and with a [position] [AudioVoice.update3d]
  /// moves every pass together. [every] is measured at the [pitch] the voice
  /// starts with; whether a later change of pitch also changes the cadence
  /// depends on the backend.
  ///
  /// [AudioVoice.stopRepeating] ends the repetition and lets the passes that
  /// sound play out; [AudioVoice.stop] cuts them at once.
  ///
  /// A backend may repeat the clip by itself, on its exact sample. The
  /// default plays each pass as a one-shot: with an audio clock
  /// ([hasAudioClock]) each pass is handed over a little ahead of its time
  /// with the `at` of [playOneShot], so the cadence is exact; without one a
  /// pass is played by the first frame that reaches its time, so the cadence
  /// follows the frames.
  ///
  /// Throws [ArgumentError] if [every] is not positive.
  AudioVoice playRepeating(
    AudioClip clip, {
    required Duration every,
    Vector3? position,
    double volume = 1.0,
    double pitch = 1.0,
    AudioBus? bus,
    AudioAttenuation? attenuation,
    AudioPriority? priority,
  }) {
    if (every <= Duration.zero) {
      throw ArgumentError.value(every, 'every', 'Must be positive.');
    }
    final voice = RepeatingVoice(
      this,
      clip,
      every: every,
      volume: volume,
      pitch: pitch,
      bus: bus,
      position: position,
      attenuation: attenuation,
      priority: priority,
    );
    _repeatingVoices.add(voice);
    voice.start();
    return voice;
  }

  /// Plays [clip] as background music: flat (not spatialized), at
  /// [AudioPriority.high] and, by default, [looping]. The returned voice
  /// controls the playback.
  ///
  /// With [loopStart] or [loopEnd] only that part of the clip repeats (see
  /// [AudioVoice.setLoopRegion]), so a track can carry its intro. With
  /// [fadeIn] the track rises from silence to [volume] over that time. Music
  /// is usually a streamed clip (see [loadStreamedClip]).
  ///
  /// To cross-fade to another track, fade the old voice out
  /// ([AudioVoice.fadeOut]) and play the new one with the same [fadeIn].
  AudioVoice playMusic(
    AudioClip clip, {
    AudioBus? bus,
    double volume = 1.0,
    bool looping = true,
    Duration loopStart = Duration.zero,
    Duration? loopEnd,
    Duration fadeIn = Duration.zero,
  }) {
    final fades = fadeIn > Duration.zero;
    final voice = createVoice(clip)
      ..volume = fades ? 0.0 : volume
      ..looping = looping
      ..priority = AudioPriority.high
      ..setBus(bus)
      ..setPositional(false);
    if (loopStart > Duration.zero || loopEnd != null) {
      voice.setLoopRegion(start: loopStart, end: loopEnd);
    }
    voice.start();
    if (fades) voice.fadeVolume(volume, fadeIn);
    return voice;
  }

  // Mounted listeners in this engine's subtree, in mount order. The
  // first is active.
  final List<AudioListener> _listeners = [];

  /// The listener whose node currently provides the ears, or null when
  /// the engine is following the camera fallback.
  AudioListener? get activeListener =>
      _listeners.isEmpty ? null : _listeners.first;

  @internal
  void registerListener(AudioListener listener) {
    _listeners.add(listener);
  }

  @internal
  void unregisterListener(AudioListener listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) _listenerVelocity.reset();
  }

  final VelocityTracker _listenerVelocity = VelocityTracker();

  /// Per-frame driver entry point, called by the scene after component
  /// ticks. Resolves the listener pose, then hands control to the
  /// backend hooks. User code should not call this directly.
  @internal
  void frameSync(double deltaSeconds, {Camera? fallbackCamera}) {
    if (!enabled || !isMounted || !isLoaded) return;
    _frameClock += Duration(
      microseconds: (deltaSeconds * Duration.microsecondsPerSecond).round(),
    );
    final listenerNode = activeListener?.node;
    if (listenerNode != null) {
      final transform = listenerNode.globalTransform;
      final position = transform.getTranslation();
      final rotation = transform.getRotation();
      // Matches the camera convention. The listener node's local -Z is
      // the facing direction and +Y is up.
      final forward = rotation.transform(Vector3(0, 0, -1))..normalize();
      final up = rotation.transform(Vector3(0, 1, 0))..normalize();
      final velocity = _listenerVelocity.derive(
        listenerNode,
        position,
        deltaSeconds,
        maxSpeed: _soundSpeed,
      );
      onSyncListener(position, forward, up, velocity);
    } else if (fallbackCamera != null) {
      final position = fallbackCamera.position;
      onSyncListener(
        position,
        fallbackCamera.forward,
        fallbackCamera.up,
        _cameraVelocity.deriveFromPosition(
          position,
          deltaSeconds,
          maxSpeed: _soundSpeed,
        ),
      );
    }
    _repeatingVoices.removeWhere((voice) => !voice.needsPump);
    for (final voice in _repeatingVoices) {
      voice.pump();
    }
    onFrameCommit(deltaSeconds);
  }

  final PositionVelocityTracker _cameraVelocity = PositionVelocityTracker();

  /// Backend hook receiving this frame's listener pose (world space).
  @protected
  void onSyncListener(
    Vector3 position,
    Vector3 forward,
    Vector3 up,
    Vector3 velocity,
  );

  /// Backend hook run once per frame after the listener and all source
  /// transforms are current. Backends that batch native commands flush
  /// here.
  @protected
  void onFrameCommit(double deltaSeconds) {}

  /// Returns the nearest [AudioEngine] on [node] or an ancestor, or
  /// null.
  static AudioEngine? findAncestor(Node node) {
    for (Node? current = node; current != null; current = current.parent) {
      final engine = current.getComponent<AudioEngine>();
      if (engine != null) return engine;
    }
    return null;
  }
}
