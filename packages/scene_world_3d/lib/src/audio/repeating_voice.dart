import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_world_3d/src/audio/audio_attenuation.dart';
import 'package:scene_world_3d/src/audio/audio_bus.dart';
import 'package:scene_world_3d/src/audio/audio_clip.dart';
import 'package:scene_world_3d/src/audio/audio_engine.dart';
import 'package:scene_world_3d/src/audio/audio_voice.dart';
import 'package:vector_math/vector_math.dart';

/// The voice `AudioEngine.playRepeating` returns on a backend without a
/// native repeat: it plays each pass as a one-shot of its own.
///
/// With an audio clock (`AudioEngine.hasAudioClock`), every frame hands to
/// the engine the passes due within [lookAhead], each with its time on the
/// clock (`playOneShot(at:)`), so the cadence is exact whatever the frame
/// rate. Without one, a pass is played by the first frame that reaches its
/// time, so the cadence follows the frames.
// TODO(audio): carry more of AudioVoice to the passes. fadeOut stops at
// once, fadePitch and fadePan jump, and stopAt and fadeAt throw even with
// an audio clock, where the passes could take them.
@internal
class RepeatingVoice extends AudioVoice {
  RepeatingVoice(
    this._engine,
    this._clip, {
    required this.every,
    required double volume,
    required double pitch,
    required AudioBus? bus,
    required Vector3? position,
    required AudioAttenuation? attenuation,
    required AudioPriority? priority,
  }) : _volume = volume,
       _pitch = pitch,
       _bus = bus,
       _positional = position != null,
       _position = position?.clone() ?? Vector3.zero(),
       _attenuation = attenuation,
       _priority = priority;

  /// How far ahead of the clock the passes are handed to the engine: more
  /// than a frame, so that the next frame comes before the pass is due.
  static const Duration lookAhead = Duration(milliseconds: 100);

  final AudioEngine _engine;
  final AudioClip _clip;

  /// The time from the start of a pass to the start of the next.
  final Duration every;

  double _volume;
  double _pitch;
  double _pan = 0.0;
  AudioBus? _bus;
  bool _positional;
  final Vector3 _position;
  final Vector3 _velocity = Vector3.zero();
  AudioAttenuation? _attenuation;
  AudioPriority? _priority;

  bool _started = false;
  bool _repeating = true;
  bool _stopped = false;
  bool _paused = false;

  // The time of the next pass on the engine's clock, and when the voice was
  // paused, to move the next passes by the pause.
  Duration _next = Duration.zero;
  Duration _pausedAt = Duration.zero;

  // The passes handed to the engine, with their times.
  final List<(Duration, AudioVoice)> _passes = [];

  bool get _alive => _started && !_stopped;

  /// Whether the engine still has to call [pump]: false once no further
  /// pass will start.
  bool get needsPump => _alive && _repeating;

  @override
  bool get isPlaying =>
      _alive && (_repeating || _passes.any((pass) => pass.$2.isPlaying));

  @override
  bool get isPaused => !_started || _paused;

  @override
  void start() => _begin(_engine.clock);

  /// Starts the repetition with its first pass at [time] on the engine's
  /// clock. Without an audio clock the frame that reaches it plays it.
  @override
  void startAt(Duration time) => _begin(time);

  void _begin(Duration first) {
    if (_started || _stopped) return;
    _started = true;
    _next = first;
    pump();
  }

  /// Hands to the engine the passes due before a later frame can. Called by
  /// the engine once per frame, and by [start].
  void pump() {
    _passes.removeWhere((pass) => !pass.$2.isPlaying);
    if (!needsPump || _paused) return;
    final clocked = _engine.hasAudioClock;
    final now = _engine.clock;
    if (_next < now) {
      // A stalled frame drops the passes it missed rather than playing
      // them all at once, so at most one plays late and the cadence holds.
      _next += every * ((now - _next).inMicroseconds ~/ every.inMicroseconds);
    }
    final horizon = now + (clocked ? lookAhead : Duration.zero);
    while (_next <= horizon) {
      _passes.add((_next, _playPass(clocked ? _next : null)));
      _next += every;
    }
  }

  AudioVoice _playPass(Duration? at) {
    final pass = _engine.createVoice(_clip)
      ..volume = _volume
      ..pitch = _pitch
      ..priority = _priority
      ..setBus(_bus)
      ..setPositional(_positional);
    if (_positional) {
      pass.update3d(_position, _velocity, _attenuation ?? _defaultAttenuation);
    } else {
      pass.pan = _pan;
    }
    if (at == null) {
      pass.start();
    } else {
      pass.startAt(at);
    }
    return pass;
  }

  static final AudioAttenuation _defaultAttenuation = AudioAttenuation();

  // The passes not heard yet: handed to the engine ahead of their time.
  Iterable<(Duration, AudioVoice)> get _pending {
    final heard = _engine.playheadTime;
    return _passes.where((pass) => pass.$1 > heard);
  }

  /// Starts no further pass, cancels the passes handed to the engine and not
  /// heard yet, and lets the ones that sound ring out.
  @override
  void stopRepeating() {
    if (!_repeating || _stopped) return;
    _repeating = false;
    if (!_started) {
      _stopped = true;
      return;
    }
    final pending = _pending.toList();
    for (final pass in pending) {
      pass.$2.stop();
    }
    _passes.removeWhere(pending.contains);
  }

  @override
  void stop() {
    if (_stopped) return;
    _stopped = true;
    _repeating = false;
    for (final pass in _passes) {
      pass.$2.stop();
    }
    _passes.clear();
  }

  /// Pauses the passes that sound and holds the next ones: those not heard
  /// yet are cancelled and handed over again at [resume], moved by the
  /// length of the pause.
  @override
  void pause() {
    if (!_alive || _paused) return;
    _paused = true;
    _pausedAt = _engine.clock;
    final pending = _pending.toList();
    for (final pass in pending) {
      pass.$2.stop();
      if (pass.$1 < _next) _next = pass.$1;
    }
    _passes.removeWhere(pending.contains);
    for (final pass in _passes) {
      pass.$2.pause();
    }
  }

  @override
  void resume() {
    if (!_alive || !_paused) return;
    _paused = false;
    _next += _engine.clock - _pausedAt;
    for (final pass in _passes) {
      pass.$2.resume();
    }
    pump();
  }

  @override
  double get volume => _volume;

  @override
  set volume(double value) {
    _volume = value;
    for (final pass in _passes) {
      pass.$2.volume = value;
    }
  }

  @override
  double get pitch => _pitch;

  /// The pitch of the passes that sound and of the next ones. The cadence
  /// stays [every].
  @override
  set pitch(double value) {
    _pitch = value;
    for (final pass in _passes) {
      pass.$2.pitch = value;
    }
  }

  @override
  double get pan => _pan;

  @override
  set pan(double value) {
    _pan = value.clamp(-1.0, 1.0);
    if (_positional) return;
    for (final pass in _passes) {
      pass.$2.pan = _pan;
    }
  }

  /// Fades the passes that sound; the next ones start at [to].
  @override
  void fadeVolume(double to, Duration duration) {
    _volume = to;
    for (final pass in _passes) {
      pass.$2.fadeVolume(to, duration);
    }
  }

  @override
  set priority(AudioPriority? value) => _priority = value;

  /// A repeating voice plays until it is stopped: it has no end to loop
  /// from, so this does nothing.
  @override
  set looping(bool value) {}

  @override
  void setBus(AudioBus? bus) {
    if (!_started) _bus = bus;
  }

  @override
  void setPositional(bool positional) {
    if (!_started) _positional = positional;
  }

  /// Moves the passes that sound and the next ones together.
  @override
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  ) {
    _position.setFrom(position);
    _velocity.setFrom(velocity);
    _attenuation = attenuation;
    for (final pass in _passes) {
      pass.$2.update3d(position, velocity, attenuation);
    }
  }
}
