/// SoLoud audio backend for flutter_scene.
///
/// Attach a [SoloudAudioEngine] to the scene root; `ClipAudioSource`,
/// `AudioListener`, and the rest of the flutter_scene audio contract
/// then play through SoLoud.
///
/// This library also exports the whole flutter_soloud API, for use with
/// [SoloudAudioEngine.system]. flutter_soloud's `AudioSource` is left out,
/// since the contract has its own `AudioSource`; import
/// `package:flutter_soloud/flutter_soloud.dart` with a prefix to name it.
library;

export 'package:flutter_soloud/flutter_soloud.dart' hide AudioSource;

export 'src/soloud_audio.dart'
    show SoloudAudioBus, SoloudAudioClip, SoloudAudioEngine, SoloudAudioVoice;
export 'src/soloud_backend.dart' show registerSoloudAudioBackend;
