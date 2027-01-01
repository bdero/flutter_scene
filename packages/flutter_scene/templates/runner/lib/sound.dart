import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show Node;

import 'game.dart';
import 'world.dart';

/// Everything the game sounds like.
///
/// The game says what happened with [notice] and calls [update] every frame.
/// The recordings are close to full scale, and each method here sets how loud
/// its own are heard.
///
/// The sounds of the canyon run through the `ambience` and `effects` buses,
/// which meet in `world`, where one low-pass covers them all. The `interface`
/// bus stays clear of it.
class Sound {
  Sound(this.world, this.engine) {
    // Nothing is heard before [on] says so.
    engine.masterVolume = 0;
  }

  final World world;
  final AudioEngine engine;
  final math.Random _random = math.Random();

  static const Duration _switching = Duration(milliseconds: 400);

  /// How long a far call stays away, in seconds, at first and after one.
  static const _firstCall = (6.0, 16.0), _nextCall = (40.0, 90.0);

  /// The notes a streak climbs, two octaves and a bit of a pentatonic scale
  /// from G. Each is a recording and how many semitones to shift it.
  static const List<(String, int)> ladder = [
    ...[('g4', 0), ('g4', 2), ('c5', 0), ('c5', 2), ('g5', -3), ('g5', 0)],
    ...[('g5', 2), ('c6', 0), ('c6', 2), ('g6', -3), ('g6', 0), ('g6', 2)],
  ];

  // What evens out the recordings of the notes.
  static const Map<String, double> _notes = {
    'g4': 1,
    'c5': 0.75,
    'g5': 1,
    'c6': 1.2,
    'g6': 0.6,
  };

  late final AudioBus _world, _ambience, _effects, _interface;
  final LowPassEffect _muffle = LowPassEffect(
    cutoff: 600,
    resonance: 0.7,
    wet: 0,
  );

  final Map<AudioClip, String> _names = {};
  final Map<String, AudioClip> _tuned = {};
  late final AudioTakes _steps, _landings, _scuffs, _bells, _brushes, _calls;
  late final AudioClip _pack;
  late final AudioVoice _insects;
  late final AudioBus _far;
  late final ClipAudioSource _weed;

  bool _ready = false, _on = false, _muffled = false, _left = false;
  double _clock = 0, _landedAt = -1, _dusk = 0, _untilCall = 0, _weedAhead = 0;
  AudioClip? _lastCall;

  SundownRun get _run => world.run;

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
    // Distance takes the top off a sound.
    _far = engine.createBus('far', parent: _ambience)
      ..addEffect(LowPassEffect(cutoff: 1800, resonance: 0.7));
    // TODO(sound): play the interface's own sounds here once they are recorded.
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
    Future<AudioClip> clip(String name) async {
      final clip = await engine.loadClip('assets/sounds/$name.ogg');
      _names[clip] = name;
      return clip;
    }

    Future<AudioTakes> takes(String name, int count) async => AudioTakes([
      for (var i = 1; i <= count; i++)
        await clip('${name}_${'$i'.padLeft(2, '0')}'),
    ]);

    _steps = await takes('step', 16);
    _landings = await takes('step_grit', 10);
    _scuffs = await takes('scuff', 5);
    _bells = await takes('shard_bell', 6);
    _brushes = await takes('brush', 8);
    for (final note in _notes.keys) {
      _tuned[note] = await clip('shard_note_$note');
    }
    _calls = AudioTakes([
      await clip('coyote_lone'),
      await clip('coyote_answer'),
    ]);
    _pack = await clip('coyote_pack');

    // TODO(sound): loop a dry canyon wind under the whole run.
    // TODO(sound): loop scarf cloth in wind, louder as the run speeds up.
    final insects = await engine.loadStreamedClip(
      'assets/sounds/dusk_insects.ogg',
    );
    _insects = engine.playMusic(insects, bus: _ambience, volume: 0);

    _weed = ClipAudioSource(
      bus: _effects,
      volume: 0.26,
      volumeVariation: 0.3,
      pitchVariation: 0.06,
      attenuation: AudioAttenuation(
        minDistance: 3,
        maxDistance: 20,
        rolloff: AudioRolloff.linear,
        dopplerFactor: 0,
      ),
    );
    world.tumbleweed.addComponent(_weed);
  }

  void dispose() {
    _ready = false;
    engine.node.removeComponent(engine);
  }

  // --- What happens ---

  void notice(Moment moment) {
    if (!_ready) return;
    switch (moment) {
      case Moment.step:
        step();
      case Moment.jump:
        // TODO(sound): play a cloth whoosh as the runner leaves the ground.
        break;
      case Moment.land:
        land();
      case Moment.swerve:
        swerve();
      case Moment.pickup:
        pickUp();
      case Moment.milestone || Moment.best:
        // TODO(sound): strike a bowl for a milestone, and a fuller one for a
        // new best.
        break;
      case Moment.crash:
        // TODO(sound): play rock knocks here, and a body fall on dirt for each
        // of the ragdoll's thuds, as loud as its speed.
        break;
    }
  }

  /// A foot lands. Steps are heard all through a run, so they stay low, and
  /// lift a little as it speeds up. The first one out of a landing is part of
  /// it.
  void step() {
    if (_clock - _landedAt < 0.12) return;
    final pace = _run.difficulty;
    _left = !_left;
    _play(
      _steps.next(),
      bus: _effects,
      volume: (0.19 + 0.06 * pace) * _about(0.15),
      rate: (1 + 0.1 * pace) * _about(0.05),
      pan: _pan + (_left ? -0.06 : 0.06),
    );
  }

  /// Both feet come down, as hard as the runner fell.
  void land() {
    _landedAt = _clock;
    final weight = remap(_run.landing, 3, 8, 0.5, 1, clamp: true);
    _play(
      _landings.next(),
      bus: _effects,
      volume: 0.34 * weight * _about(0.1),
      rate: 1.06 - 0.1 * weight + 0.03 * _random.nextDouble(),
      pan: _pan,
    );
  }

  /// The feet slip on the dirt in a change of lane.
  void swerve() => _play(
    _scuffs.next(),
    bus: _effects,
    volume: 0.18 * _about(0.15),
    rate: 1.05 * _about(0.06),
    pan: _pan,
  );

  /// A shard rings one note higher than the last one in the streak.
  void pickUp() {
    final degree = degreeOf(_run.streak);
    final (note, shift) = ladder[degree];
    final height = degree / (ladder.length - 1);
    _play(
      _tuned[note]!,
      bus: _effects,
      // The ear hears high notes as louder.
      volume: 0.15 * _notes[note]! * (1 - 0.35 * height),
      rate: math.pow(2, shift / 12).toDouble(),
      pan: _pan,
    );
    _play(
      _bells.next(),
      bus: _effects,
      volume: 0.05 * _about(0.15),
      rate: _about(0.03),
      pan: _pan,
    );
  }

  /// The place on the [ladder] of the last shard of a [streak]. A streak that
  /// reached the top goes on around the highest octave.
  static int degreeOf(int streak) {
    const octave = 5;
    final step = math.max(0, streak - 1), top = ladder.length;
    return step < top ? step : top - octave + (step - top) % octave;
  }

  // --- What goes on ---

  /// Follows the evening and the slow motion. [dt] is real time.
  void update(double dt) {
    _clock += dt;
    if (!_ready) return;
    _closeIn();
    _bringNight();
    if (world.paused) return;
    _callFar(dt);
    _brushPast();
    // TODO(sound): creak the sign's hinge as it swings out on `world.hinge`.
  }

  // Under the pause menu and at the depth of a crash the canyon sounds far
  // away. It comes back slower than it goes.
  void _closeIn() {
    if (_muffled == (world.paused || world.slowed)) return;
    _muffled = !_muffled;
    _muffle.wet.fade(
      // A little of the air stays, so that it does not read as silence.
      _muffled ? 0.85 : 0,
      Duration(milliseconds: _muffled ? 150 : 800),
    );
  }

  void _bringNight() {
    final dusk = smoothstep(0.1, 0.9, world.hour.night);
    if (dusk == _dusk || (dusk - _dusk).abs() < 0.02 && dusk > 0 && dusk < 1) {
      return;
    }
    _dusk = dusk;
    _insects.fadeVolume(0.8 * dusk, const Duration(milliseconds: 1500));
  }

  void _callFar(double dt) {
    double wait((double, double) range) =>
        range.$1 + _random.nextDouble() * (range.$2 - range.$1);
    final night = world.hour.night;
    if (night < 0.5) {
      _untilCall = wait(_firstCall);
      return;
    }
    _untilCall -= dt;
    if (_untilCall > 0) return;
    _untilCall = wait(_nextCall);
    final pack =
        night > 0.95 && _lastCall != _pack && _random.nextDouble() < 0.3;
    final call = _lastCall = pack ? _pack : _calls.next();
    final level = _names[call] == 'coyote_lone' ? 0.08 : 0.12;
    _play(
      call,
      bus: _far,
      volume: level * _about(0.2),
      rate: _about(0.04),
      pan: (_random.nextDouble() - 0.5) * 1.4,
    );
  }

  // The rustle starts just ahead of the camera and follows the weed past it.
  void _brushPast() {
    final weed = world.tumbleweed;
    final ahead = world.camera.position.z - weed.position.z;
    final reached = _weedAhead > 5 && ahead <= 5;
    _weedAhead = ahead;
    if (!reached || !weed.visible) return;
    final take = _brushes.next();
    _weed
      ..clip = take
      ..play();
    final voice = _weed.voice;
    if (voice != null) _log(take, voice);
  }

  // --- Playing ---

  // Where the runner is across the view.
  double get _pan => _run.x * 0.05;

  // A factor at most [spread] away from 1, so that no two plays are the same.
  double _about(double spread) => AudioVariation.pitch(_random, spread);

  void _play(
    AudioClip clip, {
    required AudioBus bus,
    required double volume,
    double rate = 1,
    double pan = 0,
  }) {
    final voice = engine.createVoice(clip)
      ..volume = volume
      ..pitch = rate
      ..pan = pan
      ..priority = AudioPriority.low
      ..setBus(bus)
      ..setPositional(false)
      ..start();
    _log(clip, voice);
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
      'night': fixed(world.hour.night),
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
