/// Working out a sequence's anchored times, its length, and whether it is
/// well formed.
library;

import 'package:scene/src/id.dart';
import 'package:scene/src/scene_document.dart';
import 'package:scene/src/specs.dart';

/// A sequence whose anchors cannot be resolved, naming the one at fault.
/// {@category Documents}
class SequenceAnchorException implements Exception {
  /// Creates the exception with [message].
  SequenceAnchorException(this.message);

  /// What is wrong, naming the anchor and where it is used.
  final String message;

  @override
  String toString() => 'SequenceAnchorException: $message';
}

/// Returns [sequence] with the frame of every anchored time recomputed from
/// what it follows.
///
/// Run after any edit that moves a marker, a block or a cue. A time with no
/// anchor is left alone, and when nothing moves the sequence comes back
/// unchanged, the same object.
///
/// Throws a [SequenceAnchorException] for an anchor that names nothing, is
/// misspelled, or follows itself through other anchors.
/// {@category Documents}
SequenceResource resolveSequenceTimes(SequenceResource sequence) {
  final markers = {for (final m in sequence.markers) m.name: m};
  final blocks = <String, SequenceBlock>{
    for (final track in sequence.tracks)
      if (track is SequenceBlockTrack)
        for (final block in track.blocks) block.id: block,
  };
  final cues = {for (final cue in sequence.transcript) cue.id: cue};

  // Resolved frames by what owns the time, and what is being resolved now,
  // to catch a time that follows itself.
  final markerFrames = <String, int>{};
  final blockStarts = <String, int>{};
  final visiting = <String>{};

  late int Function(SequenceTime time, String owner) resolve;

  int markerFrame(String name, String usedBy) {
    final known = markerFrames[name];
    if (known != null) return known;
    final marker = markers[name];
    if (marker == null) {
      throw SequenceAnchorException(
        '$usedBy follows a marker "$name" that does not exist',
      );
    }
    return markerFrames[name] = resolve(marker.time, 'marker "$name"');
  }

  int blockStart(String id, String usedBy) {
    final known = blockStarts[id];
    if (known != null) return known;
    final block = blocks[id];
    if (block == null) {
      throw SequenceAnchorException(
        '$usedBy follows a block "$id" that does not exist',
      );
    }
    return blockStarts[id] = resolve(block.start, 'block "$id"');
  }

  int edge(
    String what,
    String part,
    int start,
    int end,
    String usedBy,
    String anchor,
  ) => switch (part) {
    'start' => start,
    'end' => end,
    _ => throw SequenceAnchorException(
      '$usedBy has the anchor "$anchor", which must end in .start or .end',
    ),
  };

  resolve = (time, owner) {
    final anchor = time.anchor;
    if (anchor == null) return time.frame;
    if (!visiting.add(owner)) {
      throw SequenceAnchorException(
        'The anchor of $owner follows itself, through '
        '${visiting.join(', ')}',
      );
    }
    try {
      final colon = anchor.indexOf(':');
      final kind = colon < 0 ? '' : anchor.substring(0, colon);
      final rest = colon < 0 ? '' : anchor.substring(colon + 1);
      final int base;
      switch (kind) {
        case 'marker':
          base = markerFrame(rest, owner);
        case 'block':
          final dot = rest.lastIndexOf('.');
          if (dot <= 0) {
            throw SequenceAnchorException(
              '$owner has the anchor "$anchor", which must end in .start or .end',
            );
          }
          final id = rest.substring(0, dot);
          final start = blockStart(id, owner);
          base = edge(
            'block',
            rest.substring(dot + 1),
            start,
            start + blocks[id]!.duration,
            owner,
            anchor,
          );
        case 'cue':
          final dot = rest.lastIndexOf('.');
          final cue = dot <= 0 ? null : cues[rest.substring(0, dot)];
          if (cue == null) {
            throw SequenceAnchorException(
              '$owner follows "$anchor", and the transcript has no such cue',
            );
          }
          base = edge(
            'cue',
            rest.substring(dot + 1),
            cue.start,
            cue.end,
            owner,
            anchor,
          );
        case 'word':
          final parts = rest.split('.');
          final cue = parts.length == 3 ? cues[parts[0]] : null;
          final index = parts.length == 3 ? int.tryParse(parts[1]) : null;
          if (cue == null ||
              index == null ||
              index < 0 ||
              index >= cue.words.length) {
            throw SequenceAnchorException(
              '$owner follows "$anchor", and the transcript has no such word',
            );
          }
          final word = cue.words[index];
          base = edge('word', parts[2], word.start, word.end, owner, anchor);
        default:
          throw SequenceAnchorException(
            '$owner has the anchor "$anchor", which must begin with marker:, '
            'block:, cue: or word:',
          );
      }
      return base + time.offset;
    } finally {
      visiting.remove(owner);
    }
  };

  var changed = false;
  SequenceTime settle(SequenceTime time, int frame) {
    if (time.frame == frame) return time;
    changed = true;
    return time.withFrame(frame);
  }

  final newMarkers = [
    for (final marker in sequence.markers)
      () {
        final time = settle(
          marker.time,
          markerFrame(marker.name, 'marker "${marker.name}"'),
        );
        return identical(time, marker.time)
            ? marker
            : marker.copyWith(time: time);
      }(),
  ];
  final newTracks = <SequenceTrack>[
    for (final track in sequence.tracks)
      if (track is SequenceBlockTrack)
        () {
          var moved = false;
          final newBlocks = [
            for (final block in track.blocks)
              () {
                final time = settle(
                  block.start,
                  blockStart(block.id, 'block "${block.id}"'),
                );
                if (identical(time, block.start)) return block;
                moved = true;
                return block.copyWith(start: time);
              }(),
          ];
          return moved ? track.copyWith(blocks: newBlocks) : track;
        }()
      else
        track,
  ];
  if (!changed) return sequence;
  return sequence.copyWith(markers: newMarkers, tracks: newTracks);
}

/// The frame after the last thing on [sequence]'s timeline, the end of its
/// last block, its last key and its last marker. What [SequenceResource]
/// with no duration runs to.
/// {@category Documents}
int sequenceContentEnd(SequenceResource sequence) {
  var end = 0;
  void reach(int frame) {
    if (frame > end) end = frame;
  }

  for (final track in sequence.tracks) {
    switch (track) {
      case SequenceBlockTrack(:final blocks):
        for (final block in blocks) {
          reach(block.end);
        }
      case SequenceCurveTrack(:final spec):
        if (spec.data case KeyframedTrackData(:final lanes)) {
          for (final lane in lanes) {
            final last = switch (lane) {
              ScalarCurveLane(:final keys) =>
                keys.isEmpty ? 0 : keys.last.frame,
              RotationCurveLane(:final keys) =>
                keys.isEmpty ? 0 : keys.last.frame,
              DiscreteCurveLane(:final keys) =>
                keys.isEmpty ? 0 : keys.last.frame,
            };
            reach(last);
          }
        }
    }
  }
  for (final marker in sequence.markers) {
    reach(marker.time.frame);
  }
  return end;
}

/// The length of [sequence] in frames, its own duration when it has one and
/// otherwise [sequenceContentEnd].
/// {@category Documents}
int sequenceDuration(SequenceResource sequence) =>
    sequence.duration ?? sequenceContentEnd(sequence);

/// What is wrong with [sequence], one sentence each, or nothing when it is
/// well formed. [document] lets block sources be checked too.
///
/// Anchors are checked by [resolveSequenceTimes], not here.
/// {@category Documents}
List<String> validateSequence(
  SequenceResource sequence, {
  SceneDocument? document,
}) {
  final problems = <String>[];
  // Records [problem] unless [ok].
  void expect(bool ok, String problem) {
    if (!ok) problems.add(problem);
  }

  final roles = <String>{};
  for (final role in sequence.roles) {
    expect(role.name.isNotEmpty, 'A role has no name');
    expect(roles.add(role.name), 'Two roles are named "${role.name}"');
    expect(
      SequenceRoleKinds.all.contains(role.kind),
      'Role "${role.name}" has the kind "${role.kind}", which is not one of '
      '${SequenceRoleKinds.all.join(', ')}',
    );
    final node = role.node;
    expect(
      node == null || document == null || document.nodes.containsKey(node),
      'Role "${role.name}" is bound to a node that does not exist',
    );
  }
  expect((sequence.duration ?? 0) >= 0, 'The duration is negative');

  final blockIds = <String>{};
  final driven = <String>{};
  for (var index = 0; index < sequence.tracks.length; index++) {
    final track = sequence.tracks[index];
    // A track that places sequences or media drives no node of its own.
    final needsRole =
        track is! SequenceBlockTrack ||
        !const {
          SequenceBlockKinds.sequence,
          SequenceBlockKinds.audio,
          SequenceBlockKinds.footage,
        }.contains(track.kind);
    expect(
      roles.contains(track.role) || (track.role.isEmpty && !needsRole),
      'Track $index names the role "${track.role}", which is not declared',
    );
    if (track is SequenceCurveTrack) {
      final spec = track.spec;
      final target = spec.target?.toToken() ?? spec.targetPath;
      expect(
        driven.add('${track.role}\n$target\n${spec.property}'),
        'Track $index is a second track driving ${spec.property} of one '
        'node under the role "${track.role}". Put its keys on the first',
      );
    }
    if (track is! SequenceBlockTrack) continue;
    expect(
      SequenceBlockKinds.all.contains(track.kind),
      'Track $index has the kind "${track.kind}", which is not one of '
      '${SequenceBlockKinds.all.join(', ')}',
    );
    for (final block in track.blocks) {
      final name = 'Block "${block.id}"';
      expect(block.id.isNotEmpty, 'A block on track $index has no id');
      expect(
        !block.id.contains('.') && !block.id.contains(':'),
        '$name has a dot or a colon in its id, which an anchor could not name',
      );
      expect(blockIds.add(block.id), 'Two blocks have the id "${block.id}"');
      expect(block.duration > 0, '$name has no length');
      expect(block.start.frame >= 0, '$name starts before frame 0');
      expect(
        block.timeScale > 0,
        '$name has a time scale of ${block.timeScale}, which must be above 0',
      );
      expect(
        block.weight >= 0 && block.weight <= 1,
        '$name has a weight outside 0 to 1',
      );
      expect(
        block.fadeIn >= 0 && block.fadeOut >= 0,
        '$name has a negative fade',
      );
      expect(
        block.duration <= 0 || block.fadeIn + block.fadeOut <= block.duration,
        '$name fades for longer than it lasts',
      );
      switch (track.kind) {
        case SequenceBlockKinds.clip || SequenceBlockKinds.sequence:
          final resource = block.resource;
          expect(resource != null, '$name names no ${track.kind}');
          if (resource == null || document == null) break;
          final found = document.resources[resource];
          expect(
            track.kind == SequenceBlockKinds.clip
                ? found is AnimationClipResource
                : found is SequenceResource,
            '$name names a resource that is not a ${track.kind}',
          );
          expect(
            found is! SequenceResource ||
                !_placesSequence(document, found, sequence.id, {}),
            '$name places the sequence inside itself',
          );
        case SequenceBlockKinds.component:
          expect(
            (block.component ?? '').isNotEmpty,
            '$name names no component type',
          );
        case SequenceBlockKinds.audio || SequenceBlockKinds.footage:
          expect((block.asset ?? '').isNotEmpty, '$name names no file');
      }
    }
  }

  final markers = <String>{};
  for (final marker in sequence.markers) {
    expect(marker.name.isNotEmpty, 'A marker has no name');
    expect(markers.add(marker.name), 'Two markers are named "${marker.name}"');
    expect(
      marker.time.frame >= 0,
      'Marker "${marker.name}" sits before frame 0',
    );
  }
  final parameters = {for (final p in sequence.parameters) p.name};
  for (final marker in sequence.markers) {
    if (marker.kind != SequenceMarkerKind.branch) continue;
    final target = marker.target;
    expect(
      target != null && markers.contains(target),
      'Marker "${marker.name}" branches to "${target ?? ''}", which is not a '
      'marker',
    );
    for (final condition in marker.conditions) {
      expect(
        parameters.contains(condition.param),
        'Marker "${marker.name}" tests the parameter "${condition.param}", '
        'which is not declared',
      );
    }
  }

  final cues = <String>{};
  for (final cue in sequence.transcript) {
    expect(cue.id.isNotEmpty, 'A cue has no id');
    expect(
      !cue.id.contains('.') && !cue.id.contains(':'),
      'Cue "${cue.id}" has a dot or a colon in its id, which an anchor could '
      'not name',
    );
    expect(cues.add(cue.id), 'Two cues have the id "${cue.id}"');
    expect(cue.end >= cue.start, 'Cue "${cue.id}" ends before it starts');
    expect(
      cue.words.every((word) => word.end >= word.start),
      'A word of cue "${cue.id}" ends before it starts',
    );
  }

  final outputs = <String>{};
  for (final output in sequence.outputs) {
    expect(outputs.add(output.name), 'Two outputs are named "${output.name}"');
    expect(
      output.width > 0 && output.height > 0,
      'Output "${output.name}" has no size',
    );
  }
  return problems;
}

// Whether [inner], or a sequence it places at any depth, is [outer].
bool _placesSequence(
  SceneDocument document,
  SequenceResource inner,
  LocalId outer,
  Set<LocalId> seen,
) {
  if (inner.id == outer) return true;
  if (!seen.add(inner.id)) return false;
  for (final track in inner.tracks) {
    if (track is! SequenceBlockTrack) continue;
    if (track.kind != SequenceBlockKinds.sequence) continue;
    for (final block in track.blocks) {
      final nested = document.resources[block.resource];
      if (nested is SequenceResource &&
          _placesSequence(document, nested, outer, seen)) {
        return true;
      }
    }
  }
  return false;
}

/// [sequence] with every id it holds passed through [remap], for placing a
/// document's resources into another.
/// {@category Documents}
SequenceResource remapSequence(
  SequenceResource sequence,
  LocalId Function(LocalId) remap,
) => sequence.copyWith(
  id: remap(sequence.id),
  roles: [
    for (final role in sequence.roles)
      role.node == null ? role : role.copyWith(node: remap(role.node!)),
  ],
  tracks: [
    for (final track in sequence.tracks)
      switch (track) {
        SequenceCurveTrack(:final spec) =>
          spec.target == null
              ? track
              : track.copyWith(
                  spec: spec.copyWith(target: remap(spec.target!)),
                ),
        SequenceBlockTrack(:final blocks) => track.copyWith(
          blocks: [
            for (final block in blocks)
              block.resource == null
                  ? block
                  : block.copyWith(resource: remap(block.resource!)),
          ],
        ),
      },
  ],
);
