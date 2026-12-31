import 'package:flutter_scene/canvas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene3d/src/canvas/blurred_round_rect.dart';

void main() {
  test('coverage is whole inside a wide shape and gone past its reach', () {
    final blur = BlurredRoundRect.of(400, 300, 12, 4)!;
    expect(blur.coverageAt(0, 0), closeTo(1, 0.01));
    // Half covered on a straight edge.
    expect(blur.coverageAt(200, 0), closeTo(0.5, 0.03));
    expect(blur.coverageAt(0, 150), closeTo(0.5, 0.03));
    expect(blur.coverageAt(200 + blur.pad, 0), lessThan(0.01));
    expect(blur.coverageAt(0, 150 + blur.pad), lessThan(0.01));
    // Less at a corner than on an edge.
    expect(blur.coverageAt(200, 150), lessThan(0.3));
  });

  test('coverage mirrors across both axes', () {
    final blur = BlurredRoundRect.of(60, 24, 8, 3)!;
    for (final (x, y) in [(10.0, 4.0), (31.0, 9.0), (28.5, 13.5)]) {
      final value = blur.coverageAt(x, y);
      expect(blur.coverageAt(-x, y), value);
      expect(blur.coverageAt(x, -y), value);
      expect(blur.coverageAt(-x, -y), value);
    }
  });

  test('a wider blur fades a small shape', () {
    final sharp = BlurredRoundRect.of(20, 20, 10, 1)!;
    final soft = BlurredRoundRect.of(20, 20, 10, 12)!;
    expect(sharp.coverageAt(0, 0), greaterThan(0.95));
    expect(soft.coverageAt(0, 0), lessThan(0.5));
    expect(soft.pad, greaterThan(sharp.pad));
  });

  test('a shape with no area has no blur', () {
    expect(BlurredRoundRect.of(0, 20, 4, 3), isNull);
    expect(BlurredRoundRect.of(20, 0, 4, 3), isNull);
    expect(BlurredRoundRect.of(double.nan, 20, 4, 3), isNull);
  });

  test('drawBlurredRRect records one shape that reaches past the rect', () {
    final list = DrawList2D();
    list.drawBlurredRRect(
      const Rect2D.fromLTWH(10, 20, 100, 40),
      8,
      5,
      const Rgba(0, 0, 0, 0.25),
    );
    expect(list.length, 1);
    final pad = BlurredRoundRect.of(100, 40, 8, 5)!.pad;
    final (left, top, right, bottom) = list.records.layerBounds()!;
    expect(left, closeTo(10 - pad, 1e-6));
    expect(top, closeTo(20 - pad, 1e-6));
    expect(right, closeTo(110 + pad, 1e-6));
    expect(bottom, closeTo(60 + pad, 1e-6));

    list.drawBlurredRRect(
      const Rect2D.fromLTWH(0, 0, 0, 40),
      8,
      5,
      const Rgba(0, 0, 0, 1),
    );
    expect(list.length, 1);
  });
}
