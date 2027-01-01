import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show Node;

import 'game.dart';
import 'menu.dart';

/// Everything the game sounds like.
///
/// There is one method for each thing that can be heard, and [update] follows
/// what goes on between them. The recordings are close to full scale, and each
/// method sets how loud its own are. Where a method takes a place, it is how
/// far across the view that is, from -1 to 1.
///
/// The water and the stones run through the `ambience` and `effects` buses,
/// which meet in `world`, where one low-pass covers them all. The menu's own
/// stones are on the `interface` bus, clear of it.
class Sound {
  Sound(this.game, this.engine) {
    // Nothing is heard before [on] says so.
    engine.masterVolume = 0;
  }

  final Game game;
  final AudioEngine engine;
  final Random _random = Random();

  static const Duration _switching = Duration(milliseconds: 400);

  /// How long the loon stays away, in seconds, at first and after a call.
  static const _firstCall = (35.0, 80.0), _nextCall = (110.0, 240.0);

  /// The notes a streak climbs, three octaves of a pentatonic scale from F.
  /// Each is a recording and how many semitones to shift it.
  static const List<(String, int)> ladder = [
    ...[('f3', 0), ('f3', 2), ('c4', -3), ('c4', 0), ('c4', 2)],
    ...[('g4', -2), ('g4', 0), ('b4', -2), ('b4', 1), ('f5', -3)],
    ...[('f5', 0), ('f5', 2), ('c6', -3), ('c6', 0)],
  ];

  // What evens out the recordings that are louder or softer than the rest.
  static const Map<String, double> _trims = {
    ...{'slab_set_02': 1.3, 'slab_set_07': 1.3, 'slab_set_10': 0.6},
    ...{'slab_set_05': 0.85, 'slab_drag_03': 1.4, 'slab_drag_04': 1.2},
    ...{'slab_scrape_02': 2.2, 'slab_scrape_low_02': 2.1},
    ...{'splash_02': 1.3, 'collapse_02': 1.6},
  };

  late final AudioBus _world, _ambience, _effects, _interface;
  final LowPassEffect _muffle = LowPassEffect(
    cutoff: 600,
    resonance: 0.7,
    wet: 0,
  );

  final Map<AudioClip, String> _names = {};
  final Map<String, AudioClip> _tuned = {};
  late final AudioTakes _sets, _drags, _scrapes, _slides, _drips, _collapses;
  late final AudioClip _plunge, _loon;
  late final AudioVoice _air;

  bool _ready = false, _on = false, _muffled = false;
  double _clock = 0, _height = 0, _scrapedAt = -1, _restedAt = -1;
  late double _untilCall = _wait(_firstCall);

  /// Whether the game is heard. Off, every sound plays on in silence.
  bool get on => _on;
  set on(bool value) {
    if (value == _on) return;
    _on = value;
    engine.fadeMasterVolume(value ? 1 : 0, _switching);
  }

  /// Starts the [engine] on [root], the scene's own, and gets every sound
  /// ready to play.
  Future<void> load(Node root) async {
    root.addComponent(engine);
    // A net for many sounds at once, which the levels below stay clear of. A
    // threshold under zero would lift everything by as much.
    engine.masterBus.addEffect(LimiterEffect(threshold: 0));
    _world = engine.createBus('world')..addEffect(_muffle);
    _ambience = engine.createBus('ambience', parent: _world);
    _effects = engine.createBus('effects', parent: _world);
    _interface = engine.createBus('interface');
    try {
      await _loadClips();
    } catch (error) {
      debugPrint('The game goes on without sound. $error');
      return;
    }
    _ready = true;
  }

  Future<void> _loadClips() async {
    String asset(String name) => 'assets/sounds/$name.ogg';
    Future<AudioClip> clip(String name) async {
      final clip = await engine.loadClip(asset(name));
      _names[clip] = name;
      return clip;
    }

    Future<AudioTakes> takes(String name, int count) async => AudioTakes(
      await Future.wait([
        for (var i = 1; i <= count; i++)
          clip('${name}_${'$i'.padLeft(2, '0')}'),
      ]),
    );

    _sets = await takes('slab_set', 12);
    _drags = await takes('slab_drag', 6);
    _scrapes = await takes('slab_scrape_low', 2);
    _slides = await takes('slab_scrape', 2);
    _drips = await takes('splash', 2);
    _collapses = await takes('collapse', 2);
    _plunge = await clip('splash_03');
    _loon = await clip('loon_far');
    for (final note in {for (final (note, _) in ladder) note}) {
      _tuned[note] = await clip('stone_note_$note');
    }

    final water = await engine.loadStreamedClip(asset('water_bed'));
    final air = await engine.loadStreamedClip(asset('high_air'));
    // Low enough to be missed until it is gone.
    engine.playMusic(
      water,
      bus: _ambience,
      volume: 0.7,
      fadeIn: const Duration(seconds: 2),
    );
    _air = engine.playMusic(air, bus: _ambience, volume: 0);
  }

  void dispose() {
    _ready = false;
    if (engine.isAttached) engine.node.removeComponent(engine);
  }

  // --- The cairn ---

  /// A slab comes down on the cairn, heard by how much of it stayed. A wide one
  /// is low and a sliver is high. One set just right rings as well.
  void setDown(Drop drop) {
    if (!_ready) return;
    final size = _share(drop.slab.width * drop.slab.depth);
    final kept = drop.kept;
    _play(
      _sets.next(),
      volume: 0.55 * (0.45 + 0.55 * kept) * _about(0.08),
      rate: (1.16 - 0.24 * size) * _about(0.025),
      pan: _aside(drop),
    );
    if (drop.isPerfect) _ring(game.streak);
  }

  // Each slab set right in a row rings one note higher than the last.
  void _ring(int streak) {
    final degree = degreeOf(streak);
    final (note, shift) = ladder[degree];
    _play(
      _tuned[note]!,
      // The ear hears high notes as louder.
      volume: 0.17 * (1 - 0.4 * degree / (ladder.length - 1)),
      rate: pow(2, shift / 12).toDouble(),
    );
  }

  /// The place on the [ladder] of the last slab of a [streak]. A streak that
  /// reached the top goes on around the highest octave.
  static int degreeOf(int streak) {
    const octave = 5;
    final step = max(0, streak - 1), top = ladder.length;
    return step < top ? step : top - octave + (step - top) % octave;
  }

  /// A slab misses, and the run ends in falling stone.
  void topple(Drop drop) {
    if (!_ready) return;
    _play(
      _collapses.next(),
      volume: 0.2 * _about(0.08),
      rate: 0.94 * _about(0.03),
      pan: _aside(drop),
    );
  }

  /// A piece of slab goes into the water at [across]. [area] is how much of
  /// the ground it covered, and a whole slab [isWhole].
  void splash(double area, double across, {required bool isWhole}) {
    if (!_ready) return;
    final size = sqrt(_share(area));
    _play(
      isWhole ? _plunge : _drips.next(),
      volume: (isWhole ? 0.38 : 0.13 + 0.2 * size) * _about(0.1),
      rate: (isWhole ? 1.1 : 1.3) - 0.3 * size + 0.05 * _random.nextDouble(),
      pan: 0.7 * across,
    );
  }

  /// The cairn comes down on the water as the game opens, then its top stone.
  void arrive({required bool isTop}) {
    if (!_ready) return;
    _play(_sets.next(), volume: isTop ? 0.3 : 0.38, rate: isTop ? 0.94 : 0.82);
    if (!isTop) _play(_drips.next(), volume: 0.13, rate: 0.8);
  }

  // --- The name ---

  /// A letter lands at [across]. They fall close together, so each is light.
  void setLetter(double across) {
    if (!_ready) return;
    _play(
      _sets.next(),
      volume: 0.19 * _about(0.12),
      rate: 1.14 * _about(0.07),
      pan: 0.7 * across,
    );
  }

  /// A letter that was knocked over goes under at [across].
  void sinkLetter(double across) {
    if (!_ready) return;
    _play(
      _drips.next(),
      volume: 0.09 * _about(0.15),
      rate: 1.2 * _about(0.12),
      pan: 0.7 * across,
    );
  }

  // --- The menu ---

  /// A stone of the menu moves at [across]. Stones that move as one are heard
  /// as one.
  void moveMenu(MenuMove move, double across) {
    if (!_ready) return;
    const together = 0.04;
    final isRest = move == MenuMove.rest;
    if (_clock - (isRest ? _restedAt : _scrapedAt) < together) return;
    isRest ? _restedAt = _clock : _scrapedAt = _clock;
    final (takes, volume, rate) = switch (move) {
      MenuMove.arrive => (_scrapes, 0.055, 1.15),
      MenuMove.leave => (_scrapes, 0.035, 1.3),
      MenuMove.roll => (_scrapes, 0.06, 1.4),
      MenuMove.slide => (_slides, 0.05, 1.3),
      MenuMove.rest => (_sets, 0.19, 1.05),
    };
    _play(
      takes.next(),
      bus: _interface,
      volume: volume * _about(0.1),
      rate: rate * _about(0.06),
      pan: 0.5 * across,
    );
  }

  // --- What goes on ---

  /// Follows the game. [dt] is real time, [flow] is how fast the world's own
  /// time passes, and the sliding slab is at [across].
  void update(
    double dt, {
    required bool isHeld,
    required double flow,
    required double across,
  }) {
    _clock += dt;
    if (!_ready) return;
    _closeIn(isHeld);
    _rise();
    _drag(flow, across);
    if (!isHeld) _call(dt);
  }

  // Under the pause menu the water sounds far away. It comes back slower than
  // it goes.
  void _closeIn(bool isHeld) {
    if (_muffled == isHeld) return;
    _muffled = isHeld;
    _muffle.wet.fade(
      // A little of the air stays, so that it does not read as silence.
      isHeld ? 0.85 : 0,
      Duration(milliseconds: isHeld ? 150 : 800),
    );
  }

  // There is more wind the higher it stands.
  void _rise() {
    final height = smoothstep(4, 45, game.score.toDouble());
    if (height == _height) return;
    _height = height;
    _air.fadeVolume(1.1 * height, const Duration(milliseconds: 1800));
  }

  AudioVoice? _dragged;
  double _dragLevel = 1;
  (int, bool)? _pass;

  // A slab is heard to drag as it sets off across the cairn, as loud as it is
  // fast, and no more once it is let go.
  void _drag(double flow, double across) {
    final isSliding = game.phase == Phase.playing;
    final velocity = game.velocity;
    if (isSliding && velocity == 0) return;
    final pass = isSliding ? (game.slabs.length, velocity > 0) : null;
    if (pass != _pass) {
      _pass = pass;
      _dragged?.fadeOut(const Duration(milliseconds: 80));
      _dragged = null;
      if (pass != null) {
        final take = _drags.next();
        _dragLevel = _trimOf(take);
        _dragged = _play(
          take,
          volume: 0,
          rate: (0.84 + 0.3 * game.difficulty) * _about(0.04),
          // Kept, though each pass begins in silence.
          priority: AudioPriority.normal,
        );
      }
    }
    final voice = _dragged;
    if (voice == null) return;
    final pace = velocity.abs() / game.speed * flow;
    voice
      ..volume = (0.065 + 0.03 * game.difficulty) * pace * _dragLevel
      ..pan = 0.35 * across;
  }

  void _call(double dt) {
    _untilCall -= dt;
    if (_untilCall > 0) return;
    _untilCall = _wait(_nextCall);
    _play(
      _loon,
      bus: _ambience,
      volume: 0.12 * _about(0.2),
      rate: _about(0.03),
      pan: (_random.nextDouble() - 0.5) * 1.4,
    );
  }

  double _wait((double, double) range) =>
      range.$1 + _random.nextDouble() * (range.$2 - range.$1);

  // --- Playing ---

  /// How much of the widest slab [area] is.
  static double _share(double area) =>
      saturate(area / (Game.fullSize * Game.fullSize));

  // The side a slab hung over, a little way across the view.
  static double _aside(Drop drop) =>
      drop.isPerfect ? 0 : 0.15 * drop.side * (drop.alongX ? 1 : -1);

  // A factor at most [spread] away from 1, so that no two plays are the same.
  double _about(double spread) => AudioVariation.pitch(_random, spread);

  double _trimOf(AudioClip clip) => _trims[_names[clip]] ?? 1;

  AudioVoice _play(
    AudioClip clip, {
    required double volume,
    AudioBus? bus,
    double rate = 1,
    double pan = 0,
    AudioPriority priority = AudioPriority.low,
  }) {
    final voice = engine.createVoice(clip)
      ..volume = volume * _trimOf(clip)
      ..pitch = rate
      ..pan = pan
      ..priority = priority
      ..setBus(bus ?? _effects)
      ..setPositional(false)
      ..start();
    _log(clip, voice);
    return voice;
  }

  // --- For the game's dev commands ---

  final List<_Heard> _heard = [];
  final Map<AudioBus, AudioAnalyzer> _meters = {};

  void _log(AudioClip clip, AudioVoice voice) {
    if (_heard.length >= 48) _heard.removeAt(0);
    _heard.add((at: _clock, take: _names[clip]!, voice: voice));
  }

  /// The levels of every bus and the last sounds played. The meters start
  /// with the first call, which reads silence.
  Map<String, Object?> describe() {
    String fixed(double value) => value.toStringAsFixed(4);
    if (!_ready) return {'on': on, 'loaded': false};
    return {
      'on': on,
      'loaded': true,
      'clock': fixed(_clock),
      'muffled': _muffled,
      'height': fixed(_height),
      'playing': _heard.where((sound) => sound.voice.isPlaying).length,
      'buses': {
        for (final bus in [
          ...[engine.masterBus, _world, _ambience, _effects, _interface],
        ])
          bus.name: _level(bus),
      },
      'heard': [
        for (final (:at, :take, :voice) in _heard.reversed.take(24))
          '${fixed(at)} $take volume ${fixed(voice.volume)} '
              'rate ${fixed(voice.pitch)}',
      ],
    };
  }

  Map<String, String> _level(AudioBus bus) {
    final meter = _meters[bus] ??= bus.createAnalyzer(fft: false);
    return {
      'rms': meter.rms.toStringAsFixed(4),
      'peak': meter.peak.toStringAsFixed(4),
    };
  }
}

typedef _Heard = ({double at, String take, AudioVoice voice});
