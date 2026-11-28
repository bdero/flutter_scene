import 'package:flutter_scene/fscene.dart';
import 'package:flutter_scene_soloud/src/soloud_audio.dart';

/// Registers the `soloud` audio backend, letting documents whose
/// `audioEngine` component names it realize a [SoloudAudioEngine]. Call once
/// at startup.
///
/// Recognized `config` keys are `maxActiveVoices` (int),
/// `pauseWhenBackgrounded` (bool), `bufferSize`, `renderAheadFrames` and
/// `devicePeriodFrames` (int frames), and `lowLatency` (bool). See
/// [SoloudAudioEngine] for what each one does.
void registerSoloudAudioBackend() {
  registerAudioEngineBackend(
    'soloud',
    (config) => SoloudAudioEngine(
      maxActiveVoices: _int(config['maxActiveVoices']) ?? 32,
      pauseWhenBackgrounded: _bool(config['pauseWhenBackgrounded']) ?? true,
      bufferSize: _int(config['bufferSize']),
      renderAheadFrames: _int(config['renderAheadFrames']),
      devicePeriodFrames: _int(config['devicePeriodFrames']),
      lowLatency: _bool(config['lowLatency']),
    ),
  );
}

int? _int(PropertyValue? value) => switch (value) {
  IntValue(:final value) => value,
  DoubleValue(:final value) => value.round(),
  _ => null,
};

bool? _bool(PropertyValue? value) => switch (value) {
  BoolValue(:final value) => value,
  _ => null,
};
