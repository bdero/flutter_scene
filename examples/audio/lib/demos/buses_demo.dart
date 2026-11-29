import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:material_ui/material_ui.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// Ambience, effects and interface sounds on their own buses, each with
/// its own volume under the master's, a pause for the game's buses, and a
/// random variation of the sounds played again and again.
class BusesDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const BusesDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<BusesDemo> createState() => _BusesDemoState();
}

class _BusesDemoState extends State<BusesDemo> {
  AudioEngine get _engine => widget.stack.engine;

  // The buses outlive the demo: they belong to the engine, so the volumes
  // set here are still there when the demo is shown again.
  AudioBus _bus(String name) =>
      _engine.findBus(name) ?? _engine.createBus(name);

  late final AudioBus _ambience = _bus('ambience');
  late final AudioBus _effects = _bus('effects');
  late final AudioBus _interface = _bus('interface');

  late final ClipAudioSource _hum = ClipAudioSource(
    clip: widget.stack.sounds.siren,
    looping: true,
    positional: false,
    volume: 0.4,
    bus: _ambience,
  );
  // The effect and the click vary a little at each play.
  late final ClipAudioSource _shot = ClipAudioSource(
    clip: widget.stack.sounds.gunshot,
    positional: false,
    bus: _effects,
  );
  late final ClipAudioSource _click = ClipAudioSource(
    clip: widget.stack.sounds.footstep,
    positional: false,
    volume: 0.6,
    bus: _interface,
  );
  late final Node _node = Node()
    ..addComponent(_hum)
    ..addComponent(_shot)
    ..addComponent(_click);

  double _variation = 0.1;

  void _play(ClipAudioSource source) {
    source
      ..pitchVariation = _variation
      ..volumeVariation = _variation * 2
      ..play();
  }

  // What a pause menu does: the game's buses hold their sounds, and the
  // interface keeps playing.
  void _pauseGame(bool paused) {
    setState(() {
      for (final bus in [_ambience, _effects]) {
        paused ? bus.pause() : bus.resume();
      }
    });
  }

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

  void _toggleAmbience(bool on) {
    setState(() => on ? _hum.play() : _hum.stop());
  }

  @override
  Widget build(BuildContext context) {
    return DemoLayout(
      hint: 'Play the sounds, then change the bus volumes.',
      body: Center(
        child: Wrap(
          direction: Axis.vertical,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.center,
          spacing: 16,
          runSpacing: 16,
          children: [
            FilterChip(
              avatar: const Icon(Icons.waves),
              label: const Text('Siren loop (ambience)'),
              selected: _hum.isPlaying,
              onSelected: _toggleAmbience,
            ),
            FilledButton.icon(
              icon: const Icon(Icons.flare),
              label: const Text('Shot (effects)'),
              onPressed: () => _play(_shot),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.touch_app),
              label: const Text('Click (interface)'),
              onPressed: () => _play(_click),
            ),
          ],
        ),
      ),
      settings: [
        _volumeSlider('Master', _engine.masterBus),
        _volumeSlider('Ambience', _ambience),
        _volumeSlider('Effects', _effects),
        _volumeSlider('Interface', _interface),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Pause the game'),
          subtitle: const Text('Holds ambience and effects, not the interface'),
          value: _ambience.isPaused,
          onChanged: _pauseGame,
        ),
        LabeledSlider(
          label: 'Variation',
          fractionDigits: 2,
          value: _variation,
          min: 0,
          max: 0.3,
          onChanged: (amount) => setState(() => _variation = amount),
        ),
        const SizedBox(height: 8),
        const Text(
          'Each bus is one SoLoud mixing bus inside the master, so a volume '
          'change is one call whatever the number of sounds on it.',
        ),
      ],
    );
  }

  Widget _volumeSlider(String label, AudioBus bus) => LabeledSlider(
    label: label,
    fractionDigits: 2,
    value: bus.volume,
    min: 0,
    max: 1,
    onChanged: (volume) => setState(() => bus.volume = volume),
  );
}
