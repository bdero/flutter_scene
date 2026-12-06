// Contract-level audio tests against a fake backend: engine discovery,
// listener resolution and pose math, velocity derivation, clip-source
// playback lifecycle, buses, and the fscene codec round-trip.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene/audio.dart';
import 'package:scene/scene.dart';
import 'package:scene_world_3d/src/fscene/realize/audio_codecs.dart';
import 'package:scene_world_3d/src/fscene/realize/component_codec.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

class FakeClip extends AudioClip {
  FakeClip(this.assetKey, {this.isStreaming = false});
  final String assetKey;

  @override
  final bool isStreaming;

  @override
  Duration? get duration => const Duration(seconds: 1);

  bool disposed = false;

  @override
  bool get isDisposed => disposed;

  @override
  void dispose() => disposed = true;
}

/// Records what a bus asks of its effects, as a backend would apply it.
class FakeEffectBinding implements AudioEffectBinding {
  final List<String> calls = [];

  @override
  void setParameter(AudioEffectParameter parameter, double value) =>
      calls.add('set ${parameter.name} $value');

  @override
  void fadeParameter(
    AudioEffectParameter parameter,
    double to,
    Duration duration,
  ) => calls.add('fade ${parameter.name} $to ${duration.inMilliseconds}');
}

class FakeBus extends AudioBus {
  FakeBus(this.name, this.parent, {this.hasEffects = false});

  /// Whether this bus plays effects, as a backend with them does.
  final bool hasEffects;

  /// What the effects on this bus were asked, by effect.
  final Map<AudioEffect, FakeEffectBinding> bindings = {};

  /// The hook calls, with the position of the effect in [effects] when the
  /// hook ran.
  final List<String> hookCalls = [];

  /// Whether the next attach or move fails, as a backend with no room does.
  bool refuse = false;

  String _label(AudioEffect effect) =>
      '${effect.runtimeType}@${effects.indexOf(effect)}';

  @override
  AudioEffectBinding? onAttachEffect(AudioEffect effect) {
    hookCalls.add('attach ${_label(effect)}');
    if (refuse) throw StateError('No room.');
    return hasEffects ? bindings[effect] = FakeEffectBinding() : null;
  }

  @override
  void onMoveEffect(AudioEffect effect) {
    hookCalls.add('move ${_label(effect)}');
    if (refuse) throw StateError('No room.');
  }

  @override
  void onDetachEffect(AudioEffect effect) => bindings.remove(effect);

  @override
  final String name;

  @override
  final AudioBus? parent;

  @override
  double volume = 1.0;
}

/// Publishes what a test hands it, as a backend does with its windows.
class TestAnalyzer extends AudioAnalyzer {
  TestAnalyzer({required super.windowSize, required super.sampleRate});

  int disposedCalls = 0;

  void push(Float32List wave, Float32List fft, [Duration? elapsed]) =>
      publish(wave, fft, elapsed);

  void silence() => publishSilence();

  @override
  void onDispose() => disposedCalls++;
}

class FakeVoice extends AudioVoice {
  FakeVoice(this.clip);
  final FakeClip clip;

  bool started = false;
  bool stopped = false;
  bool paused = false;
  bool finished = false;
  AudioBus? routedBus;
  bool? positionalMode;
  final List<Vector3> positions = [];
  final List<Vector3> velocities = [];
  AudioAttenuation? lastAttenuation;

  @override
  bool get isPlaying => started && !stopped && !finished;

  @override
  bool get isPaused => paused || !started;

  @override
  void start() => started = true;

  /// Whether this voice can be scheduled, as on a backend with a clock.
  bool hasClock = true;

  /// The time the voice was asked to start at, or null.
  Duration? startTime;

  @override
  void startAt(Duration time) {
    if (!hasClock) return super.startAt(time);
    startTime = time;
    started = true;
  }

  @override
  void pause() => paused = true;

  @override
  void resume() => paused = false;

  @override
  void stop() => stopped = true;

  @override
  double volume = 1.0;

  @override
  double pitch = 1.0;

  bool looping = false;

  @override
  AudioPriority? priority;

  /// The volume fades asked for, as (target, duration).
  final List<(double, Duration)> volumeFades = [];

  @override
  void fadeVolume(double to, Duration duration) {
    volumeFades.add((to, duration));
    super.fadeVolume(to, duration);
  }

  /// The fade-outs asked for, as (duration, thenPause).
  final List<(Duration, bool)> fadeOuts = [];

  @override
  void fadeOut(Duration duration, {bool thenPause = false}) {
    fadeOuts.add((duration, thenPause));
    super.fadeOut(duration, thenPause: thenPause);
  }

  Duration loopStart = Duration.zero;
  Duration? loopEnd;

  @override
  void setLoopRegion({Duration start = Duration.zero, Duration? end}) {
    loopStart = start;
    loopEnd = end;
  }

  @override
  Duration position = Duration.zero;

  @override
  void seek(Duration position) => this.position = position;

  @override
  void setBus(AudioBus? bus) => routedBus = bus;

  @override
  void setPositional(bool positional) => positionalMode = positional;

  @override
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  ) {
    positions.add(position.clone());
    velocities.add(velocity.clone());
    lastAttenuation = attenuation;
  }
}

/// Pauses only when its fade-out ends, as a backend that fades inside the
/// audio engine does.
class DeferredPauseVoice extends FakeVoice {
  DeferredPauseVoice(super.clip);

  @override
  void fadeOut(Duration duration, {bool thenPause = false}) {
    fadeOuts.add((duration, thenPause));
  }

  /// Ends a pending fade-out pause.
  void finishFade() => paused = true;
}

class FakeAudioEngine extends AudioEngine {
  /// Voices from [createVoice] defer a fade-out pause to its end.
  bool deferPause = false;

  /// Whether voices from [createVoice] can be scheduled.
  bool hasClock = true;

  @override
  bool get hasAudioClock => hasClock;

  final FakeBus master = FakeBus('master', null);
  final List<FakeVoice> voices = [];
  final List<String> loadedAssets = [];
  Vector3? listenerPosition;
  Vector3? listenerForward;
  Vector3? listenerUp;
  Vector3? listenerVelocity;
  int commits = 0;

  @override
  String get backendName => 'fake';

  @override
  AudioBus get masterBus => master;

  @override
  AudioBus onCreateBus(String name, AudioBus parent) => FakeBus(name, parent);

  @override
  Future<AudioClip> loadClip(String assetKey) async {
    loadedAssets.add(assetKey);
    return FakeClip(assetKey);
  }

  @override
  Future<AudioClip> loadStreamedClip(String assetKey) async {
    loadedAssets.add(assetKey);
    return FakeClip(assetKey, isStreaming: true);
  }

  @override
  Future<AudioClip> loadClipFromBytes(String key, Uint8List bytes) async {
    loadedAssets.add(key);
    return FakeClip(key);
  }

  @override
  AudioVoice createVoice(AudioClip clip) {
    final fake = clip as FakeClip;
    final voice = deferPause ? DeferredPauseVoice(fake) : FakeVoice(fake);
    voice.hasClock = hasClock;
    voices.add(voice);
    return voice;
  }

  @override
  void onSyncListener(
    Vector3 position,
    Vector3 forward,
    Vector3 up,
    Vector3 velocity,
  ) {
    listenerPosition = position.clone();
    listenerForward = forward.clone();
    listenerUp = up.clone();
    listenerVelocity = velocity.clone();
  }

  @override
  void onFrameCommit(double deltaSeconds) => commits++;
}

class FakeCamera extends Camera {
  @override
  Vector3 get position => Vector3(1, 2, 3);

  @override
  Vector3 get forward => Vector3(0, 0, 1);

  @override
  Vector3 get up => Vector3(0, 1, 0);

  @override
  CameraProjection get projection => PerspectiveProjection();

  @override
  Matrix4 getViewMatrix() => Matrix4.identity();
}

/// Builds root -> child, mounts an engine on the root, and returns both.
(Node, FakeAudioEngine) engineTree() {
  final root = Node();
  final engine = FakeAudioEngine();
  root.addComponent(engine);
  engine.mount();
  return (root, engine);
}

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  group('AudioEngine.findAncestor', () {
    test('resolves through ancestors and misses siblings', () {
      final (root, engine) = engineTree();
      final child = Node();
      final grandchild = Node();
      root.add(child);
      child.add(grandchild);
      expect(AudioEngine.findAncestor(grandchild), same(engine));
      expect(AudioEngine.findAncestor(Node()), isNull);
    });
  });

  group('buses', () {
    test('createBus routes into master by default and findBus resolves', () {
      final (_, engine) = engineTree();
      final sfx = engine.createBus('sfx');
      expect(sfx.parent, same(engine.masterBus));
      expect(engine.findBus('sfx'), same(sfx));
      expect(engine.findBus('master'), same(engine.masterBus));
      expect(engine.findBus('missing'), isNull);
      expect(() => engine.createBus('sfx'), throwsArgumentError);
      expect(() => engine.createBus('master'), throwsArgumentError);
    });

    test('masterVolume is the master bus volume', () {
      final (_, engine) = engineTree();
      engine.masterVolume = 0.5;
      expect(engine.master.volume, 0.5);
    });
  });

  group('listener resolution', () {
    test('falls back to the camera when no listener is mounted', () async {
      final (_, engine) = engineTree();
      await pump();
      engine.frameSync(1 / 60, fallbackCamera: FakeCamera());
      expect(engine.listenerPosition, Vector3(1, 2, 3));
      expect(engine.listenerForward, Vector3(0, 0, 1));
      expect(engine.commits, 1);
    });

    test('prefers a mounted AudioListener and derives its pose', () async {
      final (root, engine) = engineTree();
      await pump();
      final earNode = Node();
      root.add(earNode);
      earNode.localTransform = Matrix4.translation(Vector3(5, 0, 0));
      final listener = AudioListener();
      earNode.addComponent(listener);
      listener.mount();

      engine.frameSync(1 / 60, fallbackCamera: FakeCamera());
      expect(engine.listenerPosition, Vector3(5, 0, 0));
      // An unrotated listener faces local -Z, the camera convention.
      expect(engine.listenerForward!.z, closeTo(-1.0, 1e-6));
      expect(engine.listenerUp!.y, closeTo(1.0, 1e-6));

      // Velocity is finite-differenced across frames.
      earNode.localTransform = Matrix4.translation(Vector3(6, 0, 0));
      engine.frameSync(0.5, fallbackCamera: FakeCamera());
      expect(engine.listenerVelocity!.x, closeTo(2.0, 1e-6));

      // Unmounting reverts to the camera fallback.
      listener.unmount();
      engine.frameSync(1 / 60, fallbackCamera: FakeCamera());
      expect(engine.listenerPosition, Vector3(1, 2, 3));
    });

    test('skips sync while the engine is disabled', () {
      final (_, engine) = engineTree();
      engine.enabled = false;
      engine.frameSync(1 / 60, fallbackCamera: FakeCamera());
      expect(engine.commits, 0);
    });
  });

  group('playOneShot', () {
    test('spatializes at a position and starts the voice', () {
      final (_, engine) = engineTree();
      final clip = FakeClip('a');
      final voice =
          engine.playOneShot(clip, position: Vector3(1, 1, 1), volume: 0.5)
              as FakeVoice;
      expect(voice.started, isTrue);
      expect(voice.positionalMode, isTrue);
      expect(voice.positions.single, Vector3(1, 1, 1));
      expect(voice.volume, 0.5);
    });

    test('plays flat without a position', () {
      final (_, engine) = engineTree();
      final voice = engine.playOneShot(FakeClip('a')) as FakeVoice;
      expect(voice.positionalMode, isFalse);
      expect(voice.positions, isEmpty);
    });
  });

  group('background audio', () {
    test('playMusic is flat, loops and takes a loop region', () {
      final (_, engine) = engineTree();
      final music = engine.createBus('music');
      engine.playMusic(
        FakeClip('theme.ogg'),
        bus: music,
        volume: 0.5,
        loopStart: const Duration(seconds: 4),
        loopEnd: const Duration(seconds: 30),
      );
      final voice = engine.voices.single;
      expect(voice.started, isTrue);
      expect(voice.positionalMode, isFalse);
      expect(voice.looping, isTrue);
      expect(voice.volume, 0.5);
      expect(voice.routedBus, same(music));
      expect(voice.loopStart, const Duration(seconds: 4));
      expect(voice.loopEnd, const Duration(seconds: 30));
    });

    test('a streaming source loads its asset as a streamed clip', () async {
      final (root, _) = engineTree();
      final source = ClipAudioSource(asset: 'theme.ogg', streaming: true);
      root.addComponent(source);
      source.mount();
      await pump();
      expect(source.clip!.isStreaming, isTrue);

      final plain = ClipAudioSource(asset: 'shot.ogg');
      root.addComponent(plain);
      plain.mount();
      await pump();
      expect(plain.clip!.isStreaming, isFalse);
    });

    test('a source passes its loop region, position and seek on', () async {
      final (root, engine) = engineTree();
      final source = ClipAudioSource(
        asset: 'theme.ogg',
        looping: true,
        loopStart: const Duration(seconds: 2),
      );
      root.addComponent(source);
      source.mount();
      await pump();
      expect(source.position, Duration.zero);

      source.play();
      final voice = engine.voices.single;
      expect(voice.loopStart, const Duration(seconds: 2));
      expect(voice.loopEnd, isNull);

      source.loopEnd = const Duration(seconds: 9);
      expect(voice.loopEnd, const Duration(seconds: 9));

      source.seek(const Duration(seconds: 5));
      expect(source.position, const Duration(seconds: 5));
    });
  });

  group('fades', () {
    const second = Duration(seconds: 1);

    test('a backend without fades changes the value at once', () {
      final (_, engine) = engineTree();
      final voice = engine.playOneShot(FakeClip('a.ogg')) as FakeVoice
        ..fadeVolume(0.25, second)
        ..fadePitch(2, second);
      expect(voice.volume, 0.25);
      expect(voice.pitch, 2);
      expect(voice.pan, 0);

      voice.fadeOut(second, thenPause: true);
      expect(voice.paused, isTrue);
      voice.fadeOut(second);
      expect(voice.stopped, isTrue);

      engine.fadeMasterVolume(0.5, second);
      expect(engine.masterVolume, 0.5);
    });

    test('playMusic fades in from silence', () {
      final (_, engine) = engineTree();
      engine.playMusic(FakeClip('theme.ogg'), volume: 0.8, fadeIn: second);
      expect(engine.voices.single.volumeFades, [(0.8, second)]);
    });

    test('a source fades in on play and out on stop and pause', () async {
      final (root, engine) = engineTree();
      final source = ClipAudioSource(
        asset: 'loop.ogg',
        volume: 0.6,
        fadeIn: second,
        fadeOut: const Duration(milliseconds: 300),
      );
      root.addComponent(source);
      source.mount();
      await pump();

      source.play();
      final first = engine.voices.single;
      expect(first.volumeFades, [(0.6, second)]);

      source.pause();
      expect(first.fadeOuts, [(const Duration(milliseconds: 300), true)]);

      source.stop();
      expect(first.fadeOuts.last, (const Duration(milliseconds: 300), false));
      expect(source.voice, isNull);
    });

    test('play during a pausing fade resumes and fades back in', () async {
      final (root, engine) = engineTree();
      engine.deferPause = true;
      final source = ClipAudioSource(
        asset: 'music.ogg',
        volume: 0.6,
        fadeIn: second,
        fadeOut: second,
      );
      root.addComponent(source);
      source.mount();
      await pump();

      source.play();
      final voice = engine.voices.single as DeferredPauseVoice;
      source.pause();
      expect(source.isPlaying, isTrue);

      source.play();
      expect(engine.voices, hasLength(1));
      expect(voice.stopped, isFalse);
      expect(voice.volumeFades.last, (0.6, second));

      source.pause();
      voice.finishFade();
      expect(source.isPlaying, isFalse);
      source.play();
      expect(engine.voices, hasLength(1));
      expect(voice.paused, isFalse);
    });
  });

  group('variation', () {
    test('each play moves the pitch and lowers the volume at random', () async {
      final (root, engine) = engineTree();
      final source = ClipAudioSource(
        asset: 'step.ogg',
        volume: 0.8,
        pitchVariation: 0.1,
        volumeVariation: 0.25,
        positional: false,
        random: math.Random(7),
      );
      root.addComponent(source);
      source.mount();
      await pump();
      for (var i = 0; i < 20; i++) {
        source.play();
      }

      final pitches = {for (final voice in engine.voices) voice.pitch};
      final volumes = {for (final voice in engine.voices) voice.volume};
      expect(pitches.length, greaterThan(10));
      expect(volumes.length, greaterThan(10));
      expect(pitches, everyElement(inInclusiveRange(0.9, 1.1)));
      expect(volumes, everyElement(inInclusiveRange(0.6, 0.8)));

      // Setting the volume keeps the playback's own factor.
      final last = engine.voices.last;
      final factor = last.volume / 0.8;
      source.volume = 0.4;
      expect(last.volume, closeTo(0.4 * factor, 1e-9));
    });

    test('no variation plays the exact volume and pitch', () async {
      final (root, engine) = engineTree();
      final source = ClipAudioSource(
        asset: 'step.ogg',
        volume: 0.7,
        pitch: 1.2,
      );
      root.addComponent(source);
      source.mount();
      await pump();
      source.play();
      expect(engine.voices.single.volume, 0.7);
      expect(engine.voices.single.pitch, 1.2);
    });

    test('clips are played in turn', () async {
      final (root, engine) = engineTree();
      final clips = [FakeClip('a'), FakeClip('b'), FakeClip('c')];
      final source = ClipAudioSource(clips: clips);
      root.addComponent(source);
      source.mount();
      await pump();
      for (var i = 0; i < 5; i++) {
        source.play();
      }
      expect(
        [for (final voice in engine.voices) voice.clip.assetKey],
        ['a', 'b', 'c', 'a', 'b'],
      );
    });
  });

  group('priority', () {
    test(
      'a source and a one-shot pass their priority, music is high',
      () async {
        final (root, engine) = engineTree();
        final source = ClipAudioSource(
          asset: 'torch.ogg',
          priority: AudioPriority.normal,
        );
        root.addComponent(source);
        source.mount();
        await pump();
        source.play();
        engine
          ..playOneShot(FakeClip('hit.ogg'), priority: AudioPriority.low)
          ..playOneShot(FakeClip('hit.ogg'))
          ..playMusic(FakeClip('theme.ogg'));
        expect(
          [for (final voice in engine.voices) voice.priority],
          [AudioPriority.normal, AudioPriority.low, null, AudioPriority.high],
        );
      },
    );
  });

  group('sound speed', () {
    test('defaults to meters per second and rejects a bad value', () {
      final (_, engine) = engineTree();
      expect(engine.soundSpeed, 343);
      engine.soundSpeed = 34300;
      expect(engine.soundSpeed, 34300);
      expect(() => engine.soundSpeed = 0, throwsArgumentError);
      expect(() => engine.soundSpeed = double.nan, throwsArgumentError);
    });

    test('a teleport gives no velocity', () async {
      final (root, engine) = engineTree();
      final node = Node();
      root.add(node);
      final source = ClipAudioSource(asset: 'loop.ogg', autoplay: true);
      node.addComponent(source);
      source.mount();
      await pump();
      final voice = engine.voices.single;

      source.tick(1 / 60);
      // One meter in a frame is 60 m/s: a motion.
      node.localTransform = Matrix4.translation(Vector3(1, 0, 0));
      source.tick(1 / 60);
      expect(voice.velocities.last.x, closeTo(60, 1e-3));

      // A hundred meters in a frame is 6000 m/s: a teleport.
      node.localTransform = Matrix4.translation(Vector3(101, 0, 0));
      source.tick(1 / 60);
      expect(voice.velocities.last, Vector3.zero());
      expect(voice.positions.last, Vector3(101, 0, 0));

      // The motion after it is measured from the new place.
      node.localTransform = Matrix4.translation(Vector3(102, 0, 0));
      source.tick(1 / 60);
      expect(voice.velocities.last.x, closeTo(60, 1e-3));
    });
  });

  group('bus effects', () {
    const second = Duration(seconds: 1);

    test('a bus keeps its effects in order, and gives them back', () {
      final bus = FakeBus('sfx', null, hasEffects: true);
      final lowPass = LowPassEffect(cutoff: 500);
      final reverb = ReverbEffect();
      bus
        ..addEffect(lowPass)
        ..addEffect(reverb);
      expect(bus.effects, [lowPass, reverb]);
      expect(lowPass.bus, same(bus));

      bus.removeEffect(lowPass);
      expect(bus.effects, [reverb]);
      expect(lowPass.bus, isNull);
      expect(bus.bindings.keys, [reverb]);
      // Removing it again does nothing.
      bus.removeEffect(lowPass);
    });

    test('an effect is on one bus at a time', () {
      final echo = EchoEffect();
      final first = FakeBus('a', null)..addEffect(echo);
      expect(() => FakeBus('b', null).addEffect(echo), throwsStateError);
      first.removeEffect(echo);
      FakeBus('b', null).addEffect(echo);
    });

    test('a parameter is set and faded through the backend', () {
      final bus = FakeBus('sfx', null, hasEffects: true);
      final lowPass = LowPassEffect();
      bus.addEffect(lowPass);
      lowPass.cutoff.value = 400;
      lowPass.cutoff.fade(2000, second);
      expect(bus.bindings[lowPass]!.calls, [
        // Interpolated, so the numbers print the same on the web.
        'set cutoff ${400.0}',
        'fade cutoff ${2000.0} 1000',
      ]);
      expect(lowPass.cutoff.value, 2000);
      expect(lowPass.cutoff.effect, same(lowPass));
    });

    test('a value outside the range of its parameter is brought into it', () {
      final lowPass = LowPassEffect(cutoff: 50000, wet: -1);
      expect(lowPass.cutoff.value, 20000);
      expect(lowPass.wet.value, 0);
      lowPass.cutoff.value = 1;
      expect(lowPass.cutoff.value, 10);
      expect(lowPass.parameters.map((p) => p.name), [
        'wet',
        'cutoff',
        'resonance',
      ]);
    });

    test('an effect is inserted at a position', () {
      final bus = FakeBus('master', null, hasEffects: true);
      final limiter = LimiterEffect();
      final eq = EqEffect();
      final reverb = ReverbEffect();
      bus
        ..addEffect(limiter)
        ..addEffect(eq, index: 0)
        ..addEffect(reverb, index: 1);
      expect(bus.effects, [eq, reverb, limiter]);
      // The hook sees the effect where it goes.
      expect(bus.hookCalls, [
        'attach LimiterEffect@0',
        'attach EqEffect@0',
        'attach ReverbEffect@1',
      ]);
      final echo = EchoEffect();
      expect(() => bus.addEffect(echo, index: 4), throwsRangeError);
      expect(() => bus.addEffect(echo, index: -1), throwsRangeError);
      expect(echo.bus, isNull);
      bus.addEffect(echo, index: 3);
      expect(bus.effects.last, same(echo));
    });

    test('an effect is moved', () {
      final bus = FakeBus('master', null, hasEffects: true);
      final eq = EqEffect();
      final reverb = ReverbEffect();
      final limiter = LimiterEffect();
      bus
        ..addEffect(limiter)
        ..addEffect(eq)
        ..addEffect(reverb)
        ..hookCalls.clear()
        ..moveEffect(limiter, 2);
      expect(bus.effects, [eq, reverb, limiter]);
      bus.moveEffect(reverb, 0);
      expect(bus.effects, [reverb, eq, limiter]);
      // A move to where it is calls nothing.
      bus.moveEffect(eq, 1);
      expect(bus.hookCalls, ['move LimiterEffect@2', 'move ReverbEffect@0']);
      // A parameter set after a move still reaches the backend.
      limiter.ceiling.value = -2;
      expect(bus.bindings[limiter]!.calls, ['set ceiling ${-2.0}']);

      expect(() => bus.moveEffect(eq, 3), throwsRangeError);
      expect(() => bus.moveEffect(EchoEffect(), 0), throwsStateError);
      expect(bus.effects, [reverb, eq, limiter]);
    });

    test('a refused insert or move leaves the bus as it was', () {
      final bus = FakeBus('master', null, hasEffects: true);
      final eq = EqEffect();
      final limiter = LimiterEffect();
      bus
        ..addEffect(eq)
        ..addEffect(limiter)
        ..refuse = true;
      final reverb = ReverbEffect();
      expect(() => bus.addEffect(reverb, index: 0), throwsStateError);
      expect(bus.effects, [eq, limiter]);
      expect(reverb.bus, isNull);
      expect(() => bus.moveEffect(limiter, 0), throwsStateError);
      expect(bus.effects, [eq, limiter]);
      bus
        ..refuse = false
        ..addEffect(reverb, index: 0);
      expect(bus.effects, [reverb, eq, limiter]);
    });

    test('a backend without effects keeps the effect and its values', () {
      final bus = FakeBus('sfx', null);
      final compressor = CompressorEffect();
      bus.addEffect(compressor);
      compressor.ratio.fade(8, second);
      expect(bus.effects, [compressor]);
      expect(compressor.ratio.value, 8);
    });
  });

  group('analyzer', () {
    test('a backend without analysis reads silence', () {
      final bus = FakeBus('master', null);
      final analyzer = bus.createAnalyzer(windowSize: 512);
      expect(analyzer.windowSize, 512);
      expect(analyzer.wave, hasLength(512));
      expect(analyzer.fft, hasLength(256));
      expect(analyzer.wave.every((s) => s == 0), isTrue);
      expect(analyzer.fft.every((s) => s == 0), isTrue);
      expect(analyzer.peak, 0);
      final bands = Float32List(3)..fillRange(0, 3, 1);
      analyzer.bands(bands);
      expect(bands, [0, 0, 0]);
      analyzer.dispose();
      expect(analyzer.isDisposed, isTrue);

      final waveOnly = bus.createAnalyzer(fft: false);
      expect(waveOnly.wave, hasLength(1024));
      expect(waveOnly.fft, isEmpty);
    });

    test('the window size is a power of two from 128 to 8192', () {
      final bus = FakeBus('master', null);
      for (final size in [0, 64, 100, 300, 16384]) {
        expect(
          () => bus.createAnalyzer(windowSize: size),
          throwsArgumentError,
          reason: '$size',
        );
      }
      bus
        ..createAnalyzer(windowSize: 128)
        ..createAnalyzer(windowSize: 8192);
      expect(bus.createAnalyzer().windowSize, 1024);
    });

    test('published data is read until it goes stale', () async {
      // Raw windows, unsmoothed.
      final analyzer = TestAnalyzer(windowSize: 256, sampleRate: 48000)
        ..release = Duration.zero;
      expect(analyzer.revision, 0);
      final wave = Float32List(256)..[10] = -0.75;
      final fft = Float32List(128)
        ..[5] = 0.8
        ..[100] = 0.4;
      analyzer.push(wave, fft);
      expect(analyzer.wave, same(wave));
      expect(analyzer.fft, same(fft));
      expect(analyzer.peak, 0.75);
      expect(analyzer.revision, 1);
      expect(analyzer.frequencyOf(5), 937.5);

      analyzer.silence();
      expect(analyzer.peak, 0);
      expect(analyzer.fft[5], 0);
      expect(analyzer.revision, 2);
      // Silence twice is one change.
      analyzer.silence();
      expect(analyzer.revision, 2);

      analyzer.push(wave, fft);
      // Stale after about 200 ms.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(analyzer.peak, 0);
      expect(analyzer.revision, 4);

      analyzer.dispose();
      analyzer.push(wave, fft);
      expect(analyzer.peak, 0);
      expect(analyzer.disposedCalls, 1);
      analyzer.dispose();
      expect(analyzer.disposedCalls, 1);
    });

    test('bands are log-spaced means of the spectrum', () {
      final analyzer = TestAnalyzer(windowSize: 256, sampleRate: 25600);
      // 100 Hz bins: 0, 100, ..., 12700 Hz.
      final fft = Float32List(128);
      for (var k = 0; k < 128; k++) {
        fft[k] = k < 10 ? 1.0 : (k < 40 ? 0.5 : 0.25);
      }
      analyzer.push(Float32List(256), fft);
      // 100 Hz to 10 kHz in two bands: 100-1000 Hz and 1-10 kHz.
      final out = Float32List(2);
      analyzer.bands(out, minHz: 100, maxHz: 10000);
      expect(out[0], 1.0);
      expect(out[1], closeTo((30 * 0.5 + 60 * 0.25) / 90, 1e-6));
      // A band narrower than a bin reads the bin it falls in.
      final narrow = Float32List(1);
      analyzer.bands(narrow, minHz: 4210, maxHz: 4230);
      expect(narrow[0], 0.25);
      // Bin 0, the constant offset, is left out of a band reaching below it.
      fft[0] = 0;
      analyzer.push(Float32List(256), fft);
      analyzer.bands(narrow, minHz: 10, maxHz: 150);
      expect(narrow[0], 1.0);
      expect(
        () => analyzer.bands(narrow, minHz: 100, maxHz: 100),
        throwsArgumentError,
      );
    });

    test('rms is the level of the whole window', () {
      // Raw windows, unsmoothed.
      final analyzer = TestAnalyzer(windowSize: 256, sampleRate: 48000)
        ..release = Duration.zero;
      expect(analyzer.rms, 0);
      final fft = Float32List(128);
      // A square wave at 0.5 is at 0.5 all the time.
      final square = Float32List(256);
      for (var i = 0; i < 256; i++) {
        square[i] = i.isEven ? 0.5 : -0.5;
      }
      analyzer.push(square, fft);
      expect(analyzer.rms, closeTo(0.5, 1e-6));
      expect(analyzer.peak, 0.5);
      // A sine reads 0.7 of its peak.
      final sine = Float32List(256);
      for (var i = 0; i < 256; i++) {
        sine[i] = 0.8 * math.sin(2 * math.pi * 8 * i / 256);
      }
      analyzer.push(sine, fft);
      expect(analyzer.rms, closeTo(0.8 / math.sqrt2, 1e-6));
      expect(analyzer.peak, closeTo(0.8, 1e-6));
      // One loud sample is the peak, and hardly a level.
      analyzer.push(Float32List(256)..[10] = -1, fft);
      expect(analyzer.peak, 1);
      expect(analyzer.rms, closeTo(1 / 16, 1e-6));

      analyzer.silence();
      expect(analyzer.rms, 0);
    });

    test('a release lets the levels fall slowly, an attack rise slowly', () {
      const time = Duration(milliseconds: 100);
      final analyzer = TestAnalyzer(windowSize: 256, sampleRate: 48000)
        ..release = time;
      final loud = Float32List(256)..fillRange(0, 256, 0.5);
      final loudFft = Float32List(128)..[5] = 1;
      final quiet = Float32List(256);
      final quietFft = Float32List(128)..[9] = 0.5;
      final left = math.exp(-1);

      // No attack: a rise is followed at once.
      analyzer.push(loud, loudFft, time);
      expect(analyzer.peak, 0.5);
      expect(analyzer.rms, closeTo(0.5, 1e-6));
      expect(analyzer.fft[5], 1);
      final first = analyzer.fft;

      // A fall covers 1 - 1/e of the way in one release time, and a bin that
      // rises in the same window jumps.
      analyzer.push(quiet, quietFft, time);
      expect(analyzer.peak, closeTo(0.5 * left, 1e-6));
      expect(analyzer.rms, closeTo(0.5 * left, 1e-6));
      expect(analyzer.fft[5], closeTo(left, 1e-6));
      expect(analyzer.fft[9], 0.5);
      // Twice the time, as far again.
      analyzer.push(quiet, quietFft, time * 2);
      expect(analyzer.peak, closeTo(0.5 * left * left * left, 1e-6));
      expect(analyzer.fft[5], closeTo(left * left * left, 1e-6));

      // The wave is as published, and so are the lists of the backend and
      // the ones already read.
      expect(analyzer.wave, same(quiet));
      expect(analyzer.fft, isNot(same(quietFft)));
      expect(loudFft[5], 1);
      expect(quietFft[5], 0);
      expect(first[5], 1);
      // The bands read the smoothed spectrum: bin 5 is at 937.5 Hz.
      final band = Float32List(1);
      analyzer.bands(band, minHz: 900, maxHz: 980);
      expect(band[0], closeTo(left * left * left, 1e-6));

      // Silence is read at once, and the next window starts from it.
      analyzer.silence();
      expect(analyzer.peak, 0);
      expect(analyzer.rms, 0);
      expect(analyzer.fft[5], 0);

      // An attack alone: a rise covers 1 - 1/e of the way in one attack
      // time, and a fall is followed at once.
      analyzer
        ..release = Duration.zero
        ..attack = time;
      analyzer.push(loud, loudFft, time);
      expect(analyzer.peak, closeTo(0.5 * (1 - left), 1e-6));
      expect(analyzer.fft[5], closeTo(1 - left, 1e-6));
      analyzer.push(quiet, quietFft, time);
      expect(analyzer.peak, 0);
      expect(analyzer.fft[5], 0);

      // With no time given, the first window after silence counts for its
      // own length: 256 samples at 48 kHz.
      analyzer.silence();
      analyzer.push(loud, loudFft);
      expect(
        analyzer.peak,
        closeTo(0.5 * (1 - math.exp(-256 / 48000 / 0.1)), 1e-6),
      );

      // Without smoothing the lists are the published ones again.
      analyzer.attack = Duration.zero;
      analyzer.push(loud, loudFft);
      expect(analyzer.fft, same(loudFft));
      expect(analyzer.peak, 0.5);
    });

    test('smoothing starts again from silence after stale data', () async {
      final analyzer = TestAnalyzer(windowSize: 256, sampleRate: 48000)
        ..attack = const Duration(milliseconds: 100);
      final loud = Float32List(256)..fillRange(0, 256, 0.5);
      final fft = Float32List(128);
      analyzer.push(loud, fft, const Duration(milliseconds: 100));
      expect(analyzer.peak, closeTo(0.5 * (1 - math.exp(-1)), 1e-6));
      // Stale after about 200 ms, though nothing read it meanwhile: the next
      // window rises from zero, not from the last level.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      analyzer.push(loud, fft);
      expect(
        analyzer.peak,
        closeTo(0.5 * (1 - math.exp(-256 / 48000 / 0.1)), 1e-6),
      );
    });

    test('attack and release are set at creation, and never negative', () {
      final bus = FakeBus('master', null);
      final analyzer = bus.createAnalyzer();
      expect(analyzer.attack, Duration.zero);
      expect(analyzer.release, const Duration(milliseconds: 100));
      const negative = Duration(milliseconds: -1);
      expect(() => analyzer.attack = negative, throwsArgumentError);
      expect(() => analyzer.release = negative, throwsArgumentError);

      final smoothed = bus.createAnalyzer(
        attack: const Duration(milliseconds: 10),
        release: const Duration(milliseconds: 150),
      );
      expect(smoothed.attack, const Duration(milliseconds: 10));
      expect(smoothed.release, const Duration(milliseconds: 150));
      expect(() => bus.createAnalyzer(attack: negative), throwsArgumentError);
      expect(() => bus.createAnalyzer(release: negative), throwsArgumentError);
    });
  });

  group('clock and scheduling', () {
    test('without an audio clock, the clock adds up the frame times', () async {
      final (_, engine) = engineTree();
      await pump();
      expect(engine.clock, Duration.zero);
      engine
        ..frameSync(0.25)
        ..frameSync(0.5);
      expect(engine.clock, const Duration(milliseconds: 750));
      expect(engine.playheadTime, engine.clock);
      expect(engine.outputLatency, Duration.zero);
    });

    test('a one-shot with a time is started at it', () {
      final (_, engine) = engineTree();
      const at = Duration(milliseconds: 1500);
      final voice =
          engine.playOneShot(FakeClip('note.ogg'), at: at) as FakeVoice;
      expect(voice.startTime, at);
      expect(voice.started, isTrue);

      final now = engine.playOneShot(FakeClip('note.ogg')) as FakeVoice;
      expect(now.startTime, isNull);
      expect(now.started, isTrue);
    });

    test('a backend without a clock refuses to schedule', () {
      final voice = FakeVoice(FakeClip('note.ogg'))..hasClock = false;
      const time = Duration(seconds: 1);
      expect(() => voice.startAt(time), throwsUnsupportedError);
      expect(() => voice.stopAt(time), throwsUnsupportedError);
      expect(() => voice.fadeAt(time, 0, time), throwsUnsupportedError);
    });

    test('a refused scheduled one-shot does not keep its voice', () {
      final (_, engine) = engineTree();
      engine.hasClock = false;
      expect(
        () => engine.playOneShot(
          FakeClip('note.ogg'),
          at: const Duration(seconds: 1),
        ),
        throwsUnsupportedError,
      );
      expect(engine.voices.single.stopped, isTrue);
    });
  });

  group('playRepeating', () {
    const every = Duration(milliseconds: 100);

    List<Duration?> startTimes(FakeAudioEngine engine) => [
      for (final voice in engine.voices) voice.startTime,
    ];

    test(
      'with an audio clock, passes are handed over with their times',
      () async {
        final (_, engine) = engineTree();
        await pump();
        engine.playRepeating(FakeClip('shot.ogg'), every: every);
        // The first pass now, and the passes within the look-ahead.
        expect(startTimes(engine), [Duration.zero, every]);

        engine.frameSync(0.05);
        expect(engine.voices, hasLength(2));
        engine.frameSync(0.1);
        expect(startTimes(engine), [Duration.zero, every, every * 2]);
      },
    );

    test(
      'without an audio clock, the frame that reaches a pass plays it',
      () async {
        final (_, engine) = engineTree();
        engine.hasClock = false;
        await pump();
        engine.playRepeating(FakeClip('shot.ogg'), every: every);
        expect(engine.voices, hasLength(1));

        engine.frameSync(0.05);
        expect(engine.voices, hasLength(1));
        engine.frameSync(0.06);
        expect(engine.voices, hasLength(2));
        expect(startTimes(engine), [null, null]);
        expect(engine.voices.every((voice) => voice.started), isTrue);
      },
    );

    test('stopRepeating cancels the passes not heard yet', () async {
      final (_, engine) = engineTree();
      await pump();
      final burst = engine.playRepeating(FakeClip('shot.ogg'), every: every);
      final [heard, pending] = engine.voices;

      burst.stopRepeating();
      expect(pending.stopped, isTrue);
      expect(heard.stopped, isFalse, reason: 'the pass that sounds rings out');
      expect(burst.isPlaying, isTrue);

      engine.frameSync(0.5);
      expect(engine.voices, hasLength(2), reason: 'no further pass');
      heard.finished = true;
      expect(burst.isPlaying, isFalse);
    });

    test('stop cuts every pass', () async {
      final (_, engine) = engineTree();
      await pump();
      final burst = engine.playRepeating(FakeClip('shot.ogg'), every: every)
        ..stop();
      expect(engine.voices.every((voice) => voice.stopped), isTrue);
      expect(burst.isPlaying, isFalse);
      engine.frameSync(0.5);
      expect(engine.voices, hasLength(2));
    });

    test('the voice sets up the passes that sound and the next ones', () async {
      final (_, engine) = engineTree();
      await pump();
      final sfx = engine.createBus('sfx');
      final attenuation = AudioAttenuation(maxDistance: 40);
      final burst = engine.playRepeating(
        FakeClip('shot.ogg'),
        every: every,
        position: Vector3(1, 0, 0),
        bus: sfx,
        attenuation: attenuation,
        priority: AudioPriority.low,
      );
      burst
        ..volume = 0.5
        ..update3d(Vector3(2, 0, 0), Vector3.zero(), attenuation);
      engine.frameSync(0.15);

      expect(engine.voices, hasLength(3));
      for (final pass in engine.voices) {
        expect(pass.volume, 0.5);
        expect(pass.routedBus, same(sfx));
        expect(pass.positionalMode, isTrue);
        expect(pass.priority, AudioPriority.low);
        expect(pass.positions.last, Vector3(2, 0, 0));
        expect(pass.lastAttenuation, same(attenuation));
      }
    });

    test(
      'a pause holds the next passes and moves them by its length',
      () async {
        final (_, engine) = engineTree();
        await pump();
        final burst = engine.playRepeating(FakeClip('shot.ogg'), every: every);
        final [heard, pending] = engine.voices;

        burst.pause();
        expect(burst.isPaused, isTrue);
        expect(heard.paused, isTrue);
        expect(pending.stopped, isTrue, reason: 'handed over again at resume');
        engine.frameSync(0.5);
        expect(engine.voices, hasLength(2));

        burst.resume();
        expect(heard.paused, isFalse);
        expect(startTimes(engine).skip(2), [const Duration(milliseconds: 600)]);
      },
    );

    test('a stalled frame plays one late pass, not every missed one', () async {
      final (_, engine) = engineTree();
      await pump();
      engine.playRepeating(FakeClip('shot.ogg'), every: every);
      engine.frameSync(0.5);
      expect(startTimes(engine), [Duration.zero, every, every * 5, every * 6]);

      final (_, unclocked) = engineTree();
      unclocked.hasClock = false;
      await pump();
      unclocked.playRepeating(FakeClip('shot.ogg'), every: every);
      unclocked.frameSync(0.5);
      expect(unclocked.voices, hasLength(2));
      unclocked.frameSync(0.05);
      expect(unclocked.voices, hasLength(2), reason: 'the cadence holds');
      unclocked.frameSync(0.05);
      expect(unclocked.voices, hasLength(3));
    });

    test('every must be positive', () {
      final (_, engine) = engineTree();
      expect(
        () => engine.playRepeating(FakeClip('shot.ogg'), every: Duration.zero),
        throwsArgumentError,
      );
    });

    test('stopRepeating does nothing on a voice that does not repeat', () {
      final (_, engine) = engineTree();
      final voice = engine.playOneShot(FakeClip('shot.ogg'))..stopRepeating();
      expect(voice.isPlaying, isTrue);
    });
  });

  group('ClipAudioSource', () {
    test('loads its asset, honors autoplay, and syncs transforms', () async {
      final (root, engine) = engineTree();
      final soundNode = Node();
      root.add(soundNode);
      soundNode.localTransform = Matrix4.translation(Vector3(0, 0, 9));
      final source = ClipAudioSource(asset: 'sounds/loop.ogg', autoplay: true);
      soundNode.addComponent(source);
      source.mount();
      await pump();

      expect(engine.loadedAssets, ['sounds/loop.ogg']);
      final voice = engine.voices.single;
      expect(voice.started, isTrue);
      expect(source.isPlaying, isTrue);

      source.tick(1 / 60);
      expect(voice.positions.last, Vector3(0, 0, 9));

      soundNode.localTransform = Matrix4.translation(Vector3(0, 0, 10));
      source.tick(0.5);
      expect(voice.velocities.last.z, closeTo(2.0, 1e-6));
    });

    test('voice is the current playback, and null once it ended', () async {
      final (root, engine) = engineTree();
      final source = ClipAudioSource(asset: 'shot.ogg');
      root.addComponent(source);
      source.mount();
      await pump();
      expect(source.voice, isNull);

      source.play();
      final voice = engine.voices.single;
      expect(source.voice, same(voice));

      voice.finished = true;
      expect(source.voice, isNull);
    });

    test('play before load is deferred, not dropped', () async {
      final (root, engine) = engineTree();
      final source = ClipAudioSource(asset: 'late.ogg');
      final soundNode = Node();
      root.add(soundNode);
      soundNode.addComponent(source);
      source.play();
      expect(engine.voices, isEmpty);
      source.mount();
      await pump();
      expect(engine.voices, hasLength(1));
    });

    test('pause resumes mid-voice, stop rewinds to a fresh voice', () async {
      final (root, engine) = engineTree();
      final soundNode = Node();
      root.add(soundNode);
      final source = ClipAudioSource(asset: 'a.ogg', autoplay: true);
      soundNode.addComponent(source);
      source.mount();
      await pump();

      final first = engine.voices.single;
      source.pause();
      expect(first.paused, isTrue);
      expect(source.isPlaying, isFalse);
      source.play();
      expect(first.paused, isFalse);
      expect(engine.voices, hasLength(1));

      source.stop();
      expect(first.stopped, isTrue);
      source.play();
      expect(engine.voices, hasLength(2));
    });

    test('a stopped source skips the transform sync', () async {
      final (root, engine) = engineTree();
      final soundNode = Node();
      root.add(soundNode);
      final source = ClipAudioSource(asset: 'a.ogg');
      soundNode.addComponent(source);
      source.mount();
      await pump();

      source.tick(1 / 60);
      expect(engine.voices, isEmpty);

      // Moved far while stopped: the first sync after play must not turn
      // that jump into a velocity.
      soundNode.localTransform = Matrix4.translation(Vector3(0, 0, 100));
      source.tick(1 / 60);
      source.play();
      source.tick(1 / 60);
      final voice = engine.voices.single;
      expect(voice.positions.last, Vector3(0, 0, 100));
      expect(voice.velocities.last, Vector3.zero());
    });

    test('a naturally finished voice reads as stopped', () async {
      final (root, engine) = engineTree();
      final soundNode = Node();
      root.add(soundNode);
      final source = ClipAudioSource(asset: 'a.ogg', autoplay: true);
      soundNode.addComponent(source);
      source.mount();
      await pump();

      engine.voices.single.finished = true;
      expect(source.isPlaying, isFalse);
    });

    test(
      'routes through a named bus and applies settings to the voice',
      () async {
        final (root, engine) = engineTree();
        final sfx = engine.createBus('sfx');
        final soundNode = Node();
        root.add(soundNode);
        final source = ClipAudioSource(
          asset: 'a.ogg',
          autoplay: true,
          busName: 'sfx',
          volume: 0.25,
          pitch: 2.0,
          looping: true,
        );
        soundNode.addComponent(source);
        source.mount();
        await pump();

        final voice = engine.voices.single;
        expect(voice.routedBus, same(sfx));
        expect(voice.volume, 0.25);
        expect(voice.pitch, 2.0);
        expect(voice.looping, isTrue);

        source.volume = 0.75;
        expect(voice.volume, 0.75);
      },
    );

    test('unmount stops the voice and detach disposes an owned clip', () async {
      final (root, engine) = engineTree();
      final soundNode = Node();
      root.add(soundNode);
      final source = ClipAudioSource(asset: 'a.ogg', autoplay: true);
      soundNode.addComponent(source);
      source.mount();
      await pump();

      final voice = engine.voices.single;
      final clip = source.clip as FakeClip;
      source.unmount();
      expect(voice.stopped, isTrue);
      soundNode.removeComponent(source);
      expect(clip.disposed, isTrue);
    });
  });

  group('fscene codecs', () {
    test('audioSource realizes from a spec and round-trips', () {
      final registry = FsceneComponentRegistry()
        ..register(AudioSourceCodec())
        ..register(AudioListenerCodec());
      final document = SceneDocument();
      final context = RealizeContext(document);

      final spec = ComponentSpec(
        'audioSource',
        properties: {
          'asset': const StringValue('sounds/fire.ogg'),
          'autoplay': const BoolValue(true),
          'looping': const BoolValue(true),
          'streaming': const BoolValue(true),
          'loopStart': const DoubleValue(1.5),
          'loopEnd': const DoubleValue(12.0),
          'fadeIn': const DoubleValue(0.5),
          'fadeOut': const DoubleValue(0.25),
          'volumeVariation': const DoubleValue(0.2),
          'pitchVariation': const DoubleValue(0.05),
          'priority': const StringValue('high'),
          'volume': const DoubleValue(0.8),
          'rolloff': const StringValue('linear'),
          'maxDistance': const DoubleValue(42.0),
          'bus': const StringValue('sfx'),
        },
      );

      final component = registry.realize(spec, context) as ClipAudioSource;
      expect(component.asset, 'sounds/fire.ogg');
      expect(component.autoplay, isTrue);
      expect(component.looping, isTrue);
      expect(component.streaming, isTrue);
      expect(component.loopStart, const Duration(milliseconds: 1500));
      expect(component.loopEnd, const Duration(seconds: 12));
      expect(component.fadeIn, const Duration(milliseconds: 500));
      expect(component.fadeOut, const Duration(milliseconds: 250));
      expect(component.volumeVariation, 0.2);
      expect(component.pitchVariation, 0.05);
      expect(component.priority, AudioPriority.high);
      expect(component.volume, 0.8);
      expect(component.pitch, 1.0);
      expect(component.attenuation.rolloff, AudioRolloff.linear);
      expect(component.attenuation.maxDistance, 42.0);
      expect(component.busName, 'sfx');

      final serialized = registry.serialize(
        component,
        SerializeContext(document),
      )!;
      expect(serialized.type, 'audioSource');
      expect(
        (serialized.properties['asset']! as StringValue).value,
        'sounds/fire.ogg',
      );
      // Attenuation serializes as a nested object (the flattened keys the
      // spec above uses remain accepted on realize).
      final attenuation = serialized.properties['attenuation']! as MapValue;
      expect((attenuation.values['rolloff']! as StringValue).value, 'linear');
      expect((attenuation.values['maxDistance']! as DoubleValue).value, 42.0);
      expect((serialized.properties['bus']! as StringValue).value, 'sfx');
      expect((serialized.properties['streaming']! as BoolValue).value, isTrue);
      expect((serialized.properties['loopStart']! as DoubleValue).value, 1.5);
      expect((serialized.properties['loopEnd']! as DoubleValue).value, 12.0);
      expect((serialized.properties['fadeIn']! as DoubleValue).value, 0.5);
      expect((serialized.properties['fadeOut']! as DoubleValue).value, 0.25);
      expect((serialized.properties['priority']! as StringValue).value, 'high');
    });

    test('audioListener realizes with no properties', () {
      final registry = FsceneComponentRegistry()
        ..register(AudioListenerCodec());
      final context = RealizeContext(SceneDocument());
      final component = registry.realize(
        ComponentSpec('audioListener'),
        context,
      );
      expect(component, isA<AudioListener>());
    });
  });
}
