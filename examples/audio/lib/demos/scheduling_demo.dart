import 'package:flutter_scene/scene.dart' show Component, Node;
import 'package:material_ui/material_ui.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// A step sequencer on the audio clock: each step is started at its exact
/// time, or played from the frame that reaches it, and the step shown is
/// the one being heard.
class SchedulingDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const SchedulingDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<SchedulingDemo> createState() => _SchedulingDemoState();
}

class _SchedulingDemoState extends State<SchedulingDemo> {
  late final _Sequencer _sequencer = _Sequencer(widget.stack);
  late final Node _node = Node()..addComponent(_sequencer);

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

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DemoLayout(
      hint: 'Start the sequence, then compare the two ways of timing it.',
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 24,
          children: [
            // Follows the playhead, frame by frame.
            ValueListenableBuilder(
              valueListenable: widget.stack.frames,
              builder: (context, _, _) {
                final heard = _sequencer.stepHeard;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    for (var i = 0; i < _Sequencer.pitches.length; i++)
                      Container(
                        width: 28,
                        height: 28 + 24 * (_Sequencer.pitches[i] - 1),
                        color: i == heard
                            ? colors.primary
                            : colors.surfaceContainerHighest,
                      ),
                  ],
                );
              },
            ),
            FilledButton.icon(
              icon: Icon(_sequencer.running ? Icons.stop : Icons.play_arrow),
              label: Text(_sequencer.running ? 'Stop' : 'Start'),
              onPressed: () => setState(
                () =>
                    _sequencer.running ? _sequencer.stop() : _sequencer.start(),
              ),
            ),
          ],
        ),
      ),
      settings: [
        LabeledSlider(
          label: 'Tempo',
          unit: 'steps/min',
          fractionDigits: 0,
          value: _sequencer.stepsPerMinute,
          min: 120,
          max: 960,
          onChanged: (tempo) =>
              setState(() => _sequencer.stepsPerMinute = tempo),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('On the audio clock'),
          subtitle: const Text(
            'On: each step is started at its time on the engine clock, to '
            'the sample. Off: it is played by the frame that reaches it, '
            'at the next mix buffer, so the rhythm is uneven.',
          ),
          value: _sequencer.scheduled,
          onChanged: (on) => setState(() => _sequencer.scheduled = on),
        ),
        ValueListenableBuilder(
          valueListenable: widget.stack.frames,
          builder: (context, _, _) {
            final engine = widget.stack.engine;
            final ahead = engine.clock - engine.playheadTime;
            return Text(
              'Mixed ahead of what is heard: ${ahead.inMilliseconds} ms\n'
              'Output latency: ${engine.outputLatency.inMilliseconds} ms',
            );
          },
        ),
      ],
    );
  }
}

/// Plays a short pattern, one step per interval, on the engine's clock.
///
/// With [scheduled], every step that falls within the next tenth of a
/// second is handed to the engine with its start time, so the frame rate
/// and the mix buffer are out of the timing. Without it, a step is played
/// by the frame that reaches its time.
class _Sequencer extends Component {
  _Sequencer(this.stack);

  final AudioStack stack;

  /// The pitch of each step of the pattern.
  static const pitches = [1.0, 1.25, 1.5, 1.25, 2.0, 1.5, 1.25, 1.5];

  // How far ahead of the clock a step is handed to the engine.
  static const _lookAhead = Duration(milliseconds: 100);

  /// Steps per minute.
  double stepsPerMinute = 480;

  /// Whether the steps are started at their time on the engine clock.
  bool scheduled = true;

  /// Whether the sequence is playing.
  bool get running => _startTime != null;

  // The time of step zero on the engine clock, and the next step to play.
  Duration? _startTime;
  int _nextStep = 0;
  Duration _nextTime = Duration.zero;

  Duration get _interval =>
      Duration(microseconds: (60e6 / stepsPerMinute).round());

  void start() {
    // A short lead, so that the first step is still ahead of the clock.
    _startTime = _nextTime = stack.engine.clock + _lookAhead;
    _nextStep = 0;
  }

  void stop() => _startTime = null;

  /// The step being heard now, or null before the first one: the playhead
  /// is behind the clock by what the engine has mixed ahead.
  int? get stepHeard {
    final start = _startTime;
    if (start == null) return null;
    final heard = stack.engine.playheadTime - start;
    if (heard.isNegative) return null;
    // The steps keep the interval they were played with.
    return _stepAt(heard) % pitches.length;
  }

  int _stepAt(Duration sinceStart) {
    var step = _nextStep;
    var time = _nextTime - _startTime!;
    while (step > 0 && time > sinceStart) {
      step--;
      time -= _interval;
    }
    return step;
  }

  @override
  void update(double deltaSeconds) {
    if (!running) return;
    final engine = stack.engine;
    final horizon = engine.clock + (scheduled ? _lookAhead : Duration.zero);
    while (_nextTime <= horizon) {
      engine.playOneShot(
        stack.sounds.footstep,
        pitch: pitches[_nextStep % pitches.length],
        volume: 0.7,
        at: scheduled ? _nextTime : null,
      );
      _nextStep++;
      _nextTime += _interval;
    }
  }
}
