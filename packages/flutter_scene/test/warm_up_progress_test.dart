import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/light.dart' show lightingFeatureBitSetsOf;
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/shader_features.dart';

import 'support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WarmUpProgress', () {
    test('reports a fraction of what it has found so far', () {
      const progress = WarmUpProgress(prepared: 3, total: 12, done: false);
      expect(progress.fraction, 0.25);
      expect('$progress', 'WarmUpProgress(3 of 12)');
    });

    test('is empty before it finds anything and full once done', () {
      expect(
        const WarmUpProgress(prepared: 0, total: 0, done: false).fraction,
        0,
      );
      expect(
        const WarmUpProgress(prepared: 0, total: 0, done: true).fraction,
        1,
      );
      expect(
        const WarmUpProgress(prepared: 7, total: 7, done: true).fraction,
        1,
      );
    });
  });

  // A scene needs a GPU context on the VM. A browser makes its own lazily.
  final canMakeScene = kIsWeb || gpuAvailable();
  group(
    'Scene.prepare',
    skip: canMakeScene ? null : 'Requires a GPU device.',
    () {
      test('needs views when the scene has not rendered', () {
        final scene = Scene();
        addTearDown(scene.dispose);
        expect(
          () => scene.prepare(Node()),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('Pass views'),
            ),
          ),
        );
      });

      test('rejects a node that is already in a scene', () {
        final scene = Scene();
        addTearDown(scene.dispose);
        final node = Node();
        scene.add(node);
        expect(
          () => scene.prepare(
            node,
            views: [RenderView(camera: PerspectiveCamera())],
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('not in a scene yet'),
            ),
          ),
        );
      });
    },
  );

  group('the lighting variants a warm-up of every tier compiles', () {
    final occlusion = ShaderFeature3D.ambientOcclusion.bit;
    final pointShadows = ShaderFeature3D.pointShadows.bit;

    test('are the lean and full ones for a build with none of its own', () {
      expect(lightingFeatureBitSetsOf(null), [0, leanLightingFeatureBits]);
      expect(lightingFeatureBitSetsOf(const []), [0, leanLightingFeatureBits]);
    });

    test('are the lean one and each of the app\'s own', () {
      expect(lightingFeatureBitSetsOf([occlusion, occlusion]), [0, occlusion]);
      expect(
        lightingFeatureBitSetsOf([occlusion, occlusion | pointShadows, 0]),
        [0, occlusion, occlusion | pointShadows],
      );
    });
  });
}
