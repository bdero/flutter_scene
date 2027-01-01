import 'dart:io';

import 'package:scene3d/scene.dart';
import 'package:scene_native/scene_native.dart';
import 'package:stress_scenes/parity_scenes.dart';

/// Renders the shared parity scenes through the native backend and writes
/// each as raw premultiplied RGBA8 under the directory given as the first
/// argument.
///
/// Build the engine's assets first, from this package's directory:
///
///     dart run scene3d:build --target macos --output build/scene_assets
///     dart run tool/parity_capture.dart build/parity/native
Future<void> main(List<String> arguments) async {
  final out = Directory(
    arguments.isEmpty ? 'build/parity/native' : arguments[0],
  )..createSync(recursive: true);
  installNativeHost(assets: 'build/scene_assets');
  await Scene.preload(effects: false, shaderVariants: false);
  await captureParityScenes((name, frame) async {
    File('${out.path}/$name.rgba').writeAsBytesSync(frame.rgba);
    stdout.writeln('$name ${frame.width}x${frame.height}');
  });
  exit(0);
}
