import 'dart:math' as math;

import 'package:scene_3d/src/audio/audio_clip.dart';

/// Several recordings of one sound, handed out in a shuffled order that never
/// gives the same one twice running.
///
/// Every take comes up once before any comes back, so a few footsteps last a
/// long walk.
///
/// ```dart
/// final steps = AudioTakes([
///   for (var i = 1; i <= 6; i++) await engine.loadClip('assets/step_$i.ogg'),
/// ]);
///
/// // At each step.
/// SoundManager.playOneShot(engine, steps.next());
/// ```
/// {@category Audio}
final class AudioTakes {
  /// Takes of one sound. [random] sets the order, for one that repeats.
  ///
  /// Throws [ArgumentError] when [clips] is empty.
  AudioTakes(Iterable<AudioClip> clips, {math.Random? random})
    : clips = List.unmodifiable(clips),
      _random = random ?? math.Random() {
    if (this.clips.isEmpty) {
      throw ArgumentError.value(clips, 'clips', 'Must not be empty.');
    }
  }

  /// The recordings, in the order they were given. They stay the app's to
  /// dispose.
  final List<AudioClip> clips;

  final math.Random _random;
  final List<AudioClip> _left = [];
  AudioClip? _last;

  /// The take to play now. A single take is the only one that repeats.
  AudioClip next() {
    if (_left.isEmpty) {
      _left
        ..addAll(clips)
        ..shuffle(_random);
      // The end of the list goes out first.
      if (_left.last == _last) {
        _left.insert(0, _left.removeLast());
      }
    }
    return _last = _left.removeLast();
  }
}
