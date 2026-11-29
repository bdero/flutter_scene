/// SoLoud audio backend for flutter_scene.
///
/// Attach a [SoloudAudioEngine] to the scene root; `ClipAudioSource`,
/// `AudioListener`, and the rest of the flutter_scene audio contract
/// then play through SoLoud.
///
/// [SoloudAudioEngine.system] reaches the SoLoud engine directly. For more of
/// flutter_soloud than the types re-exported here, depend on it and import it
/// with a prefix, since its `AudioSource` clashes with the contract's.
library;

export 'package:flutter_soloud/flutter_soloud.dart'
    show Bus, SoLoud, SoundHandle;

export 'src/soloud_audio.dart'
    show SoloudAudioBus, SoloudAudioClip, SoloudAudioEngine, SoloudAudioVoice;
export 'src/soloud_backend.dart' show registerSoloudAudioBackend;
