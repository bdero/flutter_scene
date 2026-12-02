/// The `impellerc` a build with no Flutter SDK downloads when it asks to.
///
/// A Flutter build always takes the compiler from its own SDK, since a bundle
/// Flutter GPU loads has to come from the running engine's `impellerc`. A
/// plain Dart app draws through the web backends, which read the bundle's
/// OpenGL ES and WGSL entries and accept any recent compiler's output.
///
/// VM only. It uses `dart:io`.
library;

import 'package:flutter_gpu_shaders/environment.dart';

/// The engine revision the pinned `impellerc` is built from, the one Flutter
/// 3.50.1 ships.
// TODO(pinned-impellerc): move the pin to the first stable whose bundles
// reflect storage buffers (3.51 and newer). Until then a build with this
// compiler ships the compute bundle with no WGSL sidecar, so compute is off on
// WebGPU.
const String kPinnedEngineRevision = '4d35714800b9266b6693a58e1225ecd7e9e45ed7';

/// The sha256 of each host's `artifacts.zip` at [kPinnedEngineRevision], keyed
/// by the engine's host name. A host with no entry refuses the download.
const Map<String, String> kPinnedImpellercSha256 = {
  'darwin-arm64':
      '0890ca45210e7b43ab430ed4529952119583bdfa8418507abb847699661f4676',
  'darwin-x64':
      'eb29e4af2ad1c2514abf3c1cbe07f9225bb0c6d85867dcce8bd92a6f9d7ecf35',
  'linux-arm64':
      '582b16eea225eca160b5ae0eca6867c719e8ae388e098f3addb5863c82beac8d',
  'linux-x64':
      '572f5ac049fb8adb21a442329eeaa866328971792f28c20302fa8a99bea583d8',
  'windows-arm64':
      'e2222dc2f6d5767b3fcf34a759220bfd08838450b5bf57fa6aabaa819d0d91af',
  'windows-x64':
      '114ee9563f7faa96bd352ae9cc94f3ce8dc6c0a1e56bdae38653cfd26e91f8e0',
};

/// Lets this process download the pinned `impellerc` when it finds no Flutter
/// SDK. Off unless a build asks, since it fetches and runs a binary.
void allowPinnedImpellercDownload() {
  pinnedImpellerc = const PinnedImpellerc(
    engineRevision: kPinnedEngineRevision,
    archiveSha256: kPinnedImpellercSha256,
  );
}
