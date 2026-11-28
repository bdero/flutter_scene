import 'package:flutter_scene/audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vector_math/vector_math.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// A step every few meters the pointer moves, played where the step lands.
class FootstepsDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const FootstepsDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<FootstepsDemo> createState() => _FootstepsDemoState();
}

class _FootstepsDemoState extends State<FootstepsDemo> {
  double _stepLength = 0.8;
  double _volume = 0.8;
  bool _positional = true;

  // The last steps, newest last, to draw the trail.
  final List<Vector3> _steps = [];
  static const int _trailLength = 12;

  // Steps are quiet: full volume up to 1 m, silent past 15 m.
  static final AudioAttenuation _attenuation = AudioAttenuation(
    minDistance: 1,
    maxDistance: 15,
    rolloff: AudioRolloff.linear,
  );

  void _walkTo(FieldGeometry geometry, Offset point) {
    final position = geometry.toScene(point);
    final last = _steps.lastOrNull;
    if (last != null && last.distanceTo(position) < _stepLength) return;
    widget.stack.engine.playOneShot(
      widget.stack.sounds.footstep,
      position: _positional ? position : null,
      volume: _volume,
      attenuation: _attenuation,
    );
    setState(() {
      _steps.add(position);
      if (_steps.length > _trailLength) _steps.removeAt(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DemoLayout(
      hint: 'Move the mouse (or drag) to walk.',
      body: AudioField(
        builder: (geometry) => [
          Positioned.fill(
            child: MouseRegion(
              onHover: (event) => _walkTo(geometry, event.localPosition),
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerMove: (event) =>
                    _walkTo(geometry, event.localPosition),
              ),
            ),
          ),
          for (final (index, step) in _steps.indexed)
            FieldIcon(
              geometry: geometry,
              position: step,
              icon: Icons.circle,
              size: 12,
              color: colors.primary.withValues(
                alpha: (index + 1) / _steps.length,
              ),
            ),
        ],
      ),
      settings: [
        LabeledSlider(
          label: 'Step length',
          unit: 'm',
          value: _stepLength,
          min: 0.4,
          max: 2,
          onChanged: (meters) => setState(() => _stepLength = meters),
        ),
        LabeledSlider(
          label: 'Volume',
          fractionDigits: 2,
          value: _volume,
          min: 0,
          max: 1,
          onChanged: (volume) => setState(() => _volume = volume),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Positional'),
          subtitle: const Text('Off: every step plays flat, in the center'),
          value: _positional,
          onChanged: (on) => setState(() => _positional = on),
        ),
      ],
    );
  }
}
