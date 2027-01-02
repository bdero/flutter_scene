import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/view_sizing.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  tearDown(() => setCurrentViewSizing(Matrix4.identity(), const Size2D(1, 1)));

  test('the view pixel ratio is target pixels per logical pixel', () {
    setCurrentViewSizing(
      Matrix4.identity(),
      const Size2D(400, 300),
      targetSize: const Size2D(1200, 900),
    );
    expect(currentViewSizingPixelRatio, 3.0);
    expect(currentViewSizingSize, [400.0, 300.0]);
  });

  test('a render scale counts toward the view pixel ratio', () {
    setCurrentViewSizing(
      Matrix4.identity(),
      const Size2D(400, 300),
      targetSize: const Size2D(600, 450),
    );
    expect(currentViewSizingPixelRatio, 1.5);
  });

  test('a view with no target size has a pixel ratio of 1', () {
    setCurrentViewSizing(Matrix4.identity(), const Size2D(400, 300));
    expect(currentViewSizingPixelRatio, 1.0);
    setCurrentViewSizing(
      Matrix4.identity(),
      Size2D.zero,
      targetSize: const Size2D(600, 450),
    );
    expect(currentViewSizingPixelRatio, 1.0);
  });
}
