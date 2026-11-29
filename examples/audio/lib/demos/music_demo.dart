import 'package:flutter_scene/audio.dart';
import 'package:material_ui/material_ui.dart';

import '../audio_stack.dart';
import '../widgets.dart';

// Bach, Goldberg Variations, Aria. Musopen recording, CC0 1.0, hosted on
// Wikimedia Commons. Downloaded when the demo first plays; not bundled.
const _musicUrl =
    'https://upload.wikimedia.org/wikipedia/commons/a/af/'
    'Bach%2C_Goldberg_Variations%2C_Aria_%28Musopen_version%29.ogg';
const _musicCredit = 'Bach, Goldberg Aria. Musopen recording (CC0)';

/// Background music: a downloaded track, streamed or held in memory, with
/// a fade in and out, a seek bar and a loop region.
class MusicDemo extends StatefulWidget {
  /// Creates the demo on [stack].
  const MusicDemo({required this.stack, super.key});

  /// The scene and audio engine.
  final AudioStack stack;

  @override
  State<MusicDemo> createState() => _MusicDemoState();
}

class _MusicDemoState extends State<MusicDemo> {
  AudioEngine get _engine => widget.stack.engine;

  late final AudioBus _bus =
      _engine.findBus('music') ?? _engine.createBus('music');

  AudioClip? _clip;
  AudioVoice? _voice;
  bool _loading = false;
  Object? _error;

  bool _streaming = true;
  bool _loopRegion = false;
  double _fadeSeconds = 2;

  // The part the loop region repeats.
  static const _regionStart = Duration(seconds: 10);
  static const _regionEnd = Duration(seconds: 20);

  Duration get _fade => Duration(milliseconds: (_fadeSeconds * 1000).round());

  bool get _playing => _voice?.isPlaying ?? false;

  @override
  void dispose() {
    _voice?.stop();
    _clip?.dispose();
    super.dispose();
  }

  // Downloads the track, streamed from a temporary file or decoded in
  // memory, and keeps it until the mode changes.
  Future<AudioClip?> _load() async {
    if (_clip case final clip?) return clip;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final clip = await _engine.loadClipFromUrl(
        _musicUrl,
        streaming: _streaming,
      );
      if (!mounted) {
        clip.dispose();
        return null;
      }
      setState(() => _clip = clip);
      return clip;
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
      return null;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _play() async {
    final clip = await _load();
    if (clip == null || !mounted) return;
    _voice?.stop();
    final voice = _engine.playMusic(
      clip,
      bus: _bus,
      volume: 0.8,
      fadeIn: _fade,
      loopStart: _loopRegion ? _regionStart : Duration.zero,
      loopEnd: _loopRegion ? _regionEnd : null,
    );
    setState(() => _voice = voice);
  }

  // The voice ends by itself when the fade does.
  void _stop() => setState(() => _voice?.fadeOut(_fade));

  void _setStreaming(bool on) {
    _voice?.stop();
    _clip?.dispose();
    setState(() {
      _voice = null;
      _clip = null;
      _streaming = on;
    });
  }

  void _setLoopRegion(bool on) {
    setState(() => _loopRegion = on);
    _voice?.setLoopRegion(
      start: on ? _regionStart : Duration.zero,
      end: on ? _regionEnd : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final clip = _clip;
    return DemoLayout(
      hint: 'Play the track, then seek, fade and loop it.',
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: 16,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Play'),
                    onPressed: _loading ? null : _play,
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop'),
                    onPressed: _playing ? _stop : null,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading) const LinearProgressIndicator(),
              if (_error case final error?) Text('Could not load: $error'),
              if (clip != null)
                // Follows the playback, frame by frame.
                ValueListenableBuilder(
                  valueListenable: widget.stack.frames,
                  builder: (context, _, _) => _SeekBar(
                    position: _voice?.position ?? Duration.zero,
                    duration: clip.duration ?? Duration.zero,
                    onSeek: _playing ? _voice!.seek : null,
                  ),
                ),
              const SizedBox(height: 16),
              const Text(_musicCredit),
            ],
          ),
        ),
      ),
      settings: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Streamed'),
          subtitle: Text(
            clip == null
                ? 'Decoded while it plays, from a temporary file'
                : clip.isStreaming
                ? 'This clip is decoded while it plays'
                : 'This clip is held decoded in memory',
          ),
          value: _streaming,
          onChanged: _loading ? null : _setStreaming,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Loop region'),
          subtitle: const Text('Repeats from 0:10 to 0:20'),
          value: _loopRegion,
          onChanged: _setLoopRegion,
        ),
        LabeledSlider(
          label: 'Fade in and out',
          unit: 's',
          value: _fadeSeconds,
          min: 0,
          max: 5,
          onChanged: (seconds) => setState(() => _fadeSeconds = seconds),
        ),
        LabeledSlider(
          label: 'Music bus',
          fractionDigits: 2,
          value: _bus.volume,
          min: 0,
          max: 1,
          onChanged: (volume) => setState(() => _bus.volume = volume),
        ),
        FilledButton.tonal(
          // Ducks the music for two seconds, as under a line of dialogue.
          onPressed: () {
            const dip = Duration(milliseconds: 300);
            final volume = _bus.volume;
            _bus.fadeVolume(volume * 0.2, dip);
            Future<void>.delayed(const Duration(seconds: 2), () {
              if (mounted) _bus.fadeVolume(volume, dip);
            });
          },
          child: const Text('Duck for 2 s'),
        ),
      ],
    );
  }
}

/// The position in the track, which can be dragged to seek.
class _SeekBar extends StatelessWidget {
  const _SeekBar({
    required this.position,
    required this.duration,
    required this.onSeek,
  });

  final Duration position;
  final Duration duration;
  final ValueChanged<Duration>? onSeek;

  static String _clock(Duration time) {
    final seconds = time.inSeconds % 60;
    return '${time.inMinutes}:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final total = duration.inMilliseconds.toDouble();
    final onSeek = this.onSeek;
    return Row(
      children: [
        Text(_clock(position)),
        Expanded(
          child: Slider(
            value: position.inMilliseconds.toDouble().clamp(0, total),
            max: total,
            onChanged: onSeek == null || total == 0
                ? null
                : (value) => onSeek(Duration(milliseconds: value.round())),
          ),
        ),
        Text(_clock(duration)),
      ],
    );
  }
}
