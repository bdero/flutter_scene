import 'dart:async';
import 'dart:math' as math;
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
/// Without more, a sound starts at the next mix buffer, so with the default
/// [bufferSize] of 2048 frames a shot or an impact would be heard up to
/// about 46 ms after it was played. The engine therefore runs SoLoud with
/// its render-ahead ring, sized from [bufferSize]: SoLoud mixes one buffer
/// ahead into a ring and mixes a new sound back into the part not played
/// yet, so it is heard about one device period later (about 12 ms with the
/// default buffer at 44.1 kHz), without the dropouts a tiny buffer causes.
/// The same holds for a stop, and for a change of volume, pan or pitch.
///
/// What the ring costs:
///
/// * A change it cannot mix back (a seek, a resume, a move to another bus,
///   an effect added or set) is heard one to two mix buffers later, and so
///   is a sound started right after it.
/// * A fade-out ([SoloudAudioVoice.fadeOut]) starts one to two mix buffers
///   later too, without holding back a sound started after it.
/// * The end of a voice is reported up to two mix buffers early.
/// * Each start mixes the ring again, on the thread that plays the sound.
///
/// `renderAheadFrames: 0` turns the ring off; [renderAheadFrames] and
/// [devicePeriodFrames] set other sizes. The ring is native only and
/// ignored on the web.
///
/// These options take effect only when this engine initializes SoLoud; an
/// instance the app already started keeps its own settings.
///
/// ## Buses and the output device
///
/// Every bus, the master bus included, is a native SoLoud mixing bus, so a
/// bus volume change is one call whatever the number of voices on it. SoLoud
/// counts a bus as a playing voice even while it is silent, so the output
/// device keeps running while the engine is mounted: a sound that follows a
/// silence does not wait for the device to start again. Each bus takes one
/// voice, added on top of [maxActiveVoices].
///
/// ## Voice limit
///
/// At most [maxActiveVoices] voices are mixed at once. When a new sound
/// needs a slot, SoLoud stops an older voice of the same sound. The engine
/// sets each voice up for games:
///
/// * A positional voice that does not loop (a shot, a step, an impact) is
///   stopped as soon as distance makes it inaudible, so far sounds free
///   their slot.
/// * A positional loop (a torch, an engine hum) is paused while inaudible
///   and resumes when it is heard again, SoLoud's default.
/// * A non-positional voice (music, ambience, interface sounds) is never
///   stopped to make room.
///
/// A voice with an `AudioVoice.priority` (also from
/// `ClipAudioSource.priority`) follows that instead.
///
/// ## 3D updates
///
/// By default every SoLoud 3D setter recomputes all the 3D voices before it
/// returns, so a scene with many moving sources pays one full pass per
/// source per frame. While mounted, the engine turns that off
/// (`set3dAutoUpdate(false)`) and applies the listener and all the sources
/// with one `update3dAudio()` per frame, in [onFrameCommit]. It turns the
/// automatic update back on when it unmounts.
///
/// With [pauseWhenBackgrounded], the engine pauses the master bus and stops
/// the output device while the app is in the background, and starts both
/// again when it returns. Sounds played directly through SoLoud, outside
/// the engine's buses, are suspended with the device too: set
/// [pauseWhenBackgrounded] to false to keep audio running in the
/// background.
// TODO(audio): configure the platform audio session (iOS category,
// Android focus) instead of only pausing on lifecycle changes.
class SoloudAudioEngine extends AudioEngine with WidgetsBindingObserver {
  /// Creates the engine. [bufferSize] left null is SoLoud's default of 2048
  /// frames; [renderAheadFrames] and [devicePeriodFrames] left null follow
  /// the buffer (see each of them).
  SoloudAudioEngine({
    this.maxActiveVoices = 32,
    this.pauseWhenBackgrounded = true,
    int? bufferSize,
    int? renderAheadFrames,
    int? devicePeriodFrames,
    this.lowLatency,
  }) : bufferSize = bufferSize ?? _defaultBufferSize,
       renderAheadFrames =
           renderAheadFrames ?? bufferSize ?? _defaultBufferSize,
       devicePeriodFrames =
           devicePeriodFrames ??
           _devicePeriodFor(bufferSize ?? _defaultBufferSize);

  /// Maximum simultaneous voices. SoLoud's default of 16 is low for
  /// scenes with many emitters.
  final int maxActiveVoices;

  /// Whether to silence the engine and stop the output device while the app
  /// is in the background (see "Buses and the output device" above).
  final bool pauseWhenBackgrounded;

  /// Mix buffer size in frames: 2048 by default (about 46 ms at 44.1 kHz),
  /// SoLoud's own default.
  ///
  /// A smaller buffer raises the risk of crackling, above all on mobile,
  /// and is not needed for reactive sounds: the render-ahead ring starts
  /// them about one device period after they are played whatever this size
  /// is (see "Low latency" above).
  final int bufferSize;

  /// How many frames the engine mixes ahead into its render-ahead ring: as
  /// many as [bufferSize] by default, 0 to leave the ring off.
  ///
  /// With the ring on, a new sound is mixed into audio that is not played
  /// yet, so it starts about one [devicePeriodFrames] after it was played
  /// whatever [bufferSize] is. Native only; ignored on the web.
  final int renderAheadFrames;

  /// The output device period in frames used with the render-ahead ring: by
  /// default a quarter of [bufferSize], kept between 128 and 512 frames
  /// (512 frames, about 12 ms at 44.1 kHz, with the default buffer).
  ///
  /// Native only; ignored on the web.
  final int devicePeriodFrames;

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

  // The device period used with a mix buffer of [bufferSize] frames. A new
  // sound is heard about one period after it is played, and the device
  // asks for audio once per period: a quarter of the buffer keeps both
  // small, down to 128 frames and up to flutter_soloud's own default.
  static int _devicePeriodFor(int bufferSize) =>
      math.min(bufferSize, (bufferSize ~/ 4).clamp(128, 512));

  final sl.SoLoud _soloud = sl.SoLoud.instance;
  final Completer<void> _ready = Completer<void>();
  bool _observing = false;

  // Every bus of this engine, the master first, in creation order, so a
  // parent always comes before its children.
  final List<SoloudAudioBus> _buses = [];
  late final SoloudAudioBus _master = _track(
    SoloudAudioBus._(this, 'master', null),
  );
  final Set<SoloudAudioVoice> _liveVoices = {};

  SoloudAudioBus _track(SoloudAudioBus bus) {
    _buses.add(bus);
    return bus;
  }

  @override
  String get backendName => 'soloud';

  /// The SoLoud engine this backend drives, for everything the flutter_scene
  /// audio contract does not cover; null until the engine has loaded.
  ///
  /// The whole flutter_soloud API is reachable through it (filters,
  /// waveforms, streams, visualization, scheduling, ...), and the engine's
  /// own objects expose their native counterparts: [SoloudAudioClip.source],
  /// [SoloudAudioVoice.handle] and [SoloudAudioBus.bus].
  ///
  /// The engine owns part of SoLoud's state. Calling it directly works as
  /// long as these hold:
  ///
  /// * Do not call `init()` or `deinit()`: the engine and its clips would
  ///   stop working until the scene recreates them.
  /// * Leave `set3dAutoUpdate` alone. The engine turns it off and calls
  ///   `update3dAudio()` once per frame, so a 3D setter called directly
  ///   takes effect at the next frame.
  /// * Positions and directions are in the scene's space: right-handed,
  ///   with -Z forward.
  /// * A sound played directly goes to the output outside the engine's
  ///   buses, so the master volume and the background pause do not reach
  ///   it. Pass a bus's `busId` (see [SoloudAudioBus.bus]) to route it.
  /// * At the voice limit SoLoud may stop such a voice to make room;
  ///   protect the ones that must keep playing with `setProtectVoice`.
  /// * The 3D defaults of a clip's [SoloudAudioClip.source] are set by the
  ///   engine before each positional voice it starts, so a voice played
  ///   directly from that sound starts with the last voice's attenuation.
  sl.SoLoud? get system => _ready.isCompleted ? _soloud : null;

  @override
  AudioBus get masterBus => _master;

  @override
  AudioBus onCreateBus(String name, AudioBus parent) {
    final bus = _track(SoloudAudioBus._(this, name, parent as SoloudAudioBus));
    if (_ready.isCompleted && isMounted) bus._running();
    return bus;
  }

  @override
  Future<void> onLoad() async {
    // A component unmounted before its load completed loads again on its
    // next mount.
    if (_ready.isCompleted) return;
    if (!_soloud.isInitialized) {
      await _soloud.init(
        bufferSize: bufferSize,
        lowLatency: lowLatency ?? _defaultLowLatency,
        renderAheadFrames: renderAheadFrames,
        devicePeriodFrames: renderAheadFrames > 0 ? devicePeriodFrames : null,
      );
    }
    _activate();
    WidgetsBinding.instance.addObserver(this);
    _observing = true;
    _ready.complete();
  }

  @override
  void onMount() {
    // The first mount activates the engine once SoLoud is ready, in onLoad.
    if (_ready.isCompleted) _activate();
  }

  void _activate() {
    _soloud
      ..set3dAutoUpdate(false)
      ..set3dSoundSpeed(soundSpeed);
    _startBuses();
  }

  /// SoLoud's engine time: the clock of the mixer, which advances with the
  /// audio it mixes, and only while the output device runs.
  @override
  Duration get clock =>
      _soloud.isInitialized ? _soloud.getEngineTime() : super.clock;

  /// The engine time of the sample that is reaching the output device now.
  /// It is behind [clock] by the depth of the render-ahead ring, and equal
  /// to it without the ring and on the web.
  @override
  Duration get playheadTime =>
      _soloud.isInitialized ? _soloud.getPlayheadTime() : super.playheadTime;

  /// What SoLoud mixes ahead (the render-ahead ring, when it is on) plus
  /// the delay the system reports for the output device and its route,
  /// such as a Bluetooth headset.
  @override
  Duration get outputLatency => _soloud.isInitialized
      ? _soloud.getOutputLatency() + _soloud.getHardwareOutputLatency()
      : Duration.zero;

  /// SoLoud's engine time is an audio clock, on native and on the web.
  @override
  bool get hasAudioClock => true;

  @override
  void onSoundSpeedChanged(double speed) {
    if (_ready.isCompleted && _soloud.isInitialized) {
      _soloud.set3dSoundSpeed(speed);
    }
  }

  @override
  void onUnmount() {
    for (final voice in _liveVoices.toList()) {
      voice.stop();
    }
    _liveVoices.clear();
    // Children first: disposing a bus also stops the buses inside it.
    for (final bus in _buses.reversed) {
      bus._dispose();
    }
    _updateVoiceLimit();
    if (_soloud.isInitialized) _soloud.set3dAutoUpdate(true);
  }

  void _startBuses() {
    // The master bus starts with the engine, not with the first sound:
    // starting it changes what the render-ahead ring holds, so a sound that
    // starts it cannot be mixed into the ring and is heard a whole ring late.
    _master._running();
    for (final bus in _buses) {
      bus._running();
    }
  }

  // The buses are voices too, so they come on top of maxActiveVoices.
  void _updateVoiceLimit() {
    if (!_soloud.isInitialized) return;
    final running = _buses.where((bus) => bus._bus != null).length;
    _soloud.setMaxActiveVoiceCount(
      (maxActiveVoices + running).clamp(1, _maxVoiceCount),
    );
  }

  // SoLoud ignores a voice limit above this.
  static const int _maxVoiceCount = 1023;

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

  /// Loads [assetKey] as a sound that SoLoud decodes from disk while it
  /// plays (`LoadMode.disk`), or shares the one already loaded that way.
  ///
  /// What flutter_soloud says about such sounds applies:
  ///
  /// * The asset is copied to a temporary file and played from there. A
  ///   mobile OS may purge that file between the load and a later play,
  ///   which then throws.
  /// * On the web there is no disk: the clip keeps its compressed bytes in
  ///   memory, and each voice decodes them while it plays.
  /// * M4A and MP4 stream only on Android, iOS and macOS. Elsewhere, the
  ///   web included, they are decoded when loaded, and so is AAC.
  /// * [playRepeating] repeats a streamed clip with scheduled one-shots,
  ///   since only a clip held decoded in memory repeats natively.
  ///
  /// The same asset loaded with [loadClip] is a separate, decoded sound.
  @override
  Future<AudioClip> loadStreamedClip(String assetKey) => _loadShared(
    ('stream', assetKey),
    () => _soloud.loadAsset(assetKey, mode: sl.LoadMode.disk),
    streaming: true,
  );

  /// Downloads [url] with flutter_soloud's `loadUrl`, or shares the sound
  /// already loaded for it in the same mode.
  ///
  /// With [streaming] the download is decoded while it plays, from a
  /// temporary file where there is a disk, with the limits of
  /// [loadStreamedClip].
  ///
  /// This is SoLoud API. Code that targets any backend downloads the bytes
  /// itself and calls [loadClipFromBytes].
  Future<AudioClip> loadClipFromUrl(String url, {bool streaming = false}) =>
      _loadShared(
        (streaming ? 'urlStream' : 'url', url),
        () => _soloud.loadUrl(
          url,
          mode: streaming ? sl.LoadMode.disk : sl.LoadMode.memory,
        ),
        streaming: streaming,
      );

  Future<AudioClip> _loadShared(
    _ClipKey key,
    Future<sl.AudioSource> Function() load, {
    bool streaming = false,
  }) async {
    await _ready.future;
    final source = await _sources.acquire(key, load);
    return SoloudAudioClip._(
      this,
      key,
      source,
      _soloud.getLength(source),
      isStreaming: streaming,
    );
  }

  /// Plays [clip] again and again (see [AudioEngine.playRepeating]) as one
  /// native voice: SoLoud starts every pass itself, on its exact sample, so
  /// neither the frame rate nor the mix buffer moves it.
  ///
  /// [every] is the time between two passes at the [pitch] the voice starts
  /// with; changing the pitch afterwards, as a Doppler shift does, changes
  /// the cadence with it.
  ///
  /// This uses the `repeatEvery` argument of flutter_soloud's
  /// `playScheduled` and `play3dScheduled`, which throw for an [every] that
  /// is not positive, is shorter than one frame of the clip, or would make
  /// more than 256 passes sound at once. A streamed [clip] (see
  /// [loadStreamedClip]) cannot repeat natively, so it gets the contract's
  /// scheduled one-shots, still exact on SoLoud's audio clock.
  @override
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
    if (clip is SoloudAudioClip && clip.isStreaming) {
      return super.playRepeating(
        clip,
        every: every,
        position: position,
        volume: volume,
        pitch: pitch,
        bus: bus,
        attenuation: attenuation,
        priority: priority,
      );
    }
    final voice = createVoice(clip) as SoloudAudioVoice
      ..volume = volume
      ..pitch = pitch
      ..priority = priority
      ..setBus(bus)
      ..setPositional(position != null)
      .._repeatEvery = every;
    if (position != null) {
      voice.update3d(
        position,
        Vector3.zero(),
        attenuation ?? SoloudAudioVoice._defaultAttenuation,
      );
    }
    voice.start();
    return voice;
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

  // Last listener pose pushed natively, so a listener that has not moved
  // (the common static-camera case) costs no native call.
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

  // Applies the 3D state stored during the frame, by the listener sync, the
  // sources and any direct SoLoud call, in one pass over the 3D voices.
  @override
  void onFrameCommit(double deltaSeconds) {
    _liveVoices.removeWhere((voice) => !voice.isPlaying);
    if (_soloud.isInitialized) _soloud.update3dAudio();
  }

  bool _backgrounded = false;

  // Stops and starts of the output device run one after the other. Each
  // runs off the UI thread in flutter_soloud, and a start asked while a stop
  // is still under way can be overtaken by it, which leaves the device
  // stopped: an app sent to the background and brought straight back would
  // stay silent.
  Future<void> _deviceChange = Future<void>.value();

  void _queueDeviceChange(Future<void> Function() change) {
    _deviceChange = _deviceChange.then((_) async {
      if (!_soloud.isInitialized) return;
      try {
        await change();
      } on Object catch (error) {
        debugPrint(
          'SoloudAudioEngine: the output device change failed: $error',
        );
      }
    });
  }

  // Pausing the master bus silences every voice of the engine, also one
  // started while in the background, and leaves the pause state of each
  // voice alone, so a voice the app paused stays paused afterwards. The bus
  // voices keep the device running, so it is stopped explicitly.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!pauseWhenBackgrounded || !_soloud.isInitialized) return;
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        if (_backgrounded) return;
        _backgrounded = true;
        _master._setSystemPaused(true);
        _queueDeviceChange(() => _soloud.stopAudioDevice(force: true));
      case AppLifecycleState.resumed:
        if (!_backgrounded) return;
        _backgrounded = false;
        _master._setSystemPaused(false);
        _queueDeviceChange(_soloud.startAudioDevice);
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }
}

/// A SoLoud mixing bus.
///
/// Each bus is a native flutter_soloud `Bus` playing inside its parent's,
/// the master bus at the root. A volume change is one call on the bus
/// voice, and applies to every voice routed through the bus and its
/// children.
class SoloudAudioBus extends AudioBus {
  SoloudAudioBus._(this._engine, this.name, this._parent);

  final SoloudAudioEngine _engine;

  @override
  final String name;

  final SoloudAudioBus? _parent;

  @override
  AudioBus? get parent => _parent;

  // The native bus while it runs: created when the engine is ready, disposed
  // when it unmounts.
  sl.Bus? _bus;

  /// The native flutter_soloud bus, or null while the engine is not loaded
  /// or not mounted.
  ///
  /// Use it with [SoloudAudioEngine.system] for what the contract does not
  /// cover: `bus.filters` for effects on everything routed through the bus,
  /// `bus.busId` to play a sound into it directly, or its visualization.
  /// Do not dispose it: the engine owns it, and creates a new one after
  /// SoLoud is re-initialized.
  sl.Bus? get bus => _bus;

  double _volume = 1.0;

  @override
  double get volume => _volume;

  @override
  set volume(double value) {
    _volume = value;
    final handle = _bus?.soundHandle;
    if (handle != null && _engine._soloud.isInitialized) {
      _engine._soloud.setVolume(handle, value);
    }
  }

  // The voice of the native bus, when it can take a command.
  sl.SoundHandle? get _liveHandle {
    final handle = _bus?.soundHandle;
    final soloud = _engine._soloud;
    return handle != null &&
            soloud.isInitialized &&
            soloud.getIsValidVoiceHandle(handle)
        ? handle
        : null;
  }

  /// Fades the bus volume inside SoLoud, with no per-frame call. While the
  /// bus is not running the volume is set at once.
  @override
  void fadeVolume(double to, Duration duration) {
    _volume = to;
    final handle = _liveHandle;
    if (handle == null) return;
    if (duration > Duration.zero) {
      _engine._soloud.fadeVolume(handle, to, duration);
    } else {
      _engine._soloud.setVolume(handle, to);
    }
  }

  /// Swings [volume] between [from] and [to] and back once every [period],
  /// inside SoLoud, until [volume] is set or faded. Does nothing while the
  /// bus is not running.
  void oscillateVolume(double from, double to, Duration period) {
    final handle = _liveHandle;
    if (handle != null) {
      _engine._soloud.oscillateVolume(handle, from, to, period);
    }
  }

  // Returns the native bus, playing inside its parent's, and starts it (or
  // starts it again) when needed: on the first use, after the app
  // re-initialized SoLoud (which invalidates every bus), or after its voice
  // was stopped from outside the engine.
  sl.Bus _running() {
    final soloud = _engine._soloud;
    final parent = _parent?._running();
    var bus = _bus;
    if (bus != null &&
        bus.isActive &&
        soloud.getIsValidVoiceHandle(bus.soundHandle!)) {
      return bus;
    }
    if (bus == null || !bus.isActive) {
      bus = soloud.createMixingBus(name: name);
      _bus = bus;
      _leavingFilters.clear();
    }
    // SoLoud protects a bus voice itself: the voice limit never stops it.
    final handle = bus.playOnEngine(
      volume: _volume,
      paused: _userPaused || _systemPaused,
    );
    parent?.annexSound(handle);
    _engine._updateVoiceLimit();
    // A bus that was started, or started again, has no filter yet: they go
    // on in the order of effects.
    for (final effect in effects) {
      _effectBindings[effect]?.apply(bus);
    }
    _startAnalysis(bus);
    return bus;
  }

  final Map<AudioEffect, _SoloudEffectBinding> _effectBindings = {};

  // The filters of the native bus that are fading out, each with the
  // removal it waits for. SoLoud still reports them active, at their index.
  final Map<_NativeFilter, Future<void>> _leavingFilters = {};

  // How long an effect added to or removed from a bus that plays takes to
  // fade in or out: long enough to remove the click, too short to be heard.
  static const Duration _effectFade = Duration(milliseconds: 20);

  // The filters SoLoud takes on a bus.
  static const int _maxFilters = 8;

  /// Starts [effect] as a flutter_soloud filter of the native bus. Its
  /// parameters are set and faded inside SoLoud, and
  /// [oscillateEffectParameter] swings one.
  ///
  /// SoLoud's limits apply. A bus takes one effect of each kind, and
  /// [LowPassEffect] and [HighPassEffect] count as one kind, since both are
  /// the same filter. A bus takes at most 8 effects. A [ReverbEffect] needs
  /// a stereo output. An [EqEffect] band tops out at about +12 dB.
  ///
  /// The filter goes at the position of the effect in [effects]: in front
  /// of the filter of the effect that follows it there, or last. Filters the
  /// app added itself through `bus.filters` keep their place.
  ///
  /// On a bus that plays, an effect added or removed fades in or out over
  /// 20 milliseconds, so the change has no click. A removed filter keeps its
  /// place among the 8 during that time.
  ///
  /// Throws [StateError] for a second effect of a kind. The other SoLoud
  /// filters (lo-fi, flanger, pitch shift and so on) are in `bus.filters`
  /// of [bus].
  @override
  AudioEffectBinding onAttachEffect(AudioEffect effect) {
    final binding = _SoloudEffectBinding(this, effect);
    if (_effectBindings.values.any((other) => other.kind == binding.kind)) {
      throw StateError(
        'The bus "$name" already has ${binding.kind.description}: a SoLoud '
        'bus takes one of each.',
      );
    }
    final bus = _liveHandle == null ? null : _bus;
    if (bus != null) {
      // Before the index is read: cutting a filter moves the later ones.
      if (!_leavingFilters.containsKey(binding.kind)) _makeRoomForFilter(bus);
      final revived = binding.apply(
        bus,
        index: _nativeIndexOfNext(effect, bus),
        fade: _effectFade,
      );
      // A filter that was fading out is back at its old place.
      if (revived) _placeFilter(effect, binding.filterOn(bus), bus);
    }
    _effectBindings[effect] = binding;
    return binding;
  }

  /// Moves the filter of [effect] in front of the filter of the effect that
  /// now follows it in [effects], or after the last filter of the bus. The
  /// filter keeps its parameter values and its running fades and
  /// oscillations.
  @override
  void onMoveEffect(AudioEffect effect) {
    final binding = _effectBindings[effect];
    final bus = _liveHandle == null ? null : _bus;
    if (binding != null && bus != null) {
      _placeFilter(effect, binding.filterOn(bus), bus);
    }
  }

  // Moves [filter], the one of [effect], to the place of [effect] in
  // [effects] (see [onMoveEffect]).
  void _placeFilter(AudioEffect effect, sl.FilterBase filter, sl.Bus bus) {
    final current = filter.index;
    if (current < 0) return;
    final next = _nativeIndexOfNext(effect, bus);
    final target = next == null
        ? _lastFilterIndex(bus)
        // Taken out first, the filter leaves a gap before a later one.
        : (next > current ? next - 1 : next);
    if (target != current) filter.moveTo(target);
  }

  // The native index of the filter of the first effect after [effect] in
  // [effects] that has one, or null when none does.
  int? _nativeIndexOfNext(AudioEffect effect, sl.Bus bus) {
    final list = effects;
    for (var i = list.indexOf(effect) + 1; i < list.length; i++) {
      final index = _effectBindings[list[i]]?.filterOn(bus).index ?? -1;
      if (index >= 0) return index;
    }
    return null;
  }

  // Cuts the filters that are fading out when [bus] has no room for one
  // more: they still count among the filters SoLoud takes.
  void _makeRoomForFilter(sl.Bus bus) {
    if (_leavingFilters.isEmpty || _lastFilterIndex(bus) + 1 < _maxFilters) {
      return;
    }
    for (final kind in _leavingFilters.keys) {
      final filter = kind.filterOf(bus);
      if (filter.isActive) unawaited(filter.deactivate());
    }
    _leavingFilters.clear();
  }

  // The index of the last filter on [bus]. Custom filters the app added
  // itself are not counted.
  static int _lastFilterIndex(sl.Bus bus) {
    final filters = bus.filters;
    return <sl.FilterBase>[
      filters.biquadResonantFilter,
      filters.echoFilter,
      filters.lofiFilter,
      filters.flangerFilter,
      filters.bassBoostFilter,
      filters.waveShaperFilter,
      filters.robotizeFilter,
      filters.freeverbFilter,
      filters.pitchShiftFilter,
      filters.limiterFilter,
      filters.compressorFilter,
      filters.parametricEqFilter,
      filters.amplitudeModulatorFilter,
    ].map((filter) => filter.index).reduce(math.max);
  }

  /// Swings [parameter], of an effect on this bus, between [from] and [to]
  /// and back once every [period], inside SoLoud, until it is set or
  /// faded: a filter sweep that repeats. Does nothing while the bus is not
  /// running.
  ///
  /// Throws [ArgumentError] if the effect of [parameter] is not on this bus.
  void oscillateEffectParameter(
    AudioEffectParameter parameter,
    double from,
    double to,
    Duration period,
  ) {
    final binding = _effectBindings[parameter.effect];
    if (binding == null) {
      throw ArgumentError.value(
        parameter.name,
        'parameter',
        'Its effect is not on the bus "$name".',
      );
    }
    binding.oscillateParameter(
      parameter,
      from.clamp(parameter.min, parameter.max),
      to.clamp(parameter.min, parameter.max),
      period,
    );
  }

  @override
  void onDetachEffect(AudioEffect effect) {
    final binding = _effectBindings.remove(effect);
    final bus = _bus;
    if (binding == null || bus == null || !bus.isActive) return;
    final filter = binding.filterOn(bus);
    if (!filter.isActive) return;
    final removal = filter.deactivate(fade: _effectFade);
    // SoLoud removes the filter at once when nothing plays through it.
    if (!filter.isActive) return;
    final kind = binding.kind;
    _leavingFilters[kind] = removal;
    removal.whenComplete(() {
      if (identical(_leavingFilters[kind], removal)) {
        _leavingFilters.remove(kind);
      }
    }).ignore();
  }

  void _dispose() {
    _stopAnalysis();
    _appSmoothing = null;
    _leavingFilters.clear();
    final bus = _bus;
    _bus = null;
    // An inactive bus was invalidated by a re-init of SoLoud.
    if (bus != null && bus.isActive) unawaited(bus.dispose());
  }

  // The analyzers of this bus. They share one native analysis, with the
  // settings of the first.
  final List<_SoloudAnalyzer> _analyzers = [];
  StreamSubscription<sl.AudioVisualizationData>? _analysis;
  // The native bus whose FFT smoothing the analysis turned off, with the
  // factors the app had given it (null for none), to put back after.
  ({sl.Bus bus, double? smooth, double? attack})? _appSmoothing;

  /// Analyzes the bus with flutter_soloud's bus visualization: what leaves
  /// the bus, after its filters and its volume, in time with what is heard.
  /// A new window comes every device period.
  ///
  /// The analyzers of a bus share one native analysis: a second one with
  /// the same settings costs nothing more. While one is running, creating
  /// one with another [windowSize] or [fft] throws [StateError]. The
  /// analysis uses the visualization of [bus]: do not change it directly
  /// while an analyzer runs.
  ///
  /// Each analyzer smooths its own data, with its `attack` and `release`,
  /// so the FFT smoothing of [bus] is off while it has an analyzer
  /// (`Bus.setFftSmoothing(0)`), and back to what the app had given it
  /// after. flutter_soloud's shared smoothing (`SoLoud.setFftSmoothing`)
  /// and the other visualizations stay as the app set them.
  @override
  AudioAnalyzer onCreateAnalyzer({required int windowSize, required bool fft}) {
    if (_analyzers.isNotEmpty) {
      final running = _analyzers.first;
      if (running.windowSize != windowSize || running.hasFft != fft) {
        throw StateError(
          'The bus "$name" is analyzed with a window of '
          '${running.windowSize}${running.hasFft ? '' : ' without the FFT'}. '
          'Dispose its analyzers first, or use the same settings.',
        );
      }
    }
    final analyzer = _SoloudAnalyzer(this, windowSize: windowSize, fft: fft);
    _analyzers.add(analyzer);
    if (_analyzers.length == 1) {
      final bus = _liveHandle == null ? null : _bus;
      if (bus != null) _startAnalysis(bus);
    }
    return analyzer;
  }

  void _startAnalysis(sl.Bus bus) {
    if (_analyzers.isEmpty) return;
    final settings = _analyzers.first;
    // The analyzers smooth the data themselves. A bus that plays again is
    // the same native bus, whose factors are already kept.
    if (!identical(_appSmoothing?.bus, bus)) {
      _appSmoothing = (
        bus: bus,
        smooth: bus.fftSmoothing,
        attack: bus.fftAttack,
      );
    }
    bus.setFftSmoothing(0);
    bus.setVisualizationEnabled(
      true,
      windowSize: settings.windowSize,
      kind: settings.hasFft
          ? sl.VisualizationKind.waveAndFft
          : sl.VisualizationKind.wave,
    );
    unawaited(_analysis?.cancel());
    _analysis = bus.audioVisualizationEvents.listen(_onWindow);
  }

  void _stopAnalysis() {
    unawaited(_analysis?.cancel());
    _analysis = null;
    for (final analyzer in _analyzers) {
      analyzer._silence();
    }
  }

  void _onWindow(sl.AudioVisualizationData data) {
    // A window already on its way when the bus was paused.
    if (_userPaused || _systemPaused) return;
    final wave = data.waveData;
    if (wave == null) return;
    for (final analyzer in _analyzers) {
      analyzer._push(wave, data.fftData);
    }
  }

  void _removeAnalyzer(_SoloudAnalyzer analyzer) {
    if (!_analyzers.remove(analyzer) || _analyzers.isNotEmpty) return;
    unawaited(_analysis?.cancel());
    _analysis = null;
    final bus = _bus;
    if (bus != null && bus.isActive) {
      bus.setVisualizationEnabled(false);
      // The smoothing the app had on this bus, or the shared one again, for
      // a visualization of the app's own.
      final app = _appSmoothing;
      if (app != null && identical(app.bus, bus)) {
        final smooth = app.smooth;
        if (smooth == null) {
          bus.resetFftSmoothing();
        } else {
          bus.setFftSmoothing(smooth, attack: app.attack ?? 0);
        }
      }
    }
    _appSmoothing = null;
  }

  // Paused by the app with pause(), and by the engine while the app is in
  // the background. Either one holds the bus.
  bool _userPaused = false;
  bool _systemPaused = false;

  /// Pauses the native bus voice, in one call: every voice routed through
  /// the bus and the buses inside it stops being mixed, and goes on from
  /// where it was at [resume].
  @override
  void pause() {
    _userPaused = true;
    _applyPause();
  }

  @override
  void resume() {
    _userPaused = false;
    _applyPause();
  }

  @override
  bool get isPaused => _userPaused;

  void _setSystemPaused(bool paused) {
    _systemPaused = paused;
    _applyPause();
  }

  void _applyPause() {
    final paused = _userPaused || _systemPaused;
    final handle = _liveHandle;
    if (handle != null) {
      _engine._soloud.setPause(handle, paused);
    }
    if (paused) {
      for (final analyzer in _analyzers) {
        analyzer._silence();
      }
    }
  }
}

// Reads the windows of its bus's native analysis.
class _SoloudAnalyzer extends AudioAnalyzer {
  _SoloudAnalyzer(this._owner, {required super.windowSize, required super.fft})
    : super(sampleRate: 44100);

  final SoloudAudioBus _owner;

  // A bus mixes at the engine's rate.
  @override
  double get sampleRate {
    final soloud = _owner._engine._soloud;
    return soloud.isInitialized ? soloud.sampleRate.toDouble() : 44100;
  }

  void _push(Float32List wave, Float32List? fft) {
    // Windows of other settings, from a visualization set directly.
    if (wave.length != windowSize) return;
    if (hasFft && fft?.length != windowSize ~/ 2) return;
    publish(wave, fft);
  }

  void _silence() => publishSilence();

  @override
  void onDispose() => _owner._removeAnalyzer(this);
}

/// The flutter_soloud filter an effect is played with.
enum _NativeFilter {
  biquad('a low-pass or a high-pass'),
  freeverb('a reverb'),
  echo('an echo'),
  limiter('a limiter'),
  compressor('a compressor'),
  equalizer('an equalizer');

  const _NativeFilter(this.description);

  /// For messages, with its article.
  final String description;

  /// This filter on [bus].
  sl.FilterBase filterOf(sl.Bus bus) => switch (this) {
    biquad => bus.filters.biquadResonantFilter,
    freeverb => bus.filters.freeverbFilter,
    echo => bus.filters.echoFilter,
    limiter => bus.filters.limiterFilter,
    compressor => bus.filters.compressorFilter,
    equalizer => bus.filters.parametricEqFilter,
  };
}

// Plays one effect as a flutter_soloud filter of a bus.
final class _SoloudEffectBinding implements AudioEffectBinding {
  _SoloudEffectBinding(this._owner, this._effect);

  final SoloudAudioBus _owner;
  final AudioEffect _effect;

  _NativeFilter get kind => switch (_effect) {
    LowPassEffect() || HighPassEffect() => _NativeFilter.biquad,
    ReverbEffect() => _NativeFilter.freeverb,
    EchoEffect() => _NativeFilter.echo,
    LimiterEffect() => _NativeFilter.limiter,
    CompressorEffect() => _NativeFilter.compressor,
    EqEffect() => _NativeFilter.equalizer,
  };

  /// The flutter_soloud filter of this effect on [bus].
  sl.FilterBase filterOn(sl.Bus bus) => kind.filterOf(bus);

  // The flutter_soloud parameter behind [parameter] on [bus].
  sl.FilterParam _native(sl.Bus bus, AudioEffectParameter parameter) {
    final filters = bus.filters;
    return switch ((_effect, parameter.name)) {
      (LowPassEffect() || HighPassEffect(), 'wet') =>
        filters.biquadResonantFilter.wet(),
      (LowPassEffect() || HighPassEffect(), 'cutoff') =>
        filters.biquadResonantFilter.frequency(),
      (LowPassEffect() || HighPassEffect(), _) =>
        filters.biquadResonantFilter.resonance(),
      (ReverbEffect(), 'wet') => filters.freeverbFilter.wet(),
      (ReverbEffect(), 'roomSize') => filters.freeverbFilter.roomSize(),
      (ReverbEffect(), _) => filters.freeverbFilter.damp(),
      (EchoEffect(), 'wet') => filters.echoFilter.wet(),
      (EchoEffect(), 'delay') => filters.echoFilter.delay(),
      (EchoEffect(), _) => filters.echoFilter.decay(),
      (LimiterEffect(), 'wet') => filters.limiterFilter.wet(),
      (LimiterEffect(), 'threshold') => filters.limiterFilter.threshold(),
      (LimiterEffect(), _) => filters.limiterFilter.outputCeiling(),
      (CompressorEffect(), 'wet') => filters.compressorFilter.wet(),
      (CompressorEffect(), 'threshold') => filters.compressorFilter.threshold(),
      (CompressorEffect(), 'ratio') => filters.compressorFilter.ratio(),
      (CompressorEffect(), _) => filters.compressorFilter.makeupGain(),
      (EqEffect(), 'wet') => filters.parametricEqFilter.wet(),
      (EqEffect(), 'low') => filters.parametricEqFilter.bandGain(0),
      (EqEffect(), 'mid') => filters.parametricEqFilter.bandGain(1),
      (EqEffect(), _) => filters.parametricEqFilter.bandGain(2),
    };
  }

  // [value] of [parameter] as the flutter_soloud filter takes it: within
  // the biquad's range, and the equalizer's gains linear.
  double _toNative(AudioEffectParameter parameter, double value) =>
      switch ((_effect, parameter.name)) {
        (LowPassEffect() || HighPassEffect(), 'cutoff') => math.min(
          value,
          sl.BiquadResonantEnum.frequency.max,
        ),
        (EqEffect(), 'low' || 'mid' || 'high') =>
          math.pow(10, value / 20).toDouble().clamp(0, _eqMaxGain),
        _ => value,
      };

  static final double _eqMaxGain = sl.ParametricEqParam.getMax(
    sl.ParametricEqParam.bandGain(0),
  );

  // The native bus while its parameters can be reached: they need the bus
  // to be playing.
  sl.Bus? get _bus => _owner._liveHandle == null ? null : _owner._bus;

  /// Activates the filter on [bus], which is playing, at [index] in its
  /// stack (last when null), with the values the effect's parameters have,
  /// fading it in over [fade].
  ///
  /// Returns whether the filter was fading out: it then fades back in at
  /// its old place, and [index] is not used.
  bool apply(sl.Bus bus, {int? index, Duration fade = Duration.zero}) {
    final filter = filterOn(bus);
    // A filter that fades out still reads as active, and is removed at the
    // end of its fade unless it is activated again.
    final revived = _owner._leavingFilters.remove(kind) != null;
    if (revived || !filter.isActive) {
      filter.activate(index: index, fade: fade);
    }
    if (kind == _NativeFilter.biquad) {
      // 0 is a low-pass, 1 a high-pass.
      bus.filters.biquadResonantFilter.type().value = _effect is HighPassEffect
          ? 1
          : 0;
    }
    for (final parameter in _effect.parameters) {
      _native(bus, parameter).value = _toNative(parameter, parameter.value);
    }
    return revived;
  }

  @override
  void setParameter(AudioEffectParameter parameter, double value) {
    final bus = _bus;
    if (bus != null) {
      _native(bus, parameter).value = _toNative(parameter, value);
    }
  }

  @override
  void fadeParameter(
    AudioEffectParameter parameter,
    double to,
    Duration duration,
  ) {
    final bus = _bus;
    if (bus == null) return;
    final native = _native(bus, parameter);
    final target = _toNative(parameter, to);
    if (duration > Duration.zero) {
      native.fadeFilterParameter(to: target, time: duration);
    } else {
      native.value = target;
    }
  }

  // Swings [parameter] between [from] and [to] once every [period].
  void oscillateParameter(
    AudioEffectParameter parameter,
    double from,
    double to,
    Duration period,
  ) {
    final bus = _bus;
    if (bus == null) return;
    _native(bus, parameter).oscillateFilterParameter(
      from: _toNative(parameter, from),
      to: _toNative(parameter, to),
      time: period,
    );
  }
}

/// Identifies a shared sound: where it was loaded from, and its key.
typedef _ClipKey = (String kind, String key);

/// A clip decoded by SoLoud.
///
/// Clips loaded for the same asset key share one decoded [source].
class SoloudAudioClip extends AudioClip {
  SoloudAudioClip._(
    this._engine,
    this._key,
    this.source,
    this._duration, {
    this.isStreaming = false,
  });

  @override
  final bool isStreaming;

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
class SoloudAudioVoice extends AudioVoice {
  SoloudAudioVoice._(this._engine, this._clip);

  final SoloudAudioEngine _engine;
  final SoloudAudioClip _clip;

  sl.SoundHandle? _handle;

  /// The flutter_soloud handle of this voice while it plays, or null before
  /// [start] and after the voice ended.
  ///
  /// Use it with [SoloudAudioEngine.system] for what the contract does not
  /// cover, such as fades, filters on the voice, or a loop region.
  sl.SoundHandle? get handle => isPlaying ? _handle : null;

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

  // When set, the voice starts the clip again at this period until it is
  // stopped (see SoloudAudioEngine.playRepeating).
  Duration? _repeatEvery;

  // The attenuation of the last update3d, also the one received before
  // start(). Null until the first update3d: a positional voice started
  // without one uses the contract's defaults.
  AudioAttenuation? _attenuation;

  // Last attenuation values pushed natively, to skip the extra FFI
  // calls on the steady-state path.
  double? _appliedMin, _appliedMax, _appliedRolloffFactor, _appliedDoppler;
  AudioRolloff? _appliedRolloff;

  // flutter_soloud keeps the handles of a sound's playing voices in
  // AudioSource.handles, from its voice-ended event, so this costs no native
  // call. A play that started no voice (at the voice limit) never joins it.
  @override
  bool get isPlaying {
    if (_stopped || _finished) return false;
    final handle = _handle;
    if (handle != null && !_clip.source.handles.contains(handle)) {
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
    final bus = (_bus ?? _engine._master)._running();
    final repeats = _repeatEvery;
    // A repeating voice does not loop.
    final loops = _looping && repeats == null;
    final sl.SoundHandle handle;
    if (_positional) {
      // The 3D settings go on the sound right before play3d, so the new
      // voice copies them when it is created and has them from its first
      // sample. Setting them on the handle afterwards would leave a moment
      // with SoLoud's defaults (no distance attenuation), and a paused start
      // would lose the render-ahead low-latency start when unpaused.
      _applySoundDefaults(soloud, source, _attenuation ?? _defaultAttenuation);
      // A plain play starts at the next mix buffer. A start time or a
      // repetition goes through the scheduled play, which places the sound
      // on the engine clock; a time of zero there is as soon as possible.
      handle = _startAt == null && repeats == null
          ? bus.play3d(
              source,
              _position.x,
              _position.y,
              _position.z,
              velX: _velocity.x,
              velY: _velocity.y,
              velZ: _velocity.z,
              volume: _volume,
              looping: _looping,
              loopingStartAt: _loopStart,
              loopingEndAt: _loopEnd,
              scale: _pitch,
            )
          : bus.play3dScheduled(
              source,
              _startAt ?? Duration.zero,
              _position.x,
              _position.y,
              _position.z,
              velX: _velocity.x,
              velY: _velocity.y,
              velZ: _velocity.z,
              volume: _volume,
              looping: loops,
              loopingStartAt: _loopStart,
              loopingEndAt: _loopEnd,
              scale: _pitch,
              repeatEvery: repeats,
            );
    } else {
      handle = _startAt == null && repeats == null
          ? bus.play(
              source,
              volume: _volume,
              pan: _pan,
              looping: _looping,
              loopingStartAt: _loopStart,
              loopingEndAt: _loopEnd,
              scale: _pitch,
            )
          : bus.playScheduled(
              source,
              _startAt ?? Duration.zero,
              volume: _volume,
              pan: _pan,
              looping: loops,
              loopingStartAt: _loopStart,
              loopingEndAt: _loopEnd,
              scale: _pitch,
              repeatEvery: repeats,
            );
    }
    _handle = handle;
    _applyVoicePolicy();
    if (_paused) soloud.setPause(handle, true);
  }

  // When set, the voice starts at this time on SoLoud's engine clock.
  Duration? _startAt;

  /// Starts the voice at [time] on SoLoud's engine clock
  /// ([SoloudAudioEngine.clock]), to the sample, through flutter_soloud's
  /// `playScheduled` and `play3dScheduled`.
  @override
  void startAt(Duration time) {
    _startAt = time;
    start();
  }

  /// Stops the voice at [time] on SoLoud's engine clock, to the sample.
  /// Does nothing before [start] and after the voice ended.
  @override
  void stopAt(Duration time) {
    final handle = _handle;
    if (handle != null && isPlaying) {
      _engine._soloud.stopScheduled(handle, time);
    }
  }

  /// Starts a fade at [time] on SoLoud's engine clock. Does nothing before
  /// [start] and after the voice ended.
  @override
  void fadeAt(
    Duration time,
    double to,
    Duration duration, {
    bool thenStop = false,
  }) {
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    _volume = to;
    _engine._soloud.fadeScheduled(
      handle,
      time,
      to,
      duration,
      thenStop: thenStop,
    );
  }

  AudioPriority? _priority;

  /// Maps the priority to SoLoud's voice protection and inaudible
  /// behavior: [AudioPriority.low] is ended when inaudible,
  /// [AudioPriority.normal] waits while inaudible, [AudioPriority.high]
  /// keeps playing and is protected at the voice limit. Null keeps the
  /// engine's own policy (see "Voice limit" on [SoloudAudioEngine]).
  @override
  set priority(AudioPriority? value) {
    _priority = value;
    _applyVoicePolicy();
  }

  // See "Voice limit" on SoloudAudioEngine.
  void _applyVoicePolicy() {
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    final soloud = _engine._soloud;
    final priority = _priority;
    if (priority != null) {
      soloud
        ..setInaudibleBehavior(
          handle,
          priority == AudioPriority.high,
          priority == AudioPriority.low,
        )
        ..setProtectVoice(handle, priority == AudioPriority.high);
      return;
    }
    if (_positional) {
      // A voice that goes on by itself (a loop, a repetition) waits while it
      // is out of earshot; a one-shot ends there.
      soloud.setInaudibleBehavior(
        handle,
        false,
        !_looping && _repeatEvery == null,
      );
    } else {
      soloud.setProtectVoice(handle, true);
    }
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

  /// Pauses the voice where it is. On a sound that is playing that cut is
  /// often heard as a click: [fadeOut] with `thenPause` pauses without one.
  @override
  void pause() {
    _fadePause?.cancel();
    _paused = true;
    final handle = _handle;
    // SoLoud throws when pausing a voice that has ended.
    if (handle != null && isPlaying) _engine._soloud.setPause(handle, true);
  }

  @override
  void resume() {
    _fadePause?.cancel();
    _paused = false;
    final handle = _handle;
    // Also cancels the pause of a fade-out that is still running.
    if (handle != null && isPlaying) _engine._soloud.setPause(handle, false);
  }

  /// Stops the voice where it is. On a sound that is playing that cut is
  /// often heard as a click: [fadeOut] stops without one.
  @override
  void stop() {
    if (_stopped) return;
    _fadePause?.cancel();
    _stopped = true;
    final handle = _handle;
    if (handle != null) unawaited(_engine._soloud.stop(handle));
  }

  // Marks the voice paused at the end of a fade-out that pauses: until then
  // the contract has it playing, while SoLoud reports it paused at once.
  Timer? _fadePause;

  /// Fades to silence inside SoLoud, then stops or pauses the voice there,
  /// at the end of the fade and without a per-frame call.
  ///
  /// This is also how to stop or pause a voice without a click. [stop] and
  /// [pause] cut the sound where it is, which is often heard as a click; a
  /// short [duration] removes it:
  ///
  /// ```dart
  /// const fade = Duration(milliseconds: 20);
  /// voice.fadeOut(fade); // instead of stop()
  /// voice.fadeOut(fade, thenPause: true); // instead of pause()
  /// ```
  ///
  /// How long the fade lasts is up to the caller:
  ///
  /// * 10 to 20 milliseconds remove the click and are too short to be heard
  ///   as a fade. 20 is a safe value for any sound.
  /// * Less is often enough, about 5 for a sound without much bass: the
  ///   lower the sound, the longer the fade it needs. Use the shortest that
  ///   does not click when the sound must end at once.
  /// * A longer time is a fade out that is heard, as at the end of a piece
  ///   of music.
  ///
  /// A voice that has not started, or a [duration] of zero, stops or pauses
  /// at once. So does a voice that is not heard: a paused one, or one under
  /// a paused bus.
  ///
  /// The fade is not the [volume]: setting or fading the volume meanwhile
  /// does not end it. With the render-ahead ring it starts after the audio
  /// already mixed, one to two mix buffers after the call: with the default
  /// buffer a 20 millisecond fade ends about 70 to 100 milliseconds after
  /// it. A sound started meanwhile is not held back. For a sound that must
  /// end at once use [stop], heard about one device period after the call.
  // TODO(fade-after-start): a fade out asked for in the frame the voice
  // started cuts it at once, where a fadeVolume to zero there fades as asked.
  // Find which of the two SoLoud calls behind the stop loses the fade on a
  // voice that has not been mixed yet, and cover it in the device tests.
  @override
  void fadeOut(Duration duration, {bool thenPause = false}) {
    final handle = _handle;
    if (handle == null || !isPlaying || duration <= Duration.zero) {
      thenPause ? pause() : stop();
      return;
    }
    final soloud = _engine._soloud;
    if (thenPause) {
      soloud.setPause(handle, true, fade: duration);
      _fadePause?.cancel();
      _fadePause = Timer(duration, () => _paused = true);
    } else {
      unawaited(soloud.stop(handle, fadeOut: duration));
    }
  }

  @override
  void fadeVolume(double to, Duration duration) {
    _volume = to;
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    if (duration > Duration.zero) {
      _engine._soloud.fadeVolume(handle, to, duration);
    } else {
      _engine._soloud.setVolume(handle, to);
    }
  }

  @override
  void fadePitch(double to, Duration duration) {
    _pitch = to;
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    if (duration > Duration.zero) {
      _engine._soloud.fadeRelativePlaySpeed(handle, to, duration);
    } else {
      _engine._soloud.setRelativePlaySpeed(handle, to);
    }
  }

  @override
  void fadePan(double to, Duration duration) {
    _pan = to.clamp(-1.0, 1.0);
    final handle = _handle;
    if (handle == null || !isPlaying || _positional) return;
    if (duration > Duration.zero) {
      _engine._soloud.fadePan(handle, _pan, duration);
    } else {
      _engine._soloud.setPan(handle, _pan);
    }
  }

  /// Swings [volume] between [from] and [to] and back once every [period],
  /// inside SoLoud, until [volume] is set or faded: a tremolo. Does nothing
  /// before [start].
  void oscillateVolume(double from, double to, Duration period) {
    final handle = _handle;
    if (handle != null && isPlaying) {
      _engine._soloud.oscillateVolume(handle, from, to, period);
    }
  }

  /// Swings [pan] between [from] and [to] as [oscillateVolume] does for the
  /// volume: an auto-pan. Does nothing before [start], or on a positional
  /// voice.
  void oscillatePan(double from, double to, Duration period) {
    final handle = _handle;
    if (handle != null && isPlaying && !_positional) {
      _engine._soloud.oscillatePan(handle, from, to, period);
    }
  }

  /// Swings [pitch] between [from] and [to] as [oscillateVolume] does for
  /// the volume: a vibrato or a siren. Does nothing before [start].
  void oscillatePitch(double from, double to, Duration period) {
    final handle = _handle;
    if (handle != null && isPlaying) {
      _engine._soloud.oscillateRelativePlaySpeed(handle, from, to, period);
    }
  }

  double _pan = 0.0;

  @override
  double get pan => _pan;

  /// The pan of a flat voice, clamped to -1..1. Kept, but not heard, on a
  /// positional voice.
  @override
  set pan(double value) {
    _pan = value.clamp(-1.0, 1.0);
    final handle = _handle;
    if (handle != null && isPlaying && !_positional) {
      _engine._soloud.setPan(handle, _pan);
    }
  }

  /// Ends the repetition (see [AudioVoice.stopRepeating]). A pass SoLoud
  /// has already mixed, at most a mix buffer ahead, still plays.
  @override
  void stopRepeating() {
    if (_repeatEvery == null || _stopped) return;
    final handle = _handle;
    if (handle == null) {
      // Not started: there is no pass to let finish.
      _stopped = true;
    } else if (isPlaying) {
      _engine._soloud.stopRepeating(handle);
    }
  }

  @override
  double get volume => _volume;

  @override
  set volume(double value) {
    _volume = value;
    final handle = _handle;
    if (handle != null && isPlaying) _engine._soloud.setVolume(handle, value);
  }

  /// The playback rate, `1.0` being the clip's natural rate. SoLoud plays a
  /// pitch below 0.05, zero and negative values included, at 0.05.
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
    // A repeating voice plays until it is stopped: it has no end to loop
    // from.
    if (_repeatEvery != null) return;
    _looping = value;
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    _engine._soloud.setLooping(handle, value);
    _applyVoicePolicy();
  }

  Duration _loopStart = Duration.zero;
  Duration? _loopEnd;

  /// Sets the part of the clip a looping voice repeats, before or after
  /// [start] (flutter_soloud's loop points).
  ///
  /// Throws [ArgumentError] if [end] is not after [start].
  @override
  void setLoopRegion({Duration start = Duration.zero, Duration? end}) {
    if (end != null && end <= start) {
      throw ArgumentError.value(end, 'end', 'Must be after start ($start).');
    }
    _loopStart = start;
    _loopEnd = end;
    final handle = _handle;
    if (handle == null || !isPlaying) return;
    // The end first when the region moves later, so that the start never
    // passes it on the way.
    _engine._soloud
      ..setLoopEndPoint(handle, null)
      ..setLoopPoint(handle, start)
      ..setLoopEndPoint(handle, end);
  }

  /// How far into the clip the playback is, or [Duration.zero] before
  /// [start] and after the voice ended.
  @override
  Duration get position {
    final handle = _handle;
    return handle != null && isPlaying
        ? _engine._soloud.getPosition(handle)
        : Duration.zero;
  }

  @override
  void seek(Duration position) {
    final handle = _handle;
    if (handle != null && isPlaying) {
      unawaited(_engine._soloud.seek(handle, position));
    }
  }

  /// Routes this voice through [bus], or the master bus when null.
  ///
  /// A voice that already started moves to the new bus while it plays.
  @override
  void setBus(AudioBus? bus) {
    _bus = bus as SoloudAudioBus?;
    final handle = _handle;
    if (handle != null && isPlaying) {
      (_bus ?? _engine._master)._running().annexSound(handle);
    }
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

  // Pushes attenuation changes only; the values rarely change.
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
