import 'dart:io';

import 'package:scene_3d/src/dev_client/cli.dart';

/// Observes and drives a running flutter_scene app in a debug build. Run
/// `dart run flutter_scene:dev --help` for the commands.
Future<void> main(List<String> args) async {
  final code = await runDev(args);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
