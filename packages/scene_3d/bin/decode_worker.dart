import 'dart:io';

// ignore: implementation_imports
import 'package:scene_3d/src/workers/decode_worker_command.dart';

/// Compiles the decode worker script a web page serves.
///
///     dart run scene_3d:decode_worker --output web/decode_worker.dart.js
Future<void> main(List<String> arguments) async {
  exitCode = await runDecodeWorkerCommand(arguments);
}
