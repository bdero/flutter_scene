// The web runner cannot read a file outside test/, so the VM covers it.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/menu.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/sound.dart';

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

void main() {
  late Game game;
  late _Engine engine;
  late Sound sound;

  setUp(() async {
    game = Game();
    engine = _Engine();
    sound = Sound(game, engine);
    await sound.load(Node());
  });

  String nameOf(_Voice voice) =>
      voice.clip.name.split('/').last.split('.').first;
  List<String> played([String prefix = '']) => [
    for (final voice in engine.voices)
      if (nameOf(voice).startsWith(prefix)) nameOf(voice),
  ];
  void pass(double seconds, {bool isHeld = false}) {
    for (var t = 0.0; t < seconds; t += 1 / 60) {
      if (!isHeld) game.advance(1 / 60);
      sound.update(1 / 60, isHeld: isHeld, flow: isHeld ? 0 : 1, across: 0);
    }
  }

  // Lets the slab go [aim] off center, or as near to it as a step allows.
  Drop dropAt(double aim) {
    while ((game.offset - aim).abs() > 0.04) {
      game.step(Game.fixedStep);
    }
    game.drop();
    return game.lastDrop!;
  }

  test('it loads every sound that ships, and no other', () {
    final folder = [
      Directory('templates/stacker/assets/sounds'),
      Directory('../flutter_scene/templates/stacker/assets/sounds'),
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
    const base = {'f3': 0, 'c4': 7, 'g4': 14, 'b4': 18, 'f5': 24, 'c6': 31};
    final notes = [
      for (final (note, shift) in Sound.ladder) base[note]! + shift,
    ];
    for (var i = 1; i < notes.length; i++) {
      expect(notes[i], greaterThan(notes[i - 1]));
    }
    // F, G, A, C and D.
    expect({for (final note in notes) note % 12}, {0, 2, 4, 7, 9});
    expect(
      [for (var i = 1; i <= 21; i++) Sound.degreeOf(i)],
      [for (var i = 0; i < 14; i++) i, 9, 10, 11, 12, 13, 9, 10],
    );

    game.start();
    for (final aim in [0.0, 0.0, 0.0, 0.5, 0.0]) {
      sound.setDown(dropAt(aim));
    }
    expect(played('slab_set'), hasLength(5));
    expect(played('stone_note'), [
      ...['stone_note_f3', 'stone_note_f3', 'stone_note_c4', 'stone_note_f3'],
    ]);
  });

  test('a slab is as loud as what stayed, and a sliver is higher', () {
    (double, double) mean(Drop drop) {
      engine.voices.clear();
      for (var i = 0; i < 240; i++) {
        sound.setDown(drop);
      }
      final takes = played('slab_set');
      for (var i = 1; i < takes.length; i++) {
        expect(takes[i], isNot(takes[i - 1]));
      }
      final sets = engine.voices.where(
        (voice) => nameOf(voice).startsWith('slab_set'),
      );
      return (
        sets.fold(0.0, (sum, voice) => sum + voice.volume) / 240,
        sets.fold(0.0, (sum, voice) => sum + voice.pitch) / 240,
      );
    }

    game.start();
    final (loud, low) = mean(dropAt(0));
    final cut = dropAt(1.9);
    expect(cut.kept, inInclusiveRange(0.2, 0.32));
    final (soft, _) = mean(cut);
    dropAt(1.9);
    final (_, high) = mean(dropAt(0));
    expect(soft, lessThan(loud * 0.75));
    expect(high, greaterThan(low * 1.1));
    expect(loud, lessThan(0.6));
  });

  test('a slab drags once a pass, and no more once it is let go', () {
    engine.voices.clear();
    pass(3);
    expect(engine.voices, isEmpty);
    game.start();
    pass(0.5);
    expect(played(), [startsWith('slab_drag')]);
    final drag = engine.voices.single;
    expect(drag.volume, greaterThan(0));
    pass(0.1, isHeld: true);
    expect(drag.volume, 0);

    // Over to the far side and on its way back.
    pass(pi * game.reach / game.speed);
    expect(engine.voices, hasLength(2));
    expect(engine.voices.every((voice) => voice.volume < 0.13), isTrue);
    game.drop();
    pass(0.1);
    expect(engine.voices[1].isPlaying, isFalse);
  });

  test('the wind comes up with the cairn and goes with it', () {
    final air = engine.voices.singleWhere(
      (voice) => nameOf(voice) == 'high_air',
    );
    expect(air.looping, isTrue);
    for (final (score, level) in [(0, 0.0), (60, 1.1), (0, 0.0)]) {
      game.score = score;
      pass(0.1);
      expect(air.volume, closeTo(level, 1e-9));
    }
    final water = engine.voices.singleWhere(
      (voice) => nameOf(voice) == 'water_bed',
    );
    expect((water.looping, water.volume), (true, 0.7));
  });

  test('a loon calls once in a long while, and not in a pause', () {
    pass(600, isHeld: true);
    expect(played('loon'), isEmpty);
    pass(3600);
    expect(played('loon').length, inInclusiveRange(15, 34));
  });

  test('stones that move as one are heard as one', () {
    engine.voices.clear();
    for (var i = 0; i < 4; i++) {
      sound.moveMenu(MenuMove.roll, 0);
    }
    for (var i = 0; i < 4; i++) {
      sound.moveMenu(MenuMove.rest, 0);
    }
    expect(played(), [startsWith('slab_scrape_low'), startsWith('slab_set')]);
    pass(0.1);
    sound.moveMenu(MenuMove.slide, 0);
    expect(engine.voices, hasLength(3));
    expect({for (final voice in engine.voices) voice.bus?.name}, {'interface'});
  });

  test('a pause muffles the water and lets it back', () {
    final muffle = engine.findBus('world')!.effects.single as LowPassEffect;
    for (final isHeld in [false, true, false]) {
      pass(0.1, isHeld: isHeld);
      expect(muffle.wet.value, isHeld ? 0.85 : 0);
    }
    expect(engine.findBus('interface')!.parent, engine.masterBus);
  });

  test('off is silent and keeps what plays playing', () {
    expect(engine.masterVolume, 0);
    sound.on = true;
    expect(engine.masterVolume, 1);
    sound
      ..setLetter(0)
      ..on = false;
    expect(engine.masterVolume, 0);
    expect(engine.voices.every((voice) => voice.isPlaying), isTrue);
  });

  test('the game goes on when a sound is missing', () async {
    final sound = Sound(
      game,
      _Engine()..broken = 'assets/sounds/splash_03.ogg',
    );
    await sound.load(Node());
    game.start();
    sound
      ..setDown(dropAt(0))
      ..topple(dropAt(0))
      ..update(1, isHeld: false, flow: 1, across: 0);
    expect(sound.describe()['loaded'], isFalse);
  });
}
