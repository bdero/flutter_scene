import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import '../dev/dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  test('framesPerSecond needs a few frames', () {
    final stats = RenderStats();
    expect(stats.framesPerSecond, isNull);
    for (var i = 0; i < 5; i++) {
      stats.debugRecordFrame(i * 20000);
    }
    expect(stats.framesPerSecond, isNull);
    stats.debugRecordFrame(100000);
    expect(stats.framesPerSecond, closeTo(50, 1e-9));
  });

  test('framesPerSecond leaves pauses out', () {
    final stats = RenderStats();
    for (var i = 0; i < 10; i++) {
      stats.debugRecordFrame(i * 10000);
    }
    for (var i = 0; i < 10; i++) {
      stats.debugRecordFrame(5000000 + i * 10000);
    }
    expect(stats.framesPerSecond, closeTo(100, 1e-9));
    expect(stats.framePeriods(), List.filled(18, 10000));
  });

  test('a frame that held its image is not a drawn frame', () {
    final stats = RenderStats();
    for (var i = 0; i < 20; i++) {
      stats.debugRecordFrame(i * 10000, drewScene: i.isEven);
    }
    expect(stats.framesPerSecond, closeTo(50, 1e-9));
  });

  test('framesPerSecond covers the last second, whatever the history', () {
    final stats = RenderStats(historyLength: 0);
    var at = 0;
    for (var i = 0; i < 20; i++) {
      stats.debugRecordFrame(at += 40000);
    }
    for (var i = 0; i < 50; i++) {
      stats.debugRecordFrame(at += 10000);
    }
    // Half a second at 100, and 13 frames of 40 ms to fill the rest.
    expect(stats.framesPerSecond, closeTo(63 / 1.02, 1e-9));
    for (var i = 0; i < 50; i++) {
      stats.debugRecordFrame(at += 10000);
    }
    expect(stats.framesPerSecond, closeTo(100, 1e-9));
  });

  // Feeds [count] frames cycling through [milliseconds] apart.
  RenderStats cadence(List<double> milliseconds, int count) {
    final stats = RenderStats();
    var at = 0.0;
    for (var i = 0; i < count; i++) {
      stats.debugRecordFrame(at.round());
      at += milliseconds[i % milliseconds.length] * 1000;
    }
    return stats;
  }

  for (final (milliseconds, rate) in [
    ([1000 / 60], 60.0),
    ([250.0], 4.0),
    ([700.0], 1 / 0.7),
    ([450.0, 550.0], 2.0),
  ]) {
    test('frames of $milliseconds ms read $rate', () {
      final stats = cadence(milliseconds, 200);
      expect(stats.framesPerSecond, closeTo(rate, rate * 0.05));
    });
  }

  test('held frames do not crowd out a slow rate', () {
    final stats = RenderStats();
    for (var i = 0; i < 600; i++) {
      stats.debugRecordFrame(i * 16667, drewScene: i % 42 == 0);
    }
    expect(stats.framesPerSecond, closeTo(1 / 0.7, 0.01));
  });

  test('one long gap does not move the rate', () {
    final stats = RenderStats();
    var at = 0;
    for (var i = 0; i < 200; i++) {
      stats.debugRecordFrame(at += i == 170 ? 2000000 : 16667);
      if (i > 10) expect(stats.framesPerSecond, closeTo(60, 0.1));
    }
  });

  group('starts over', () {
    late Scene scene;
    var at = 0;

    setUp(() {
      at = 0;
      scene = Scene();
      addTearDown(scene.dispose);
      for (var i = 0; i < 100; i++) {
        scene.renderStats.debugRecordFrame(at += 70000);
      }
      expect(scene.renderStats.framesPerSecond, closeTo(14.3, 0.1));
    });

    void expectOnlyNew() {
      final stats = scene.renderStats;
      expect(stats.framesPerSecond, isNull);
      for (var i = 0; i < 8; i++) {
        stats.debugRecordFrame(at += 500000);
        expect(stats.framesPerSecond, anyOf(isNull, closeTo(2, 1e-9)));
      }
      expect(stats.framesPerSecond, isNotNull);
    }

    test('on a tier change', () {
      scene.renderQuality.tier =
          scene.effectiveRenderQualityTier == RenderQualityTier.low
          ? RenderQualityTier.high
          : RenderQualityTier.low;
      expectOnlyNew();
    });

    test('on a render scale change', () {
      scene.renderScale = 0.5;
      expectOnlyNew();
    });

    test('when frame timing is discarded', () {
      scene.discardFrameTiming();
      expectOnlyNew();
    });

    test('while a dev clock holds the scene', () {
      scene.devClock.paused = true;
      scene.debugFrameRendered();
      expect(scene.renderStats.framesPerSecond, isNull);
    });

    test('when the adaptive controller steps', () async {
      var micros = 0;
      scene.debugFrameMicros = () => micros;
      scene.renderQuality
        ..tier = RenderQualityTier.high
        ..adaptive = true
        ..debugEndGrace();
      for (var i = 0; i < 100; i++) {
        scene.renderStats.debugRecordFrame(at += 70000);
      }
      expect(scene.renderStats.framesPerSecond, isNotNull);
      while (scene.adaptiveRenderScale == 1.0) {
        micros += 70000;
        scene.debugFrameRendered();
      }
      await null;
      expectOnlyNew();
    });
  });
}
