// Covers how a highlight outline's logical width becomes texels.

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_world_3d/src/render/selection_outline_pass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('scales by the device pixel ratio', () {
    const logical = Size2D(400, 300);
    expect(selectionOutlineReach(3, const Size2D(400, 300), logical), 3);
    expect(selectionOutlineReach(3, const Size2D(800, 600), logical), 6);
    expect(selectionOutlineReach(3, const Size2D(1200, 900), logical), 9);
    expect(
      selectionOutlineReach(3, const Size2D(1050, 788), logical),
      closeTo(7.875, 1e-9),
    );
  });

  test('a view with no logical size takes its own pixels', () {
    expect(selectionOutlineReach(5, const Size2D(256, 256), null), 5);
    expect(
      selectionOutlineReach(5, const Size2D(256, 256), const Size2D(0, 0)),
      5,
    );
  });

  test('stays between one texel and the widest outline', () {
    const size = Size2D(100, 100);
    expect(selectionOutlineReach(0.1, size, size), 1);
    expect(
      selectionOutlineReach(40, const Size2D(300, 300), size),
      kSelectionOutlineMaxReach,
    );
  });
}
