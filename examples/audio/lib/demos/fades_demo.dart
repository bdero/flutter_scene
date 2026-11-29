import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:material_ui/material_ui.dart';

import '../audio_stack.dart';
import '../widgets.dart';

/// Fades and oscillators on a looping sound. They run inside the audio
/// engine, so there is no per-frame call behind them.
class FadesDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const FadesDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<FadesDemo> createState() => _FadesDemoState();
}

/// What an oscillator swings.
enum _Swing {
  tremolo('Tremolo', Icons.graphic_eq),
  autoPan('Auto-pan', Icons.swap_horiz),
  vibrato('Vibrato', Icons.waves);

  const _Swing(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _FadesDemoState extends State<FadesDemo> {
  // A flat (not positional) loop, so that it can be panned.
  // Oscillators are SoLoud API, so the voice is SoLoud's.
  late final SoloudAudioVoice _voice;

  double _volume = 0.6;
  double _seconds = 1.5;
  double _periodSeconds = 0.5;
  final Set<_Swing> _swinging = {};

  Duration get _duration => Duration(milliseconds: (_seconds * 1000).round());

  Duration get _period =>
      Duration(milliseconds: (_periodSeconds * 1000).round());

  @override
  void initState() {
    super.initState();
    _voice = widget.stack.engine.playMusic(
      widget.stack.sounds.siren,
      volume: _volume,
    ) as SoloudAudioVoice;
  }

  @override
  void dispose() {
    _voice.stop();
    super.dispose();
  }

  void _fadeVolume(double to) {
    setState(() {
      _volume = to;
      _swinging.remove(_Swing.tremolo);
    });
    _voice.fadeVolume(to, _duration);
  }

  // Starts an oscillator, or ends it by setting the value it swings.
  void _swing(_Swing swing, bool on) {
    setState(() => on ? _swinging.add(swing) : _swinging.remove(swing));
    switch (swing) {
      case _Swing.tremolo when on:
        _voice.oscillateVolume(0.1, _volume, _period);
      case _Swing.tremolo:
        _voice.volume = _volume;
      case _Swing.autoPan when on:
        _voice.oscillatePan(-1, 1, _period);
      case _Swing.autoPan:
        _voice.fadePan(0, const Duration(milliseconds: 200));
      case _Swing.vibrato when on:
        _voice.oscillatePitch(0.9, 1.1, _period);
      case _Swing.vibrato:
        _voice.fadePitch(1, const Duration(milliseconds: 200));
    }
  }

  // A new period reaches the oscillators that are running.
  void _setPeriod(double seconds) {
    setState(() => _periodSeconds = seconds);
    for (final swing in _swinging) {
      _swing(swing, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DemoLayout(
      hint: 'Fade the loop, and switch the oscillators on.',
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
                FilledButton(
                  onPressed: () => _fadeVolume(0),
                  child: const Text('Fade out'),
                ),
                FilledButton(
                  onPressed: () => _fadeVolume(0.6),
                  child: const Text('Fade in'),
                ),
                OutlinedButton(
                  onPressed: () => _voice.fadePitch(0.5, _duration),
                  child: const Text('Glide down'),
                ),
                OutlinedButton(
                  onPressed: () => _voice.fadePitch(1, _duration),
                  child: const Text('Glide back'),
                ),
              ],
            ),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              alignment: WrapAlignment.center,
              children: [
                for (final swing in _Swing.values)
                  FilterChip(
                    avatar: Icon(swing.icon),
                    label: Text(swing.label),
                    selected: _swinging.contains(swing),
                    onSelected: (on) => _swing(swing, on),
                  ),
              ],
            ),
          ],
        ),
      ),
      settings: [
        LabeledSlider(
          label: 'Fade and glide time',
          unit: 's',
          value: _seconds,
          min: 0.1,
          max: 5,
          onChanged: (seconds) => setState(() => _seconds = seconds),
        ),
        LabeledSlider(
          label: 'Oscillator period',
          unit: 's',
          fractionDigits: 2,
          value: _periodSeconds,
          min: 0.05,
          max: 2,
          onChanged: _setPeriod,
        ),
        const Text(
          'A fade or an oscillator is one call. SoLoud then moves the value '
          'while it mixes, smoothly whatever the frame rate.',
        ),
      ],
    );
  }
}
