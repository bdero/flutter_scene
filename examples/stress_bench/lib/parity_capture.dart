import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:stress_scenes/parity_scenes.dart';

/// Renders the shared parity scenes through Flutter GPU and writes each as
/// raw premultiplied RGBA8, for comparing against another backend's frames.
///
/// The app is sandboxed on macOS, so the frames go under its temporary
/// directory, which it prints.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterScene.ensureInitialized();
  try {
    final out = Directory('${Directory.systemTemp.path}/scene_parity');
    if (out.existsSync()) out.deleteSync(recursive: true);
    out.createSync(recursive: true);
    stdout.writeln('PARITY_OUT ${out.path}');
    await Scene.preload(effects: false, shaderVariants: false);
    await captureParityScenes((name, frame) async {
      File('${out.path}/$name.rgba').writeAsBytesSync(frame.rgba);
      stdout.writeln('$name ${frame.width}x${frame.height}');
    });
    stdout.writeln('PARITY_DONE');
    exit(0);
  } catch (error, stack) {
    stderr.writeln('PARITY_FAILED $error\n$stack');
    exit(1);
  }
}
