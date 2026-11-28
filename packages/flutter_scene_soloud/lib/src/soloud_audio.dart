import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/audio.dart';
import 'package:flutter_soloud/flutter_soloud.dart' as sl;
import 'package:flutter_scene_soloud/src/shared_cache.dart';
import 'package:vector_math/vector_math.dart';

// The engine world and SoLoud's 3D space are both right-handed, with +X
// right, +Y up and -Z forward, in the same units. Positions, directions and
// velocities cross into SoLoud unchanged.

/// SoLoud implementation of the flutter_scene [AudioEngine] contract.
///
/// Attach to the scene root before mounting sources. Initializes the
/// shared [sl.SoLoud] instance on first mount (leaving an instance the
/// app already initialized untouched) and stops its live voices on
/// unmount. The SoLoud engine itself is never deinitialized here, since
/// clips and other engines may outlive this component.
///
/// ## Low latency
///
/// A sound starts at the next mix buffer, so with the default [bufferSize]
/// of 2048 frames a shot or an impact can be heard up to about 46 ms after
/// it was played. For games, keep the default [bufferSize] and turn on
/// flutter_soloud's render-ahead ring instead of shrinking the buffer:
///
/// ```dart
/// scene.root.addComponent(
///   SoloudAudioEngine(renderAheadFrames: 2048, devicePeriodFrames: 512),
/// );
/// ```
///
/// The engine then mixes ahead into a ring and mixes a new sound back into
/// the part not played yet, so it is heard about one device period later
/// (about 12 ms with 512 frames at 44.1 kHz) without the dropouts a tiny
/// buffer causes. The ring is native only and ignored on the web. With it,
/// the end of a voice is reported up to [renderAheadFrames] early.
///
/// These options take effect only when this engine initializes SoLoud; an
/// instance the app already started keeps its own settings.
// TODO(audio): configure the platform audio session (iOS category,
// Android focus) instead of only pausing on lifecycle changes.
class SoloudAudioEngine extends AudioEngine with WidgetsBindingObserver {
  SoloudAudioEngine({
    this.maxActiveVoices = 32,
    this.pauseWhenBackgrounded = true,
    this.bufferSize,
    this.renderAheadFrames,
    this.devicePeriodFrames,
    this.lowLatency,
  });

  /// Maximum simultaneous voices. SoLoud's default of 16 is low for
  /// scenes with many emitters.
  final int maxActiveVoices;

  /// Pause all live voices while the app is backgrounded.
  final bool pauseWhenBackgrounded;

  /// Mix buffer size in frames, or null for SoLoud's default of 2048 (about
  /// 46 ms at 44.1 kHz).
  ///
  /// A smaller buffer shortens the delay before a new sound is heard, at a
  /// higher risk of crackling, above all on mobile. For reactive sounds
  /// prefer [renderAheadFrames], which lowers that delay while keeping this
  /// buffer large (see "Low latency" above).
  final int? bufferSize;

  /// How many frames the engine mixes ahead into its render-ahead ring, or
  /// null to leave the ring off (the default).
  ///
  /// With the ring on, a new sound is mixed into audio that is not played
  /// yet, so it starts about one [devicePeriodFrames] after it was played
  /// whatever [bufferSize] is. A value equal to [bufferSize] is a good
  /// start. Native only; ignored on the web.
  final int? renderAheadFrames;

  /// The output device period in frames used with the render-ahead ring, or
  /// null for flutter_soloud's default of 512 (about 12 ms at 44.1 kHz).
  ///
  /// Native only; ignored on the web.
  final int? devicePeriodFrames;

  /// The backend's performance profile, or null for flutter_soloud's default
  /// (`true`).
  ///
  /// On Android `true` uses AAudio's low-latency path, which screen
  /// recorders cannot capture and which leaves less CPU headroom for heavy
  /// effects; `false` is capturable, with a higher output latency. Native
  /// only.
  final bool? lowLatency;

  // flutter_soloud's own defaults, used when an option is null.
  static const int _defaultBufferSize = 2048;
  static const bool _defaultLowLatency = true;

  final sl.SoLoud _soloud = sl.SoLoud.instance;
  final Completer<void> _ready = Completer<void>();
  bool _observing = false;

  late final SoloudAudioBus _master = SoloudAudioBus._(this, 'master', null);
  final Set<SoloudAudioVoice> _liveVoices = {};

  @override
  String get backendName => 'soloud';

  @override
  AudioBus get masterBus => _master;

  @override
  AudioBus onCreateBus(String name, AudioBus parent) =>
      SoloudAudioBus._(this, name, parent as SoloudAudioBus);

  @override
  Future<void> onLoad() async {
    // A component unmounted before its load completed loads again on its
    // next mount.
    if (_ready.isCompleted) return;
    if (!_soloud.isInitialized) {
      await _soloud.init(
        bufferSize: bufferSize ?? _defaultBufferSize,
        lowLatency: lowLatency ?? _defaultLowLatency,
        renderAheadFrames: renderAheadFrames,
        devicePeriodFrames: devicePeriodFrames,
      );
    }
    _soloud.setMaxActiveVoiceCount(maxActiveVoices);
    _master._pushNative();
    WidgetsBinding.instance.addObserver(this);
    _observing = true;
    _ready.complete();
  }

  @override
  void onUnmount() {
    for (final voice in _liveVoices.toList()) {
      voice.stop();
    }
    _liveVoices.clear();
  }

  @override
  void onDetach() {
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  // One decoded sound per asset key (or bytes key), shared by every clip
  // loaded for it. flutter_soloud loads a second, independent copy when the
  // same file is loaded again, so without this every source with the same
  // asset would hold its own decoded copy.
  late final SharedCache<_ClipKey, sl.AudioSource> _sources = SharedCache(
    release: (source) => unawaited(_soloud.disposeSource(source)),
  );

  /// Loads [assetKey], or shares the sound already loaded for it.
  ///
  /// Every clip loaded for the same asset key plays the same decoded sound,
  /// which is freed when the last of them is disposed.
  @override
  Future<AudioClip> loadClip(String assetKey) =>
      _loadShared(('asset', assetKey), () => _soloud.loadAsset(assetKey));

  /// Loads [bytes] under [key], or shares the sound already loaded for
  /// [key].
  ///
  /// The clips loaded with the same [key] share one decoded sound, so [key]
  /// must name one logical sound, as the contract asks.
  @override
  Future<AudioClip> loadClipFromBytes(String key, Uint8List bytes) =>
      _loadShared(('bytes', key), () => _soloud.loadMem(key, bytes));

  Future<AudioClip> _loadShared(
    _ClipKey key,
    Future<sl.AudioSource> Function() load,
  ) async {
    await _ready.future;
    final source = await _sources.acquire(key, load);
    return SoloudAudioClip._(this, key, source, _soloud.getLength(source));
  }

  // Stops the voices started from [clip] (not those of other clips that
  // share its sound).
  void _stopVoicesOf(SoloudAudioClip clip) {
    for (final voice in _liveVoices.toList()) {
      if (identical(voice._clip, clip)) voice.stop();
    }
  }

  @override
  AudioVoice createVoice(AudioClip clip) {
    if (!_soloud.isInitialized) {
      throw StateError('SoloudAudioEngine is not initialized yet.');
    }
    if (clip is! SoloudAudioClip) {
      throw ArgumentError('createVoice needs a clip loaded by this backend.');
    }
    if (clip.isDisposed) {
      throw StateError('AudioClip is disposed.');
    }
    final voice = SoloudAudioVoice._(this, clip);
    _liveVoices.add(voice);
    return voice;
  }

  // Last listener pose pushed natively. Every SoLoud 3D setter runs a
  // full native 3D update under the audio mutex, so a listener that has
  // not moved (the common static-camera case) skips the call entirely.
  final Vector3 _lastListenerPosition = Vector3(double.nan, 0, 0);
  final Vector3 _lastListenerForward = Vector3.zero();
  final Vector3 _lastListenerUp = Vector3.zero();
  final Vector3 _lastListenerVelocity = Vector3.zero();

  static bool _isFinite(Vector3 v) =>
      v.x.isFinite && v.y.isFinite && v.z.isFinite;

  static bool _closeEnough(Vector3 a, Vector3 b) =>
      (a.x - b.x).abs() < 1e-4 &&
      (a.y - b.y).abs() < 1e-4 &&
      (a.z - b.z).abs() < 1e-4;

  @override
  void onSyncListener(
    Vector3 position,
    Vector3 forward,
    Vector3 up,
    Vector3 velocity,
  ) {
    if (!_soloud.isInitialized) return;
    // A non-finite pose would make SoLoud throw inside the frame tick: keep
    // the last good one instead.
    if (!_isFinite(position) ||
        !_isFinite(forward) ||
        !_isFinite(up) ||
        !_isFinite(velocity)) {
      return;
    }
    if (_closeEnough(position, _lastListenerPosition) &&
        _closeEnough(forward, _lastListenerForward) &&
        _closeEnough(up, _lastListenerUp) &&
        _closeEnough(velocity, _lastListenerVelocity)) {
      return;
    }
    _lastListenerPosition.setFrom(position);
    _lastListenerForward.setFrom(forward);
    _lastListenerUp.setFrom(up);
    _lastListenerVelocity.setFrom(velocity);
    _soloud.set3dListenerParameters(
      position.x,
      position.y,
      position.z,
      forward.x,
      forward.y,
      forward.z,
      up.x,
      up.y,
      up.z,
      velocity.x,
      velocity.y,
      velocity.z,
    );
  }

  @override
  void onFrameCommit(double deltaSeconds) {
    _liveVoices.removeWhere((voice) => !voice.isPlaying);
  }

  // Voices already paused by the user stay paused across a background
  // round trip; only the ones this observer paused are resumed.
  final Set<SoloudAudioVoice> _pausedByLifecycle = {};

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!pauseWhenBackgrounded) return;
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        for (final voice in _liveVoices) {
          if (!voice.isPaused) {
            voice.pause();
            _pausedByLifecycle.add(voice);
          }
        }
      case AppLifecycleState.resumed:
        for (final voice in _pausedByLifecycle) {
          voice.resume();
        }
        _pausedByLifecycle.clear();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  // Bus volumes multiply into each voice's native volume, so a bus
  // change re-pushes every live voice.
  void _busVolumeChanged() {
    for (final voice in _liveVoices) {
      voice._pushVolume();
    }
  }
}

/// SoLoud mix bus.
///
/// The master bus maps to SoLoud's global volume; child buses are
/// applied per voice (SoLoud's native bus objects are not exposed by
/// flutter_soloud).
// TODO(audio): route through native SoLoud buses if flutter_soloud
// exposes them, so bus volume changes stop touching every voice.
class SoloudAudioBus implements AudioBus {
  SoloudAudioBus._(this._engine, this.name, this._parent);

  final SoloudAudioEngine _engine;

  @override
  final String name;

  final SoloudAudioBus? _parent;

  @override
  AudioBus? get parent => _parent;

  bool get _isMaster => _parent == null;

  double _volume = 1.0;

  @override
  double get volume => _volume;

  @override
  set volume(double value) {
    _volume = value;
    if (_isMaster) {
      _pushNative();
    } else {
      _engine._busVolumeChanged();
    }
  }

  void _pushNative() {
    if (_engine._soloud.isInitialized) {
      _engine._soloud.setGlobalVolume(_volume);
    }
  }

  // The gain this bus chain contributes to a voice. The master's gain
  // is excluded, since it is applied natively as the global volume.
  double get _effectiveVolume =>
      _isMaster ? 1.0 : _volume * _parent!._effectiveVolume;
}

/// Identifies a shared sound: where it was loaded from, and its key.
typedef _ClipKey = (String kind, String key);

/// A clip decoded by SoLoud.
///
/// Clips loaded for the same asset key share one decoded [source].
class SoloudAudioClip implements AudioClip {
  SoloudAudioClip._(this._engine, this._key, this.source, this._duration);

  final SoloudAudioEngine _engine;
  final _ClipKey _key;

  /// The underlying flutter_soloud source, for interop with the raw
  /// SoLoud API.
  ///
  /// Other clips loaded for the same asset key may share it, so do not
  /// dispose it directly: dispose the clip.
  final sl.AudioSource source;

  final Duration _duration;

  @override
  Duration? get duration => _duration;

  bool _disposed = false;

  @override
  bool get isDisposed => _disposed;

  /// Stops the voices started from this clip and releases its share of the
  /// decoded sound, which is freed once no other clip uses it.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _engine._stopVoicesOf(this);
    _engine._sources.release(_key);
  }
}

/// One SoLoud playback (a voice handle).
class SoloudAudioVoice implements AudioVoice {
  SoloudAudioVoice._(this._engine, this._clip);

  final SoloudAudioEngine _engine;
  final SoloudAudioClip _clip;

  sl.SoundHandle? _handle;
  bool _started = false;
  bool _stopped = false;
  bool _finished = false;
  bool _paused = false;

  double _volume = 1.0;
  double _pitch = 1.0;
  bool _looping = false;
  SoloudAudioBus? _bus;
  bool _positional = false;

  final Vector3 _position = Vector3.zero();
  final Vector3 _velocity = Vector3.zero();

  // The attenuation of the last update3d, also the one received before
  // start(). Null until the first update3d: a positional voice started
  // without one uses the contract's defaults.
  AudioAttenuation? _attenuation;

  // Last attenuation values pushed natively, to skip the extra FFI
  // calls on the steady-state path.
  double? _appliedMin, _appliedMax, _appliedRolloffFactor, _appliedDoppler;
  AudioRolloff? _appliedRolloff;

  @override
  bool get isPlaying {
    if (_stopped || _finished) return false;
    final handle = _handle;
    if (handle != null && !_engine._soloud.getIsValidVoiceHandle(handle)) {
      _finished = true;
      return false;
    }
    return true;
  }

  @override
  bool get isPaused => !_started || _paused;

  @override
  void start() {
    if (_started || _stopped) return;
    _started = true;
    final soloud = _engine._soloud;
    final source = _clip.source;
    final sl.SoundHandle handle;
    if (_positional) {
      // The 3D settings go on the sound right before play3d, so the new
      // voice copies them when it is created and has them from its first
      // sample. Setting them on the handle afterwards would leave a moment
      // with SoLoud's defaults (no distance attenuation), and a paused start
      // would lose the render-ahead low-latency start when unpaused.
      _applySoundDefaults(soloud, source, _attenuation ?? _defaultAttenuation);
      handle = soloud.play3d(
        source,
        _position.x,
        _position.y,
        _position.z,
        velX: _velocity.x,
        velY: _velocity.y,
        velZ: _velocity.z,
        volume: _effectiveVolume,
        looping: _looping,
        scale: _pitch,
      );
    } else {
      handle = soloud.play(
        source,
        volume: _effectiveVolume,
        looping: _looping,
        scale: _pitch,
      );
    }
    _handle = handle;
    if (_paused) soloud.setPause(handle, true);
  }

  static final AudioAttenuation _defaultAttenuation = AudioAttenuation();

  // Sets the 3D defaults of [source] that the next voice started from it
  // begins with, and records them as already applied to this voice.
  void _applySoundDefaults(
    sl.SoLoud soloud,
    sl.AudioSource source,
    AudioAttenuation attenuation,
  ) {
    soloud
      ..set3dDefaultMinMaxDistance(
        source,
        attenuation.minDistance,
        attenuation.maxDistance,
      )
      ..set3dDefaultAttenuation(
        source,
        _attenuationModel(attenuation.rolloff),
        attenuation.rolloffFactor,
      )
      ..set3dDefaultDopplerFactor(source, attenuation.dopplerFactor);
    _appliedMin = attenuation.minDistance;
    _appliedMax = attenuation.maxDistance;
    _appliedRolloff = attenuation.rolloff;
    _appliedRolloffFactor = attenuation.rolloffFactor;
    _appliedDoppler = attenuation.dopplerFactor;
  }

  // SoLoud's attenuation model number for [rolloff].
  static int _attenuationModel(AudioRolloff rolloff) => switch (rolloff) {
    AudioRolloff.none => 0,
    AudioRolloff.inverse => 1,
    AudioRolloff.linear => 2,
    AudioRolloff.exponential => 3,
  };

  @override
  void pause() {
    _paused = true;
    final handle = _handle;
    if (handle != null) _engine._soloud.setPause(handle, true);
  }

  @override
  void resume() {
    _paused = false;
    final handle = _handle;
    if (handle != null) _engine._soloud.setPause(handle, false);
  }

  @override
  void stop() {
    if (_stopped) return;
    _stopped = true;
    final handle = _handle;
    if (handle != null) unawaited(_engine._soloud.stop(handle));
  }

  double get _effectiveVolume => _volume * (_bus?._effectiveVolume ?? 1.0);

  void _pushVolume() {
    final handle = _handle;
    if (handle != null && isPlaying) {
      _engine._soloud.setVolume(handle, _effectiveVolume);
    }
  }

  @override
  double get volume => _volume;

  @override
  set volume(double value) {
    _volume = value;
    _pushVolume();
  }

  @override
  double get pitch => _pitch;

  @override
  set pitch(double value) {
    _pitch = value;
    final handle = _handle;
    if (handle != null) _engine._soloud.setRelativePlaySpeed(handle, value);
  }

  @override
  set looping(bool value) {
    _looping = value;
    final handle = _handle;
    if (handle != null) _engine._soloud.setLooping(handle, value);
  }

  @override
  void setBus(AudioBus? bus) {
    _bus = bus as SoloudAudioBus?;
    _pushVolume();
  }

  @override
  void setPositional(bool positional) {
    _positional = positional;
  }

  @override
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  ) {
    // A node transform can turn non-finite; keep the last good position
    // instead of passing it to SoLoud, which would throw in the frame tick.
    if (!SoloudAudioEngine._isFinite(position) ||
        !SoloudAudioEngine._isFinite(velocity)) {
      return;
    }
    final moved =
        !SoloudAudioEngine._closeEnough(position, _position) ||
        !SoloudAudioEngine._closeEnough(velocity, _velocity);
    _position.setFrom(position);
    _velocity.setFrom(velocity);
    _attenuation = attenuation;
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    final soloud = _engine._soloud;
    if (!moved) {
      _apply3dConfig(soloud, handle, attenuation);
      return;
    }
    soloud.set3dSourceParameters(
      handle,
      position.x,
      position.y,
      position.z,
      velocity.x,
      velocity.y,
      velocity.z,
    );
    _apply3dConfig(soloud, handle, attenuation);
  }

  // Pushes attenuation changes only; the values rarely change, and each
  // native 3D setter is a full update pass.
  void _apply3dConfig(
    sl.SoLoud soloud,
    sl.SoundHandle handle,
    AudioAttenuation attenuation,
  ) {
    if (attenuation.minDistance != _appliedMin ||
        attenuation.maxDistance != _appliedMax) {
      _appliedMin = attenuation.minDistance;
      _appliedMax = attenuation.maxDistance;
      soloud.set3dSourceMinMaxDistance(
        handle,
        attenuation.minDistance,
        attenuation.maxDistance,
      );
    }
    if (attenuation.rolloff != _appliedRolloff ||
        attenuation.rolloffFactor != _appliedRolloffFactor) {
      _appliedRolloff = attenuation.rolloff;
      _appliedRolloffFactor = attenuation.rolloffFactor;
      soloud.set3dSourceAttenuation(
        handle,
        _attenuationModel(attenuation.rolloff),
        attenuation.rolloffFactor,
      );
    }
    if (attenuation.dopplerFactor != _appliedDoppler) {
      _appliedDoppler = attenuation.dopplerFactor;
      soloud.set3dSourceDopplerFactor(handle, attenuation.dopplerFactor);
    }
  }
}
