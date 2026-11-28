import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

Scene? _tryScene() {
  try {
    return Scene();
  } catch (_) {
    return null;
  }
}

void main() {
  test('SceneViewController starts detached and tolerates detached calls', () {
    final controller = SceneViewController();
    expect(controller.isAttached, isFalse);
    expect(() => controller.requestFrame(), returnsNormally);
    expect(() => controller.requestFrame(settleFrames: 4), returnsNormally);
  });

  testWidgets('onDemand settles and sleeps until woken by controller', (
    tester,
  ) async {
    final scene = _tryScene();
    if (scene == null) {
      markTestSkipped('No Impeller GPU context');
      return;
    }
    final controller = SceneViewController();
    var ticks = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 200,
          height: 200,
          child: SceneView(
            scene,
            renderMode: SceneRenderMode.onDemand,
            settleFrames: 3,
            controller: controller,
            onTick: (_, _) => ticks++,
          ),
        ),
      ),
    );
    expect(controller.isAttached, isTrue);

    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ticks, 3);

    controller.requestFrame(settleFrames: 2);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ticks, 5);
    scene.dispose();
  });

  testWidgets('SceneScope reflects MediaQuery.disableAnimations', (
    tester,
  ) async {
    final scene = _tryScene();
    if (scene == null) {
      markTestSkipped('No Impeller GPU context');
      return;
    }
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 200,
            height: 200,
            child: SceneView(
              scene,
              autoTick: false,
              reducedMotion: ReducedMotionPolicy.respectPlatform,
            ),
          ),
        ),
      ),
    );
    expect(
      tester.widget<SceneScope>(find.byType(SceneScope)).reducedMotion,
      isTrue,
    );

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 200,
            height: 200,
            child: SceneView(
              scene,
              autoTick: false,
              reducedMotion: ReducedMotionPolicy.ignore,
            ),
          ),
        ),
      ),
    );
    expect(
      tester.widget<SceneScope>(find.byType(SceneScope)).reducedMotion,
      isFalse,
    );
    scene.dispose();
  });
}
