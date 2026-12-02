import '_gpu.dart';

/// The backend for a platform with neither `dart:io` nor `dart:js_interop`.
/// The analyzer resolves to this file.
GpuBackend createPlatformGpuBackend() => throw UnsupportedError(
  'flutter_scene has no GPU backend for this platform.',
);
