import '../../base/host.dart'
    show isSceneHostInstalled, sceneNotInitializedMessage;
import '_gpu.dart';

/// Whether this platform's backends ship with the engine. False here, where
/// the host installs one.
const bool hasBuiltInGpuBackend = false;

/// Reached when the engine needs a GPU backend and the host installed none.
GpuBackend createPlatformGpuBackend() => throw StateError(
  isSceneHostInstalled
      ? 'The scene host did not provide a GPU backend.'
      : sceneNotInitializedMessage,
);
