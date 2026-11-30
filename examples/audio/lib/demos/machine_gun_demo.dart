import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Component, Node;
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart'
    show SoloudAudioVoice;
import 'package:material_ui/material_ui.dart';
import 'package:vector_math/vector_math.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// Automatic fire at the pointer while the button is held, timed in one of
/// three ways, with or without the render-ahead ring: what each choice does
/// to the cadence and to the delay of the first shot is heard, and written at
/// the bottom left.
class MachineGunDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const MachineGunDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<MachineGunDemo> createState() => _MachineGunDemoState();
}

/// How the shots of a burst are timed.
enum _Timing {
  /// A one-shot per shot, played by the frame that reaches its time.
  oneShots('One-shot per shot'),

  /// A one-shot per shot, handed to the engine ahead of its time with its
  /// start on the audio clock.
  onTheClock('One-shot on the audio clock'),

  /// One voice that SoLoud repeats by itself.
  repeating('Repeating voice');

  const _Timing(this.label);

  final String label;
}

class _MachineGunDemoState extends State<MachineGunDemo> {
  // Kept when the engine restarts, which rebuilds the demo.
  static _Timing _timing = _Timing.oneShots;
  static double _roundsPerMinute = 600;

  late final _Trigger _trigger = _Trigger(widget.stack)
    ..timing = _timing
    ..roundsPerMinute = _roundsPerMinute;
  late final Node _node = Node()..addComponent(_trigger);
  bool _restarting = false;

  @override
  void initState() {
    super.initState();
    widget.stack.scene.root.add(_node);
  }

  @override
  void dispose() {
    widget.stack.scene.root.remove(_node);
    super.dispose();
  }

  void _aim(FieldGeometry geometry, Offset point, {bool? firing}) {
    _trigger.target.setFrom(geometry.toScene(point));
    if (firing != null) setState(() => _trigger.firing = firing);
  }

  Future<void> _restart({bool? renderAhead, int? bufferSize}) async {
    setState(() => _restarting = true);
    await widget.stack.restart(
      renderAhead: renderAhead,
      bufferSize: bufferSize,
    );
  }

  // The length of [frames] at the engine's rate, for the notes.
  int _milliseconds(int frames) {
    final rate = widget.stack.engine.system?.sampleRate ?? 44100;
    return (frames * 1000 / rate).round();
  }

  // What the current choices do, shown at the bottom left.
  String get _behavior {
    final stack = widget.stack;
    final buffer = _milliseconds(stack.bufferSize);
    final period = _milliseconds(stack.engine.devicePeriodFrames);
    final cadence = switch ((_timing, stack.renderAhead)) {
      (_Timing.repeating, _) =>
        'Cadence: exact. SoLoud starts every shot on its sample.',
      (_Timing.onTheClock, _) =>
        'Cadence: exact. Each shot is handed to the engine ahead of time, '
            'with its start on the audio clock.',
      (_Timing.oneShots, false) =>
        'Cadence: uneven. Each shot is played by the first frame after '
            'its time and waits for the next mix buffer, so it lands on a '
            '$buffer ms grid.',
      (_Timing.oneShots, true) =>
        'Cadence: nearly even. Each shot is played by the first frame '
            'after its time and mixed into audio not played yet, so it '
            'lands on a $period ms grid, up to a frame late.',
    };
    final first = stack.renderAhead
        ? 'First shot: about $period ms after the press (one device period).'
        : 'First shot: up to $buffer ms after the press (one mix buffer).';
    return 'Hold the mouse button to fire where the pointer is.\n'
        '$cadence\n$first';
  }

  @override
  Widget build(BuildContext context) {
    final stack = widget.stack;
    final soloud = stack.engine.system;
    final colors = Theme.of(context).colorScheme;
    return DemoLayout(
      hint: _behavior,
      body: AudioField(
        builder: (geometry) => [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) =>
                  _aim(geometry, event.localPosition, firing: true),
              onPointerMove: (event) => _aim(geometry, event.localPosition),
              onPointerUp: (event) =>
                  _aim(geometry, event.localPosition, firing: false),
              onPointerCancel: (event) =>
                  _aim(geometry, event.localPosition, firing: false),
            ),
          ),
          if (_trigger.firing)
            ValueListenableBuilder(
              valueListenable: stack.frames,
              builder: (context, _, _) => FieldIcon(
                geometry: geometry,
                position: _trigger.target,
                icon: Icons.flare,
                color: colors.error,
              ),
            ),
        ],
      ),
      settings: [
        LabeledSlider(
          label: 'Rate of fire',
          unit: 'rounds/min',
          fractionDigits: 0,
          value: _trigger.roundsPerMinute,
          min: 120,
          max: 2000,
          onChanged: (rate) => setState(
            () => _roundsPerMinute = _trigger.roundsPerMinute = rate,
          ),
        ),
        const Text('Timing of the shots'),
        SegmentedButton<_Timing>(
          direction: Axis.vertical,
          segments: [
            for (final timing in _Timing.values)
              ButtonSegment(value: timing, label: Text(timing.label)),
          ],
          selected: {_timing},
          onSelectionChanged: (selection) =>
              setState(() => _timing = _trigger.timing = selection.single),
        ),
        const SizedBox(height: 8),
        const Text('Mix buffer'),
        SegmentedButton<int>(
          segments: [
            for (final frames in const [1024, 2048, 4096])
              ButtonSegment(
                value: frames,
                label: Text('$frames (${_milliseconds(frames)} ms)'),
              ),
          ],
          selected: {stack.bufferSize},
          onSelectionChanged: _restarting
              ? null
              : (selection) => _restart(bufferSize: selection.single),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Render-ahead ring'),
          subtitle: const Text(
            'On by default. Restarts SoLoud with or without it',
          ),
          value: stack.renderAhead,
          onChanged: _restarting ? null : (on) => _restart(renderAhead: on),
        ),
        if (soloud != null)
          Text(
            'Render-ahead ring: '
            '${soloud.isRenderAheadEnabled ? 'on' : 'off'}\n'
            'Mix cushion: ${soloud.getOutputLatency().inMilliseconds} ms\n'
            'Device and route: '
            '${soloud.getHardwareOutputLatency().inMilliseconds} ms',
          ),
      ],
    );
  }
}

/// Fires at [target] while [firing], timed as [timing] says.
///
/// With [_Timing.oneShots], every shot is a one-shot played from the frame
/// that reaches its time, as a game loop does. It starts at the next mix
/// buffer, or, with the render-ahead ring, about one device period later, so
/// the frame and the buffer both shift it.
///
/// With [_Timing.onTheClock], every shot is a one-shot too, but handed to the
/// engine before its time with `playOneShot(at:)`, so it starts on its sample
/// of the audio clock. On release, the shots handed over and not heard yet
/// are cancelled.
///
/// With [_Timing.repeating], the burst is one voice that SoLoud repeats by
/// itself. It starts when the trigger is pressed and follows the target; on
/// release it starts no further shot and lets the last ones ring out. The
/// frame loop takes no part in the timing.
class _Trigger extends Component {
  _Trigger(this.stack);

  final AudioStack stack;

  /// Where the shots land, in the scene.
  final Vector3 target = Vector3.zero();

  /// Whether the trigger is held.
  bool firing = false;

  /// Shots per minute.
  double roundsPerMinute = 600;

  /// How the shots are timed.
  _Timing timing = _Timing.oneShots;

  // The voice of the burst while SoLoud repeats it, and its cadence.
  SoloudAudioVoice? _burst;
  double _burstRate = 0;

  // The game clock, in seconds, and the time of the next one-shot on it.
  double _clock = 0;
  double _nextShot = 0;

  // On the audio clock: the time of the next shot, null when the trigger is
  // released, and the shots handed to the engine with their times.
  Duration? _nextTime;
  final List<(Duration, AudioVoice)> _handedOver = [];

  // Gunfire carries: full volume up to 2 m, silent past 40 m.
  static final AudioAttenuation _attenuation = AudioAttenuation(
    minDistance: 2,
    maxDistance: 40,
    rolloff: AudioRolloff.linear,
  );

  static final Vector3 _still = Vector3.zero();

  @override
  void update(double deltaSeconds) {
    _clock += deltaSeconds;
    final repeats = firing && timing == _Timing.repeating;
    // A new cadence is a new burst.
    if (!repeats || _burstRate != roundsPerMinute) _endBurst();
    if (!firing || timing != _Timing.onTheClock) _cancelHandedOver();
    if (!firing) {
      // The next press fires at once.
      _nextShot = _clock;
    } else if (repeats) {
      final burst = _burst ??= _startBurst();
      burst.update3d(target, _still, _attenuation);
    } else if (timing == _Timing.onTheClock) {
      _fireOnTheClock();
    } else {
      _fireFromTheLoop();
    }
  }

  @override
  void onUnmount() {
    _endBurst();
    _cancelHandedOver();
  }

  SoloudAudioVoice _startBurst() {
    _burstRate = roundsPerMinute;
    return stack.engine.playRepeating(
      stack.sounds.gunshot,
      every: Duration(microseconds: (60e6 / roundsPerMinute).round()),
      position: target,
      volume: 0.8,
      attenuation: _attenuation,
    );
  }

  // No further shot; the ones that sound keep their tail.
  void _endBurst() {
    _burst?.stopRepeating();
    _burst = null;
  }

  // Plays the shots that are due in this frame.
  void _fireFromTheLoop() {
    while (_nextShot <= _clock) {
      stack.engine.playOneShot(
        stack.sounds.gunshot,
        position: target,
        volume: 0.8,
        attenuation: _attenuation,
      );
      _nextShot += 60 / roundsPerMinute;
    }
  }

  Duration _frames(int frames) {
    final rate = stack.engine.system?.sampleRate ?? 44100;
    return Duration(microseconds: frames * 1000000 ~/ rate);
  }

  // Hands to the engine the shots due before the next frames can, each with
  // its time on the audio clock.
  void _fireOnTheClock() {
    final engine = stack.engine;
    // The first shot starts one device period past what is heard now: with
    // the ring, it is mixed into audio not played yet, at once.
    var next =
        _nextTime ?? engine.playheadTime + _frames(engine.devicePeriodFrames);
    // How far ahead the shots are handed over: past the next frames, and,
    // without the ring, past the next mix buffer, which moves the clock by a
    // whole buffer at once. A shot past the clock is only delayed by the
    // engine, without mixing the ring again.
    final horizon =
        engine.clock +
        _frames(stack.renderAhead ? 0 : stack.bufferSize) +
        const Duration(milliseconds: 50);
    final interval = Duration(microseconds: (60e6 / roundsPerMinute).round());
    // Shots heard already need no cancelling.
    final heard = engine.playheadTime;
    _handedOver.removeWhere((shot) => shot.$1 < heard);
    while (next <= horizon) {
      _handedOver.add((
        next,
        engine.playOneShot(
          stack.sounds.gunshot,
          position: target,
          volume: 0.8,
          attenuation: _attenuation,
          at: next,
        ),
      ));
      next += interval;
    }
    _nextTime = next;
  }

  // The next press starts a new burst; the shots handed over and not heard
  // yet are cancelled, the ones heard keep their tail.
  void _cancelHandedOver() {
    _nextTime = null;
    if (_handedOver.isEmpty) return;
    final heard = stack.engine.playheadTime;
    for (final (time, voice) in _handedOver) {
      if (time > heard) voice.stop();
    }
    _handedOver.clear();
  }
}
