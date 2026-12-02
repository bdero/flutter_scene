import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:material_ui/material_ui.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// Effects on a bus: a low-pass, a reverb, an echo and a limiter on
/// everything that plays through it, each brought in and out with its wet
/// level, in an order that can be changed.
class EffectsDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const EffectsDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<EffectsDemo> createState() => _EffectsDemoState();
}

class _EffectsDemoState extends State<EffectsDemo> {
  AudioEngine get _engine => widget.stack.engine;

  // The bus outlives the demo, which takes its effects off when it goes.
  late final AudioBus _bus =
      _engine.findBus('processed') ?? _engine.createBus('processed');

  final LowPassEffect _lowPass = LowPassEffect(cutoff: 600);
  final ReverbEffect _reverb = ReverbEffect(roomSize: 0.8, wet: 0.5);
  final EchoEffect _echo = EchoEffect(delay: 0.25, decay: 0.5, wet: 0.5);
  final LimiterEffect _limiter = LimiterEffect(threshold: -12, ceiling: -9);

  late final Map<AudioEffect, String> _names = {
    _lowPass: 'Low-pass',
    _reverb: 'Reverb',
    _echo: 'Echo',
    _limiter: 'Limiter',
  };

  late final ClipAudioSource _loop = ClipAudioSource(
    clip: widget.stack.sounds.siren,
    looping: true,
    positional: false,
    volume: 0.5,
    bus: _bus,
  );
  late final Node _node = Node()..addComponent(_loop);

  static const _fade = Duration(milliseconds: 400);

  @override
  void initState() {
    super.initState();
    widget.stack.scene.root.add(_node);
  }

  @override
  void dispose() {
    widget.stack.scene.root.remove(_node);
    for (final effect in _names.keys) {
      _bus.removeEffect(effect);
    }
    super.dispose();
  }

  bool _isOn(AudioEffect effect) => effect.bus != null;

  void _toggle(AudioEffect effect, bool on) {
    setState(() {
      if (!on) return _bus.removeEffect(effect);
      // An effect switched on while the limiter is last goes in front of
      // it, so the limiter keeps the level of everything under its ceiling.
      final effects = _bus.effects;
      final limiterLast = effects.isNotEmpty && effects.last == _limiter;
      _bus.addEffect(
        effect,
        index: limiterLast && _keepLimiterLast ? effects.length - 1 : null,
      );
    });
  }

  bool _keepLimiterLast = true;

  void _move(AudioEffect effect, int index) {
    setState(() => _bus.moveEffect(effect, index));
  }

  @override
  Widget build(BuildContext context) {
    return DemoLayout(
      hint: 'Play the sounds, then switch the effects of their bus on.',
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 24,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 16,
              alignment: WrapAlignment.center,
              children: [
                FilterChip(
                  avatar: const Icon(Icons.waves),
                  label: const Text('Siren loop'),
                  selected: _loop.isPlaying,
                  onSelected: (on) =>
                      setState(() => on ? _loop.play() : _loop.stop()),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.flare),
                  label: const Text('Shot'),
                  onPressed: () => _engine.playOneShot(
                    widget.stack.sounds.gunshot,
                    bus: _bus,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              alignment: WrapAlignment.center,
              children: [
                for (final MapEntry(key: effect, value: label)
                    in _names.entries)
                  FilterChip(
                    label: Text(label),
                    selected: _isOn(effect),
                    onSelected: (on) => _toggle(effect, on),
                  ),
              ],
            ),
            _chain(context),
          ],
        ),
      ),
      settings: [
        // SoLoud's low-pass tops out at 8000 Hz.
        _slider(
          'Low-pass cutoff',
          _lowPass.cutoff,
          unit: 'Hz',
          digits: 0,
          max: 8000,
        ),
        _slider('Reverb room size', _reverb.roomSize),
        _slider('Reverb wet', _reverb.wet),
        _slider('Echo delay', _echo.delay, unit: 's'),
        _slider('Echo wet', _echo.wet),
        _slider('Limiter ceiling', _limiter.ceiling, unit: 'dB', digits: 0),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Switch effects on in front of the limiter'),
          value: _keepLimiterLast,
          onChanged: (on) => setState(() => _keepLimiterLast = on),
        ),
        FilledButton.tonal(
          // Closes the low-pass and opens it again, inside the engine.
          onPressed: _isOn(_lowPass)
              ? () {
                  _lowPass.cutoff.fade(100, _fade);
                  Future<void>.delayed(const Duration(seconds: 1), () {
                    if (!mounted) return;
                    setState(() => _lowPass.cutoff.fade(600, _fade));
                  });
                }
              : null,
          child: const Text('Sweep the low-pass'),
        ),
        const SizedBox(height: 8),
        const Text(
          'An effect is on the bus, not on a sound: one reverb costs the '
          'same whatever the number of sounds that play through it. The '
          'effects process the sound in the order of the chain.',
        ),
      ],
    );
  }

  /// The effects on the bus in the order they process the sound, each with
  /// arrows that move it.
  Widget _chain(BuildContext context) {
    final effects = _bus.effects;
    if (effects.isEmpty) {
      return const Text('No effect on the bus.');
    }
    return Wrap(
      spacing: 4,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('Sound'),
        for (final (index, effect) in effects.indexed) ...[
          const Icon(Icons.arrow_forward, size: 16),
          Card(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  tooltip: 'Earlier',
                  onPressed: index > 0 ? () => _move(effect, index - 1) : null,
                ),
                Text(_names[effect]!),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  tooltip: 'Later',
                  onPressed: index < effects.length - 1
                      ? () => _move(effect, index + 1)
                      : null,
                ),
              ],
            ),
          ),
        ],
        const Icon(Icons.arrow_forward, size: 16),
        const Text('Out'),
      ],
    );
  }

  Widget _slider(
    String label,
    AudioEffectParameter parameter, {
    String unit = '',
    int digits = 2,
    double? max,
  }) => LabeledSlider(
    label: label,
    unit: unit,
    fractionDigits: digits,
    value: parameter.value,
    min: parameter.min,
    max: max ?? parameter.max,
    onChanged: (value) => setState(() => parameter.value = value),
  );
}
