// The web runner cannot read a file outside test/, so the VM covers it.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/interface.dart' show Sheet;
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/shell.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/sound.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/world.dart';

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
  bool positional = false;
  Vector3? place;

  @override
  bool isPlaying = true;
  @override
  bool isPaused = true;
  @override
  double volume = 1, pitch = 1, pan = 0;
  @override
  bool looping = false;

  /// The volume it started at, and how long its last fades take.
  double loudness = 0;
  Duration? fadesIn, fadesOutIn;

  @override
  void fadeOut(Duration duration, {bool thenPause = false}) =>
      fadesOutIn = duration;
  @override
  void start() {
    isPaused = false;
    loudness = volume;
  }

  @override
  void fadeVolume(double to, Duration duration) {
    volume = to;
    fadesIn = duration;
  }

  @override
  void pause() => isPaused = true;
  @override
  void resume() => isPaused = false;
  @override
  void stop() => isPlaying = false;
  @override
  void setBus(AudioBus? bus) => this.bus = bus;
  @override
  void setPositional(bool positional) => this.positional = positional;
  @override
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  ) => place = position.clone();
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
  _World(this.game);
  @override
  final Game game;
  @override
  bool paused = false;
  @override
  double life = 1, waveAge = 10;
  @override
  final Node lantern = Node();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Store implements Store {
  _Store([this.saved = const {}]);
  final Map<String, Object?> saved;

  @override
  Future<Map<String, Object?>> read() async => saved;
  @override
  Future<void> write(String key, Object value) async {}
}

void main() {
  late Game game;
  late _World world;
  late Node root;
  late _Engine engine;
  late Sound sound;

  setUp(() async {
    game = Game(seed: 3);
    world = _World(game);
    root = Node()..add(world.lantern);
    engine = _Engine();
    sound = Sound(world, engine);
    await sound.load(root);
    final nearest = root.children.firstWhere(
      (node) => node.name == 'Nearest shade',
    );
    for (final node in [world.lantern, nearest]) {
      for (final source in node.getComponents<ClipAudioSource>()) {
        source.mount();
      }
    }
    await pumpEventQueue();
    game
      ..shades.clear()
      ..phase = Phase.playing;
  });

  String nameOf(_Voice voice) =>
      voice.clip.name.split('/').last.split('.').first;
  _Voice loop(String name) =>
      engine.voices.lastWhere((voice) => nameOf(voice) == name);
  List<String> played() => [
    for (final voice in engine.voices)
      if (!voice.looping) nameOf(voice),
  ];
  void pass(double seconds) {
    for (var t = 0.0; t < seconds; t += 0.05) {
      sound.update(0.05);
    }
  }

  void notice(GameEvent event, [Vector2? at]) {
    sound
      ..update(0.06)
      ..notice(event, at ?? Vector2.zero());
  }

  test('it loads every sound that ships, and no other', () {
    final folder = [
      Directory('templates/arena/assets/sounds'),
      Directory('../flutter_scene/templates/arena/assets/sounds'),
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

  test('a run of embers climbs a minor pentatonic scale and starts over', () {
    for (var i = 1; i < Sound.ladder.length; i++) {
      expect(Sound.ladder[i], greaterThan(Sound.ladder[i - 1]));
    }
    expect({for (final note in Sound.ladder) note % 12}, {0, 3, 5, 7, 10});
    expect(
      [for (var i = 1; i <= 14; i++) Sound.degreeOf(i)],
      [
        0, 1, 2, 3, 4, 5, 6, 7, 3, 4, 5, 6, 7, 3, //
      ],
    );

    const rings = {
      'ember_bell_06': 930,
      'ember_bell_02': 1088,
      'ember_bell_04': 1944,
    };
    engine.voices.clear();
    for (final chain in [1, 2, 3, 4, 5, 6, 7, 8, 1]) {
      game.chain = chain;
      notice(GameEvent.collected);
    }
    final bells = engine.voices.where(
      (voice) => nameOf(voice).contains('bell'),
    );
    final heights = [
      for (final bell in bells) rings[nameOf(bell)]! * bell.pitch,
    ];
    for (var i = 1; i < 8; i++) {
      expect(heights[i], greaterThan(heights[i - 1] * 1.1));
    }
    expect(heights.last, closeTo(heights.first, 1e-6));
    expect(played().where((name) => name.contains('pop')), hasLength(9));
  });

  test('embers that land together still climb', () {
    engine.voices.clear();
    sound.update(0.06);
    for (var chain = 1; chain <= 30; chain++) {
      game.chain = chain;
      sound.notice(GameEvent.collected, Vector2.zero());
    }
    final bells = played().where((name) => name.contains('bell'));
    expect(bells.length, inInclusiveRange(6, 9));
  });

  test('a growth rings under the run, and its stone answers higher', () {
    engine.voices.clear();
    notice(GameEvent.grew);
    sound.wake(Vector2(6, 0));
    final [bell, answer] = engine.voices;
    expect(bell.positional, isFalse);
    expect(answer.pitch / bell.pitch, closeTo(1.5, 1e-9));
    expect(answer.place!.x, 6);
  });

  test('steps soften with the pace, and no take plays twice running', () {
    double mean(double pace) {
      engine.voices.clear();
      for (var i = 0; i < 300; i++) {
        sound.step(pace);
      }
      final takes = played();
      for (var i = 1; i < takes.length; i++) {
        expect(takes[i], isNot(takes[i - 1]));
      }
      return engine.voices.fold(0.0, (sum, voice) => sum + voice.volume) / 300;
    }

    expect(mean(0.4), lessThan(mean(1)));
    expect(mean(1), lessThan(0.2));
    engine.voices.clear();
    sound.step(0.1);
    expect(engine.voices, isEmpty);
  });

  test('each bolt takes over from the one before', () {
    engine.voices.clear();
    notice(GameEvent.threw);
    final first = engine.voices.single;
    expect(first.loudness, greaterThan(0));
    expect(first.volume, 0);
    expect(first.fadesIn, lessThan(const Duration(milliseconds: 500)));
    expect(first.fadesOutIn, isNull);
    notice(GameEvent.threw);
    expect(first.fadesOutIn, lessThan(first.fadesIn!));
  });

  test('a run tells each throw of fire once, however many bolts', () {
    var throws = 0;
    game
      ..onEvent = ((event, _) => throws += event == GameEvent.threw ? 1 : 0)
      ..start(seed: 3)
      ..growths = 8
      ..shades.clear()
      ..shades.addAll([for (var i = 0; i < 5; i++) Shade(3, i * 1.0)]);
    for (var i = 0; i < 30; i++) {
      game.step(1 / 60);
    }
    expect(game.boltsPerShot, greaterThan(1));
    expect(throws, 1);
  });

  test('a shade hisses where it was, a small one softer', () {
    engine.voices.clear();
    for (final big in [false, true]) {
      game.lastBanished = Shade(-4, 2, big: big);
      notice(GameEvent.banished, Vector2(-4, 2));
    }
    final [small, great] = engine.voices;
    expect(small.place!.x, -4);
    expect(small.place!.z, 2);
    expect(great.loudness, greaterThan(small.loudness * 1.5));
    expect(great.fadesIn, greaterThan(small.fadesIn!));
  });

  test('what happens twice in a frame is heard once', () {
    engine.voices.clear();
    game.lastBanished = Shade(1, 1);
    sound.update(0.02);
    for (var i = 0; i < 20; i++) {
      sound.notice(GameEvent.banished, Vector2(1, 1));
    }
    expect(engine.voices, hasLength(1));
  });

  test('the flame follows the light', () {
    final flame = loop('flame_loop');
    expect(flame.looping, isTrue);
    world.life = 0;
    sound.update(0.1);
    expect(flame.volume, 0);
    world.life = 1;
    sound.update(0.1);
    final steady = flame.volume;
    expect(steady, greaterThan(0));

    notice(GameEvent.flameLost);
    sound.update(0.02);
    expect(flame.volume, lessThan(steady * 0.2));
    pass(0.5);
    expect(flame.volume, closeTo(steady, 1e-9));

    game.growths = 6;
    notice(GameEvent.grew);
    sound.update(0.02);
    final swollen = flame.volume;
    pass(1);
    expect(flame.volume, inExclusiveRange(steady, swollen));

    game.phase = Phase.over;
    sound.update(0.1);
    expect(flame.volume, 0);
  });

  test('the cold breath rises as shades come near, from where they are', () {
    final breath = loop('shade_wind_a'), deep = loop('shade_wind_b');
    sound.update(0.1);
    expect([breath.volume, deep.volume], [0, 0]);
    game.shades.add(Shade(9, 0));
    sound.update(0.1);
    expect(breath.volume, 0);

    game.shades.add(Shade(3, 0));
    sound.update(0.1);
    final one = breath.volume;
    expect(one, greaterThan(0));
    expect(deep.volume, 0);
    expect(
      root.children
          .firstWhere((node) => node.name == 'Nearest shade')
          .position
          .x,
      3,
    );
    for (var i = 0; i < 6; i++) {
      game.shades.add(Shade(0, 3.0 + i * 0.2));
    }
    sound.update(0.1);
    expect(breath.volume, greaterThan(one));

    game.shades.add(Shade(0, -3, big: true));
    sound.update(0.1);
    expect(deep.volume, greaterThan(0));

    game.shades.clear();
    sound.update(0.1);
    expect([breath.volume, deep.volume], [0, 0]);
    game.phase = Phase.over;
    sound.update(0.1);
    expect(breath.volume, greaterThan(0));
  });

  test('a watch is rung in and its name traced with a quill', () {
    for (final (wave, bell) in [(1, 'bell_far_01'), (5, 'bell_deep_01')]) {
      engine.voices.clear();
      game.time = (wave - 1) * Game.waveLength;
      world.waveAge = 0;
      notice(GameEvent.waveBegan);
      sound.update(0.1);
      expect(played(), [bell]);
      world.waveAge = 0.6;
      sound
        ..update(0.1)
        ..update(0.1);
      expect(played(), [bell, startsWith('quill')]);
      expect(engine.voices.last.fadesOutIn, isNull);
      world.waveAge = 1.8;
      sound.update(0.1);
      expect(engine.voices.last.fadesOutIn, isNotNull);
      expect(engine.voices, hasLength(2));
    }
  });

  test('the owl calls now and then, and not behind the shutter', () {
    engine.voices.clear();
    world.paused = true;
    pass(600);
    expect(played(), isEmpty);
    world.paused = false;
    pass(3600);
    expect(played(), everyElement('owl'));
    expect(played().length, inInclusiveRange(20, 52));
  });

  test('a pause muffles the night and lets it back, but not the book', () {
    final muffle = engine.findBus('world')!.effects.single as LowPassEffect;
    for (final paused in [false, true, false]) {
      world.paused = paused;
      sound.update(0.01);
      expect(muffle.wet.value, paused ? 0.85 : 0);
    }
    expect(engine.findBus('interface')!.parent, engine.masterBus);
  });

  test('the shutter is iron and the book is paper', () {
    List<String> heard(Sheet from, Sheet to) {
      engine.voices.clear();
      sound.turn(from, to);
      for (final voice in engine.voices) {
        expect(voice.bus, engine.findBus('interface'));
      }
      return [for (final name in played()) name.split('_').first];
    }

    expect(heard(Sheet.none, Sheet.pause), ['iron']);
    expect(heard(Sheet.pause, Sheet.none), ['iron']);
    const opened = ['book', 'page', 'leather'];
    expect(heard(Sheet.pause, Sheet.settings), opened);
    expect(heard(Sheet.none, Sheet.settings), [...opened, 'iron']);
    expect(heard(Sheet.settings, Sheet.pause), ['book']);
    expect(heard(Sheet.settings, Sheet.none), ['book', 'iron']);
  });

  test('off is silent and keeps what plays playing', () {
    expect(engine.masterVolume, 0);
    sound.on = true;
    expect(engine.masterVolume, 1);
    sound
      ..step(1)
      ..on = false;
    expect(engine.masterVolume, 0);
    expect(engine.voices.every((voice) => voice.isPlaying), isTrue);
  });

  test('the choice of sound is saved, and known once it is read', () async {
    final settings = Settings(_Store({'sound': false}));
    expect(settings.loaded, isFalse);
    await settings.load();
    expect(settings.loaded, isTrue);
    expect(settings.sound, isFalse);
  });

  test('the game goes on when a sound is missing', () async {
    final sound = Sound(
      _World(game),
      _Engine()..broken = 'assets/sounds/quench_01.ogg',
    );
    await sound.load(Node());
    sound
      ..notice(GameEvent.collected, Vector2.zero())
      ..step(1)
      ..wake(Vector2.zero())
      ..turn(Sheet.none, Sheet.pause)
      ..write()
      ..update(1);
    expect(sound.describe()['loaded'], isFalse);
  });
}
