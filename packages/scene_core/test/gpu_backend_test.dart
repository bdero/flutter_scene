@TestOn('vm')
library;

import 'package:scene_core/gpu_backend.dart';
import 'package:scene_core/host.dart';
import 'package:test/test.dart';

final class _Backend extends GpuBackend {
  @override
  bool isInitialized = false;

  @override
  Future<void> initialize() async => isInitialized = true;

  @override
  final GpuContext context = _Context();

  @override
  final GpuHost host = _Images();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Context extends GpuContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Images extends GpuHost {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Host extends SceneHost {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'a standalone host installs its backend before initialization',
    () async {
      expect(isSceneHostInstalled, isFalse);
      expect(isGpuBackendInstalled, isFalse);
      expect(
        () => gpuContext,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('installGpuBackend'),
          ),
        ),
      );

      installSceneHost(_Host());
      final backend = _Backend();
      installGpuBackend(backend);
      expect(isSceneHostInstalled, isTrue);
      expect(isGpuBackendInstalled, isTrue);
      expect(isGpuBackendInitialized, isFalse);
      await initializeGpuBackend();
      expect(isGpuBackendInitialized, isTrue);
      expect(gpuContext, same(backend.context));
      expect(gpuHost, same(backend.host));
    },
  );
}
