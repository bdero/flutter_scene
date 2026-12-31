import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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

  test('framesPerSecond covers only the history', () {
    final stats = RenderStats(historyLength: 10);
    var at = 0;
    for (var i = 0; i < 20; i++) {
      stats.debugRecordFrame(at += 40000);
    }
    for (var i = 0; i < 10; i++) {
      stats.debugRecordFrame(at += 10000);
    }
    expect(stats.framesPerSecond, closeTo(100, 1e-9));
    stats.historyLength = 0;
    stats.debugRecordFrame(at += 10000);
    expect(stats.framesPerSecond, isNull);
  });
}
