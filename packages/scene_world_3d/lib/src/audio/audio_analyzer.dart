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
/// final level = analyzer.rms;    // 0 to 1, how loud it sounds
/// final peak = analyzer.peak;    // 0 to 1, the largest sample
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
/// The levels rise at once and fall over a 100 ms [release] by default, so
/// they jump with a beat and sink back instead of flickering, with no code
/// per frame. An [attack] slows the rise too, and a zero [release] reads the
/// raw windows:
///
/// ```dart
/// final analyzer = bus.createAnalyzer(
///   release: const Duration(milliseconds: 300), // a slower fall
/// );
/// ```
///
/// The analysis itself runs in the audio engine, one window at a time, so
/// create an analyzer when something shows it and [dispose] it after.
/// {@category Audio}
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
  double _rms = 0;
  Duration _attack = Duration.zero;
  Duration _release = const Duration(milliseconds: 100);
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
  /// centered at [frequencyOf] `k`. Smoothed over time with an [attack] or a
  /// [release]. Empty when the analyzer was created without the spectrum.
  Float32List get fft {
    _expire();
    return _fft;
  }

  /// The largest absolute sample of [wave], from `0` to `1`: how close the
  /// sound comes to clipping. Smoothed over time with an [attack] or a
  /// [release].
  double get peak {
    _expire();
    return _peak;
  }

  /// The root mean square of [wave], from `0` to `1`: the level of the
  /// window as a whole, which follows how loud it sounds better than [peak].
  /// A sine wave reads about 0.7 of its peak. Smoothed over time with an
  /// [attack] or a [release].
  double get rms {
    _expire();
    return _rms;
  }

  /// How long [peak], [rms] and the [fft] bins (and so [bands]) take to
  /// rise toward a louder window: a value covers about two thirds of the
  /// way in this time, and nearly all of it in three times as long.
  /// [Duration.zero], the default, follows a rise at once.
  ///
  /// The smoothing runs when a window arrives, on the time since the one
  /// before, so it looks the same at any frame rate. The [fft] bins are
  /// smoothed on their 0 to 1 scale, so a backend leaves its own native
  /// smoothing off. [wave] is never
  /// smoothed, and silence from a paused bus still reads at once. Throws
  /// [ArgumentError] when negative.
  Duration get attack => _attack;
  set attack(Duration value) {
    if (value.isNegative) {
      throw ArgumentError.value(value, 'attack', 'Must not be negative.');
    }
    _attack = value;
  }

  /// How long [peak], [rms] and the [fft] bins take to fall toward a quieter
  /// window, as for [attack]. The default, 100 ms, gives bars and meters
  /// that jump with a beat and sink back. [Duration.zero] follows a fall at
  /// once. Throws [ArgumentError] when negative.
  Duration get release => _release;
  set release(Duration value) {
    if (value.isNegative) {
      throw ArgumentError.value(value, 'release', 'Must not be negative.');
    }
    _release = value;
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
  ///
  /// [elapsed] is the time of audio since the window before, for a backend
  /// that knows it; the [attack] and the [release] run on it. Without it
  /// the analyzer takes the time since the last call.
  @protected
  void publish(Float32List wave, [Float32List? fft, Duration? elapsed]) {
    if (_disposed) return;
    // Data that went stale unread is silence, which the smoothing starts
    // from.
    _expire();
    var peak = 0.0;
    var squares = 0.0;
    for (final sample in wave) {
      final magnitude = sample.abs();
      if (magnitude > peak) peak = magnitude;
      squares += sample * sample;
    }
    peak = math.min(peak, 1.0);
    var rms = wave.isEmpty
        ? 0.0
        : math.min(math.sqrt(squares / wave.length), 1.0);
    var spectrum = hasFft ? (fft ?? _silentFft) : _silentFft;

    if (_attack > Duration.zero || _release > Duration.zero) {
      // After silence nothing says how long ago the sound began: count the
      // window itself.
      final seconds = elapsed != null
          ? elapsed.inMicroseconds / Duration.microsecondsPerSecond
          : _silent
          ? windowSize / sampleRate
          : _sincePublish.elapsedMicroseconds / Duration.microsecondsPerSecond;
      final rise = _share(_attack, seconds);
      final fall = _share(_release, seconds);
      peak = _peak + (peak - _peak) * (peak > _peak ? rise : fall);
      rms = _rms + (rms - _rms) * (rms > _rms ? rise : fall);
      final before = _fft;
      if (spectrum.isNotEmpty && before.length == spectrum.length) {
        // A new list, as [fft] is never changed in place.
        final smoothed = Float32List(spectrum.length);
        for (var k = 0; k < smoothed.length; k++) {
          final from = before[k];
          final to = spectrum[k];
          smoothed[k] = from + (to - from) * (to > from ? rise : fall);
        }
        spectrum = smoothed;
      }
    }

    _wave = wave;
    _fft = spectrum;
    _peak = peak;
    _rms = rms;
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
    _rms = 0;
    _silent = true;
    _revision++;
  }

  /// Backend hook ending the analysis. Called once, by [dispose].
  @protected
  void onDispose() {}

  // The share of the way to a new value covered in [seconds] with the time
  // constant [time]: all of it without one.
  static double _share(Duration time, double seconds) => time > Duration.zero
      ? 1 -
            math.exp(
              -seconds * Duration.microsecondsPerSecond / time.inMicroseconds,
            )
      : 1;

  void _expire() {
    if (!_silent && _sincePublish.elapsed > _staleAfter) publishSilence();
  }
}
