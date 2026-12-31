// Covers the particle and gradient graph sources: the adapters that let the
// animation graph editor edit particle curves and colour gradients. The
// gradient case is the load-bearing one, stops share a time axis, so
// committing one channel must resample the others rather than drop them.

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene/scene.dart'
    show ColorGradient, ColorStop, ParticleCurve, ParticleKeyframe;
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:flutter_scene_editor/src/inspector/particle_value_editors.dart';
// ignore: implementation_imports
import 'package:flutter_scene_editor/src/panels/curve_editor.dart'
    show CurveKey;

void main() {
  test('a particle curve round-trips through the graph source', () {
    Object? emitted;
    final source = ParticleCurveSource(
      curve: ParticleCurve(const [
        ParticleKeyframe(0, 0),
        ParticleKeyframe(1, 1),
      ]),
      onChanged: (v) => emitted = v,
    );
    expect(source.lanes().keys, ['']);
    expect(source.lanes()['']!.map((k) => k.t), [0, 1]);

    source.commit('', [CurveKey(1, 1), CurveKey(0.5, 0.25), CurveKey(0, 0)]);
    expect(source.curve.keyframes.map((k) => k.t), [0, 0.5, 1]);
    expect((emitted! as Map)['keys'], [
      {'t': 0.0, 'v': 0.0},
      {'t': 0.5, 'v': 0.25},
      {'t': 1.0, 'v': 1.0},
    ]);
  });

  test('a gradient exposes one lane per colour channel', () {
    final source = GradientCurveSource(
      gradient: ColorGradient([
        ColorStop(0, Vector4(1, 0, 0, 1)),
        ColorStop(1, Vector4(0, 0, 1, 0)),
      ]),
      onChanged: (_) {},
    );
    expect(source.lanes().keys, ['r', 'g', 'b', 'a']);
    expect(source.lanes()['r']!.map((k) => k.v), [1, 0]);
    expect(source.lanes()['a']!.map((k) => k.v), [1, 0]);
  });

  test('committing one channel resamples the others at the new time', () {
    final source = GradientCurveSource(
      gradient: ColorGradient([
        ColorStop(0, Vector4(0, 0, 0, 0)),
        ColorStop(1, Vector4(1, 1, 1, 1)),
      ]),
      onChanged: (_) {},
    );
    // Vector4 is float32-backed, hence the loose tolerances.
    // Add a red key halfway; every other channel must gain a stop there at
    // its interpolated value, not lose its endpoints.
    source.commit('r', [CurveKey(0, 0), CurveKey(0.5, 0.9), CurveKey(1, 1)]);

    final stops = source.gradient.stops;
    expect(stops.map((s) => s.t), [0, 0.5, 1]);
    expect(stops[1].color.x, closeTo(0.9, 1e-6), reason: 'the edited channel');
    expect(stops[1].color.y, closeTo(0.5, 1e-6), reason: 'resampled green');
    expect(stops[1].color.w, closeTo(0.5, 1e-6), reason: 'resampled alpha');
    expect(stops.first.color.x, 0);
    expect(stops.last.color.z, 1);
  });

  test('an empty gradient reports why there is nothing to edit', () {
    final source = GradientCurveSource(
      gradient: ColorGradient(const []),
      onChanged: (_) {},
    );
    expect(source.unavailableReason, isNotNull);
  });
}
