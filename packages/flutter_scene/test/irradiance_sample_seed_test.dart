// The injection pass seeds its 64 jittered samples per probe from a frame
// counter. A field that is invalidated and refilled has to be gathered from the
// same seeds as a field that was just created, or the same camera pose renders
// a different bounce after the reset.
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_world_3d/src/render/irradiance_pass.dart';

List<int> _seeds(IrradianceFieldState state, int frames) => [
  for (var i = 0; i < frames; i++) state.advanceSampleFrame(),
];

void main() {
  group('IrradianceFieldState sample seeds', () {
    test('a fresh field starts its seed sequence from one', () {
      final state = IrradianceFieldState();
      expect(state.sampleFrame, 0);
      expect(_seeds(state, 3), [1, 2, 3]);
    });

    test('invalidate restarts the seed sequence of the first start', () {
      final fresh = IrradianceFieldState();
      final firstRun = _seeds(fresh, 5);

      final state = IrradianceFieldState();
      _seeds(state, 37);
      state.invalidate();
      expect(state.resetPending, isTrue);
      expect(state.sampleFrame, 0);
      expect(_seeds(state, 5), firstRun);
    });

    test('repeated invalidates keep landing on the same sequence', () {
      final state = IrradianceFieldState();
      final firstRun = _seeds(state, 4);
      for (var i = 0; i < 3; i++) {
        _seeds(state, 11 + i);
        state.invalidate();
        expect(_seeds(state, 4), firstRun);
      }
    });
  });
}
