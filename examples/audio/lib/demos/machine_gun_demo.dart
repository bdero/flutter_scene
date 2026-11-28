import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Component, Node;
import 'package:material_ui/material_ui.dart';
import 'package:vector_math/vector_math.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// Automatic fire at the pointer while the button is held: repeated
/// positional one-shots, and what the low-latency setup changes.
class MachineGunDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const MachineGunDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<MachineGunDemo> createState() => _MachineGunDemoState();
}

class _MachineGunDemoState extends State<MachineGunDemo> {
  late final _Trigger _trigger = _Trigger(widget.stack);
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

  Future<void> _setLowLatency(bool on) async {
    setState(() => _restarting = true);
    await widget.stack.restart(lowLatency: on);
  }

  @override
  Widget build(BuildContext context) {
    final soloud = widget.stack.engine.system;
    final colors = Theme.of(context).colorScheme;
    return DemoLayout(
      hint: 'Hold the mouse button to fire where the pointer is.',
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
              valueListenable: widget.stack.frames,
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
          max: 1200,
          onChanged: (rate) => setState(() => _trigger.roundsPerMinute = rate),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Low-latency setup'),
          subtitle: const Text('Restarts SoLoud with the render-ahead ring'),
          value: widget.stack.lowLatency,
          onChanged: _restarting ? null : _setLowLatency,
        ),
        if (soloud != null)
          Text(
            'Render-ahead ring: '
            '${soloud.isRenderAheadEnabled ? 'on' : 'off'}\n'
            'Mix cushion: ${soloud.getOutputLatency().inMilliseconds} ms\n'
            'Device and route: '
            '${soloud.getHardwareOutputLatency().inMilliseconds} ms',
          ),
        const SizedBox(height: 8),
        const Text(
          'Each shot starts at the next mix buffer, so at a high rate shots '
          'that fall in the same buffer start together and the cadence '
          'sounds uneven.',
        ),
      ],
    );
  }
}

/// Fires one shot per interval while [firing], at [target].
class _Trigger extends Component {
  _Trigger(this.stack);

  final AudioStack stack;

  /// Where the shots land, in the scene.
  final Vector3 target = Vector3.zero();

  /// Whether the trigger is held.
  bool firing = false;

  /// Shots per minute.
  double roundsPerMinute = 600;

  // Seconds until the next shot; zero or less means now.
  double _untilNextShot = 0;

  // Gunfire carries: full volume up to 2 m, silent past 40 m.
  static final AudioAttenuation _attenuation = AudioAttenuation(
    minDistance: 2,
    maxDistance: 40,
    rolloff: AudioRolloff.linear,
  );

  @override
  void update(double deltaSeconds) {
    if (!firing) {
      _untilNextShot = 0;
      return;
    }
    _untilNextShot -= deltaSeconds;
    // Counting the interval from the ideal time of the previous shot keeps
    // the rate steady when frames arrive late.
    while (_untilNextShot <= 0) {
      stack.engine.playOneShot(
        stack.sounds.gunshot,
        position: target,
        volume: 0.8,
        attenuation: _attenuation,
      );
      _untilNextShot += 60 / roundsPerMinute;
    }
  }
}
