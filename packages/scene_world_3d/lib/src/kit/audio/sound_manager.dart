import 'dart:math' as math;
import 'package:scene_world_3d/src/audio/audio_attenuation.dart';
import 'package:scene_world_3d/src/audio/audio_bus.dart';
import 'package:scene_world_3d/src/audio/audio_clip.dart';
import 'package:scene_world_3d/src/audio/audio_engine.dart';
import 'package:scene_world_3d/src/audio/audio_variation.dart';
import 'package:scene_world_3d/src/audio/audio_voice.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// High-level audio utility providing one-shot sound playback with pitch jitter and 3D positioning.
/// {@category Audio}
class SoundManager {
  static final math.Random _rng = math.Random(1337);

  /// Plays an audio clip once with optional pitch jitter, attenuation curve, and 3D positioning.
  static AudioVoice playOneShot(
    AudioEngine engine,
    AudioClip clip, {
    vm.Vector3? position,
    double volume = 1.0,
    double pitchJitter = 0.05,
    AudioAttenuation? attenuation,
    AudioBus? bus,
  }) {
    return engine.playOneShot(
      clip,
      position: position,
      volume: volume,
      pitch: AudioVariation.pitch(_rng, pitchJitter),
      attenuation: attenuation,
      bus: bus,
    );
  }
}
