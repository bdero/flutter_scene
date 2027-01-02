// Covers the motion summary: what a channel's per-frame values say about
// speed, corners, holds, overshoot and a loop's seam.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/animation/motion_summary.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/clip_motion.dart';
import 'package:vector_math/vector_math.dart';

List<String> _codes(MotionSummary summary) => [
  for (final finding in summary.findings) finding.code,
];

AnimationClipResource _clip(
  List<AnimationCurveLane> lanes, {
  AnimationLoopMode loop = AnimationLoopMode.once,
  int? duration,
}) => AnimationClipResource(
  LocalId.parse('K9PF0VG000002'),
  name: 'Move',
  loop: loop,
  duration: duration,
  tracks: [
    AnimationTrackSpec(
      targetPath: 'Cube',
      property: AnimationTrackProperties.translation,
      data: KeyframedTrackData(lanes: lanes),
    ),
  ],
);

Map<String, Object?> _lane(Map<String, Object?> summary, [int lane = 0]) {
  final tracks = summary['tracks']! as List;
  final lanes = (tracks.single as Map)['lanes']! as List;
  return (lanes[lane] as Map).cast<String, Object?>();
}

List<String> _laneCodes(Map<String, Object?> lane) => [
  for (final finding in lane['findings']! as List)
    (finding as Map)['code']! as String,
];

void main() {
  group('summarizeMotion', () {
    test('a steady move has one speed and no findings', () {
      final summary = summarizeMotion([
        for (var f = 0; f <= 60; f++) f / 15,
      ], framesPerSecond: 60);
      expect(summary.firstFrame, 0);
      expect(summary.lastFrame, 60);
      expect(summary.startValue, 0);
      expect(summary.endValue, closeTo(4, 1e-9));
      expect(summary.travel, closeTo(4, 1e-9));
      expect(summary.peakSpeed, closeTo(4, 1e-9));
      expect(summary.startSpeed, closeTo(4, 1e-9));
      expect(summary.endSpeed, closeTo(4, 1e-9));
      expect(summary.turns, isEmpty);
      expect(summary.findings, isEmpty);
    });

    test('a corner is a velocity jump and a turn', () {
      final summary = summarizeMotion([
        for (var f = 0; f <= 60; f++) f <= 30 ? f / 30 : (60 - f) / 30,
      ], framesPerSecond: 60);
      expect(summary.maxFrame, 30);
      expect(summary.turns, [30]);
      expect(_codes(summary), ['motion.velocityJump']);
      expect(summary.findings.single.frames, [30, 30]);
      expect(summary.findings.single.amount, closeTo(4, 1e-9));
    });

    test('a smooth ease has no velocity jump', () {
      final summary = summarizeMotion([
        for (var f = 0; f <= 60; f++) (1 - math.cos(math.pi * f / 60)) / 2,
      ], framesPerSecond: 60);
      expect(summary.findings, isEmpty);
      expect(summary.startSpeed, lessThan(summary.peakSpeed * 0.1));
      expect(summary.endSpeed, lessThan(summary.peakSpeed * 0.1));
      expect(summary.peakSpeedFrame, closeTo(30, 1));
    });

    test('a still run inside a move is a hold', () {
      final summary = summarizeMotion([
        for (var f = 0; f <= 10; f++) f / 10,
        for (var f = 0; f < 20; f++) 1.0,
        for (var f = 1; f <= 10; f++) 1 + f / 10,
      ], framesPerSecond: 60);
      final hold = summary.findings.firstWhere((f) => f.code == 'motion.hold');
      expect(hold.frames, [10, 30]);
      expect(hold.amount, 20);
    });

    test('a channel that never moves reports nothing', () {
      final summary = summarizeMotion(
        List.filled(30, 2.5),
        framesPerSecond: 60,
      );
      expect(summary.findings, isEmpty);
      expect(summary.peakSpeed, 0);
      expect(summary.travel, 0);
    });

    test('a value past the keys either side of it is an overshoot', () {
      final summary = summarizeMotion(
        [0, 0.6, 1.2, 1.3, 1.1, 1],
        framesPerSecond: 60,
        keyFrames: [0, 5],
      );
      final overshoot = summary.findings.firstWhere(
        (f) => f.code == 'motion.overshoot',
      );
      expect(overshoot.frames, [0, 5]);
      expect(overshoot.amount, closeTo(0.3, 1e-9));
    });

    test('a loop that does not meet itself breaks at the seam', () {
      final open = summarizeMotion(
        [for (var f = 0; f <= 60; f++) f / 60],
        framesPerSecond: 60,
        loops: true,
      );
      expect(_codes(open), ['motion.loopSeam.value']);

      // Meets in value, but arrives falling and leaves rising.
      final kinked = summarizeMotion(
        [for (var f = 0; f <= 60; f++) math.sin(math.pi * f / 60)],
        framesPerSecond: 60,
        loops: true,
      );
      expect(_codes(kinked), ['motion.loopSeam.velocity']);

      final closed = summarizeMotion(
        [for (var f = 0; f <= 60; f++) math.sin(2 * math.pi * f / 60)],
        framesPerSecond: 60,
        loops: true,
      );
      expect(closed.findings, isEmpty);
    });

    test('frames count from the first frame given', () {
      final summary = summarizeMotion(
        [0, 1, 2, 1],
        framesPerSecond: 30,
        firstFrame: 100,
      );
      expect(summary.firstFrame, 100);
      expect(summary.lastFrame, 103);
      expect(summary.maxFrame, 102);
      expect(summary.turns, [102]);
      expect(summary.peakSpeed, 30);
    });

    test('no frames is refused', () {
      expect(
        () => summarizeMotion([], framesPerSecond: 60),
        throwsArgumentError,
      );
    });
  });

  group('summarizeClipMotion', () {
    test('linear keys read as a steady move', () {
      final summary = summarizeClipMotion(
        _clip([
          ScalarCurveLane(
            'x',
            keys: [
              ScalarKey(0, -2, interp: AnimationKeyInterp.linear),
              ScalarKey(60, 2, interp: AnimationKeyInterp.linear),
            ],
          ),
        ]),
      );
      expect(summary['name'], 'Move');
      expect(summary['frameRate'], [60, 1]);
      expect(summary['findingCount'], 0);
      final lane = _lane(summary);
      expect(lane['lane'], 'x');
      expect(lane['keys'], 2);
      expect(lane['frames'], [0, 60]);
      expect((lane['peakSpeed']! as Map)['value'], closeTo(4, 1e-6));
      expect(lane['startSpeed'], closeTo(4, 1e-6));
    });

    test('a looping clip that ends away from its start is flagged', () {
      final summary = summarizeClipMotion(
        _clip([
          ScalarCurveLane(
            'x',
            keys: [
              ScalarKey(0, 0, interp: AnimationKeyInterp.linear),
              ScalarKey(30, 3, interp: AnimationKeyInterp.linear),
            ],
          ),
        ], loop: AnimationLoopMode.loop),
      );
      expect(summary['findingCount'], 1);
      expect(_laneCodes(_lane(summary)), ['motion.loopSeam.value']);
    });

    test('a held key then a snap is a hold and a jump', () {
      final lane = _lane(
        summarizeClipMotion(
          _clip([
            ScalarCurveLane(
              'y',
              keys: [
                ScalarKey(0, 0, interp: AnimationKeyInterp.constant),
                ScalarKey(20, 1, interp: AnimationKeyInterp.linear),
                ScalarKey(40, 2, interp: AnimationKeyInterp.linear),
              ],
            ),
          ]),
        ),
      );
      expect(
        _laneCodes(lane),
        containsAll(['motion.hold', 'motion.velocityJump']),
      );
    });

    test('a handle that pulls past the next key is an overshoot', () {
      final lane = _lane(
        summarizeClipMotion(
          _clip([
            ScalarCurveLane(
              'x',
              keys: [
                ScalarKey(
                  0,
                  0,
                  interp: AnimationKeyInterp.bezier,
                  outTangent: const KeyTangent(10, 0),
                ),
                ScalarKey(
                  30,
                  1,
                  interp: AnimationKeyInterp.bezier,
                  inTangent: const KeyTangent(-10, 1.5),
                ),
              ],
            ),
          ]),
        ),
      );
      expect(_laneCodes(lane), contains('motion.overshoot'));
      expect((lane['max']! as Map)['value'], greaterThan(1.05));
    });

    test('a rotation is read as degrees turned', () {
      final lane = _lane(
        summarizeClipMotion(
          _clip([
            RotationCurveLane(
              keys: [
                RotationKey(
                  0,
                  Quaternion.identity(),
                  interp: AnimationKeyInterp.linear,
                ),
                RotationKey(
                  60,
                  Quaternion.axisAngle(Vector3(0, 1, 0), math.pi / 2),
                  interp: AnimationKeyInterp.linear,
                ),
              ],
            ),
          ]),
        ),
      );
      expect(lane['lane'], 'rotation');
      expect(lane['unit'], 'degrees turned');
      expect(lane['travel'], closeTo(90, 0.01));
      expect((lane['peakSpeed']! as Map)['value'], closeTo(90, 0.5));
      expect(lane.containsKey('min'), isFalse);
    });

    test('the clip duration extends the span past the last key', () {
      final lane = _lane(
        summarizeClipMotion(
          _clip([
            ScalarCurveLane(
              'x',
              keys: [
                ScalarKey(0, 0, interp: AnimationKeyInterp.linear),
                ScalarKey(30, 1, interp: AnimationKeyInterp.linear),
              ],
            ),
          ], duration: 90),
        ),
      );
      expect(lane['frames'], [0, 90]);
      expect(_laneCodes(lane), contains('motion.hold'));
    });

    test('track and lane narrow the summary', () {
      final clip = _clip([
        ScalarCurveLane('x', keys: [ScalarKey(0, 0), ScalarKey(10, 1)]),
        ScalarCurveLane('y', keys: [ScalarKey(0, 0), ScalarKey(10, 2)]),
      ]);
      final only = summarizeClipMotion(clip, track: 0, lane: 'y');
      final lanes = ((only['tracks']! as List).single as Map)['lanes']! as List;
      expect(lanes, hasLength(1));
      expect((lanes.single as Map)['lane'], 'y');
      expect(() => summarizeClipMotion(clip, track: 3), throwsArgumentError);
    });
  });
}
