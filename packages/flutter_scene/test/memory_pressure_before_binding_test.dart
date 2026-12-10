// The web runner shares one binding across every test file.
@TestOn('vm')
library;

import 'package:flutter_scene_core/src/flutter/flutter_host_base.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_world_3d/src/memory_pressure.dart';

/// Runs before any binding exists, like an app building a `Scene` before
/// `runApp`.
void main() {
  test('the Flutter host registers only once a binding exists', () {
    const host = FlutterSceneHost();
    expect(host.addMemoryPressureListener(() {}), isFalse);
  });

  test('registering before a binding retries once one exists', () {
    expect(listenForMemoryPressure, returnsNormally);
    expect(isListeningForMemoryPressure, isFalse);

    TestWidgetsFlutterBinding.ensureInitialized();
    listenForMemoryPressure();
    expect(isListeningForMemoryPressure, isTrue);
  });
}
