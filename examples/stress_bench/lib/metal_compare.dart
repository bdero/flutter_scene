import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:stress_scenes/offscreen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterScene.ensureInitialized();
  try {
    await runOffscreenBenchmark('flutter_gpu');
    exit(0);
  } catch (error, stack) {
    stderr.writeln('$error\n$stack');
    exit(1);
  }
}
