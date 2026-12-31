import 'dart:math' as math;

import 'package:flutter_scene/kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// The spring equation stepped finely by the midpoint method.
(double, double) _integrate(
  double x,
  double v,
  double stiffness,
  double damping,
  double seconds,
) {
  const steps = 200000;
  final h = seconds / steps;
  double accelerate(double x, double v) => -stiffness * x - damping * v;
  for (var i = 0; i < steps; i++) {
    final mx = x + v * h / 2, mv = v + accelerate(x, v) * h / 2;
    x += mv * h;
    v += accelerate(mx, mv) * h;
  }
  return (x, v);
}

void main() {
  const ratios = [0.0, 0.2, 0.7, 0.999999, 1.0, 1.000001, 1.5, 6.0];

  test('matches a fine numerical integration at any damping', () {
    for (final ratio in ratios) {
      final spring = Spring.withResponse(
        response: 0.5,
        dampingRatio: ratio,
        value: 3,
        target: 1,
      )..impulse(-4);
      final (x, v) = _integrate(2, -4, spring.stiffness, spring.damping, 0.4);
      spring.update(0.4);
      expect(spring.value, closeTo(1 + x, 1e-6), reason: 'ratio $ratio');
      expect(spring.velocity, closeTo(v, 1e-5), reason: 'ratio $ratio');
    }
  });

  test('is the same at any frame rate', () {
    for (final ratio in ratios) {
      Spring make() =>
          Spring.withResponse(response: 0.3, dampingRatio: ratio, target: 1)
            ..impulse(5);
      final slow = make(), fast = make(), uneven = make();
      for (var i = 0; i < 30; i++) {
        slow.update(1 / 30);
        fast
          ..update(1 / 60)
          ..update(1 / 60);
        uneven
          ..update(1 / 40)
          ..update(1 / 120);
      }
      expect(fast.value, closeTo(slow.value, 1e-9));
      expect(uneven.velocity, closeTo(slow.velocity, 1e-9));
    }
  });

  test('is stable at any delta', () {
    for (final ratio in [0.1, 1.0, 50.0]) {
      final spring = Spring.withResponse(
        response: 0.01,
        dampingRatio: ratio,
        target: 1,
      );
      spring.update(1000);
      expect(spring.value, closeTo(1, 1e-6));
      expect(spring.isSettled(), isTrue);
    }
  });

  test('overshoots only when underdamped', () {
    double peak(double ratio) {
      final spring = Spring.withResponse(
        response: 0.5,
        dampingRatio: ratio,
        target: 1,
      );
      var highest = 0.0;
      for (var i = 0; i < 600; i++) {
        highest = math.max(highest, spring.update(1 / 240));
      }
      return highest;
    }

    // The closed-form peak of an underdamped step.
    final expected = 1 + math.exp(-0.5 * math.pi / math.sqrt(0.75));
    expect(peak(0.5), closeTo(expected, 1e-4));
    expect(peak(1), lessThanOrEqualTo(1));
    expect(peak(2), lessThanOrEqualTo(1));
  });

  test('an impulse kicks and decays by the documented amount', () {
    for (final (ratio, share) in [(0.0, 0.16), (1.0, 0.06)]) {
      final spring = Spring.withResponse(response: 0.4, dampingRatio: ratio)
        ..impulse(10);
      var peak = 0.0;
      for (var i = 0; i < 400; i++) {
        peak = math.max(peak, spring.update(1 / 1000));
      }
      expect(peak, closeTo(share * 0.4 * 10, 0.03));
    }
  });

  test('tuning round-trips, retargeting keeps velocity, snap rests', () {
    final spring = Spring(stiffness: 100, damping: 10);
    expect(spring.dampingRatio, 0.5);
    expect(spring.response, closeTo(2 * math.pi / 10, 1e-12));
    spring.tune(response: 0.25, dampingRatio: 0.8);
    expect(spring.response, closeTo(0.25, 1e-12));
    expect(spring.dampingRatio, closeTo(0.8, 1e-12));

    spring.target = 1;
    spring.update(0.05);
    final velocity = spring.velocity;
    spring.target = -1;
    expect(spring.velocity, velocity);
    expect(spring.isSettled(), isFalse);
    spring.snap(7);
    expect((spring.value, spring.velocity, spring.target), (7, 0, 7));
    expect(spring.update(1), 7);
    expect(spring.isSettled(epsilon: 0), isTrue);
    spring
      ..target = 8
      ..update(0)
      ..update(-1);
    expect(spring.value, 7);
  });

  test('vector springs move each axis as a Spring and reuse their storage', () {
    final x = Spring.withResponse(response: 0.4, dampingRatio: 0.3, target: 1);
    final y = Spring.withResponse(response: 0.4, dampingRatio: 0.3)..impulse(3);
    final two = Spring2.withResponse(
      response: 0.4,
      dampingRatio: 0.3,
      target: Vector2(1, 0),
    )..impulse(Vector2(0, 3));
    final three = Spring3.withResponse(
      response: 0.4,
      dampingRatio: 0.3,
      target: Vector3(1, 0, 1),
    )..impulse(Vector3(0, 3, 0));
    final storage = three.value;
    for (var i = 0; i < 40; i++) {
      x.update(1 / 60);
      y.update(1 / 60);
      two.update(1 / 60);
      expect(three.update(1 / 60), same(storage));
    }
    expect(two.value.x, closeTo(x.value, 1e-5));
    expect(two.value.y, closeTo(y.value, 1e-5));
    expect(three.value.x, closeTo(x.value, 1e-5));
    expect(three.value.y, closeTo(y.value, 1e-5));
    expect(three.value.z, closeTo(x.value, 1e-5));
    expect(three.velocity.y, closeTo(y.velocity, 1e-4));
    three.snap(Vector3(4, 5, 6));
    two.snap(Vector2(4, 5));
    expect(three.isSettled() && two.isSettled(), isTrue);
    expect(three.target, Vector3(4, 5, 6));
  });

  group('SpringRotation', () {
    test('about one axis turns as a Spring does', () {
      final axis = Vector3(1, 2, -2) / 3;
      final angle = Spring.withResponse(
        response: 0.5,
        dampingRatio: 0.4,
        value: 2,
        target: 0.5,
      )..impulse(3);
      final spring = SpringRotation.withResponse(
        response: 0.5,
        dampingRatio: 0.4,
        value: Quaternion.axisAngle(axis, 2),
        target: Quaternion.axisAngle(axis, 0.5),
      )..impulse(axis * 3);
      for (var i = 0; i < 40; i++) {
        final expected = Quaternion.axisAngle(axis, angle.update(1 / 60));
        final value = spring.update(1 / 60);
        final dot =
            value.x * expected.x +
            value.y * expected.y +
            value.z * expected.z +
            value.w * expected.w;
        expect(dot.abs(), closeTo(1, 1e-6));
        expect(spring.velocity.dot(axis), closeTo(angle.velocity, 1e-3));
      }
    });

    SpringRotation tumbling() => SpringRotation.withResponse(
      response: 0.6,
      dampingRatio: 0.3,
      value: Quaternion.axisAngle(Vector3(0, 1, 0), 1.5),
      target: Quaternion.axisAngle(Vector3(1, 0, 0), 0.7),
    )..impulse(Vector3(2, -1, 4));

    test('is the same at any frame rate while tumbling', () {
      final slow = tumbling(), fast = tumbling();
      for (var i = 0; i < 20; i++) {
        slow.update(1 / 30);
        fast
          ..update(1 / 60)
          ..update(1 / 60);
        for (var k = 0; k < 4; k++) {
          expect(fast.value.storage[k], closeTo(slow.value.storage[k], 1e-4));
        }
      }
    });

    test('reports the angular velocity it moves at', () {
      final spring = tumbling()..update(0.1);
      final before = spring.value.clone();
      final velocity = spring.velocity.clone();
      const dt = 1 / 256;
      spring.update(dt);
      velocity
        ..add(spring.velocity)
        ..scale(0.5);
      // For a small turn, twice the vector part is the angle turned.
      final turn = spring.value * (before..conjugate());
      final sign = turn.w < 0 ? -1.0 : 1.0;
      expect(2 * sign * turn.x / dt, closeTo(velocity.x, 5e-3));
      expect(2 * sign * turn.y / dt, closeTo(velocity.y, 5e-3));
      expect(2 * sign * turn.z / dt, closeTo(velocity.z, 5e-3));
    });

    test('takes the short way and settles', () {
      final target = Quaternion.axisAngle(Vector3(0, 0, 1), 0.2);
      final spring = SpringRotation(
        stiffness: 200,
        damping: 30,
        // The same rotation as -0.2, written with the other sign.
        value: Quaternion.axisAngle(Vector3(0, 0, 1), 2 * math.pi - 0.2),
        target: target,
      );
      spring.update(0.02);
      expect(spring.velocity.z, greaterThan(0));
      expect(spring.isSettled(), isFalse);
      spring.update(5);
      expect(spring.isSettled(), isTrue);
      spring.snap(Quaternion.identity());
      expect(spring.update(1).w, 1);
    });
  });
}
