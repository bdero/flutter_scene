import 'dart:math' as math;

import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show smoothingWeight;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('remap and its clamp', () {
    expect(remap(5, 0, 10, 100, 200), 150);
    expect(remap(20, 0, 10, 0, 1), 2);
    expect(remap(20, 0, 10, 0, 1, clamp: true), 1);
    expect(remap(2, 10, 0, 0, 1), closeTo(0.8, 1e-12));
    expect(remap(1, 3, 3, 5, 6), 5);
    expect(remap(3, 3, 3, 5, 6), 6);
  });

  test('saturate, smoothstep and pingPong', () {
    expect([saturate(-1), saturate(0.4), saturate(3)], [0, 0.4, 1]);
    expect(
      [smoothstep(2, 4, 1), smoothstep(2, 4, 3), smoothstep(2, 4, 9)],
      [0, 0.5, 1],
    );
    expect(
      [for (var i = 0; i < 6; i++) pingPong(i * 0.5)],
      [0, 0.5, 1, 0.5, 0, 0.5],
    );
    expect(pingPong(7, 5), 3);
  });

  test('damp halves the distance per half life at any frame rate', () {
    expect(damp(10, 0, 0.5, 0.5), closeTo(5, 1e-12));
    expect(damp(10, 0, 0.5, 1), closeTo(2.5, 1e-12));
    expect(
      damp(damp(10, 2, 0.3, 1 / 60), 2, 0.3, 1 / 60),
      closeTo(damp(10, 2, 0.3, 1 / 30), 1e-12),
    );
    expect(damp(10, 0, 0, 0.1), 0);
    expect(damp(10, 0, 0.5, 0), 10);
    final weight = smoothingWeight(0.1, rate: math.ln2 / 0.3);
    expect(damp(10, 2, 0.3, 0.1), closeTo(10 + (2 - 10) * weight, 1e-12));
  });

  test('dampAngle turns the short way and stays continuous', () {
    final turned = dampAngle(3, -3, 0.1, 0.1);
    expect(turned, closeTo(3 + (2 * math.pi - 6) / 2, 1e-9));
    expect(dampAngle(0, 1, 0.1, 0.1), closeTo(0.5, 1e-9));
  });

  test('Wiggle is smooth, bounded, seeded and frame-rate independent', () {
    final a = Wiggle(seed: 4, frequency: 2, amplitude: 0.5);
    final b = Wiggle(seed: 4, frequency: 2, amplitude: 0.5);
    var last = a.value;
    var low = 0.0, high = 0.0;
    for (var i = 0; i < 6000; i++) {
      final next = a.update(1 / 60);
      expect((next - last).abs(), lessThan(0.06));
      last = next;
      low = math.min(low, next);
      high = math.max(high, next);
      if (i.isOdd) expect(b.update(1 / 30), closeTo(next, 1e-6));
    }
    expect(low, inInclusiveRange(-0.5, -0.3));
    expect(high, inInclusiveRange(0.3, 0.5));
  });

  test('neighboring Wiggle seeds do not move together', () {
    final a = Wiggle(seed: 1), b = Wiggle(seed: 2);
    var both = 0.0, squareA = 0.0, squareB = 0.0;
    for (var i = 0; i < 4000; i++) {
      final x = a.update(0.25), y = b.update(0.25);
      both += x * y;
      squareA += x * x;
      squareB += y * y;
    }
    expect((both / math.sqrt(squareA * squareB)).abs(), lessThan(0.15));
  });
}
