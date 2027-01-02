/// Summaries of what an authored clip's curves do, lane by lane.
library;

import 'dart:math' as math;

import 'package:scene/scene.dart';
import 'package:scene_3d/src/animation/motion_summary.dart';
import 'package:scene_3d/src/fscene/realize/skin_animation.dart';
import 'package:vector_math/vector_math.dart';

/// Summarizes the motion of [clip], one entry for each lane of each track,
/// as JSON.
///
/// Each lane is read at every frame of the clip's grid, from its first key
/// to its last, or to the clip's duration when that is later. [track]
/// narrows the summary to one track by index and [lane] to one lane by name
/// (`x`, `y`, `z`, `rotation`). A rotation lane is summarized by the angle
/// it has turned through, in degrees.
///
/// Throws an [ArgumentError] when [track] is out of range.
Map<String, Object?> summarizeClipMotion(
  AnimationClipResource clip, {
  int? track,
  String? lane,
}) {
  if (track != null && (track < 0 || track >= clip.tracks.length)) {
    throw ArgumentError.value(
      track,
      'track',
      'The clip has ${clip.tracks.length} tracks',
    );
  }
  final rate = clip.frameRate;
  final loops = clip.loop == AnimationLoopMode.loop;
  final tracks = <Map<String, Object?>>[];
  var findings = 0;
  for (var index = 0; index < clip.tracks.length; index++) {
    if (track != null && track != index) continue;
    final spec = clip.tracks[index];
    final entry = <String, Object?>{
      'track': index,
      'property': spec.property,
      if (spec.target != null) 'target': spec.target!.toToken(),
      if (spec.targetPath.isNotEmpty) 'targetPath': spec.targetPath,
      if (spec.muted) 'muted': true,
    };
    final data = spec.data;
    if (data is! KeyframedTrackData) {
      // TODO(motion-summary-sampled): read a sampled track's payloads and
      // summarize each component as a lane.
      entry['skipped'] = 'A sampled track. Convert it to keys to summarize it.';
      tracks.add(entry);
      continue;
    }
    final lanes = <Map<String, Object?>>[];
    for (final curve in data.lanes) {
      final name = switch (curve) {
        ScalarCurveLane(lane: final name) => name,
        RotationCurveLane() => 'rotation',
        DiscreteCurveLane() => 'value',
      };
      if (lane != null && lane != name) continue;
      final summary = _summarizeLane(curve, rate, clip.duration, loops);
      if (summary == null) continue;
      findings += (summary['findings'] as List?)?.length ?? 0;
      lanes.add({'lane': name, ...summary});
    }
    entry['lanes'] = lanes;
    tracks.add(entry);
  }
  return {
    'clip': clip.id.toToken(),
    'name': clip.name,
    'frameRate': [rate.numerator, rate.denominator],
    if (clip.duration != null) 'duration': clip.duration,
    'loop': clip.loop.name,
    'findingCount': findings,
    'tracks': tracks,
  };
}

Map<String, Object?>? _summarizeLane(
  AnimationCurveLane lane,
  FrameRate rate,
  int? duration,
  bool loops,
) {
  switch (lane) {
    case ScalarCurveLane():
      if (lane.keys.isEmpty) return null;
      final first = lane.keys.first.frame;
      final last = math.max(lane.keys.last.frame, duration ?? 0);
      final curve = compileScalarLane(lane, rate);
      return {
        'keys': lane.keys.length,
        ...summarizeMotion(
          [
            for (var f = first; f <= last; f++)
              curve.evaluate(rate.secondsAt(f)),
          ],
          framesPerSecond: rate.framesPerSecond,
          firstFrame: first,
          keyFrames: [for (final key in lane.keys) key.frame],
          loops: loops,
        ).toJson(),
      };
    case RotationCurveLane():
      if (lane.keys.isEmpty) return null;
      final first = lane.keys.first.frame;
      final last = math.max(lane.keys.last.frame, duration ?? 0);
      final curve = compileRotationLane(lane, rate);
      final poses = <Quaternion>[];
      for (var f = first; f <= last; f++) {
        final pose = Quaternion.identity();
        curve.evaluate(rate.secondsAt(f), pose);
        poses.add(pose);
      }
      // The angle turned through so far, which only grows, so its speed is
      // the angular speed and a still run is a held pose.
      final turned = <double>[0];
      for (var i = 1; i < poses.length; i++) {
        turned.add(turned.last + _degreesBetween(poses[i - 1], poses[i]));
      }
      final summary = summarizeMotion(
        turned,
        framesPerSecond: rate.framesPerSecond,
        firstFrame: first,
        loops: loops,
        seamGap: _degreesBetween(poses.last, poses.first),
      ).toJson();
      return {
        'keys': lane.keys.length,
        'unit': 'degrees turned',
        // The extremes of a running total say nothing a reader wants.
        for (final entry in summary.entries)
          if (entry.key != 'min' && entry.key != 'max' && entry.key != 'turns')
            entry.key: entry.value,
      };
    case DiscreteCurveLane():
      if (lane.keys.isEmpty) return null;
      return {
        'keys': lane.keys.length,
        'frames': [lane.keys.first.frame, lane.keys.last.frame],
        'changes': [for (final key in lane.keys) key.frame],
      };
  }
}

// The angle of the rotation taking [a] to [b]. From the sine and cosine of
// its half, since the cosine alone loses a small angle to rounding.
double _degreesBetween(Quaternion a, Quaternion b) {
  final w = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z;
  final x = a.w * b.x - a.x * b.w - a.y * b.z + a.z * b.y;
  final y = a.w * b.y + a.x * b.z - a.y * b.w - a.z * b.x;
  final z = a.w * b.z - a.x * b.y + a.y * b.x - a.z * b.w;
  return 2 *
      math.atan2(math.sqrt(x * x + y * y + z * z), w.abs()) *
      180 /
      math.pi;
}
