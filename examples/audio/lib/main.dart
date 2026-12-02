// The flutter_scene audio example: each demo plays through the SoLoud
// backend (flutter_scene_soloud). See README.md for how to run it.

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'audio_stack.dart';
import 'demos/buses_demo.dart';
import 'demos/effects_demo.dart';
import 'demos/fades_demo.dart';
import 'demos/machine_gun_demo.dart';
import 'demos/music_demo.dart';
import 'demos/position_demo.dart';
import 'demos/scheduling_demo.dart';
import 'demos/spectrum_demo.dart';

void main() => runApp(const AudioExampleApp());

/// The example app.
class AudioExampleApp extends StatelessWidget {
  /// Creates the app.
  const AudioExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'flutter_scene audio',
      home: Scaffold(body: _DemoHost()),
    );
  }
}

/// The demos, in the order the picker lists them.
enum Demo {
  machineGun('Machine gun'),
  position('3D position'),
  buses('Buses'),
  music('Background music'),
  fades('Fades and oscillators'),
  effects('Bus effects'),
  spectrum('Spectrum'),
  scheduling('Scheduling');

  const Demo(this.label);

  /// The name shown in the picker.
  final String label;

  Widget build(AudioStack stack) => switch (this) {
    machineGun => MachineGunDemo(stack: stack),
    position => PositionDemo(stack: stack),
    buses => BusesDemo(stack: stack),
    music => MusicDemo(stack: stack),
    fades => FadesDemo(stack: stack),
    effects => EffectsDemo(stack: stack),
    spectrum => SpectrumDemo(stack: stack),
    scheduling => SchedulingDemo(stack: stack),
  };
}

/// Owns the audio stack, advances it every frame, and shows the selected
/// demo with the picker above it.
class _DemoHost extends StatefulWidget {
  const _DemoHost();

  @override
  State<_DemoHost> createState() => _DemoHostState();
}

class _DemoHostState extends State<_DemoHost>
    with SingleTickerProviderStateMixin {
  final AudioStack _stack = AudioStack();
  late final Ticker _ticker = createTicker(_onTick);
  Duration _lastElapsed = Duration.zero;
  Demo _demo = Demo.machineGun;

  @override
  void initState() {
    super.initState();
    _stack.start();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _stack.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    final seconds = (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;
    // A long pause (a breakpoint, a background tab) is not replayed as one
    // huge step.
    if (seconds > 0) _stack.tick(math.min(seconds, 0.1));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _stack,
      builder: (context, _) => Stack(
        children: [
          Positioned.fill(child: _body()),
          Positioned(
            left: 16,
            top: 16,
            child: SafeArea(
              child: _DemoPicker(
                selected: _demo,
                onSelected: (demo) => setState(() => _demo = demo),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_stack.error case final error?) {
      return Center(child: Text('The audio could not start: $error'));
    }
    if (!_stack.isReady) {
      return const Center(child: CircularProgressIndicator());
    }
    // A new engine (after a restart) rebuilds the demo from scratch.
    return KeyedSubtree(
      key: ValueKey((_demo, _stack.generation)),
      child: _demo.build(_stack),
    );
  }
}

/// The demo selector, at the top left.
class _DemoPicker extends StatelessWidget {
  const _DemoPicker({required this.selected, required this.onSelected});

  final Demo selected;
  final ValueChanged<Demo> onSelected;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: PopupMenuButton<Demo>(
        initialValue: selected,
        tooltip: 'Choose a demo',
        onSelected: onSelected,
        itemBuilder: (context) => [
          for (final demo in Demo.values)
            PopupMenuItem(value: demo, child: Text(demo.label)),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                selected.label,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Icon(Icons.arrow_drop_down),
            ],
          ),
        ),
      ),
    );
  }
}
