import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:material_ui/material_ui.dart';

import '../audio_stack.dart';
import '../music_track.dart';
import '../widgets.dart';

/// Visuals that follow the sound: an analyzer on the master bus or on the
/// music's bus, read once per frame, drawn as spectrum bars and a wave line,
/// and three circles that pulse with the bass, the mids and the treble.
class SpectrumDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const SpectrumDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<SpectrumDemo> createState() => _SpectrumDemoState();
}

/// What is analyzed.
enum _Tap { master, music }

class _SpectrumDemoState extends State<SpectrumDemo> {
  SoloudAudioEngine get _engine => widget.stack.engine;

  // The bus outlives the demo, which takes its effect off when it goes.
  late final AudioBus _bus =
      _engine.findBus('spectrum') ?? _engine.createBus('spectrum');

  final LowPassEffect _lowPass = LowPassEffect(cutoff: 600);

  // A streamed track, downloaded the first time it is switched on.
  late final ClipAudioSource _music = ClipAudioSource(
    looping: true,
    positional: false,
    volume: 0.8,
    bus: _bus,
  );
  late final Node _node = Node()..addComponent(_music);
  AudioClip? _track;
  bool _musicOn = false;
  bool _loading = false;
  Object? _error;

  _Tap _tap = _Tap.master;
  int _windowSize = 1024;
  late AudioAnalyzer _analyzer = _createAnalyzer();

  AudioAnalyzer _createAnalyzer() => switch (_tap) {
    _Tap.master => _engine.masterBus,
    _Tap.music => _bus,
  }.createAnalyzer(windowSize: _windowSize);

  void _reconfigure({_Tap? tap, int? windowSize}) {
    setState(() {
      _analyzer.dispose();
      _tap = tap ?? _tap;
      _windowSize = windowSize ?? _windowSize;
      _analyzer = _createAnalyzer();
    });
  }

  @override
  void initState() {
    super.initState();
    widget.stack.scene.root.add(_node);
  }

  @override
  void dispose() {
    _analyzer.dispose();
    // Removing the node stops the music; then the track can go.
    widget.stack.scene.root.remove(_node);
    _track?.dispose();
    _bus.removeEffect(_lowPass);
    super.dispose();
  }

  Future<void> _toggleMusic(bool on) async {
    setState(() => _musicOn = on);
    if (!on) {
      _music.stop();
      return;
    }
    if (_track == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
      try {
        final track = await _engine.loadClipFromUrl(musicUrl, streaming: true);
        if (!mounted) {
          track.dispose();
          return;
        }
        _track = track;
        _music.clip = track;
      } on Object catch (error) {
        if (mounted) {
          setState(() {
            _error = error;
            _musicOn = false;
          });
        }
        return;
      } finally {
        if (mounted) setState(() => _loading = false);
      }
    }
    // Switched off again while the track was loading.
    if (_musicOn) _music.play();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DemoLayout(
      hint: 'Play the music and the shots, and watch what each bus sends.',
      body: Padding(
        padding: const EdgeInsets.fromLTRB(32, 80, 32, 96),
        child: Column(
          spacing: 24,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 16,
              alignment: WrapAlignment.center,
              children: [
                FilterChip(
                  avatar: const Icon(Icons.music_note),
                  label: const Text('Music'),
                  selected: _musicOn,
                  onSelected: _loading ? null : _toggleMusic,
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.flare),
                  label: const Text('Shot'),
                  // On the master bus, not the music's.
                  onPressed: () =>
                      _engine.playOneShot(widget.stack.sounds.gunshot),
                ),
                FilterChip(
                  label: const Text('Low-pass on the music bus'),
                  selected: _lowPass.bus != null,
                  onSelected: (on) => setState(
                    () => on
                        ? _bus.addEffect(_lowPass)
                        : _bus.removeEffect(_lowPass),
                  ),
                ),
              ],
            ),
            if (_loading) const Text('Downloading the track...'),
            if (_error case final error?) Text('Could not load: $error'),
            if (_musicOn && !_loading) const Text(musicCredit),
            SegmentedButton<_Tap>(
              segments: const [
                ButtonSegment(value: _Tap.master, label: Text('Master bus')),
                ButtonSegment(value: _Tap.music, label: Text('Music bus')),
              ],
              selected: {_tap},
              onSelectionChanged: (selection) =>
                  _reconfigure(tap: selection.single),
            ),
            Expanded(
              child: CustomPaint(
                size: Size.infinite,
                painter: _SpectrumPainter(
                  analyzer: _analyzer,
                  frames: widget.stack.frames,
                  bars: colors.primary,
                  wave: colors.tertiary,
                ),
              ),
            ),
            SizedBox(
              height: 120,
              child: CustomPaint(
                size: Size.infinite,
                painter: _PulsePainter(
                  analyzer: _analyzer,
                  frames: widget.stack.frames,
                  color: colors.secondary,
                ),
              ),
            ),
          ],
        ),
      ),
      settings: [
        const Text('FFT Window size'),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          segments: [
            for (final size in [256, 1024, 2048])
              ButtonSegment(value: size, label: Text('$size')),
          ],
          selected: {_windowSize},
          onSelectionChanged: (selection) =>
              _reconfigure(windowSize: selection.single),
        ),
        const SizedBox(height: 16),
        const Text(
          'The analyzer reads what leaves the bus, after its effects and its '
          'volume, in time with what is heard: a new window every device '
          'period. The shots play on the master bus, so the music bus does '
          'not show them, and the low-pass shows on both. A larger window '
          'tells close frequencies apart, a smaller one follows the shots '
          'more closely.',
        ),
      ],
    );
  }
}

/// Spectrum bars, log-spaced, with the wave line over them.
class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter({
    required this.analyzer,
    required ValueNotifier<int> frames,
    required this.bars,
    required this.wave,
  }) : super(repaint: frames);

  final AudioAnalyzer analyzer;
  final Color bars;
  final Color wave;

  // Reused every frame: bands() fills it.
  final Float32List _levels = Float32List(32);

  @override
  void paint(Canvas canvas, Size size) {
    // The FFT bins are evenly spaced, 43 Hz apart with a 1024 window at
    // 44.1 kHz, while the bands are log-spaced: a low band narrower than a
    // bin reads the same bin as its neighbours, and they draw as equal
    // bars. From 100 Hz, 32 bands are nearly all a bin wide or more.
    analyzer.bands(_levels, minHz: 100, maxHz: 16000);
    final barWidth = size.width / _levels.length;
    final barPaint = Paint()..color = bars;
    for (var i = 0; i < _levels.length; i++) {
      final height = _levels[i] * size.height;
      canvas.drawRect(
        Rect.fromLTWH(
          i * barWidth + 1,
          size.height - height,
          barWidth - 2,
          height,
        ),
        barPaint,
      );
    }

    final samples = analyzer.wave;
    final path = Path();
    final middle = size.height / 2;
    for (var i = 0; i < samples.length; i++) {
      final x = i / (samples.length - 1) * size.width;
      final y = middle - samples[i] * middle;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = wave
        ..style = PaintingStyle.stroke
        ..blendMode = BlendMode.multiply
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_SpectrumPainter old) =>
      old.analyzer != analyzer || old.bars != bars || old.wave != wave;
}

/// Three circles, for the bass, the mids and the treble, each scaled by the
/// level of its band.
class _PulsePainter extends CustomPainter {
  _PulsePainter({
    required this.analyzer,
    required ValueNotifier<int> frames,
    required this.color,
  }) : super(repaint: frames);

  final AudioAnalyzer analyzer;
  final Color color;

  final Float32List _bands = Float32List(3);

  @override
  void paint(Canvas canvas, Size size) {
    // Bass up to 250 Hz, mids up to 2 kHz, treble up to 16 kHz: equal
    // ratios on a log scale.
    analyzer.bands(_bands, minHz: 31.25, maxHz: 16000);
    final paint = Paint()..color = color;
    final largest = math.min(size.height, size.width / 3) / 2;
    for (var i = 0; i < 3; i++) {
      final center = Offset(size.width * (i + 0.5) / 3, size.height / 2);
      canvas.drawCircle(center, largest * (0.2 + 0.8 * _bands[i]), paint);
    }
  }

  @override
  bool shouldRepaint(_PulsePainter old) =>
      old.analyzer != analyzer || old.color != color;
}
