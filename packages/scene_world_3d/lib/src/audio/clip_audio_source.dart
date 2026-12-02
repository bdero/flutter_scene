import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_world_3d/src/audio/audio_attenuation.dart';
import 'package:scene_world_3d/src/audio/audio_bus.dart';
import 'package:scene_world_3d/src/audio/audio_clip.dart';
import 'package:scene_world_3d/src/audio/audio_source.dart';
import 'package:scene_world_3d/src/audio/audio_variation.dart';
import 'package:scene_world_3d/src/audio/audio_voice.dart';
import 'package:vector_math/vector_math.dart';

/// Plays an [AudioClip] at a node, on any backend.
///
/// The clip comes from [clip] (loaded by the app) or [asset] (loaded by
/// the source itself on first mount). Each [play] starts a fresh
/// playback through a backend voice; [pause] and [play] resume
/// mid-clip, [stop] rewinds.
///
/// This is the source the scene-description format realizes for
/// `audioSource` components, so a serialized scene's sounds play on
/// whichever engine the app mounts.
/// {@category Audio}
class ClipAudioSource extends AudioSource {
  ClipAudioSource({
    AudioClip? clip,
    this.asset,
    this.streaming = false,
    this.autoplay = false,
    bool looping = false,
    Duration loopStart = Duration.zero,
    Duration? loopEnd,
    this.fadeIn = Duration.zero,
    this.fadeOut = Duration.zero,
    double volume = 1.0,
    double pitch = 1.0,
    this.volumeVariation = 0.0,
    this.pitchVariation = 0.0,
    List<AudioClip>? clips,
    this.priority,
    math.Random? random,
    bool positional = true,
    AudioAttenuation? attenuation,
    this.bus,
    this.busName,
  }) : _clip = clip,
       _looping = looping,
       _loopStart = loopStart,
       _loopEnd = loopEnd,
       _volume = volume,
       _pitch = pitch,
       clips = clips ?? [],
       _random = random ?? math.Random() {
    this.positional = positional;
    if (attenuation != null) this.attenuation = attenuation;
  }

  /// Asset key loaded on first mount when [clip] is not set directly.
  String? asset;

  /// Whether [asset] is loaded as a streamed clip, decoded while it plays
  /// (see `AudioEngine.loadStreamedClip`): for music, ambience and dialogue.
  /// Read when the asset is loaded, on first mount.
  bool streaming;

  /// Begin playing as soon as the source is mounted and loaded.
  bool autoplay;

  /// How long [play] takes to rise from silence to [volume], on a new
  /// playback and on a resume, so a sound that starts mid-wave does not
  /// click. Zero starts at full volume.
  Duration fadeIn;

  /// How long [stop] and [pause] take to fade to silence before they act
  /// (see `AudioVoice.fadeOut`). Zero cuts at once. A pausing source reads
  /// as playing until the fade ends, and [play] during it resumes. A
  /// stopping source reads as stopped at once, and its fading voice no
  /// longer follows the node.
  Duration fadeOut;

  /// Explicit bus to route through. Takes precedence over [busName].
  AudioBus? bus;

  /// Name of an engine bus to route through, resolved at [play] time.
  /// Useful from serialized scenes, where bus objects cannot be
  /// referenced directly.
  String? busName;

  /// How much each [play] may lower the volume, at random: `0.2` plays
  /// between 80% and 100% of [volume]. With [pitchVariation] it keeps a
  /// sound that repeats, such as a footstep, from sounding mechanical.
  double volumeVariation;

  /// How far each [play] may move the pitch, at random: `0.05` plays between
  /// 95% and 105% of [pitch].
  double pitchVariation;

  /// Clips that [play] takes in turn, one per playback, instead of [clip]:
  /// several recordings of the same sound. Empty by default. The source
  /// does not dispose them.
  List<AudioClip> clips;

  /// What the voices of this source give up under load, or null for the
  /// backend's choice (see `AudioVoice.priority`). Read at [play].
  AudioPriority? priority;

  final math.Random _random;
  int _nextClip = 0;

  // The random factors of the current playback, kept so that setting
  // [volume] or [pitch] while it plays does not lose them.
  double _volumeFactor = 1.0;
  double _pitchFactor = 1.0;

  AudioClip? _clip;
  bool _ownsClip = false;

  /// The clip this source plays. Assigning while playing takes effect
  /// on the next [play].
  AudioClip? get clip => _clip;
  set clip(AudioClip? value) {
    if (_ownsClip) _clip?.dispose();
    _ownsClip = false;
    _clip = value;
  }

  AudioVoice? _voice;
  bool _pendingPlay = false;

  // Set by a [pause] that fades out, which the voice does not report as
  // paused until the fade ends.
  bool _pausing = false;

  /// The voice of the current playback, or null while the source is
  /// stopped or its clip has finished.
  ///
  /// Each [play] that does not resume a pause starts a new voice. Use it
  /// for what the source does not expose, such as a fade, or cast it to
  /// the backend's voice type for backend features.
  AudioVoice? get voice => _liveVoice;

  // Drops the voice reference once the backend reports the playback
  // finished, so a completed non-looping clip reads as stopped.
  AudioVoice? get _liveVoice {
    final voice = _voice;
    if (voice != null && !voice.isPlaying) _voice = null;
    return _voice;
  }

  @override
  Future<void> onLoad() async {
    final engine = this.engine;
    if (_clip == null && asset != null && engine != null) {
      _clip = streaming
          ? await engine.loadStreamedClip(asset!)
          : await engine.loadClip(asset!);
      _ownsClip = true;
    }
    if ((autoplay || _pendingPlay) && isMounted) play();
  }

  @override
  void onMount() {
    super.onMount();
    // onLoad handles the first mount; later remounts restart here.
    if (isLoaded && autoplay) play();
  }

  @override
  void onUnmount() {
    _voice?.stop();
    _voice = null;
    _pendingPlay = false;
    _pausing = false;
    super.onUnmount();
  }

  @override
  void onDetach() {
    if (_ownsClip) _clip?.dispose();
    _clip = null;
    _ownsClip = false;
  }

  @override
  void play() {
    final paused = _liveVoice;
    if (paused != null && (paused.isPaused || _pausing)) {
      _pausing = false;
      if (fadeIn > Duration.zero) {
        paused
          ..volume = 0.0
          ..resume()
          ..fadeVolume(_volume * _volumeFactor, fadeIn);
      } else {
        paused.resume();
      }
      return;
    }
    final engine = this.engine;
    final clip = clips.isEmpty ? _clip : clips[_nextClip % clips.length];
    if (engine == null || clip == null) {
      // Not ready yet (asset still loading, or mounted without an
      // engine). Remember the intent; onLoad retries.
      _pendingPlay = true;
      return;
    }
    _pendingPlay = false;
    _pausing = false;
    _voice?.stop();
    if (clips.isNotEmpty) _nextClip = (_nextClip + 1) % clips.length;
    _volumeFactor = AudioVariation.volume(_random, volumeVariation);
    _pitchFactor = AudioVariation.pitch(_random, pitchVariation);
    final fadesIn = fadeIn > Duration.zero;
    final voice = engine.createVoice(clip)
      ..volume = fadesIn ? 0.0 : _volume * _volumeFactor
      ..pitch = _pitch * _pitchFactor
      ..priority = priority
      ..looping = _looping
      ..setBus(bus ?? (busName != null ? engine.findBus(busName!) : null))
      ..setPositional(positional);
    if (_hasLoopRegion) voice.setLoopRegion(start: _loopStart, end: _loopEnd);
    if (positional && isMounted) {
      voice.update3d(
        node.globalTransform.getTranslation(),
        Vector3.zero(),
        attenuation,
      );
    }
    voice.start();
    if (fadesIn) voice.fadeVolume(_volume * _volumeFactor, fadeIn);
    _voice = voice;
  }

  @override
  void pause() {
    final voice = _liveVoice;
    if (voice == null) return;
    if (fadeOut > Duration.zero) {
      _pausing = true;
      voice.fadeOut(fadeOut, thenPause: true);
    } else {
      voice.pause();
    }
  }

  @override
  void stop() {
    _pendingPlay = false;
    _pausing = false;
    final voice = _voice;
    _voice = null;
    if (voice == null) return;
    if (fadeOut > Duration.zero && isMounted) {
      // The voice ends by itself after the fade.
      voice.fadeOut(fadeOut);
    } else {
      voice.stop();
    }
  }

  @override
  bool get isPlaying {
    final voice = _liveVoice;
    return voice != null && !voice.isPaused;
  }

  double _volume;

  @override
  double get volume => _volume;

  @override
  set volume(double value) {
    _volume = value;
    _liveVoice?.volume = value * _volumeFactor;
  }

  double _pitch;

  @override
  double get pitch => _pitch;

  @override
  set pitch(double value) {
    _pitch = value;
    _liveVoice?.pitch = value * _pitchFactor;
  }

  bool _looping;

  /// Whether playback repeats until stopped.
  bool get looping => _looping;
  set looping(bool value) {
    _looping = value;
    _liveVoice?.looping = value;
  }

  Duration _loopStart;
  Duration? _loopEnd;

  bool get _hasLoopRegion => _loopStart > Duration.zero || _loopEnd != null;

  /// Where a looping playback continues from when it reaches [loopEnd]
  /// (see `AudioVoice.setLoopRegion`). What comes before plays once.
  Duration get loopStart => _loopStart;
  set loopStart(Duration value) {
    _loopStart = value;
    _liveVoice?.setLoopRegion(start: _loopStart, end: _loopEnd);
  }

  /// Where a looping playback goes back to [loopStart], or null for the end
  /// of the clip.
  Duration? get loopEnd => _loopEnd;
  set loopEnd(Duration? value) {
    _loopEnd = value;
    _liveVoice?.setLoopRegion(start: _loopStart, end: _loopEnd);
  }

  /// How far into the clip the current playback is, or [Duration.zero]
  /// while stopped.
  Duration get position => _liveVoice?.position ?? Duration.zero;

  /// Moves the current playback to [position] in the clip. Does nothing
  /// while stopped.
  void seek(Duration position) => _liveVoice?.seek(position);

  /// Only while a voice exists: a stopped source has nothing to move.
  @override
  @protected
  bool get needsTransformSync => _voice != null;

  @override
  @protected
  void onTransformSync(Vector3 position, Vector3 velocity) {
    _liveVoice?.update3d(position, velocity, attenuation);
  }
}
