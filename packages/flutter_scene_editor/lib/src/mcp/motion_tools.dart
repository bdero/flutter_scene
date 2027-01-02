/// Motion queries over the open document, for the editor's agent tools.
library;

import 'package:scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/clip_motion.dart';

/// Summarizes the motion of the clip [clip] names in [document], by id
/// token or by name, narrowed to one [track] and [lane] when given.
///
/// Throws an [ArgumentError] naming what did not match.
Map<String, Object?> clipMotionSummary(
  SceneDocument document, {
  required String clip,
  int? track,
  String? lane,
}) {
  AnimationClipResource? found;
  try {
    final resource = document.resources[LocalId.parse(clip)];
    if (resource is AnimationClipResource) found = resource;
  } on FormatException {
    // Not an id token, so a name.
  }
  if (found == null) {
    final named = [
      for (final resource in document.resources.values)
        if (resource is AnimationClipResource && resource.name == clip)
          resource,
    ];
    if (named.length > 1) {
      throw ArgumentError(
        '${named.length} clips are named "$clip". Pass one by id: '
        '${[for (final r in named) r.id.toToken()].join(', ')}',
      );
    }
    if (named.isNotEmpty) found = named.single;
  }
  if (found == null) throw ArgumentError('No animation clip matches "$clip"');
  return summarizeClipMotion(found, track: track, lane: lane);
}
