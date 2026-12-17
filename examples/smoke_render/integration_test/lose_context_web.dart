import 'dart:js_interop';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:web/web.dart' as web;

extension type _LoseContext._(JSObject _) implements JSObject {
  external void loseContext();
  external void restoreContext();
}

/// Takes the graphics context away and gives it back, or null where the
/// backend does not recover one.
Future<void> Function()? get loseAndRestoreContext {
  // The WebGPU backend hands out no context.
  final context = gpu.nativeGraphicsContext;
  if (context == null) return null;
  return () async {
    Future<void> until(bool lost) async {
      final clock = Stopwatch()..start();
      while (gpu.graphicsContextLost.value != lost) {
        if (clock.elapsed > const Duration(seconds: 20)) {
          throw StateError('graphicsContextLost never became $lost');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    final extension =
        (context as web.WebGL2RenderingContext).getExtension(
              'WEBGL_lose_context',
            )!
            as _LoseContext;
    extension.loseContext();
    await until(true);
    extension.restoreContext();
    await until(false);
  };
}
