// The injection pass seeds its 64 jittered samples per probe from a frame
// counter. A field that is invalidated and refilled has to be gathered from the
// same seeds as a field that was just created, or the same camera pose renders
// a different bounce after the reset.
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_world_3d/src/render/irradiance_field.dart';
import 'package:scene_world_3d/src/render/irradiance_pass.dart';
import 'package:scene_world_3d/src/render/irradiance_trace.dart';
import 'package:vector_math/vector_math.dart';

List<int> _seeds(IrradianceFieldState state, int frames) => [
  for (var i = 0; i < frames; i++) state.advanceSampleFrame(),
];

void main() {
  test('invalidate restarts the traced feed\'s ray rotations', () {
    List<List<double>> rotations(IrradianceTraceState state) => [
      for (var i = 0; i < 2; i++) state.nextRayRotation().storage.toList(),
    ];
    final firstRun = rotations(IrradianceTraceState());

    final state = IrradianceTraceState();
    rotations(state);
    rotations(state);
    state.invalidate();
    expect(rotations(state), firstRun);
  });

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

  group('IrradianceFieldState row schedule', () {
    final layout = IrradianceFieldLayout(Vector3(16, 16, 16));
    final placement = IrradianceGridPlacement(
      anchor: Vector3.zero(),
      spacing: Vector3(1, 1, 1),
    );
    // Two tile rows per frame, so the schedule walks several frames.
    final budget = layout.tilesPerRow * 2;

    // A field that finished its reset frame, as a running field is.
    IrradianceFieldState running() {
      final state = IrradianceFieldState()
        ..adoptPlacement(layout, placement)
        ..finishBlend();
      return state;
    }

    List<(int, int)> rows(IrradianceFieldState state, int frames) => [
      for (var i = 0; i < frames; i++) state.scheduleRows(budget),
    ];

    test('the layout has room for several budgeted frames', () {
      expect(layout.tileRows, greaterThan(8));
    });

    test('a fresh field walks the rows from zero', () {
      final firstRun = rows(running(), 4);
      expect(firstRun.first, (0, 2));
      expect(firstRun, [(0, 2), (2, 4), (4, 6), (6, 8)]);
    });

    test('invalidate restarts the row walk of a fresh field', () {
      final firstRun = rows(running(), 4);
      final state = running();
      rows(state, 5);
      state.invalidate();
      // The reset frame refreshes everything and leaves the cursor alone.
      expect(state.scheduleRows(budget), (0, layout.tileRows));
      state.finishBlend();
      expect(rows(state, 4), firstRun);
    });

    test('a changed probe spacing restarts the row walk', () {
      final firstRun = rows(running(), 4);
      final state = running();
      rows(state, 5);
      state.adoptPlacement(
        layout,
        IrradianceGridPlacement(
          anchor: Vector3.zero(),
          spacing: Vector3(2, 2, 2),
        ),
      );
      expect(state.resetPending, isTrue);
      expect(state.sampleFrame, 0);
      state.finishBlend();
      expect(rows(state, 4), firstRun);
    });

    test('a changed layout restarts the row walk', () {
      final firstRun = rows(running(), 4);
      final state = running();
      rows(state, 5);
      state.adoptPlacement(IrradianceFieldLayout(Vector3(8, 8, 8)), placement);
      expect(state.resetPending, isTrue);
      state.adoptPlacement(layout, placement);
      state.finishBlend();
      expect(rows(state, 4), firstRun);
    });
  });

  group('IrradianceFieldState seed wrap', () {
    test('the counter wraps at 4096', () {
      final state = IrradianceFieldState();
      for (var i = 0; i < 4095; i++) {
        state.advanceSampleFrame();
      }
      expect(state.sampleFrame, 4095);
      expect(state.advanceSampleFrame(), 0);
      expect(state.advanceSampleFrame(), 1);
    });
  });
}
