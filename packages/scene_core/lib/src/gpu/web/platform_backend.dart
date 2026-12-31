import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../api/_gpu.dart';
import '../webgpu/webgpu_backend.dart' show createWebGpuBackend;
import '../webgpu/webgpu_backend.dart'
    deferred as webgpu_library
    show createWebGpuBackend;
import 'webgl/_webgl.dart' show createWebGlBackend;
import 'webgl/_webgl.dart' deferred as webgl_library show createWebGlBackend;

/// The browser backends ship with the engine.
const bool hasBuiltInGpuBackend = true;

/// The web backend this build selected. [useWebGpuBackend] is const, so the
/// one left out is tree-shaken.
GpuBackend createPlatformGpuBackend() =>
    useWebGpuBackend ? createWebGpuBackend() : createWebGlBackend();

/// Picks a backend for this page and readies it: WebGPU when the browser
/// hands out an adapter and the device comes up, WebGL2 otherwise. [install]
/// is given each candidate before it starts, and null when one fails.
///
/// Reached only in a build with [selectWebBackendAtRuntime], where nothing
/// calls [createPlatformGpuBackend], so each backend's code sits in a
/// deferred part and the page fetches the one it runs.
Future<void> selectPlatformGpuBackend(
  void Function(GpuBackend? backend) install,
) async {
  if (await _webGpuAdapterAvailable()) {
    try {
      await webgpu_library.loadLibrary();
      final backend = webgpu_library.createWebGpuBackend();
      install(backend);
      await backend.initialize();
      return;
    } catch (error) {
      // An adapter that cannot give a device, or a blocked script.
      install(null);
      globalContext
          .getProperty<JSObject>('console'.toJS)
          .callMethod<JSAny?>(
            'warn'.toJS,
            'flutter_scene: WebGPU did not start, so this page draws with '
                    'WebGL2. $error'
                .toJS,
          );
    }
  }
  await webgl_library.loadLibrary();
  final backend = webgl_library.createWebGlBackend();
  install(backend);
  await backend.initialize();
}

// Whether the browser has WebGPU and hands out an adapter for it.
Future<bool> _webGpuAdapterAvailable() async {
  try {
    final navigator = globalContext.getProperty<JSObject?>('navigator'.toJS);
    final gpu = navigator?.getProperty<JSObject?>('gpu'.toJS);
    if (gpu == null) return false;
    final adapter = await gpu
        .callMethod<JSPromise<JSAny?>>('requestAdapter'.toJS)
        .toDart;
    return adapter != null;
  } catch (_) {
    return false;
  }
}
