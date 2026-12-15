@TestOn('vm')
library;

import 'dart:isolate';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_core/src/flutter/flutter_host_base.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/base/host.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

void main() {
  test(
    'an unregistered isolate explains how to initialize Flutter Scene',
    () async {
      final missingInitialization = throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          allOf(
            contains('Flutter Scene was not initialized'),
            contains('before main()'),
            contains('FlutterScene.ensureInitialized()'),
          ),
        ),
      );

      await expectLater(Isolate.run(() => sceneHost), missingInitialization);
      await expectLater(
        Isolate.run(Scene.initializeStaticResources),
        missingInitialization,
      );
    },
  );

  test(
    'explicit initialization supplies both the host and GPU backend',
    () async {
      final ready = await Isolate.run(() {
        FlutterScene.ensureInitialized();
        return isSceneHostInstalled && gpu.isGpuBackendInstalled;
      });
      expect(ready, isTrue);
    },
  );

  test('a host without a backend reports the missing backend', () async {
    await expectLater(
      Isolate.run(() {
        installSceneHost(const FlutterSceneHost());
        return gpu.initializeGpuBackend();
      }),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('host did not provide a GPU backend'),
        ),
      ),
    );
  });
}
