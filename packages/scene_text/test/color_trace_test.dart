library;

import 'package:test/test.dart';

import '../tool/paint_trace.dart';

void main() {
  test('paint traces round decimal ties to even and clean negative zero', () {
    final painter = PaintTracePainter();
    painter.pushTransform(
      233.4765625,
      98.1015625,
      233.5234375,
      -98.1015625,
      -233.5234375,
      -0.0,
    );
    painter.popTransform();
    expect(
      painter.output.toString(),
      '  transform 233.476562 98.101562 233.523438 '
      '-98.101562 -233.523438 0.000000\n'
      '  end transform\n',
    );
  });
}
