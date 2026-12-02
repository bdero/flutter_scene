import 'dart:async';

import 'package:flutter_scene/src/flutter/flutter_host.dart';

/// Runs before each test file. An app gets the engine's host from Flutter's
/// plugin registrant, which the test harness does not invoke.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  FlutterScene.ensureInitialized();
  await testMain();
}
