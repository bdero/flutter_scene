import 'dart:math' as math;

import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Component, Node;
import 'package:material_ui/material_ui.dart';
import 'package:vector_math/vector_math.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// A looping siren dragged around the listener: panning, distance
/// attenuation and the Doppler shift.
class PositionDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const PositionDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<PositionDemo> createState() => _PositionDemoState();
}

class _PositionDemoState extends State<PositionDemo> {
  // Mutable on purpose: the audio source applies it again every frame.
  final AudioAttenuation _attenuation = AudioAttenuation(
    minDistance: 2,
    maxDistance: 20,
    rolloff: AudioRolloff.linear,
  );
  final _Follow _follow = _Follow(Vector3(4, 0, -4));
  late final ClipAudioSource _siren = ClipAudioSource(
    clip: widget.stack.sounds.siren,
    autoplay: true,
    looping: true,
    attenuation: _attenuation,
  );
  late final Node _node = Node()
    ..position = Vector3(4, 0, -4)
    // The follower moves the node before the source reads its position in
    // the same frame.
    ..addComponent(_follow)
    ..addComponent(_siren);

  @override
  void initState() {
    super.initState();
    widget.stack.scene.root.add(_node);
  }

  @override
  void dispose() {
    // Unmounting the source stops its voice.
    widget.stack.scene.root.remove(_node);
    super.dispose();
  }

  void _moveTo(FieldGeometry geometry, Offset point) {
    _follow.target = geometry.toScene(point);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DemoLayout(
      hint:
          'Drag anywhere to move the siren. Drag fast to hear the Doppler '
          'shift.',
      body: AudioField(
        builder: (geometry) => [
          Positioned.fill(
            child: GestureDetector(
              onPanStart: (details) => _moveTo(geometry, details.localPosition),
              onPanUpdate: (details) =>
                  _moveTo(geometry, details.localPosition),
              onTapDown: (details) => _moveTo(geometry, details.localPosition),
            ),
          ),
          ValueListenableBuilder(
            valueListenable: widget.stack.frames,
            builder: (context, _, _) {
              final position = _node.position;
              return Stack(
                children: [
                  FieldCircle(
                    geometry: geometry,
                    position: position,
                    radius: _attenuation.minDistance,
                    color: colors.primary,
                  ),
                  FieldCircle(
                    geometry: geometry,
                    position: position,
                    radius: _attenuation.maxDistance,
                    color: colors.outline,
                  ),
                  FieldIcon(
                    geometry: geometry,
                    position: position,
                    icon: Icons.campaign,
                    label: _siren.isPlaying ? 'Siren' : 'Siren (stopped)',
                    color: colors.primary,
                  ),
                ],
              );
            },
          ),
        ],
      ),
      settings: [
        ValueListenableBuilder(
          valueListenable: widget.stack.frames,
          builder: (context, _, _) => Text(
            'Distance ${_node.position.length.toStringAsFixed(1)} m, '
            'speed ${_follow.speed.toStringAsFixed(1)} m/s',
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Doppler'),
          value: _attenuation.dopplerFactor > 0,
          onChanged: (on) =>
              setState(() => _attenuation.dopplerFactor = on ? 1 : 0),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Loop'),
          value: _siren.looping,
          onChanged: (on) => setState(() => _siren.looping = on),
        ),
        if (!_siren.looping)
          OutlinedButton(onPressed: _siren.play, child: const Text('Play')),
        const SizedBox(height: 8),
        DropdownMenu<AudioRolloff>(
          label: const Text('Distance rolloff'),
          initialSelection: _attenuation.rolloff,
          expandedInsets: EdgeInsets.zero,
          dropdownMenuEntries: [
            for (final rolloff in AudioRolloff.values)
              DropdownMenuEntry(value: rolloff, label: rolloff.name),
          ],
          onSelected: (rolloff) {
            if (rolloff != null) setState(() => _attenuation.rolloff = rolloff);
          },
        ),
        const SizedBox(height: 8),
        LabeledSlider(
          label: 'Min distance',
          unit: 'm',
          value: _attenuation.minDistance,
          min: 0.5,
          max: 10,
          onChanged: (meters) => setState(() {
            _attenuation.minDistance = meters;
            _attenuation.maxDistance = math.max(
              _attenuation.maxDistance,
              meters + 1,
            );
          }),
        ),
        LabeledSlider(
          label: 'Max distance',
          unit: 'm',
          value: _attenuation.maxDistance,
          min: 2,
          max: 50,
          onChanged: (meters) => setState(() {
            _attenuation.maxDistance = meters;
            _attenuation.minDistance = math.min(
              _attenuation.minDistance,
              meters - 1,
            );
          }),
        ),
      ],
    );
  }
}

/// Moves its node toward [target] smoothly, so the source has a steady
/// velocity for the Doppler shift instead of the jumps of pointer events.
class _Follow extends Component {
  _Follow(this.target);

  /// Where the node is heading, in the scene.
  Vector3 target;

  /// The node's speed in the last frame, in meters per second.
  double speed = 0;

  // How fast the node closes the distance: 1 / seconds.
  static const double _rate = 8;

  final Vector3 _step = Vector3.zero();

  @override
  void update(double deltaSeconds) {
    final current = node.position;
    _step
      ..setFrom(target)
      ..sub(current)
      ..scale(1 - math.exp(-_rate * deltaSeconds));
    node.position = current..add(_step);
    speed = deltaSeconds > 0 ? _step.length / deltaSeconds : 0;
  }
}
