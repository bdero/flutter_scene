// Covers the frame grid authored animation time is counted on.

import 'package:scene/scene.dart';
import 'package:test/test.dart';

void main() {
  test('a frame and its time convert both ways without drift', () {
    for (final rate in FrameRate.common) {
      for (final frame in [0, 1, 7, 59, 60, 1001, 86400 * 60]) {
        expect(
          rate.nearestFrame(rate.secondsAt(frame)),
          frame,
          reason: 'frame $frame at $rate',
        );
      }
    }
    expect(const FrameRate(60).secondsAt(30), 0.5);
    expect(const FrameRate(30000, 1001).secondsAt(30), closeTo(1.001, 1e-12));
    expect(const FrameRate(24).frameAt(0.5), 12);
    expect(const FrameRate(24).framesPerSecond, 24);
  });

  test('rates compare by value and print as a ratio', () {
    expect(const FrameRate(60), FrameRate.fps60);
    expect(const FrameRate(60).hashCode, FrameRate.fps60.hashCode);
    expect(const FrameRate(30000, 1001), isNot(const FrameRate(30)));
    expect('${const FrameRate(24)}', '24');
    expect('${const FrameRate(30000, 1001)}', '30000/1001');
  });

  test('fitting finds the grid a set of times sits on', () {
    List<double> every(double step, int count) => [
      for (var i = 0; i < count; i++) i * step,
    ];
    // The default wins whenever it fits, 30 a second included.
    expect(FrameRate.fitting(every(1 / 60, 90)), FrameRate.fps60);
    expect(FrameRate.fitting(every(1 / 30, 90)), FrameRate.fps60);
    expect(FrameRate.fitting(every(1 / 24, 90)), const FrameRate(24));
    expect(FrameRate.fitting(every(1 / 25, 90)), const FrameRate(25));
    expect(
      FrameRate.fitting(every(1001 / 30000, 90)),
      const FrameRate(30000, 1001),
    );
    // Sparse keys still name their grid.
    expect(FrameRate.fitting([0, 5 / 24, 2]), const FrameRate(24));
    expect(FrameRate.fitting([0, 0.1234567]), isNull);
    expect(FrameRate.fitting(const []), isNull);
  });

  test('times read from 32-bit floats still count as on the grid', () {
    final rate = const FrameRate(24);
    // Ten minutes in, a float32 time is off by tens of microseconds.
    expect(rate.isOnGrid(600 + 1 / 24 + 3e-5), isTrue);
    expect(rate.isOnGrid(600 + 0.5 / 24), isFalse);
  });
}
