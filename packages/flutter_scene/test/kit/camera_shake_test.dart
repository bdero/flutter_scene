import 'package:flutter_scene/kit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CameraShake', () {
    test('trauma decays linearly over time', () {
      final shake = CameraShake(decayRate: 1.0);
      shake.addTrauma(0.8);

      expect(shake.trauma, equals(0.8));

      final offset = shake.update(0.5);
      expect(shake.trauma, closeTo(0.3, 0.001));
      expect(offset.translation.length2, greaterThan(0.0));

      shake.update(0.5);
      expect(shake.trauma, equals(0.0));

      final zeroOffset = shake.update(0.1);
      expect(
        zeroOffset.translation,
        equals(CameraShakeOffset.zero.translation),
      );
    });

    test('frequency is the number of swings a second', () {
      final shake = CameraShake(decayRate: 0, frequency: 10)..addTrauma(1);
      // Count how often the sideways offset changes direction in one second.
      var turns = 0;
      double? last, before;
      for (var i = 0; i < 1000; i++) {
        final x = shake.update(0.001).translation.x;
        if (last != null &&
            before != null &&
            (x - last) * (last - before) < 0) {
          turns++;
        }
        before = last;
        last = x;
      }
      expect(turns, inInclusiveRange(6, 40));
    });

    test('a frame of no time holds the offset', () {
      final shake = CameraShake(decayRate: 0.1)..addTrauma(1);
      shake.update(0.05);
      final held = shake.update(0).translation.clone();
      expect(held.length2, greaterThan(0));
      expect(shake.update(0).translation, held);
      expect(shake.trauma, closeTo(0.995, 1e-9));
    });

    test('addTrauma clamps at 1.0', () {
      final shake = CameraShake();
      shake.addTrauma(1.5);
      expect(shake.trauma, equals(1.0));
    });

    test('CameraShakeOffset.zero returns independent unshared instances', () {
      final z1 = CameraShakeOffset.zero;
      final z2 = CameraShakeOffset.zero;

      z1.translation.x = 99.0;
      expect(z2.translation.x, equals(0.0));
    });
  });
}
