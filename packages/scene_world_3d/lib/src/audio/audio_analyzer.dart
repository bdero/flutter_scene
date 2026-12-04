import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';

/// The sound leaving an `AudioBus`, as a waveform and a spectrum, read once
/// per frame: visuals that follow the sound, such as bars, a pulsing light
/// or a level meter. Create one with `AudioBus.createAnalyzer`.
///
/// ```dart
/// final analyzer = engine.masterBus.createAnalyzer(windowSize: 512);
///
/// // In update(), every frame:
/// final level = analyzer.peak;   // 0 to 1
/// final bass = analyzer.fft[2];  // 0 to 1
/// analyzer.bands(levels);        // fills a list, log-spaced bands
///
/// analyzer.dispose();            // stops the analysis
/// ```
///
/// The data is what leaves the bus, after its effects and its volume, in
/// time with what is heard, as far as the backend can tell. It is silence
/// while the bus is paused or nothing plays through it. A backend without
/// analysis gives silence too.
///
/// Reading costs nothing: the data is the latest window the backend
/// analyzed. [wave] and [fft] are replaced when a new window arrives, never
/// changed in place, so a reference stays good for the frame. [revision]
/// goes up with each new window, so a frame can tell whether the data
/// changed since the one it last drew.
///
/// The analysis itself runs in the audio engine, one window at a time, so
/// create an analyzer when something shows it and [dispose] it after.
/// {@category Audio}
// TODO(audio): add optional smoothing over time (attack and release, as
// visuals usually want) and an RMS level beside [peak]. Until then apps
// smooth the values themselves.
class AudioAnalyzer {
  /// Creates an analyzer of [windowSize] samples of audio at [sampleRate]
  /// Hz, silent until the backend [publish]es data. With [fft] false only
  /// the waveform is analyzed, and [fft] reads empty.
  ///
  /// Backends create one in `AudioBus.onCreateAnalyzer`; apps call
  /// `AudioBus.createAnalyzer`.
  AudioAnalyzer({
    required this.windowSize,
    required this.sampleRate,
    bool fft = true,
  }) : hasFft = fft,
       _silentWave = Float32List(windowSize),
       _silentFft = Float32List(fft ? windowSize ~/ 2 : 0) {
    _wave = _silentWave;
    _fft = _silentFft;
  }

  /// The number of samples in a window. The spectrum has half as many bins.
  final int windowSize;

  /// The rate, in Hz, of the analyzed audio, which sets the frequency of
  /// each [fft] bin (see [frequencyOf]).
  final double sampleRate;

  /// Whether the spectrum is analyzed. Without it [fft] is empty and
  /// [bands] fills zeros.
  final bool hasFft;

  final Float32List _silentWave;
  final Float32List _silentFft;
  late Float32List _wave;
  late Float32List _fft;
  double _peak = 0;
  int _revision = 0;
  bool _silent = true;
  bool _disposed = false;
  final Stopwatch _sincePublish = Stopwatch();

  // How long the last window is kept when no new one comes, before the
  // analyzer reads silence: the bus, or the output device, stopped.
  static const Duration _staleAfter = Duration(milliseconds: 200);

  /// The latest window of the sound, [windowSize] samples from `-1` to `1`,
  /// the channels mixed to one.
  Float32List get wave {
    _expire();
    return _wave;
  }

  /// The magnitudes of the latest window, `windowSize / 2` bins on a
  /// decibel scale, `0` at -100 dB and `1` at -30 dB or louder: bin `k` is
  /// centered at [frequencyOf] `k`. Empty when the analyzer was created
  /// without the spectrum.
  Float32List get fft {
    _expire();
    return _fft;
  }

  /// The largest absolute sample of [wave], from `0` to `1`.
  double get peak {
    _expire();
    return _peak;
  }

  /// A counter that goes up each time the data changes: a new window, or
  /// the data turning to silence.
  int get revision {
    _expire();
    return _revision;
  }

  /// The frequency, in Hz, at the center of [fft] bin [bin].
  double frequencyOf(int bin) => bin * sampleRate / windowSize;

  /// Fills [out] with the level of `out.length` bands of the spectrum,
  /// spaced evenly on a log scale from [minHz] to [maxHz] (capped at half
  /// the [sampleRate]), so the low notes get as many bands as the high
  /// ones. Each level is the mean of the [fft] bins in its band, from `0`
  /// to `1`; a band narrower than a bin reads the bin it falls in. Bin `0`,
  /// the constant offset of the signal, is left out.
  ///
  /// Three bands from 40 Hz to 8 kHz make a bass, mid and treble for an
  /// object that pulses with the music. Fills zeros without the spectrum.
  void bands(Float32List out, {double minHz = 40, double maxHz = 16000}) {
    if (!(minHz > 0) || !(maxHz > minHz)) {
      throw ArgumentError(
        'minHz ($minHz) must be positive and below maxHz '
        '($maxHz).',
      );
    }
    final fft = this.fft;
    if (fft.length < 2 || out.isEmpty) {
      out.fillRange(0, out.length, 0);
      return;
    }
    final top = math.min(maxHz, sampleRate / 2);
    final bottom = math.min(minHz, top);
    final ratio = top / bottom;
    final binHz = sampleRate / windowSize;
    for (var i = 0; i < out.length; i++) {
      final lo = bottom * math.pow(ratio, i / out.length);
      final hi = bottom * math.pow(ratio, (i + 1) / out.length);
      var first = (lo / binHz).round().clamp(1, fft.length - 1);
      var end = (hi / binHz).round().clamp(1, fft.length);
      if (end <= first) {
        first = ((lo + hi) / 2 / binHz).round().clamp(1, fft.length - 1);
        end = first + 1;
      }
      var sum = 0.0;
      for (var k = first; k < end; k++) {
        sum += fft[k];
      }
      out[i] = sum / (end - first);
    }
  }

  /// Whether [dispose] was called.
  bool get isDisposed => _disposed;

  /// Stops the analysis. The analyzer then reads silence. Calling it again
  /// does nothing.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    publishSilence();
    onDispose();
  }

  /// Hands the analyzer a new window: [wave] of [windowSize] samples and,
  /// when [hasFft], [fft] of `windowSize / 2` magnitudes. The analyzer keeps
  /// the lists, so pass new ones each time. Ignored once disposed.
  @protected
  void publish(Float32List wave, [Float32List? fft]) {
    if (_disposed) return;
    _wave = wave;
    _fft = hasFft ? (fft ?? _silentFft) : _silentFft;
    var peak = 0.0;
    for (final sample in wave) {
      final magnitude = sample.abs();
      if (magnitude > peak) peak = magnitude;
    }
    _peak = math.min(peak, 1.0);
    _silent = false;
    _revision++;
    _sincePublish
      ..reset()
      ..start();
  }

  /// Turns the data to silence at once, as when the bus is paused, instead
  /// of about 200 ms after the last window.
  @protected
  void publishSilence() {
    _sincePublish.stop();
    if (_silent) return;
    _wave = _silentWave;
    _fft = _silentFft;
    _peak = 0;
    _silent = true;
    _revision++;
  }

  /// Backend hook ending the analysis. Called once, by [dispose].
  @protected
  void onDispose() {}

  void _expire() {
    if (!_silent && _sincePublish.elapsed > _staleAfter) publishSilence();
  }
}
