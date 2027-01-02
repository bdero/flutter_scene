// SoloudAudioEngine with the real SoLoud engine: what is heard is measured
// on the captured mixer output. Skipped unless run with `-P device` (see
// dart_test.yaml), since it needs an audio output device.
@Tags(['device'])
library;

// The engine's per-frame hook and the bare render scene are internal to
// flutter_scene; a test drives them directly instead of rendering a Scene,
// which needs a GPU.
// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:flutter_soloud/flutter_soloud.dart' as sl;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final soloud = sl.SoLoud.instance;
  final tone = _sineWav();

  setUpAll(() async {
    // SoLoud.init() asks path_provider for a temporary directory.
    final temp = Directory.systemTemp.createTempSync('soloud_scene_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => temp.path,
        );
    addTearDown(() => temp.deleteSync(recursive: true));
  });

  // The first engine initializes SoLoud, with the settings an app gets by
  // default (the render-ahead ring among them); the engines that follow
  // keep that instance.

  late Node root;
  late Node holder;
  late SoloudAudioEngine engine;

  Future<void> waitForLoad() async {
    while (!engine.isLoaded) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> mountEngine([SoloudAudioEngine? configured]) async {
    root = Node()..debugMountInto(RenderScene());
    holder = Node();
    engine = configured ?? SoloudAudioEngine();
    holder.addComponent(engine);
    // An unrotated listener at the origin.
    holder.add(Node()..addComponent(AudioListener()));
    root.add(holder);
    await waitForLoad();
    // A low global volume, so the tests are quiet.
    soloud.setGlobalVolume(0.05);
    engine.frameSync(1 / 60);
  }

  setUp(() => mountEngine());
  tearDown(() => root.remove(holder));
  tearDownAll(() => soloud.deinit());

  Future<AudioClip> loadTone([String key = 'tone']) =>
      engine.loadClipFromBytes(key, tone);

  test('a positional one-shot gets quieter with distance', () async {
    final clip = await loadTone();

    final nearVoice = engine.playOneShot(clip, position: Vector3(0, 0, -1));
    final near = (await _capture()).level;
    nearVoice.stop();
    final farVoice = engine.playOneShot(clip, position: Vector3(0, 0, -50));
    final far = (await _capture()).level;
    farVoice.stop();

    // Inverse distance with the default attenuation: 1 / 50.
    expect(far / near, closeTo(1 / 50, 0.01));
  });

  test('a voice started before any frame has its attenuation', () async {
    final clip = await loadTone();
    final source = ClipAudioSource(clip: clip, looping: true, autoplay: true);
    holder.add(
      Node()
        ..position = Vector3(0, 0, -50)
        ..addComponent(source),
    );
    final far = (await _capture()).level;
    source.stop();

    final reference = engine.playOneShot(clip, position: Vector3(0, 0, -1));
    final near = (await _capture()).level;
    reference.stop();

    expect(far / near, lessThan(0.05));
  });

  test('a moving source is heard where it is after the frame', () async {
    final clip = await loadTone();
    final source = ClipAudioSource(clip: clip, looping: true, autoplay: true);
    final node = Node()
      ..position = Vector3(-5, 0, 0)
      ..addComponent(source);
    holder.add(node);
    final before = await _capture();

    node.position = Vector3(5, 0, 0);
    source.tick(1 / 60);
    engine.frameSync(1 / 60);
    final after = await _capture();
    source.stop();

    // Which ear is which depends on the listener's facing; the source must
    // have changed side.
    expect(before.left > before.right, isNot(after.left > after.right));
    expect((before.left - before.right).abs(), greaterThan(0.001));
    expect((after.left - after.right).abs(), greaterThan(0.001));
  });

  test('the engine batches 3D updates only while mounted', () async {
    expect(soloud.get3dAutoUpdate(), isFalse);

    root.remove(holder);
    expect(soloud.get3dAutoUpdate(), isTrue);

    root.add(holder);
    expect(soloud.get3dAutoUpdate(), isFalse);
  });

  // Silent beyond 10 m.
  final shortRange = AudioAttenuation(
    minDistance: 1,
    maxDistance: 10,
    rolloff: AudioRolloff.linear,
  );

  test('a positional one-shot out of earshot is stopped', () async {
    final clip = await loadTone();
    final voice = engine.playOneShot(
      clip,
      position: Vector3(0, 0, -20),
      attenuation: shortRange,
    );
    engine.frameSync(1 / 60);
    await _settle();

    expect(voice.isPlaying, isFalse);
  });

  test('a positional loop out of earshot waits until it is heard', () async {
    final clip = await loadTone();
    final source = ClipAudioSource(
      clip: clip,
      looping: true,
      autoplay: true,
      attenuation: shortRange,
    );
    final node = Node()
      ..position = Vector3(0, 0, -20)
      ..addComponent(source);
    holder.add(node);
    engine.frameSync(1 / 60);
    await _settle();
    expect(source.isPlaying, isTrue);

    node.position = Vector3(0, 0, -2);
    source.tick(1 / 60);
    engine.frameSync(1 / 60);
    final level = (await _capture()).level;
    source.stop();

    expect(level, greaterThan(0.001));
  });

  test('system exposes the SoLoud engine and its native objects', () async {
    final clip = await loadTone();
    final sfx = engine.createBus('sfx') as SoloudAudioBus;
    final voice = engine.playOneShot(clip, bus: sfx) as SoloudAudioVoice;

    expect(engine.system, same(soloud));
    expect(sfx.bus!.isActive, isTrue);
    expect(sfx.bus!.getActiveVoiceCount(), 1);
    final handle = voice.handle!;
    expect(soloud.getIsValidVoiceHandle(handle), isTrue);
    expect(soloud.getProtectVoice(handle), isTrue);

    voice.stop();
    expect(voice.handle, isNull);
  });

  test('a repeating voice keeps its exact spacing', () async {
    final click = await engine.loadClipFromBytes('click', _clickWav());
    final output = _captureMono(seconds: 1.4);
    final burst =
        engine.playRepeating(
              click,
              every: const Duration(milliseconds: 100),
              position: Vector3(0, 0, -1),
            )
            as SoloudAudioVoice;
    final onsets = _onsets(await output, soloud.sampleRate);

    expect(onsets.length, greaterThanOrEqualTo(10));
    for (var i = 1; i < onsets.length; i++) {
      expect(
        onsets[i] - onsets[i - 1],
        closeTo(0.1, 0.0005),
        reason: 'pass $i of $onsets',
      );
    }
    // One voice for the whole repetition, which goes on until it is ended.
    expect(burst.isPlaying, isTrue);
    expect(soloud.getIsValidVoiceHandle(burst.handle!), isTrue);
    expect((click as SoloudAudioClip).source.handles, hasLength(1));

    burst.stop();
    expect(burst.isPlaying, isFalse);
  });

  test('stopRepeating lets the passes that sound finish', () async {
    // A second of tone every 400 ms: three passes sound together.
    final clip = await loadTone('repeating');
    final burst =
        engine.playRepeating(clip, every: const Duration(milliseconds: 400))
            as SoloudAudioVoice;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    burst.stopRepeating();

    // Not cut: the passes that started are still sounding...
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(burst.isPlaying, isTrue);
    // ...and the voice ends by itself with the last of them, which started
    // at 800 ms and lasts a second.
    await Future<void>.delayed(const Duration(milliseconds: 1300));
    expect(burst.isPlaying, isFalse);
    expect(burst.handle, isNull);

    // On a voice that does not repeat it does nothing.
    final plain = engine.playOneShot(clip) as SoloudAudioVoice..stopRepeating();
    expect(plain.isPlaying, isTrue);
    plain.stop();
  });

  group('background audio', () {
    // Serves the tone as any asset key, as the app's bundle would.
    void serveAssets() {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler(
        'flutter/assets',
        (message) async => ByteData.sublistView(tone),
      );
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
    }

    test(
      'a streamed clip is decoded from disk, apart from the decoded one',
      () async {
        serveAssets();
        final streamed = await engine.loadStreamedClip('theme.wav');
        final again = await engine.loadStreamedClip('theme.wav');
        final decoded = await engine.loadClip('theme.wav');

        expect(streamed.isStreaming, isTrue);
        expect(decoded.isStreaming, isFalse);
        SoloudAudioClip sl(AudioClip clip) => clip as SoloudAudioClip;
        expect(sl(again).source, same(sl(streamed).source));
        expect(sl(decoded).source, isNot(same(sl(streamed).source)));

        // Music is flat, so the voice limit never stops it.
        final voice = engine.playMusic(streamed) as SoloudAudioVoice;
        await _settle();
        expect(voice.isPlaying, isTrue);
        expect(soloud.getProtectVoice(voice.handle!), isTrue);
        expect(soloud.getLooping(voice.handle!), isTrue);
        voice.stop();
      },
    );

    test('a streamed clip repeats with scheduled one-shots', () async {
      serveAssets();
      final streamed = await engine.loadStreamedClip('theme.wav');
      final burst = engine.playRepeating(
        streamed,
        every: const Duration(milliseconds: 200),
      );
      expect(burst, isNot(isA<SoloudAudioVoice>()));
      await _settle();
      expect(burst.isPlaying, isTrue);
      burst.stop();
    });

    test('a loop region repeats only its part of the clip', () async {
      // One second of tone, looping between 200 and 400 ms.
      final clip = await loadTone('region');
      final voice = engine.playMusic(
        clip,
        loopStart: const Duration(milliseconds: 200),
        loopEnd: const Duration(milliseconds: 400),
      );
      // Long enough to have reached the end of the region several times.
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(voice.isPlaying, isTrue);
      expect(voice.position.inMilliseconds, inInclusiveRange(190, 420));

      expect(
        () => voice.setLoopRegion(
          start: const Duration(milliseconds: 500),
          end: const Duration(milliseconds: 300),
        ),
        throwsArgumentError,
      );
      voice.stop();
    });

    test('position follows the playback, and seek moves it', () async {
      final clip = await loadTone('seek');
      final voice = engine.playMusic(clip, looping: false);
      expect(voice.position, lessThan(const Duration(milliseconds: 200)));

      voice.seek(const Duration(milliseconds: 600));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(voice.position.inMilliseconds, inInclusiveRange(600, 950));

      voice.stop();
      expect(voice.position, Duration.zero);
    });
  });

  group('fades and oscillators', () {
    const short = Duration(milliseconds: 300);

    test('a volume fade is heard, and ends at its target', () async {
      final clip = await loadTone('fade');
      final voice = engine.playMusic(clip);
      final full = (await _capture()).level;

      voice.fadeVolume(0.1, short);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final faded = (await _capture()).level;
      expect(voice.volume, 0.1);
      expect(faded / full, closeTo(0.1, 0.03));
      voice.stop();
    });

    test('music fades in from silence', () async {
      final clip = await loadTone('fadeIn');
      final voice = engine.playMusic(clip, fadeIn: const Duration(seconds: 2));
      final early = (await _capture(frames: 4096, skipFrames: 0)).level;
      await Future<void>.delayed(const Duration(seconds: 2));
      final late = (await _capture()).level;
      expect(early, lessThan(late * 0.5));
      voice.stop();
    });

    test('fadeOut stops the voice at the end of the fade', () async {
      final clip = await loadTone('fadeOut');
      final voice = engine.playMusic(clip)..fadeOut(short);
      // Still playing while it fades.
      expect(voice.isPlaying, isTrue);
      await _until(() => !voice.isPlaying);
      expect(voice.isPlaying, isFalse);
    });

    test('fadeOut can pause, and resume brings the volume back', () async {
      final clip = await loadTone('fadePause');
      final voice = engine.playMusic(clip);
      final full = (await _capture()).level;

      voice.fadeOut(short, thenPause: true);
      expect(voice.isPaused, isFalse);
      await _until(() => voice.isPaused);
      expect(voice.isPlaying, isTrue);
      expect((await _capture()).level, lessThan(full * 0.01));

      voice.resume();
      expect(voice.isPaused, isFalse);
      expect((await _capture()).level, closeTo(full, full * 0.1));
      voice.stop();
    });

    test('fadeOut stops a paused voice at once', () async {
      final clip = await loadTone('fadePaused');
      final voice = engine.playMusic(clip)..pause();
      // Nothing is heard, so nothing fades: the voice neither waits the
      // five seconds nor stays paused.
      voice.fadeOut(const Duration(seconds: 5));
      await _until(() => !voice.isPlaying);
    });

    test('a volume set during fadeOut does not end the fade', () async {
      final clip = await loadTone('fadeVolume');
      final voice = engine.playMusic(clip);
      final full = (await _capture()).level;

      voice
        ..fadeOut(const Duration(seconds: 2))
        ..volume = 1;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect((await _capture()).level, lessThan(full * 0.7));
      expect(voice.volume, 1);
      await _until(() => !voice.isPlaying);
    });

    test('a flat voice pans, a positional one does not', () async {
      final clip = await loadTone('pan');
      final voice = engine.playMusic(clip)..pan = -1;
      final left = await _capture();
      expect(left.right, lessThan(left.left * 0.05));

      voice.fadePan(1, const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final right = await _capture();
      expect(right.left, lessThan(right.right * 0.05));
      expect(voice.pan, 1);
      voice.stop();

      // Straight ahead: the position decides, not the pan.
      final spatial = engine.playOneShot(clip, position: Vector3(0, 0, -1))
        ..pan = -1;
      final ahead = await _capture();
      expect(ahead.right, closeTo(ahead.left, ahead.left * 0.1));
      spatial.stop();
    });

    test('an oscillator swings the volume until it is set', () async {
      final clip = await loadTone('tremolo');
      final voice = engine.playMusic(clip) as SoloudAudioVoice;
      final full = (await _capture()).level;

      // Between silence and full, eight times a second: on average quieter.
      voice.oscillateVolume(0, 1, const Duration(milliseconds: 125));
      final swinging = (await _capture(frames: 16384)).level;
      expect(swinging, lessThan(full * 0.9));
      expect(swinging, greaterThan(full * 0.2));

      voice.volume = 1;
      expect((await _capture()).level, closeTo(full, full * 0.1));
      voice.stop();
    });

    test('a bus fades everything routed through it', () async {
      final sfx = engine.createBus('faded');
      final clip = await loadTone('busFade');
      final voice = engine.playMusic(clip, bus: sfx);
      final full = (await _capture()).level;

      sfx.fadeVolume(0.2, short);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(sfx.volume, 0.2);
      expect((await _capture()).level / full, closeTo(0.2, 0.05));

      engine.fadeMasterVolume(0.5, short);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect((await _capture()).level / full, closeTo(0.1, 0.03));
      voice.stop();
    });
  });

  test('a paused bus holds its voices, and the others play on', () async {
    final sfx = engine.createBus('sfxPause');
    final ui = engine.createBus('uiPause');
    // One second of tone, played once.
    final clip = await loadTone('pause');
    final held = engine.playMusic(clip, bus: sfx, looping: false);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    sfx.pause();
    expect(sfx.isPaused, isTrue);
    expect(ui.isPaused, isFalse);
    expect((await _capture()).level, lessThan(1e-4));

    // Another bus plays on.
    final other = engine.playMusic(clip, bus: ui);
    expect((await _capture()).level, greaterThan(1e-3));
    other.stop();

    // Held for longer than the clip lasts: the voice has not ended, and
    // keeps its own pause state.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(held.isPlaying, isTrue);
    expect(held.isPaused, isFalse);

    sfx.resume();
    expect(sfx.isPaused, isFalse);
    expect((await _capture()).level, greaterThan(1e-3));
    held.stop();
  });

  test('a priority overrides the voice policy', () async {
    final clip = await loadTone('priority');
    // A positional one-shot is expendable by default; high keeps it.
    final kept =
        engine.playOneShot(
              clip,
              position: Vector3(0, 0, -1),
              priority: AudioPriority.high,
            )
            as SoloudAudioVoice;
    expect(soloud.getProtectVoice(kept.handle!), isTrue);
    kept.stop();

    // A flat voice is protected by default; low gives that up, and ends
    // the voice once it cannot be heard.
    final dropped =
        engine.playOneShot(clip, priority: AudioPriority.low)
            as SoloudAudioVoice;
    expect(soloud.getProtectVoice(dropped.handle!), isFalse);
    dropped.volume = 0;
    await _until(() => !dropped.isPlaying);
    expect(dropped.isPlaying, isFalse);
  });

  test('the sound speed reaches SoLoud', () {
    expect(soloud.get3dSoundSpeed(), 343);
    engine.soundSpeed = 34300;
    expect(soloud.get3dSoundSpeed(), 34300);
    engine.soundSpeed = 343;
  });

  group('bus effects', () {
    test('a low-pass muffles the bus, and its wet opens it again', () async {
      final sfx = engine.createBus('lowPass');
      final clip = await loadTone('lowPass');
      final voice = engine.playMusic(clip, bus: sfx);
      final dry = (await _capture()).level;

      // The tone is at 440 Hz: a cutoff far below removes most of it.
      final lowPass = LowPassEffect(cutoff: 40, resonance: 0.5);
      sfx.addEffect(lowPass);
      expect((await _capture()).level, lessThan(dry * 0.2));

      lowPass.wet.fade(0, const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect((await _capture()).level, closeTo(dry, dry * 0.1));

      // Another bus is not touched.
      lowPass.wet.value = 1;
      voice.setBus(engine.createBus('untouched'));
      expect((await _capture()).level, closeTo(dry, dry * 0.1));
      voice.stop();
    });

    test('a high-pass thins the bus, and removing it restores it', () async {
      final sfx = engine.createBus('highPass');
      final clip = await loadTone('highPass');
      final voice = engine.playMusic(clip, bus: sfx);
      final dry = (await _capture()).level;

      final highPass = HighPassEffect(cutoff: 6000, resonance: 0.5);
      sfx.addEffect(highPass);
      expect((await _capture()).level, lessThan(dry * 0.2));

      sfx.removeEffect(highPass);
      expect(sfx.effects, isEmpty);
      expect((await _capture()).level, closeTo(dry, dry * 0.1));
      voice.stop();
    });

    test('an effect removed while the bus plays fades out', () async {
      final sfx = engine.createBus('leaving') as SoloudAudioBus;
      final clip = await loadTone('leaving');
      final voice = engine.playMusic(clip, bus: sfx);
      final lowPass = LowPassEffect(cutoff: 40, resonance: 0.5);
      sfx.addEffect(lowPass);
      await _settle();
      final filter = sfx.bus!.filters.biquadResonantFilter;

      sfx.removeEffect(lowPass);
      // Still there while it fades, then gone.
      expect(filter.isActive, isTrue);
      await _until(() => !filter.isActive);
      voice.stop();
    });

    test('an effect of a kind that fades out takes its filter', () async {
      final sfx = engine.createBus('revived') as SoloudAudioBus;
      final clip = await loadTone('revived');
      final voice = engine.playMusic(clip, bus: sfx);
      final dry = (await _capture()).level;
      final filters = sfx.bus!.filters;
      final lowPass = LowPassEffect(cutoff: 40, resonance: 0.5);
      sfx
        ..addEffect(lowPass)
        ..addEffect(EqEffect());
      await _settle();

      // The high-pass is the SoLoud filter of the low-pass, which is still
      // fading out: it fades back in, and moves after the equalizer.
      sfx
        ..removeEffect(lowPass)
        ..addEffect(HighPassEffect(cutoff: 6000, resonance: 0.5));
      expect(filters.parametricEqFilter.index, 0);
      expect(filters.biquadResonantFilter.index, 1);
      // Not removed when the fade out would have ended.
      await _settle();
      expect(filters.biquadResonantFilter.isActive, isTrue);
      expect((await _capture()).level, lessThan(dry * 0.2));
      voice.stop();
    });

    test('a full bus cuts a filter that fades out for a new one', () async {
      final sfx = engine.createBus('full') as SoloudAudioBus;
      final clip = await loadTone('full');
      final voice = engine.playMusic(clip, bus: sfx);
      final filters = sfx.bus!.filters;
      final echo = EchoEffect();
      sfx
        ..addEffect(LowPassEffect())
        ..addEffect(ReverbEffect())
        ..addEffect(echo)
        ..addEffect(CompressorEffect())
        ..addEffect(EqEffect());
      // Filters the app adds itself fill the bus up to SoLoud's 8.
      final own = [
        filters.lofiFilter,
        filters.flangerFilter,
        filters.bassBoostFilter,
      ];
      for (final filter in own) {
        filter.activate();
      }
      await _settle();

      sfx
        ..removeEffect(echo)
        ..addEffect(LimiterEffect());
      expect(filters.echoFilter.isActive, isFalse);
      expect(filters.limiterFilter.index, 7);
      voice.stop();
      for (final filter in own) {
        await filter.deactivate();
      }
    });

    test('unmounting while an effect fades out is clean', () async {
      final sfx = engine.createBus('unmounted');
      final clip = await loadTone('unmounted');
      engine.playMusic(clip, bus: sfx);
      final echo = EchoEffect();
      sfx.addEffect(echo);
      await _settle();

      sfx.removeEffect(echo);
      root.remove(holder);
      // The removal the fade waits for finds its bus gone, with no error.
      await _settle();
      // Mounted again for tearDown.
      await mountEngine();
    });

    test('an effect parameter swings inside SoLoud', () async {
      final sfx = engine.createBus('swing') as SoloudAudioBus;
      final clip = await loadTone('swing');
      final voice = engine.playMusic(clip, bus: sfx);
      final dry = (await _capture()).level;

      // Between fully muffled and untouched, eight times a second: on
      // average in between.
      final lowPass = LowPassEffect(cutoff: 40, resonance: 0.5);
      sfx
        ..addEffect(lowPass)
        ..oscillateEffectParameter(
          lowPass.wet,
          0,
          1,
          const Duration(milliseconds: 125),
        );
      final swinging = (await _capture(frames: 16384)).level;
      expect(swinging, lessThan(dry * 0.95));
      expect(swinging, greaterThan(dry * 0.25));
      voice.stop();

      // A parameter of an effect that is not on the bus is refused.
      expect(
        () => sfx.oscillateEffectParameter(
          EchoEffect().delay,
          0.1,
          0.3,
          const Duration(seconds: 1),
        ),
        throwsArgumentError,
      );
    });

    test('a bus takes one effect of each kind', () {
      final sfx = engine.createBus('kinds')
        ..addEffect(LowPassEffect())
        ..addEffect(ReverbEffect())
        ..addEffect(EchoEffect())
        ..addEffect(CompressorEffect())
        ..addEffect(EqEffect())
        ..addEffect(LimiterEffect());
      // A low-pass and a high-pass are the same SoLoud filter.
      expect(() => sfx.addEffect(HighPassEffect()), throwsStateError);
      expect(() => sfx.addEffect(ReverbEffect()), throwsStateError);
      expect(sfx.effects, hasLength(6));

      // Once the low-pass is gone there is room for a high-pass.
      sfx
        ..removeEffect(sfx.effects.first)
        ..addEffect(HighPassEffect());
      expect(sfx.effects.last, isA<HighPassEffect>());
    });

    test('an echo and a reverb go on after the sound', () async {
      for (final effect in [
        EchoEffect(delay: 0.2, decay: 0.8),
        ReverbEffect(roomSize: 0.9, damping: 0.1),
      ]) {
        final sfx = engine.createBus('tail${effect.runtimeType}')
          ..addEffect(effect);
        final clip = await loadTone('tail${effect.runtimeType}');
        final voice = engine.playMusic(clip, bus: sfx);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        voice.stop();
        // The voice is gone, and the bus still sounds.
        final tail = (await _capture(frames: 4096, skipFrames: 4096)).level;
        expect(tail, greaterThan(1e-4), reason: '${effect.runtimeType}');
        sfx.removeEffect(effect);
      }
    });

    test('a limiter keeps the bus under its ceiling', () async {
      final sfx = engine.createBus('limited');
      final clip = await loadTone('limited');
      // Eight voices of a half-scale tone, in phase: four times full scale.
      final voices = [
        for (var i = 0; i < 8; i++) engine.playMusic(clip, bus: sfx),
      ];
      final loud = (await _capture()).level;

      sfx.addEffect(LimiterEffect(threshold: -20, ceiling: -18));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final limited = (await _capture()).level;
      expect(limited, lessThan(loud * 0.25));
      for (final voice in voices) {
        voice.stop();
      }
    });

    test('effects take their position in the native filter stack', () {
      final sfx = engine.createBus('order') as SoloudAudioBus;
      final filters = sfx.bus!.filters;
      final limiter = LimiterEffect();
      sfx.addEffect(limiter);
      // A filter the app adds itself, behind the limiter.
      filters.lofiFilter.activate();
      final eq = EqEffect();
      sfx.addEffect(eq, index: 0);
      expect(
        [
          filters.parametricEqFilter.index,
          filters.limiterFilter.index,
          filters.lofiFilter.index,
        ],
        [0, 1, 2],
      );

      // Moved last, the EQ goes after every filter.
      sfx.moveEffect(eq, 1);
      expect(sfx.effects, [limiter, eq]);
      expect(
        [
          filters.limiterFilter.index,
          filters.lofiFilter.index,
          filters.parametricEqFilter.index,
        ],
        [0, 1, 2],
      );
      // Moved first, it goes in front of the limiter.
      sfx.moveEffect(eq, 0);
      expect(filters.parametricEqFilter.index, 0);
      expect(filters.limiterFilter.index, 1);

      // Added last, an effect goes after every filter too.
      final echo = EchoEffect();
      sfx.addEffect(echo);
      expect(filters.echoFilter.index, 3);
      // A parameter set after the moves reaches its filter.
      limiter.ceiling.value = -6;
      expect(filters.limiterFilter.outputCeiling().value, closeTo(-6, 1e-6));
      filters.lofiFilter.deactivate();
    });

    test(
      'an EQ boost in front of a limiter is limited, behind it not',
      () async {
        final sfx = engine.createBus('boosted');
        final clip = await loadTone('boosted');
        final voice = engine.playMusic(clip, bus: sfx);
        final limiter = LimiterEffect(threshold: -20, ceiling: -18);
        final boost = EqEffect(low: 12, mid: 12, high: 12);
        sfx
          ..addEffect(limiter)
          ..addEffect(boost, index: 0);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final limited = (await _capture()).level;

        sfx.moveEffect(boost, 1);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final boosted = (await _capture()).level;
        expect(boosted, greaterThan(limited * 2));
        voice.stop();
      },
    );

    test(
      'an effect added before the engine runs is applied when it does',
      () async {
        root.remove(holder);
        final engine = SoloudAudioEngine();
        final lowPass = LowPassEffect(cutoff: 40, resonance: 0.5);
        final sfx = engine.createBus('early')..addEffect(lowPass);
        holder = Node()..addComponent(engine);
        root.add(holder);
        while (!engine.isLoaded) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final clip = await engine.loadClipFromBytes('early', tone);
        final muffled = engine.playMusic(clip, bus: sfx);
        final wet = (await _capture()).level;
        muffled.stop();
        final plain = engine.playMusic(clip);
        final dry = (await _capture()).level;
        plain.stop();
        expect(wet, lessThan(dry * 0.2));
      },
    );
  });

  group('analyzer', () {
    // The frequency of the loudest FFT bin of [analyzer], once its data has
    // settled.
    Future<double> loudestFrequency(AudioAnalyzer analyzer) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final fft = analyzer.fft;
      var loudest = 0;
      for (var k = 1; k < fft.length; k++) {
        if (fft[k] > fft[loudest]) loudest = k;
      }
      return analyzer.frequencyOf(loudest);
    }

    test(
      'a 440 Hz tone peaks in its FFT bin, on the master and on a bus',
      () async {
        final sfx = engine.createBus('analyzed');
        final onBus = sfx.createAnalyzer(windowSize: 1024);
        final onMaster = engine.masterBus.createAnalyzer(windowSize: 1024);
        final clip = await loadTone('analyzed');
        // Quiet, so the loudest bin stays under the top of the decibel range
        // (-30 dB by default) instead of several bins reading 1.
        final voice = engine.playMusic(clip, bus: sfx, volume: 0.02);
        final binHz = onBus.sampleRate / 1024;
        expect(await loudestFrequency(onBus), closeTo(440, binHz));
        expect(await loudestFrequency(onMaster), closeTo(440, binHz));
        expect(onBus.wave, hasLength(1024));
        expect(onBus.fft, hasLength(512));
        // The tone at 0.01, panned to the middle (0.007 on each channel).
        expect(onBus.peak, inInclusiveRange(0.005, 0.012));
        // New windows keep coming, about one per device period.
        final before = onBus.revision;
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(onBus.revision, greaterThan(before + 5));
        voice.stop();
        onBus.dispose();
        onMaster.dispose();
      },
    );

    test('silence and a paused bus read zeros', () async {
      final sfx = engine.createBus('paused');
      final analyzer = sfx.createAnalyzer(release: Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // A playing bus with nothing in it.
      expect(analyzer.peak, 0);
      final clip = await loadTone('paused');
      final voice = engine.playMusic(clip, bus: sfx);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(analyzer.peak, greaterThan(0.1));

      sfx.pause();
      // At once, without waiting for the data to go stale.
      expect(analyzer.peak, 0);
      expect(analyzer.fft.every((bin) => bin == 0), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(analyzer.peak, 0);
      sfx.resume();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(analyzer.peak, greaterThan(0.1));
      voice.stop();
      analyzer.dispose();
    });

    test('a low-pass on a bus takes the tone out of its data', () async {
      final sfx = engine.createBus('filteredData');
      final analyzer = sfx.createAnalyzer(fft: false, release: Duration.zero);
      final clip = await loadTone('filteredData');
      final voice = engine.playMusic(clip, bus: sfx);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final dry = analyzer.peak;
      sfx.addEffect(LowPassEffect(cutoff: 40, resonance: 0.5));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(analyzer.peak, lessThan(dry * 0.2));
      // And its volume.
      sfx.removeEffect(sfx.effects.single);
      sfx.volume = 0.25;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(analyzer.peak, closeTo(dry * 0.25, dry * 0.05));
      expect(analyzer.fft, isEmpty);
      voice.stop();
      analyzer.dispose();
    });

    test('the analyzers of a bus share its analysis', () async {
      final sfx = engine.createBus('shared') as SoloudAudioBus;
      final first = sfx.createAnalyzer(windowSize: 512);
      final second = sfx.createAnalyzer(windowSize: 512);
      expect(() => sfx.createAnalyzer(), throwsStateError);
      expect(sfx.bus!.getVisualizationEnabled(), isTrue);
      first.dispose();
      expect(sfx.bus!.getVisualizationEnabled(), isTrue);
      second.dispose();
      expect(sfx.bus!.getVisualizationEnabled(), isFalse);
      // Once they are gone, other settings are taken.
      sfx.createAnalyzer().dispose();
    });

    test('an analyzer comes back with the engine', () async {
      final clip = await loadTone('remount');
      final sfx = engine.createBus('remount');
      final analyzer = sfx.createAnalyzer(release: Duration.zero);
      root.remove(holder);
      expect(analyzer.peak, 0);
      root.add(holder);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final voice = engine.playMusic(clip, bus: sfx);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(analyzer.peak, greaterThan(0.1));
      voice.stop();
      analyzer.dispose();
    });

    test('the rms level and a release follow a tone', () async {
      final sfx = engine.createBus('levels');
      final analyzer = sfx.createAnalyzer(
        release: const Duration(milliseconds: 300),
      );
      final clip = await loadTone('levels');
      final voice = engine.playMusic(clip, bus: sfx);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final peak = analyzer.peak;
      expect(peak, greaterThan(0.1));
      // A sine: 0.7 of its peak.
      expect(analyzer.rms, closeTo(peak / math.sqrt2, peak * 0.08));
      expect(analyzer.fft.reduce(math.max), greaterThan(0.9));

      voice.stop();
      // Half a release time later the levels are on their way down.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(analyzer.peak, inExclusiveRange(peak * 0.4, peak * 0.9));
      expect(analyzer.rms, inExclusiveRange(peak * 0.25, peak * 0.65));
      expect(analyzer.fft.reduce(math.max), inExclusiveRange(0.4, 0.9));
      // And five release times later they are down.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(analyzer.peak, lessThan(peak * 0.03));
      expect(analyzer.fft.reduce(math.max), lessThan(0.03));
      analyzer.dispose();
    });

    test(
      "an analyzer turns flutter_soloud's FFT smoothing off for its bus only",
      () async {
        // The app's own setting, which freezes every bin at zero: only a
        // visualization that does not follow it moves.
        soloud.setFftSmoothing(1, attack: 1);
        addTearDown(() => soloud.setFftSmoothing(0.8));
        final sfx = engine.createBus('raw') as SoloudAudioBus;
        final other = engine.createBus('other') as SoloudAudioBus;
        final clip = await loadTone('raw');

        // What a visualization of the app's own reads from [bus] while the
        // tone plays through [through].
        Future<double> appReads(sl.Bus bus, SoloudAudioBus through) async {
          bus.setVisualizationEnabled(
            true,
            windowSize: 1024,
            kind: sl.VisualizationKind.fft,
          );
          Float32List? latest;
          final events = bus.audioVisualizationEvents.listen(
            (data) => latest = data.fftData,
          );
          final voice = engine.playMusic(clip, bus: through);
          await Future<void>.delayed(const Duration(milliseconds: 300));
          voice.stop();
          await events.cancel();
          bus.setVisualizationEnabled(false);
          return latest!.reduce(math.max);
        }

        final analyzer = sfx.createAnalyzer(release: Duration.zero);
        final voice = engine.playMusic(clip, bus: sfx);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(analyzer.fft.reduce(math.max), greaterThan(0.9));
        voice.stop();
        // Unsmoothed, the bins of a tone that stopped fall at once.
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(analyzer.fft.reduce(math.max), lessThan(0.05));

        // Another bus still follows the app's setting.
        expect(await appReads(other.bus!, other), 0);
        expect(sfx.bus!.fftSmoothing, 0);
        analyzer.dispose();
        // And so does the analyzed bus, once its analyzer is gone.
        expect(sfx.bus!.fftSmoothing, isNull);
        expect(await appReads(sfx.bus!, sfx), 0);
      },
    );

    test(
      "an analyzer gives the bus back the app's own FFT smoothing",
      () async {
        final sfx = engine.createBus('own') as SoloudAudioBus;
        final clip = await loadTone('own');
        // A first sound starts the native bus.
        engine.playMusic(clip, bus: sfx).stop();
        final bus = sfx.bus!..setFftSmoothing(0.6, attack: 0.2);

        final first = sfx.createAnalyzer();
        final second = sfx.createAnalyzer();
        expect(bus.fftSmoothing, 0);
        expect(bus.fftAttack, 0);
        first.dispose();
        expect(bus.fftSmoothing, 0, reason: 'an analyzer is left');
        second.dispose();
        expect(bus.fftSmoothing, 0.6);
        expect(bus.fftAttack, 0.2);
      },
    );
  });

  group('clock and scheduling', () {
    test(
      'the clock follows the audio, and the playhead is not ahead',
      () async {
        final clip = await loadTone('clock');
        // A voice keeps the output device, and so the clock, running.
        final voice = engine.playMusic(clip);
        final before = engine.clock;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final elapsed = engine.clock - before;
        expect(elapsed.inMilliseconds, inInclusiveRange(350, 700));
        expect(engine.playheadTime, lessThanOrEqualTo(engine.clock));
        expect(engine.outputLatency, greaterThanOrEqualTo(Duration.zero));
        voice.stop();
      },
    );

    test('one-shots started at a time keep their exact spacing', () async {
      final click = await engine.loadClipFromBytes('scheduled', _clickWav());
      final output = _captureMono(seconds: 1.2);
      // All asked for at once: started plainly, they would begin together.
      final first = engine.clock + const Duration(milliseconds: 200);
      for (var i = 0; i < 6; i++) {
        engine.playOneShot(
          click,
          at: first + const Duration(milliseconds: 150) * i,
        );
      }
      final onsets = _onsets(await output, soloud.sampleRate);

      expect(onsets, hasLength(6));
      for (var i = 1; i < onsets.length; i++) {
        expect(onsets[i] - onsets[i - 1], closeTo(0.15, 0.0005));
      }
    });

    test('a voice with a start time is live and silent until then', () async {
      final clip = await loadTone('pending');
      final voice = engine.playOneShot(
        clip,
        at: engine.clock + const Duration(seconds: 5),
      );
      expect(voice.isPlaying, isTrue);
      expect((await _capture()).level, lessThan(1e-4));
      voice.stop();
      expect(voice.isPlaying, isFalse);
    });

    test('stopAt and fadeAt act at their time', () async {
      final clip = await loadTone('stopAt');
      final stopped = engine.playMusic(clip);
      final faded = engine.playMusic(clip);
      final at = engine.clock + const Duration(milliseconds: 400);
      stopped.stopAt(at);
      faded.fadeAt(at, 0, const Duration(milliseconds: 200), thenStop: true);
      // Before the time both still play.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(stopped.isPlaying, isTrue);
      expect(faded.isPlaying, isTrue);

      await _until(() => !stopped.isPlaying);
      expect(engine.clock, greaterThanOrEqualTo(at));
      await _until(() => !faded.isPlaying);
      expect(
        engine.clock,
        greaterThanOrEqualTo(at + const Duration(milliseconds: 200)),
      );
    });
  });

  test('clips of one asset share one decoded sound', () async {
    final before = soloud.activeSounds.length;
    final a = await loadTone('shared');
    final b = await loadTone('shared');
    expect(soloud.activeSounds.length, before + 1);

    a.dispose();
    expect(soloud.activeSounds.length, before + 1);
    expect(b.isDisposed, isFalse);

    b.dispose();
    await _settle();
    expect(soloud.activeSounds.length, before);
  });

  test('disposing a clip stops only its own voices', () async {
    final a = await loadTone('shared');
    final b = await loadTone('shared');
    final voiceA = engine.playOneShot(a);
    final voiceB = engine.playOneShot(b);

    a.dispose();
    await _settle();

    expect(voiceA.isPlaying, isFalse);
    expect(voiceB.isPlaying, isTrue);
    b.dispose();
  });

  test('a bus volume scales the voices routed through it', () async {
    final clip = await loadTone();
    final sfx = engine.createBus('sfx');

    final voice = engine.playOneShot(clip, bus: sfx);
    final full = (await _capture()).level;
    sfx.volume = 0.25;
    final quarter = (await _capture()).level;
    voice.stop();

    expect(quarter / full, closeTo(0.25, 0.03));
  });

  test('nested bus volumes multiply', () async {
    final clip = await loadTone();
    final sfx = engine.createBus('sfx');
    final steps = engine.createBus('steps', parent: sfx);

    final voice = engine.playOneShot(clip, bus: steps);
    final full = (await _capture()).level;
    sfx.volume = 0.5;
    steps.volume = 0.5;
    final quarter = (await _capture()).level;
    voice.stop();

    expect(quarter / full, closeTo(0.25, 0.03));
  });

  test('a bus volume set before the engine loaded is applied', () async {
    root.remove(holder);
    holder = Node();
    engine = SoloudAudioEngine();
    final sfx = engine.createBus('sfx')..volume = 0.25;
    holder.addComponent(engine);
    root.add(holder);
    await waitForLoad();
    final clip = await loadTone();

    final quiet = engine.playOneShot(clip, bus: sfx);
    final quarter = (await _capture()).level;
    quiet.stop();
    final loud = engine.playOneShot(clip);
    final full = (await _capture()).level;
    loud.stop();

    expect(quarter / full, closeTo(0.25, 0.03));
  });

  test('the master volume scales every bus', () async {
    final clip = await loadTone();
    final sfx = engine.createBus('sfx');

    final voice = engine.playOneShot(clip, bus: sfx);
    final full = (await _capture()).level;
    engine.masterVolume = 0.5;
    final half = (await _capture()).level;
    voice.stop();

    expect(half / full, closeTo(0.5, 0.05));
    expect(soloud.getGlobalVolume(), closeTo(0.05, 1e-6));
  });

  test('a playing voice can move to another bus', () async {
    final clip = await loadTone();
    final muted = engine.createBus('muted')..volume = 0;

    final voice = engine.playOneShot(clip);
    final before = (await _capture()).level;
    voice.setBus(muted);
    final after = (await _capture()).level;
    voice.stop();

    expect(before, greaterThan(0.001));
    expect(after, lessThan(before * 0.01));
  });

  test('a moved voice stays on its bus when another starts', () async {
    final clip = await loadTone();
    final muted = engine.createBus('muted')..volume = 0;

    final voice = engine.playOneShot(clip);
    final before = (await _capture()).level;
    voice.setBus(muted);
    // A play right after the move makes the render-ahead ring mix again
    // from before it, which must not put the voice back on the master bus.
    final other = engine.playOneShot(clip, bus: muted);
    final after = (await _capture()).level;
    voice.stop();
    other.stop();

    expect(before, greaterThan(0.001));
    expect(after, lessThan(before * 0.01));
  });

  test(
    'backgrounding stops the device and resuming restores the sound',
    () async {
      final clip = await loadTone();
      final voice = engine.playOneShot(clip);
      final playing = (await _capture()).level;

      engine
        ..didChangeAppLifecycleState(AppLifecycleState.hidden)
        ..didChangeAppLifecycleState(AppLifecycleState.paused);
      await _until(
        () => soloud.getAudioDeviceState() == sl.AudioDeviceState.stopped,
      );
      engine.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _until(
        () => soloud.getAudioDeviceState() == sl.AudioDeviceState.started,
      );
      final resumed = (await _capture()).level;
      voice.stop();

      expect(resumed / playing, closeTo(1, 0.1));
    },
  );

  test('a voice started in the background stays silent', () async {
    final clip = await loadTone();
    engine.didChangeAppLifecycleState(AppLifecycleState.paused);
    await _until(
      () => soloud.getAudioDeviceState() == sl.AudioDeviceState.stopped,
    );

    final voice = engine.playOneShot(clip);
    final level = (await _capture()).level;
    voice.stop();
    engine.didChangeAppLifecycleState(AppLifecycleState.resumed);

    expect(level, lessThan(0.0001));
  });

  test('a voice the app paused stays paused after a round trip', () async {
    final clip = await loadTone();
    final voice = engine.playOneShot(clip)..pause();

    engine.didChangeAppLifecycleState(AppLifecycleState.paused);
    engine.didChangeAppLifecycleState(AppLifecycleState.resumed);
    final level = (await _capture()).level;
    voice.stop();

    expect(voice.isPaused, isTrue);
    expect(level, lessThan(0.0001));
  });

  test('the buses come back after the app re-initialized SoLoud', () async {
    final sfx = engine.createBus('sfx');
    soloud.deinit();
    await soloud.init();
    // The next test's engine initializes SoLoud with its defaults again.
    addTearDown(soloud.deinit);
    soloud.setGlobalVolume(0.05);
    final clip = await loadTone();

    final voice = engine.playOneShot(clip, bus: sfx);
    final level = (await _capture()).level;
    voice.stop();

    expect(level, greaterThan(0.001));
  });

  group('render-ahead ring', () {
    // Mounts an engine that initializes SoLoud with its own options, in
    // place of the one setUp mounted. SoLoud is left deinitialized, so the
    // next test's engine initializes it with the defaults again.
    Future<void> remount(SoloudAudioEngine configured) async {
      root.remove(holder);
      soloud.deinit();
      await mountEngine(configured);
      addTearDown(soloud.deinit);
    }

    test('it is on by default', () async {
      await remount(SoloudAudioEngine());
      expect(soloud.isRenderAheadEnabled, isTrue);

      // The playhead trails the mixer by what is in the ring.
      final clip = await loadTone();
      final voice = engine.playOneShot(clip);
      await _capture();
      expect(engine.playheadTime, lessThan(engine.clock));
      expect(engine.outputLatency, greaterThan(Duration.zero));
      voice.stop();
    });

    // Starting a bus changes what the ring holds: a sound that started the
    // master bus could not be mixed into the ring and was heard a ring late.
    test('the master bus runs before the first sound', () async {
      await remount(SoloudAudioEngine());
      final master = engine.masterBus as SoloudAudioBus;
      final handle = master.bus?.soundHandle;
      expect(handle, isNotNull);

      final voice = engine.playOneShot(await loadTone());
      // The first sound did not start the bus again.
      expect(master.bus!.soundHandle, handle);
      expect(soloud.getIsValidVoiceHandle(handle!), isTrue);
      voice.stop();
    });

    test('renderAheadFrames: 0 leaves it off', () async {
      await remount(SoloudAudioEngine(renderAheadFrames: 0));
      expect(soloud.isRenderAheadEnabled, isFalse);
      expect(soloud.getOutputLatency(), Duration.zero);
    });
  });

  test('unmounting stops the voices and the buses', () async {
    final clip = await loadTone();
    engine
      ..createBus('sfx')
      ..playOneShot(clip);

    root.remove(holder);
    await _settle();
    expect(soloud.getActiveVoiceCount(), 0);

    // Mounted again for tearDown.
    root.add(holder);
  });
}

/// Waits until [done] holds, or fails after two seconds.
Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Lets SoLoud report ended voices and disposed sounds.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 300));

/// The bytes of a one-second, 440 Hz mono WAV at half amplitude.
Uint8List _sineWav() {
  const sampleRate = 44100;
  const frames = sampleRate;
  final data = ByteData(44 + frames * 2);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      data.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + frames * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, frames * 2, Endian.little);
  for (var i = 0; i < frames; i++) {
    final sample = 0.5 * math.sin(2 * math.pi * 440 * i / sampleRate);
    data.setInt16(44 + i * 2, (sample * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

/// A 60 ms WAV: a 2 ms burst, then silence.
Uint8List _clickWav() {
  const sampleRate = 44100;
  final frames = (sampleRate * 0.06).round();
  final data = ByteData(44 + frames * 2);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      data.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + frames * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, frames * 2, Endian.little);
  for (var i = 0; i < (sampleRate * 0.002).round(); i++) {
    data.setInt16(44 + i * 2, 26000, Endian.little);
  }
  return data.buffer.asUint8List();
}

/// The left channel of the mixer output over [seconds].
Future<List<double>> _captureMono({required double seconds}) async {
  final soloud = sl.SoLoud.instance;
  final wanted = (seconds * soloud.sampleRate).round();
  final samples = <double>[];
  final stream = soloud.startMixerOutputStream(chunkPCMFrames: 2048);
  try {
    await for (final chunk in stream) {
      final frames = Uint8List.fromList(chunk).buffer.asFloat32List();
      for (var i = 0; i < frames.length; i += 2) {
        samples.add(frames[i]);
      }
      if (samples.length >= wanted) break;
    }
  } finally {
    soloud.stopMixerOutputStream();
  }
  return samples;
}

/// The times, in seconds, where a sound starts after 50 ms of silence.
List<double> _onsets(List<double> samples, int sampleRate) {
  final onsets = <double>[];
  var quietUntil = -1;
  for (var i = 0; i < samples.length; i++) {
    if (i > quietUntil && samples[i].abs() > 0.005) {
      onsets.add(i / sampleRate);
      quietUntil = i + (sampleRate * 0.05).round();
    }
  }
  return onsets;
}

/// RMS of each output channel over a short window of the mixer output.
typedef _Output = ({double left, double right});

extension on _Output {
  double get level => math.max(left, right);
}

// The first [skipFrames] frames are left out, so that what was mixed before
// the call does not count: with the render-ahead ring a change the ring
// cannot mix back is heard up to two mix buffers and a device period later.
Future<_Output> _capture({int frames = 8192, int skipFrames = 6144}) async {
  const channels = 2;
  final wanted = (frames + skipFrames) * channels * 4;
  final builder = BytesBuilder(copy: false);
  final soloud = sl.SoLoud.instance;
  final stream = soloud.startMixerOutputStream(chunkPCMFrames: 2048);
  try {
    await for (final chunk in stream) {
      builder.add(chunk);
      if (builder.length >= wanted) break;
    }
  } finally {
    soloud.stopMixerOutputStream();
  }
  final bytes = builder.takeBytes();
  final samples = Uint8List.fromList(
    bytes.sublist(skipFrames * channels * 4, wanted),
  ).buffer.asFloat32List();
  double rms(int channel) {
    var sum = 0.0;
    for (var i = channel; i < samples.length; i += channels) {
      sum += samples[i] * samples[i];
    }
    return math.sqrt(sum / (samples.length / channels));
  }

  return (left: rms(0), right: rms(1));
}
