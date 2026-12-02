/// Audio for flutter_scene, an optional pluggable-backend contract.
///
/// The spatial-audio scene-graph surface, [AudioEngine] (the contract a
/// backend implements), [AudioListener], [AudioSource] / [ClipAudioSource],
/// [AudioBus], [AudioClip], [AudioAnalyzer], and the attenuation model.
/// Attach a backend engine, `SoloudAudioEngine` from
/// `package:flutter_scene_soloud` or `FmodAudioEngine` from
/// `package:flutter_scene_fmod`. Import this only when a build needs audio;
/// the core `package:flutter_scene/scene.dart` does not carry it.
library;

export 'package:flutter_scene_3d/audio.dart';
