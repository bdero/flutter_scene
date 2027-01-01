import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:vector_math/vector_math.dart';

import 'game.dart';
import 'interface.dart' show Sheet;
import 'world.dart';

/// Everything the game sounds like.
///
/// The game says what happened with [notice] and a few calls of its own, and
/// calls [update] every frame. The recordings are close to full scale, and
/// each method here sets how loud its own are heard.
///
/// The sounds of the night run through the `ambience` and `effects` buses,
/// which meet in `world`, where one low-pass covers them all. The book and the
/// shutter play on the `interface` bus, which stays clear of it.
class Sound {
  Sound(this.world, this.engine) {
    // Nothing is heard before [on] says so.
    engine.masterVolume = 0;
  }

  final World world;
  final AudioEngine engine;
  final math.Random _random = math.Random();

  static const Duration _switching = Duration(milliseconds: 400);

  /// How long the owl stays away, in seconds, at first and after a call.
  static const _firstCall = (25.0, 60.0), _nextCall = (70.0, 160.0);

  /// The watches from this one on are the last, told by the deep bell.
  static const int lastWatches = 5;

  /// Semitones over [_root] that a run of embers climbs, a pentatonic scale in
  /// a minor mode.
  static const List<int> ladder = [0, 3, 5, 7, 10, 12, 15, 17];
  static const double _root = 830.6;

  // How high each hand bell rings, in hertz.
  static const Map<String, double> _rings = {
    'ember_bell_06': 930,
    'ember_bell_02': 1088,
    'ember_bell_04': 1944,
  };

  late final AudioBus _world, _ambience, _effects, _interface, _far;
  final LowPassEffect _muffle = LowPassEffect(
    cutoff: 600,
    resonance: 0.7,
    wet: 0,
  );

  final Map<AudioClip, String> _names = {};
  final Map<String, AudioClip> _handBells = {};
  late final AudioTakes _steps, _strikes, _quenches, _pops;
  late final AudioTakes _quills, _pages, _opening, _closing, _unlatching;
  late final AudioClip _latching, _leather, _owl, _bell, _deepBell;

  // The flame hangs in the lantern. All the shades share one cold breath,
  // which is wherever the nearest of them is.
  late final _Loop _flame, _breath, _deepBreath;
  final Node _ears = Node(name: 'Ears')..addComponent(AudioListener());
  final Node _nearest = Node(name: 'Nearest shade');

  bool _ready = false, _on = false, _muffled = false, _left = false;
  double _clock = 0, _untilCall = 0, _watchAge = 10;
  double _guttering = 0, _swelling = 0;
  double _rungUntil = 0;
  final Map<Object, double> _lastAt = {};
  AudioVoice? _bolt, _tolling, _naming, _writing;

  Game get _game => world.game;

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
      ..addEffect(LowPassEffect(cutoff: 2000, resonance: 0.7));
    _interface = engine.createBus('interface');
    _placeEars();
    root.addAll([_ears, _nearest]);
    try {
      await _loadClips();
    } catch (error) {
      debugPrint('The game goes on without sound. $error');
      return;
    }
    _untilCall = _wait(_firstCall);
    _ready = true;
  }

  Future<void> _loadClips() async {
    Future<AudioClip> clip(String name) async {
      final clip = await engine.loadClip('assets/sounds/$name.ogg');
      _names[clip] = name;
      return clip;
    }

    Future<AudioTakes> takes(String name, List<int> numbers) async =>
        AudioTakes([
          for (final number in numbers)
            await clip('${name}_${'$number'.padLeft(2, '0')}'),
        ]);

    _steps = await takes('step', [1, 2, 3, 4, 6, 7, 8, 9, 10]);
    _strikes = await takes('match', [1, 2]);
    _quenches = await takes('quench', [1, 2, 3, 4]);
    _pops = await takes('ember_pop', [1, 2, 3, 4, 5, 6, 7, 8]);
    for (final name in _rings.keys) {
      _handBells[name] = await clip(name);
    }
    _quills = await takes('quill', [1, 2, 3, 5]);
    _pages = await takes('page', [1, 2, 3]);
    _opening = await takes('book', [2, 4]);
    _closing = await takes('book', [1]);
    _unlatching = await takes('iron', [1, 3]);
    // Its second knock comes as the leaves of the shutter meet.
    _latching = await clip('iron_02');
    _leather = await clip('leather_01');
    _owl = await clip('owl');
    _bell = await clip('bell_far_01');
    _deepBell = await clip('bell_deep_01');

    Future<AudioClip> loop(String name) =>
        engine.loadStreamedClip('assets/sounds/$name.ogg');
    final night = await loop('night_bed');
    _flame = _Loop(await loop('flame_loop'), _effects);
    _breath = _Loop(await loop('shade_wind_a'), _ambience);
    _deepBreath = _Loop(await loop('shade_wind_b'), _ambience);
    engine.playMusic(
      night,
      bus: _ambience,
      volume: 0.8,
      fadeIn: const Duration(seconds: 3),
    );
    world.lantern.addComponent(_flame.source);
    _nearest
      ..addComponent(_breath.source)
      ..addComponent(_deepBreath.source);
    // TODO(sound): play a slow air on a lyre under the title, and let it go as
    // the first watch begins.
  }

  void dispose() {
    _ready = false;
    engine.node.removeComponent(engine);
  }

  // --- What happens ---

  void notice(GameEvent event, Vector2 at) {
    if (!_ready) return;
    if (event != GameEvent.collected && _isEcho(event)) return;
    switch (event) {
      case GameEvent.began:
        // TODO(sound): lift the lantern by its handle as a run begins.
        break;
      case GameEvent.waveBegan:
        toll();
      case GameEvent.threw:
        throwFire();
      case GameEvent.banished:
        putOut(at, great: _game.lastBanished!.big);
      case GameEvent.collected:
        takeEmber();
      case GameEvent.grew:
        grow();
      case GameEvent.flameLost:
        // TODO(sound): snuff one of the three candles.
        _guttering = 0.16;
      case GameEvent.lightDied:
        // TODO(sound): snuff the lantern as its flame fails, and blow a low
        // horn over the dark for a new longest night.
        break;
    }
  }

  // What happens twice in a frame is heard once.
  bool _isEcho(Object what) {
    final last = _lastAt[what] ?? -1;
    _lastAt[what] = _clock;
    return _clock - last < 0.01;
  }

  /// A foot lands on the flagstones, [pace] being 1 at a full walk.
  void step(double pace) {
    if (!_ready || pace < 0.2) return;
    _left = !_left;
    _play(
      _steps.next(),
      bus: _effects,
      volume: 0.15 * (0.4 + 0.6 * pace) * _about(0.18),
      rate: _about(0.06),
      pan: _left ? -0.07 : 0.07,
    );
  }

  /// The keeper throws fire. It comes again and again, so each strike is cut
  /// short and takes over from the one before.
  void throwFire() {
    _bolt?.fadeOut(const Duration(milliseconds: 60));
    _bolt = _play(
      _strikes.next(),
      bus: _effects,
      volume: 0.4 * _about(0.2),
      rate: 1.15 * _about(0.08),
      dying: 0.45,
    );
  }

  /// A shade goes out [at] a place on the floor.
  void putOut(Vector2 at, {required bool great}) => _play(
    _quenches.next(),
    bus: _effects,
    volume: (great ? 0.42 : 0.17) * _about(0.15),
    rate: (great ? 0.82 : 1.12) * _about(0.06),
    at: Vector3(at.x, 0.6, at.y),
    dying: great ? 2.4 : 0.9,
  );

  /// An ember cracks in the lantern, and a bell rings one note higher than for
  /// the last one in the run. Embers that land together are heard one after
  /// another.
  void takeEmber() {
    final wait = math.max(0.0, _rungUntil - _clock);
    if (wait > 0.4) return;
    _rungUntil = _clock + wait + 0.055;
    final degree = degreeOf(_game.chain);
    final height = degree / (ladder.length - 1);
    _play(
      _pops.next(),
      bus: _effects,
      volume: (0.45 + 0.2 * height) * _about(0.1),
      rate: _about(0.08),
      wait: wait,
    );
    _ring(
      _root * math.pow(2, ladder[degree] / 12),
      // The ear hears high notes as louder.
      volume: 0.1 * (1 - 0.35 * height),
      wait: wait,
    );
  }

  /// The lantern grows. The flame swells, over a bell an octave under the
  /// first of the run.
  void grow() {
    _swelling = 0.45;
    _ring(_root / 2, volume: 0.17);
  }

  /// The letter of a growth lands [at] its stone, which answers from there a
  /// fifth higher.
  void wake(Vector2 at) {
    if (!_ready || _isEcho('wake')) return;
    _ring(_root * 0.75, volume: 0.1, at: Vector3(at.x, 0.3, at.y));
  }

  /// A watch of the night is rung in from far away.
  void toll() {
    final late = _game.wave >= lastWatches;
    _watchAge = 0;
    _tolling?.fadeOut(const Duration(milliseconds: 1500));
    _tolling = _play(
      late ? _deepBell : _bell,
      bus: _ambience,
      volume: late ? 0.16 : 0.14,
    );
  }

  /// The place on the [ladder] of the last ember of a [chain]. One that
  /// reached the top goes on around the highest octave.
  static int degreeOf(int chain) {
    const octave = 5;
    final step = math.max(0, chain - 1), top = ladder.length;
    return step < top ? step : top - octave + (step - top) % octave;
  }

  /// The bell to ring for a note of [hertz], and how fast to play it.
  static (String, double) bellFor(double hertz) {
    double away(double ring) => math.log(hertz / ring).abs();
    final MapEntry(key: name, value: ring) = _rings.entries.reduce(
      (a, b) => away(a.value) <= away(b.value) ? a : b,
    );
    return (name, hertz / ring);
  }

  void _ring(
    double hertz, {
    required double volume,
    Vector3? at,
    double wait = 0,
  }) {
    final (name, rate) = bellFor(hertz);
    _play(
      _handBells[name]!,
      bus: _effects,
      volume: volume,
      rate: rate,
      at: at,
      wait: wait,
    );
  }

  // --- The keeper's book ---

  /// The shutter and the book move as the interface goes from one sheet to
  /// another.
  void turn(Sheet from, Sheet to) {
    if (!_ready) return;
    if (to == Sheet.settings) _openBook();
    if (from == Sheet.settings) {
      _play(_closing.next(), bus: _interface, volume: 0.2, rate: _about(0.04));
    }
    // Between the pause and the book the shutter stays where it is.
    if (from != Sheet.none && to != Sheet.none) return;
    final shuts = from == Sheet.none;
    final alone = from != Sheet.settings && to != Sheet.settings;
    _play(
      shuts ? _latching : _unlatching.next(),
      bus: _interface,
      volume: (shuts ? 0.11 : 0.08) * (alone ? 1 : 0.6),
      rate: _about(0.04),
    );
  }

  // The cover creaks back and the page comes over.
  void _openBook() {
    _play(_opening.next(), bus: _interface, volume: 0.2, rate: _about(0.04));
    _play(_pages.next(), bus: _interface, volume: 0.24, rate: _about(0.05));
    _play(
      _leather,
      bus: _interface,
      volume: 0.05,
      rate: _about(0.05),
      dying: 1.3,
    );
  }

  /// A setting is changed, and its new note written into the book.
  void write() {
    if (!_ready) return;
    // TODO(sound): press or crack the wax seal when vibration changes, and
    // strum or slacken the lyre when sound does.
    _writing?.fadeOut(const Duration(milliseconds: 80));
    _writing = _play(
      _quills.next(),
      bus: _interface,
      volume: 0.14,
      rate: _about(0.06),
      dying: 0.8,
    );
  }

  // --- What goes on ---

  /// Follows the night. [dt] is real time.
  void update(double dt) {
    _clock += dt;
    if (!_ready) return;
    _placeEars();
    _closeIn();
    _nameWatch();
    _tendFlame(dt);
    _breathe(dt);
    _callOwl(dt);
  }

  // Over the keeper and a little behind, so that left and right are the
  // view's own.
  void _placeEars() {
    final keeper = _game.keeper, blend = _game.blend;
    _ears.position = Vector3(keeper.xAt(blend), 4, keeper.yAt(blend) + 5);
  }

  // Behind the shutter the night sounds far away. It comes back slower than it
  // goes.
  void _closeIn() {
    if (_muffled == world.paused) return;
    _muffled = !_muffled;
    _muffle.wet.fade(
      // A little of the air stays, so that it does not read as silence.
      _muffled ? 0.85 : 0,
      Duration(milliseconds: _muffled ? 150 : 800),
    );
  }

  // The quill is heard for as long as the name of a watch is being traced.
  void _nameWatch() {
    final was = _watchAge, now = _watchAge = world.waveAge;
    if (was < 0.5 && now >= 0.5 && now < 1.7) {
      _naming = _play(
        _quills.next(),
        bus: _interface,
        volume: 0.13,
        rate: _about(0.05),
      );
    }
    final left = world.paused || _game.phase != Phase.playing;
    if (was >= 1.7 || now < 1.7 && !left) return;
    _naming?.fadeOut(const Duration(milliseconds: 250));
    _naming = null;
  }

  // The flame grows with the light and with a run of embers. A growth swells
  // it, a hit all but puts it out, and it dies with the light.
  void _tendFlame(double dt) {
    _swelling -= dt;
    _guttering -= dt;
    if (_game.phase == Phase.over) {
      return _flame.fade(0, const Duration(milliseconds: 1200));
    }
    final grown = remap(_game.lightReach, 3.5, 9, 1.3, 2.3, clamp: true);
    final heat = math.min(1, _game.chain / 8);
    final burning = world.life * grown * (1 + 0.25 * heat);
    final (share, time) = _guttering > 0
        ? (0.1, 60)
        : (_swelling > 0 ? (1.6, 120) : (1.0, 800));
    _flame.fade(share * burning, Duration(milliseconds: time));
  }

  // The breath rises with how many shades are close, and comes from where the
  // nearest one is. The great ones and the last watches add a deeper one.
  void _breathe(double dt) {
    final keeper = _game.keeper.position;
    Shade? nearest;
    var least = double.infinity, crowd = 0.0, great = 0.0;
    for (final shade in _game.shades) {
      if (shade.fading) continue;
      final away = shade.position.distanceTo(keeper);
      final near = smoothstep(8, 2.5, away);
      crowd += near;
      if (shade.big) great = math.max(great, near);
      if (away >= least) continue;
      (nearest, least) = (shade, away);
    }
    if (nearest != null) {
      final place = Vector3(nearest.position.x, 0.6, nearest.position.y);
      // Out of hearing it may jump. Heard, it drifts from one to the next.
      _nearest.position = _breath.level < 0.02
          ? place
          : Vector3(
              damp(_nearest.position.x, place.x, 0.2, dt),
              place.y,
              damp(_nearest.position.z, place.z, 0.2, dt),
            );
    }
    final over = _game.phase == Phase.over;
    // Once the light is out the dark is all there is.
    final many = over ? 1.3 : 1 - math.exp(-crowd / 4);
    final last = over || _game.wave >= lastWatches;
    final time = Duration(milliseconds: over ? 2600 : 500);
    _breath.fade(0.5 * many, time);
    _deepBreath.fade(0.4 * math.max(great, last ? many : 0), time);
  }

  void _callOwl(double dt) {
    if (world.paused || (_tolling?.isPlaying ?? false)) return;
    _untilCall -= dt;
    if (_untilCall > 0) return;
    _untilCall = _wait(_nextCall);
    _play(
      _owl,
      bus: _far,
      volume: 0.08 * _about(0.2),
      rate: _about(0.04),
      pan: (_random.nextDouble() - 0.5) * 1.4,
    );
  }

  double _wait((double, double) range) =>
      range.$1 + _random.nextDouble() * (range.$2 - range.$1);

  // --- Playing ---

  static final AudioAttenuation _acrossTheClearing = AudioAttenuation(
    minDistance: 7,
    maxDistance: 30,
    rolloff: AudioRolloff.linear,
    dopplerFactor: 0,
  );

  static Duration _seconds(double seconds) =>
      Duration(microseconds: (seconds * 1e6).round());

  // A factor at most [spread] away from 1, so that no two plays are the same.
  double _about(double spread) => AudioVariation.pitch(_random, spread);

  // Plays [clip] once, from a place in the clearing when [at] is given, and
  // [wait] seconds from now on an engine that keeps time. It sinks to nothing
  // over the seconds of [dying].
  AudioVoice _play(
    AudioClip clip, {
    required AudioBus bus,
    required double volume,
    double rate = 1,
    double pan = 0,
    Vector3? at,
    double wait = 0,
    double? dying,
  }) {
    final voice = engine.createVoice(clip)
      ..volume = volume
      ..pitch = rate
      ..pan = pan
      ..priority = AudioPriority.low
      ..setBus(bus)
      ..setPositional(at != null);
    if (at != null) voice.update3d(at, Vector3.zero(), _acrossTheClearing);
    wait > 0 && engine.hasAudioClock
        ? voice.startAt(engine.clock + _seconds(wait))
        : voice.start();
    _log(clip, voice);
    // Silent, it ends by itself.
    if (dying != null) voice.fadeVolume(0, _seconds(dying));
    return voice;
  }

  // --- For the game's dev commands ---

  final List<_Heard> _heard = [];
  final Map<AudioBus, AudioAnalyzer> _meters = {};

  void _log(AudioClip clip, AudioVoice voice) {
    if (_heard.length >= 48) _heard.removeAt(0);
    _heard.add((
      at: _clock,
      take: _names[clip]!,
      volume: voice.volume,
      voice: voice,
    ));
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
      'playing': _heard.where((sound) => sound.voice.isPlaying).length,
      'loops': {
        'flame': fixed(_flame.level),
        'breath': fixed(_breath.level),
        'deepBreath': fixed(_deepBreath.level),
      },
      'buses': {
        for (final bus in [
          ...[engine.masterBus, _world, _ambience, _effects, _interface],
        ])
          bus.name: _level(bus),
      },
      'heard': [
        for (final (:at, :take, :volume, :voice) in _heard.reversed.take(24))
          '${fixed(at)} $take volume ${fixed(volume)} '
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

typedef _Heard = ({double at, String take, double volume, AudioVoice voice});

/// A sound that never stops, placed at a node, whose level is all that changes.
class _Loop {
  _Loop(AudioClip clip, AudioBus bus)
    : source = ClipAudioSource(
        clip: clip,
        bus: bus,
        autoplay: true,
        looping: true,
        volume: 0,
        // Its level says how near it is.
        attenuation: AudioAttenuation(
          rolloff: AudioRolloff.none,
          dopplerFactor: 0,
        ),
      );

  final ClipAudioSource source;

  /// Where the last fade goes.
  double level = 0;

  /// Moves the level [to] over [time]. Changes too small to hear are let be.
  void fade(double to, Duration time) {
    final voice = source.voice;
    if (voice == null || to == level) return;
    if (to > 0 && (to - level).abs() < 0.05 * math.max(to, level)) return;
    level = to;
    voice.fadeVolume(to, time);
  }
}
