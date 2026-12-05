import 'package:scene_world_3d/scene.dart';
import 'package:scene_world_3d/src/render/taa_pass.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  test(
    'strand anchor poses belong to the preceding frame of their own view',
    () {
      final left = TaaHistoryState();
      final right = TaaHistoryState();
      final anchor = Node();
      final model = Matrix4.translationValues(2, 0, 0);
      final frame = left.createStrandFrame();
      frame.currentModels[anchor] = model;
      left.finishResolve(frame);
      expect(left.createStrandFrame().previousModels[anchor], model);
      expect(right.createStrandFrame().previousModels, isEmpty);

      left.finishResolve(left.createStrandFrame());
      expect(left.createStrandFrame().previousModels, isEmpty);
    },
  );

  test('a wet pose advances only its view history and clears on reset', () {
    final left = TaaHistoryState(), right = TaaHistoryState();
    final pass = Object();
    final frame = left.createStrandFrame();
    frame.currentWetness[pass] = .7;
    left.finishResolve(frame);
    expect(left.createStrandFrame().previousWetness[pass], .7);
    expect(right.createStrandFrame().previousWetness, isEmpty);
    left.reset();
    expect(left.createStrandFrame().previousWetness, isEmpty);
  });

  test('a temporal reset clears prior strand transforms and jitter phase', () {
    final history = TaaHistoryState();
    final frame = history.createStrandFrame();
    frame.currentModels[Node()] = Matrix4.identity();
    history.finishResolve(frame);
    history.previousViewTransform = Matrix4.identity();
    history.previousJitterNdc = Vector2(.01, .02);
    history.frameIndex = 8;

    history.reset();

    expect(history.hasHistory, isFalse);
    expect(history.hasStrandHistory, isFalse);
    expect(history.frameIndex, 0);
    expect(history.previousJitterNdc, Vector2.zero());
    expect(history.createStrandFrame().previousViewProjection, isNull);
    expect(history.createStrandFrame().previousModels, isEmpty);
  });
}
