import '../api/_gpu.dart';
import '../webgpu/webgpu_backend.dart' show createWebGpuBackend;
import 'webgl/_webgl.dart' show createWebGlBackend;

/// The browser backends ship with the engine.
const bool hasBuiltInGpuBackend = true;

/// The web backend this build selected. [useWebGpuBackend] is const, so the
/// one left out is tree-shaken.
GpuBackend createPlatformGpuBackend() =>
    useWebGpuBackend ? createWebGpuBackend() : createWebGlBackend();
