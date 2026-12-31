// Covers ModelView as a value, its equality, copying and interpolation.

import 'dart:math' as math;

// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

void main() {
  test('equal fields make equal views', () {
    final a = ModelView(
      azimuth: 0.3,
      polar: 0.2,
      distance: 4.0,
      target: Vector3(1, 2, 3),
      fovRadiansY: 0.6,
    );
    final b = ModelView(
      azimuth: 0.3,
      polar: 0.2,
      distance: 4.0,
      target: Vector3(1, 2, 3),
      fovRadiansY: 0.6,
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(const ModelView(), const ModelView());
    expect(const ModelView().hashCode, const ModelView().hashCode);
  });

  test('any differing field makes views differ', () {
    final base = ModelView(
      azimuth: 0.3,
      polar: 0.2,
      distance: 4.0,
      target: Vector3(1, 2, 3),
      fovRadiansY: 0.6,
    );
    expect(base, isNot(base.copyWith(azimuth: 0.31)));
    expect(base, isNot(base.copyWith(polar: 0.21)));
    expect(base, isNot(base.copyWith(distance: 4.1)));
    expect(base, isNot(base.copyWith(target: Vector3(1, 2, 3.5))));
    expect(base, isNot(base.copyWith(fovRadiansY: 0.7)));
    expect(
      const ModelView(azimuth: 0.3, polar: 0.2),
      isNot(const ModelView(azimuth: 0.3, polar: 0.2, distance: 4.0)),
    );
    expect(base, isNot(const ModelView(azimuth: 0.3, polar: 0.2)));
  });

  test('the default is a three-quarter view of the frame', () {
    const view = ModelView();
    expect(view.azimuth, math.pi / 4);
    expect(view.polar, math.pi / 9);
    expect(view.distance, isNull);
    expect(view.target, isNull);
    expect(view.fovRadiansY, isNull);
  });

  test('copyWith keeps what it is not given', () {
    final view = ModelView(
      azimuth: 0.3,
      polar: 0.2,
      distance: 4.0,
      target: Vector3(1, 2, 3),
    );
    final copy = view.copyWith(polar: 0.5);
    expect(copy.azimuth, 0.3);
    expect(copy.polar, 0.5);
    expect(copy.distance, 4.0);
    expect(copy.target, Vector3(1, 2, 3));
    expect(copy.fovRadiansY, isNull);
  });

  group('lerp', () {
    final a = ModelView(
      azimuth: 0.2,
      polar: -0.1,
      distance: 2.0,
      target: Vector3(0, 0, 0),
      fovRadiansY: 0.4,
    );
    final b = ModelView(
      azimuth: 1.2,
      polar: 0.5,
      distance: 6.0,
      target: Vector3(2, 4, -6),
      fovRadiansY: 0.8,
    );

    test('returns the ends at zero and one', () {
      expect(ModelView.lerp(a, b, 0.0), a);
      final end = ModelView.lerp(a, b, 1.0);
      expect(end.azimuth, closeTo(b.azimuth, 1e-12));
      expect(end.polar, closeTo(b.polar, 1e-12));
      expect(end.distance, b.distance);
      expect(end.target, b.target);
      expect(end.fovRadiansY, closeTo(b.fovRadiansY!, 1e-12));
    });

    test('interpolates every field', () {
      final mid = ModelView.lerp(a, b, 0.25);
      expect(mid.azimuth, closeTo(0.45, 1e-12));
      expect(mid.polar, closeTo(0.05, 1e-12));
      expect(mid.distance, closeTo(3.0, 1e-12));
      expect(mid.target, Vector3(0.5, 1, -1.5));
      expect(mid.fovRadiansY, closeTo(0.5, 1e-12));
    });

    test('turns the short way around', () {
      const from = ModelView(azimuth: 0.2, polar: 0.0);
      const to = ModelView(azimuth: 2 * math.pi - 0.2, polar: 0.0);
      // Through zero, not all the way around.
      expect(ModelView.lerp(from, to, 0.5).azimuth, closeTo(0.0, 1e-12));
      expect(ModelView.lerp(from, to, 1.0).azimuth, closeTo(-0.2, 1e-12));
      expect(ModelView.lerp(to, from, 0.5).azimuth, closeTo(2 * math.pi, 1e-9));

      const far = ModelView(azimuth: -3.0, polar: 0.0);
      const near = ModelView(azimuth: 3.0, polar: 0.0);
      final turn = ModelView.lerp(far, near, 1.0).azimuth - far.azimuth;
      expect(turn, closeTo(6.0 - 2 * math.pi, 1e-12));
    });

    test('a field unset on one side takes the other side', () {
      const open = ModelView(azimuth: 0.0, polar: 0.0);
      final set = ModelView(
        azimuth: 1.0,
        polar: 0.0,
        distance: 5.0,
        target: Vector3(1, 1, 1),
        fovRadiansY: 0.7,
      );
      for (final t in [0.0, 0.3, 1.0]) {
        final forward = ModelView.lerp(open, set, t);
        expect(forward.distance, 5.0);
        expect(forward.target, Vector3(1, 1, 1));
        expect(forward.fovRadiansY, 0.7);
        final backward = ModelView.lerp(set, open, t);
        expect(backward.distance, 5.0);
        expect(backward.target, Vector3(1, 1, 1));
      }
      final both = ModelView.lerp(open, open.copyWith(azimuth: 1.0), 0.5);
      expect(both.distance, isNull);
      expect(both.target, isNull);
      expect(both.fovRadiansY, isNull);
    });
  });
}
