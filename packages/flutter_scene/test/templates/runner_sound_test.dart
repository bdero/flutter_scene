// The web runner cannot read a file outside test/, so the VM covers it.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/ragdoll.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/sound.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/world.dart';

class _Clip extends AudioClip {
  _Clip(this.name);
  final String name;

  @override
  Duration? get duration => null;

  @override
  bool get isDisposed => false;

  @override
  void dispose() {}
}

class _Voice extends AudioVoice {
  _Voice(this.clip);
  final _Clip clip;
  AudioBus? bus;

  @override
  bool isPlaying = true;
  @override
  bool isPaused = true;
  @override
  double volume = 1, pitch = 1, pan = 0;
  @override
  bool looping = false;

  @override
  void start() => isPaused = false;
  @override
  void pause() => isPaused = true;
  @override
  void resume() => isPaused = false;
  @override
  void stop() => isPlaying = false;
  @override
  void setBus(AudioBus? bus) => this.bus = bus;
  @override
  void setPositional(bool positional) {}
  @override
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  ) {}
}

class _Bus extends AudioBus {
  _Bus(this.name, this.parent);
  @override
  final String name;
  @override
  final AudioBus? parent;
  @override
  double volume = 1;
}

class _Engine extends AudioEngine {
  final List<_Voice> voices = [];
  final Set<String> loaded = {};

  /// The asset whose load fails.
  String? broken;

  @override
  String get backendName => 'fake';
  @override
  late final AudioBus masterBus = _Bus('master', null);
  @override
  AudioBus onCreateBus(String name, AudioBus parent) => _Bus(name, parent);
  @override
  Future<AudioClip> loadClip(String assetKey) async {
    if (assetKey == broken) throw StateError('No $assetKey');
    loaded.add(assetKey);
    return _Clip(assetKey);
  }

  @override
  Future<AudioClip> loadClipFromBytes(String key, Uint8List bytes) async =>
      _Clip(key);
  @override
  AudioVoice createVoice(AudioClip clip) {
    final voice = _Voice(clip as _Clip);
    voices.add(voice);
    return voice;
  }

  @override
  void onSyncListener(
    Vector3 position,
    Vector3 forward,
    Vector3 up,
    Vector3 velocity,
  ) {}
}

// What the sounds read of the scene, which needs a GPU.
class _World implements World {
  _World(this.run);
  @override
  final SundownRun run;
  @override
  Hour hour = Hour.of(0);
  @override
  bool paused = false, slowed = false;
  @override
  double hinge = 1;
  @override
  Size viewSize = const Size(1280, 800);
  @override
  final Node tumbleweed = Node();
  @override
  final PerspectiveCamera camera = PerspectiveCamera();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SundownRun run;
  late _World world;
  late Node root;
  late _Engine engine;
  late Sound sound;

  setUp(() async {
    run = SundownRun();
    world = _World(run);
    root = Node()..add(world.tumbleweed);
    engine = _Engine();
    sound = Sound(world, engine);
    await sound.load(root);
    world.tumbleweed.getComponent<ClipAudioSource>()!.mount();
  });

  _Voice loop(String name) =>
      engine.voices.firstWhere((voice) => voice.clip.name.contains(name));
  List<String> played() => [
    for (final voice in engine.voices)
      voice.clip.name.split('/').last.split('.').first,
  ];
  LowPassEffect muffle() =>
      engine.findBus('world')!.effects.single as LowPassEffect;
  void pass(double seconds) {
    for (var t = 0.0; t < seconds; t += 0.05) {
      sound.update(0.05);
    }
  }

  test('it loads every sound that ships, and no other', () {
    final folder = [
      Directory('templates/runner/assets/sounds'),
      Directory('../flutter_scene/templates/runner/assets/sounds'),
    ].firstWhere((directory) => directory.existsSync());
    final shipped = {
      for (final file in folder.listSync())
        if (file.path.endsWith('.ogg'))
          'assets/sounds/${file.uri.pathSegments.last}',
    };
    expect(engine.loaded, shipped);
    expect(
      File.fromUri(folder.uri.resolve('SOURCES.txt')).existsSync(),
      isTrue,
    );
  });

  test('a streak climbs a pentatonic scale and starts over', () {
    const base = {'g4': 0, 'c5': 5, 'g5': 12, 'c6': 17, 'g6': 24};
    final notes = [
      for (final (note, shift) in Sound.ladder) base[note]! + shift,
    ];
    for (var i = 1; i < notes.length; i++) {
      expect(notes[i], greaterThan(notes[i - 1]));
    }
    // G, A, C, D and E.
    expect({for (final note in notes) note % 12}, {0, 2, 5, 7, 9});

    expect(
      [for (var i = 1; i <= 12; i++) Sound.degreeOf(i)],
      [for (var i = 0; i < 12; i++) i],
    );
    expect(
      [for (var i = 13; i <= 18; i++) Sound.degreeOf(i)],
      [
        7, 8, 9, 10, 11, 7, //
      ],
    );

    engine.voices.clear();
    for (final streak in [1, 2, 3, 1]) {
      run.streak = streak;
      sound.pickUp();
    }
    expect(
      [
        for (final voice in engine.voices)
          if (voice.clip.name.contains('note')) voice.clip.name.split('_').last,
      ],
      ['g4.ogg', 'g4.ogg', 'c5.ogg', 'g4.ogg'],
    );
    expect(engine.voices[2].pitch, closeTo(math.pow(2, 2 / 12), 1e-9));
  });

  test('steps lift with speed, and no take plays twice running', () {
    double mean(double speed) {
      engine.voices.clear();
      run.speed = speed;
      for (var i = 0; i < 300; i++) {
        sound.notice(Moment.step);
      }
      final takes = played();
      for (var i = 1; i < takes.length; i++) {
        expect(takes[i], isNot(takes[i - 1]));
      }
      return engine.voices.fold(0.0, (sum, voice) => sum + voice.volume) / 300;
    }

    final slow = mean(SundownRun.startSpeed);
    final fast = mean(SundownRun.topSpeed);
    expect(fast, greaterThan(slow));
    expect(fast, lessThan(0.3));
  });

  test('a step does not double a landing', () {
    engine.voices.clear();
    sound
      ..notice(Moment.land)
      ..notice(Moment.step)
      ..update(0.3)
      ..notice(Moment.step);
    expect(engine.voices, hasLength(2));
    expect(played().first, startsWith('step_grit'));
  });

  test('the insects sing by night alone', () {
    final insects = loop('dusk_insects');
    expect(insects.looping, isTrue);
    for (final (at, level) in [(0.0, 0.0), (1400.0, 0.8), (0.0, 0.0)]) {
      world.hour = Hour.of(at);
      sound.update(0.1);
      expect(insects.volume, closeTo(level, 1e-9));
    }
  });

  test('the wind never stops and lifts a little with speed', () {
    final wind = loop('wind_bed');
    expect(wind.looping, isTrue);
    expect(wind.volume, 0);
    sound.update(0.1);
    final calm = wind.volume;
    expect(calm, inInclusiveRange(0.4, 0.6));
    run.speed = SundownRun.topSpeed;
    sound.update(0.1);
    expect(wind.volume, greaterThan(calm));
    expect(wind.volume, lessThan(0.8));
  });

  test('gusts come and go and are never there for long', () {
    final gusts = loop('wind_gusts');
    var rises = 0, longest = 0.0, blowing = 0.0;
    for (var t = 0.0; t < 1800; t += 0.1) {
      final before = gusts.volume;
      sound.update(0.1);
      if (before == 0 && gusts.volume > 0) rises++;
      blowing = gusts.volume > 0 ? blowing + 0.1 : 0;
      longest = math.max(longest, blowing);
      expect(gusts.volume, lessThanOrEqualTo(0.7));
    }
    expect(rises, inInclusiveRange(38, 90));
    expect(longest, lessThan(14.5));
  });

  test('the scarf flaps in a run alone, louder with speed', () {
    final scarf = loop('scarf_loop');
    sound.update(0.1);
    expect(scarf.volume, 0);
    run.start(seed: 1);
    sound.update(0.1);
    final slow = scarf.volume;
    expect(slow, greaterThan(0));
    run.speed = SundownRun.topSpeed;
    sound.update(0.1);
    expect(scarf.volume, greaterThan(slow));
    world.paused = true;
    sound.update(0.1);
    expect(scarf.volume, 0);
    world.paused = false;
    sound.update(0.1);
    expect(scarf.volume, greaterThan(slow));
    run.phase = Phase.over;
    sound.update(0.1);
    expect(scarf.volume, 0);
  });

  test('each landing of the body is heard once, up to a few', () {
    final body = run.body = Ragdoll(const Stride(0).joints(), [
      for (var i = 0; i < Ragdoll.count; i++) Vector3.zero(),
    ]);
    engine.voices.clear();
    void land(double speed) {
      body.thuds.add((at: Vector3(2, 0, 0), speed: speed));
      sound
        ..update(0.1)
        ..update(0.1);
    }

    land(9);
    land(2.5);
    expect(played(), everyElement(startsWith('body_fall')));
    expect(engine.voices, hasLength(2));
    expect(engine.voices[0].volume, greaterThan(2 * engine.voices[1].volume));
    for (var i = 0; i < 4; i++) {
      land(3);
    }
    expect(engine.voices, hasLength(3));

    run.body = null;
    sound.update(0.1);
    run.body = body;
    sound.update(0.1);
    expect(engine.voices, hasLength(6));
  });

  test('the sign creaks once each time it swings out', () {
    engine.voices.clear();
    pass(1);
    for (var i = 1; i <= 2; i++) {
      for (final hinge in [0.0, 0.0, 0.1, 0.6, 1.0, 1.0]) {
        world.hinge = hinge;
        sound.update(0.1);
      }
      expect(played(), hasLength(i));
      expect(played(), everyElement(startsWith('hinge')));
    }
    expect(engine.voices.first.pan, lessThan(0));
  });

  test(
    'a sign that started without the sounds creaks if it just did',
    () async {
      for (final (hinge, creaks) in [(0.1, 1), (0.6, 0)]) {
        final late = _Engine();
        final sound = Sound(_World(run)..hinge = hinge, late);
        await sound.load(Node());
        sound
          ..update(0.1)
          ..update(0.1);
        expect(
          late.voices.where((voice) => voice.clip.name.contains('hinge')),
          hasLength(creaks),
        );
      }
    },
  );

  test('one bell rings at a time, and a new best goes first', () {
    engine.voices.clear();
    sound.notice(Moment.milestone);
    sound.notice(Moment.best);
    expect(played(), ['milestone_bell', 'best_bell']);
    expect(engine.voices.first.isPlaying, isFalse);
    sound.notice(Moment.milestone);
    expect(engine.voices, hasLength(2));
    engine.voices.last.stop();
    sound.notice(Moment.milestone);
    expect(played().last, 'milestone_bell');
    expect(engine.voices.every((voice) => voice.volume < 0.2), isTrue);
  });

  test('a hawk cries now and then by day and falls silent at dusk', () {
    engine.voices.clear();
    pass(3600);
    final cries = played();
    expect(cries, everyElement(startsWith('hawk')));
    expect(cries.length, inInclusiveRange(22, 52));
    for (var i = 1; i < cries.length; i++) {
      expect(cries[i], isNot(cries[i - 1]));
    }
    expect(engine.voices.first.bus!.name, 'far');
  });

  test('a coyote calls now and then after dark, never the same twice', () {
    world.hour = Hour.of(600);
    engine.voices.clear();
    pass(300);
    expect(engine.voices, isEmpty);

    world.hour = Hour.of(1000);
    pass(1800);
    expect(engine.voices.length, inInclusiveRange(20, 46));
    expect(played(), isNot(contains('coyote_pack')));

    world.hour = Hour.of(1400);
    pass(3600);
    final calls = played();
    expect(calls, contains('coyote_pack'));
    for (var i = 1; i < calls.length; i++) {
      expect(calls[i], isNot(calls[i - 1]));
    }
  });

  test('a pause and a slow motion muffle the canyon and let it back', () {
    void expectMuffled({required bool muffled}) {
      sound.update(0.01);
      expect(muffle().wet.value, muffled ? 0.85 : 0);
    }

    expectMuffled(muffled: false);
    world.paused = true;
    expectMuffled(muffled: true);
    world.paused = false;
    expectMuffled(muffled: false);
    world.slowed = true;
    expectMuffled(muffled: true);
    world.slowed = false;
    expectMuffled(muffled: false);
    expect(engine.findBus('interface')!.parent, engine.masterBus);
  });

  test('a tumbleweed rustles as it passes, when it is there', () {
    engine.voices.clear();
    void roll() {
      for (var z = -20.0; z < 20; z++) {
        world.tumbleweed.position = Vector3(-6, 0.5, z);
        sound.update(0.1);
      }
    }

    roll();
    expect(played(), [startsWith('brush')]);
    world.tumbleweed.visible = false;
    roll();
    expect(engine.voices, hasLength(1));
  });

  test('off is silent and keeps what plays playing', () {
    expect(engine.masterVolume, 0);
    sound.on = true;
    expect(engine.masterVolume, 1);
    sound
      ..step()
      ..on = false;
    expect(engine.masterVolume, 0);
    expect(engine.voices.every((voice) => voice.isPlaying), isTrue);
  });

  test('the game goes on when a sound is missing', () async {
    final sound = Sound(
      _World(run),
      _Engine()..broken = 'assets/sounds/scuff_01.ogg',
    );
    await sound.load(Node());
    sound
      ..notice(Moment.swerve)
      ..update(1);
    expect(sound.describe()['loaded'], isFalse);
  });
}
