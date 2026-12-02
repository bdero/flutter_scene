import 'dart:async';

import 'package:flutter_scene_3d/src/flutter/flutter_host.dart';

import 'support/engine_root_stub.dart'
    if (dart.library.io) 'support/engine_root_io.dart';

/// Runs before each test file. An app gets the engine's host from Flutter's
/// plugin registrant, which the test harness does not invoke.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  FlutterScene.ensureInitialized();
  enterEngineRoot();
  await testMain();
}
