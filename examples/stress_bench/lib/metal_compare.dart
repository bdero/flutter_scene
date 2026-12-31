import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:stress_scenes/offscreen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterScene.ensureInitialized();
  try {
    final capture = Platform.environment['SCENE_BENCH_CAPTURE'];
    await runOffscreenBenchmark(
      'flutter_gpu',
      terrain: Platform.environment['SCENE_TERRAIN'] == '1',
      capture: capture == null
          ? null
          : (name, texture) async {
              final bytes = await gpu.readTextureAsync(texture);
              await File('$capture/$name.rgba').writeAsBytes(bytes);
            },
      city: Platform.environment['SCENE_INSTANCED_CITY'] == '1'
          ? const [CityCulling.cpu]
          : const [],
    );
    exit(0);
  } catch (error, stack) {
    stderr.writeln('$error\n$stack');
    exit(1);
  }
}
