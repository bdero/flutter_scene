import 'package:flutter_scene/kit.dart';
import 'package:flutter_test/flutter_test.dart';

const _monotonic = <String, EaseCurve>{
  'linear': Ease.linear,
  'smooth': Ease.smooth,
  'inQuad': Ease.inQuad,
  'outQuad': Ease.outQuad,
  'inOutQuad': Ease.inOutQuad,
  'inCubic': Ease.inCubic,
  'outCubic': Ease.outCubic,
  'inOutCubic': Ease.inOutCubic,
  'inQuart': Ease.inQuart,
  'outQuart': Ease.outQuart,
  'inOutQuart': Ease.inOutQuart,
  'inQuint': Ease.inQuint,
  'outQuint': Ease.outQuint,
  'inOutQuint': Ease.inOutQuint,
  'inExpo': Ease.inExpo,
  'outExpo': Ease.outExpo,
  'inOutExpo': Ease.inOutExpo,
  'inSine': Ease.inSine,
  'outSine': Ease.outSine,
  'inOutSine': Ease.inOutSine,
  'inCirc': Ease.inCirc,
  'outCirc': Ease.outCirc,
  'inOutCirc': Ease.inOutCirc,
};

final _others = <String, EaseCurve>{
  'inBack': Ease.inBack,
  'outBack': Ease.outBack,
  'inOutBack': Ease.inOutBack,
  'inBackBy': Ease.inBackBy(0.3),
  'outBackBy': Ease.outBackBy(0.3),
  'inOutBackBy': Ease.inOutBackBy(0.3),
  'outElastic': Ease.outElastic,
  'outBounce': Ease.outBounce,
  'cubicBezier': Ease.cubicBezier(0.3, -0.4, 0.2, 1.6),
  'steps': Ease.steps(5),
  'reversed': Ease.reversed(Ease.outBounce),
  'chain': Ease.chain(Ease.inBack, Ease.outElastic, at: 0.3, value: 0.6),
};

(double, double) _range(EaseCurve curve) {
  var low = double.infinity, high = double.negativeInfinity;
  for (var i = 0; i <= 20000; i++) {
    final y = curve(i / 20000);
    if (y < low) low = y;
    if (y > high) high = y;
  }
  return (low, high);
}

void main() {
  test('every curve is exact at its ends and clamps its input', () {
    for (final MapEntry(:key, :value) in {..._monotonic, ..._others}.entries) {
      for (final t in [0.0, -0.5]) {
        expect(value(t), 0, reason: '$key($t)');
      }
      for (final t in [1.0, 1.5]) {
        expect(value(t), 1, reason: '$key($t)');
      }
    }
  });

  test('every curve is continuous up to its ends', () {
    for (final MapEntry(:key, :value) in {..._monotonic, ..._others}.entries) {
      if (key == 'steps') continue;
      expect(value(1e-9), closeTo(0, 1e-3), reason: key);
      expect(value(1 - 1e-9), closeTo(1, 1e-3), reason: key);
    }
  });

  test('the plain curves never turn back', () {
    for (final MapEntry(:key, :value) in _monotonic.entries) {
      var last = 0.0;
      for (var i = 1; i <= 1000; i++) {
        final y = value(i / 1000);
        expect(y, greaterThanOrEqualTo(last), reason: '$key at $i');
        last = y;
      }
    }
  });

  test('known midpoints', () {
    expect(Ease.inQuad(0.5), 0.25);
    expect(Ease.outQuad(0.5), 0.75);
    expect(Ease.inCubic(0.5), 0.125);
    expect(Ease.outCubic(0.5), 0.875);
    expect(Ease.inQuart(0.5), 0.0625);
    expect(Ease.outQuint(0.5), 0.96875);
    expect(Ease.outExpo(0.5), closeTo(1 - 31 / 1023, 1e-12));
    expect(Ease.inSine(0.5), closeTo(0.2928932188, 1e-9));
    expect(Ease.inCirc(0.6), closeTo(0.2, 1e-12));
    expect(Ease.outBounce(1 / 2.75), closeTo(1, 1e-12));
    for (final MapEntry(:key, :value) in _monotonic.entries) {
      if (key.startsWith('inOut')) {
        expect(value(0.5), closeTo(0.5, 1e-12), reason: key);
      }
    }
  });

  test('back curves overshoot by the fraction asked for', () {
    expect(_range(Ease.outBack).$2, closeTo(1.1, 1e-6));
    expect(_range(Ease.inBack).$1, closeTo(-0.1, 1e-6));
    expect(_range(Ease.inOutBack).$1, closeTo(-0.1, 1e-6));
    expect(_range(Ease.inOutBack).$2, closeTo(1.1, 1e-6));
    for (final overshoot in [0.0, 0.001, 0.1, 0.35, 2.0, 10.0]) {
      expect(
        _range(Ease.outBackBy(overshoot)).$2,
        closeTo(1 + overshoot, 1e-5),
      );
      expect(_range(Ease.inOutBackBy(overshoot)).$1, closeTo(-overshoot, 1e-5));
    }
    expect(() => Ease.outBackBy(-0.1), throwsArgumentError);
  });

  test('cubicBezier solves for x', () {
    // Handles on the diagonal make a straight line.
    final straight = Ease.cubicBezier(0.25, 0.25, 0.75, 0.75);
    for (var i = 0; i <= 100; i++) {
      expect(straight(i / 100), closeTo(i / 100, 1e-12));
    }
    // Points taken from the curve's own parameter, vertical slopes included.
    for (final (x1, y1, x2, y2) in [
      (0.25, 0.1, 0.25, 1.0),
      (1.0, 0.0, 0.0, 1.0),
      (0.0, 1.0, 0.0, 1.0),
      (0.9, -1.0, 0.1, 2.0),
    ]) {
      final curve = Ease.cubicBezier(x1, y1, x2, y2);
      double at(double a, double b, double s) =>
          3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s;
      for (var i = 1; i < 50; i++) {
        // The vertical middle of the second curve has no single y.
        if (x1 == 1 && (i - 25).abs() < 2) continue;
        final s = i / 50;
        expect(curve(at(x1, x2, s)), closeTo(at(y1, y2, s), 1e-6));
      }
    }
    expect(() => Ease.cubicBezier(1.2, 0, 0, 1), throwsArgumentError);
  });

  test('steps holds each level', () {
    final curve = Ease.steps(4);
    expect(curve(0.2), 0);
    expect(curve(0.25), 0.25);
    expect(curve(0.99), 0.75);
    expect(Ease.steps(100)(0.29), 0.29);
    expect(() => Ease.steps(0), throwsArgumentError);
  });

  test('combinators', () {
    expect(
      Ease.reversed(Ease.outCubic)(0.3),
      closeTo(Ease.inCubic(0.3), 1e-12),
    );
    final there = Ease.mirrored(Ease.inQuad);
    expect(
      [there(0), there(0.25), there(0.5), there(0.75), there(1)],
      [0, 0.25, 1, 0.25, 0],
    );
    final joined = Ease.chain(Ease.linear, Ease.linear, at: 0.2, value: 0.8);
    expect(joined(0.1), closeTo(0.4, 1e-12));
    expect(joined(0.2), closeTo(0.8, 1e-12));
    expect(joined(0.6), closeTo(0.9, 1e-12));
  });
}
