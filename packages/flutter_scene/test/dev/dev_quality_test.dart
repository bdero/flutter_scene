import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/dev/dev_build.dart';

import 'dev_test_support.dart';

// Fails to compile unless the gate is a constant, so a release build drops
// what is behind it.
const Object _gate = kSceneDevService ? 'on' : 'off';

void main() {
  useIdleGpuBackend();

  late Scene scene;

  setUp(() {
    dev.host = null;
    scene = Scene();
    addTearDown(scene.dispose);
  });

  test('the gate is constant, on in debug and off in release', () {
    const debug = bool.fromEnvironment('dart.vm.product') == false;
    expect(_gate, debug ? 'on' : 'off');
  });

  test('quality reads the defaults', () async {
    final result = await dev.call('quality');
    expect(result, {
      'tier': 'auto',
      'effectiveTier': RenderQualitySettings.platformDefaultTier.name,
      'adaptive': false,
      'renderScale': 1.0,
      'renderSize': null,
      'maxPixelRatio': null,
      'targetFrameRate': 60.0,
      'frameRateCap': null,
      'framesPerSecond': null,
      'lastDecision': {
        'reason': 'none',
        'meanFrameSeconds': 0.0,
        'targetFrameSeconds': 0.0,
      },
      'pacedFrameCount': 0,
      'load': 0.0,
    });
  });

  test('quality sets what it is given', () async {
    final result = await dev.call('quality', {
      'tier': 'low',
      'adaptive': true,
      'maxPixelRatio': 1.5,
      'targetFrameRate': 30,
      'load': 2.5,
    });
    final quality = scene.renderQuality;
    expect(quality.tier, RenderQualityTier.low);
    expect(quality.adaptive, isTrue);
    expect(quality.maxPixelRatio, 1.5);
    expect(quality.targetFrameRate, 30);
    expect(scene.devFrameLoad, const Duration(microseconds: 2500));
    expect(result['effectiveTier'], 'low');
    expect(result['load'], 2.5);

    // What is not given stays.
    await dev.call('quality', {'tier': 'auto'});
    expect(quality.tier, isNull);
    expect(quality.adaptive, isTrue);
    expect(quality.maxPixelRatio, 1.5);

    await dev.call('quality', {'maxPixelRatio': 0});
    expect(quality.maxPixelRatio, isNull);
    quality.maxPixelRatio = 2;
    await dev.call('quality', {'maxPixelRatio': null});
    expect(quality.maxPixelRatio, isNull);
  });

  test('quality rejects bad values and changes nothing', () async {
    for (final bad in [
      {'tier': 'ultra'},
      {'maxPixelRatio': -1},
      {'targetFrameRate': 0},
      {'load': -1},
      {'load': 5000},
      {'speed': 1},
    ]) {
      await expectLater(
        dev.call('quality', {'adaptive': true, ...bad}),
        throwsDev(SceneDevException.invalidArgument),
        reason: '$bad',
      );
      expect(scene.renderQuality.adaptive, isFalse);
    }
  });

  test('a synthetic load raises the measured period', () async {
    await dev.call('quality', {'tier': 'high', 'adaptive': true, 'load': 40});
    scene.renderQuality.debugEndGrace();
    // Two windows, and one frame to measure the first from.
    for (var i = 0; i < 61; i++) {
      scene.debugTickFrame();
      scene.debugFrameRendered();
    }
    final result = await dev.call('quality', {'load': 0});
    final decision = result['lastDecision']! as Map;
    expect(decision['reason'], 'demotedTier');
    expect(decision['meanFrameSeconds'], greaterThanOrEqualTo(0.039));
    expect(result['effectiveTier'], 'medium');
    expect(result['renderScale'], lessThan(1));

    final watch = Stopwatch()..start();
    scene.debugTickFrame();
    expect(watch.elapsedMilliseconds, lessThan(30));
  });

  test('stats reports the frame rate and period spread', () async {
    var at = 0;
    for (var i = 0; i < 101; i++) {
      scene.renderStats.debugRecordFrame(at += i < 91 ? 10000 : 30000);
    }
    final stats = await dev.call('stats');
    final history = stats['history']! as Map;
    expect(history['medianPeriodMicros'], 10000);
    expect(history['p95PeriodMicros'], 30000);
    expect(stats['framesPerSecond'], closeTo(1e6 / 12000, 1e-6));
    expect((await dev.call('quality'))['framesPerSecond'], closeTo(83.3, 0.1));
  });
}
