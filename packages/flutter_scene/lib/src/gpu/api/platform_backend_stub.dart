import '_gpu.dart';

/// Whether this platform's backends ship with the engine. False here, where
/// the host installs one.
const bool hasBuiltInGpuBackend = false;

/// Reached when the engine needs a GPU backend and the host installed none.
GpuBackend createPlatformGpuBackend() => throw StateError(
  'No GPU backend is installed for flutter_scene. A Flutter app installs one '
  'at startup. Call FlutterScene.ensureInitialized() first where that has not '
  'run, such as a background isolate.',
);
