import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/src/gpu/impeller/impeller_backend.dart';
import 'package:stress_scenes/draw_calls.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final backend = createImpellerBackend();
    await backend.initialize();
    final library = await backend.loadShaderLibraryFromBytesAsync(
      await rootBundle.load('assets/instanced.shaderbundle'),
    );
    await benchmarkDrawCalls(backend, library!, path: 'flutter');
    exit(0);
  } catch (error, stack) {
    stderr.writeln('$error\n$stack');
    exit(1);
  }
}
