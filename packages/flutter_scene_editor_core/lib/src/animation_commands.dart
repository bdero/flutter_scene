/// The animation clip command set.
///
/// Every edit replaces the whole clip resource in one [ChangeRecord]
/// (old spec to new spec), so any keyframe edit, however bulky, is one
/// reversible step. Key lists ride [ParamType.jsonList] in the same shapes
/// the `.fscene` JSON uses (`{f, v, i, tin, tout}` scalar keys,
/// `{f, q, i, tin, tout}` rotation keys, `{f, v: <tagged value>}` discrete
/// keys, `{f, name, payload}` events). Every `f` is a whole frame on the
/// clip's frame rate, and a tangent is a `[df, dv]` pair with `df` in frames.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:scene/scene.dart' hide NodeChange;
import 'package:vector_math/vector_math.dart';

import 'change.dart';
import 'command.dart';
import 'params.dart';

part 'sequence_commands.dart';

AnimationClipResource _requireClip(CommandContext ctx, LocalId id) {
  final resource = ctx.document.resource(id);
  if (resource is! AnimationClipResource) {
    throw CommandException(
      'Resource is not an animation clip: ${id.toToken()}',
    );
  }
  return resource;
}

AnimationTrackSpec _requireTrack(AnimationClipResource clip, int index) {
  if (index < 0 || index >= clip.tracks.length) {
    throw CommandException(
      'Track index $index out of range (clip "${clip.name}" has '
      '${clip.tracks.length})',
    );
  }
  return clip.tracks[index];
}

AnimationClipResource _copyClip(
  AnimationClipResource clip, {
  String? name,
  FrameRate? frameRate,
  int? duration,
  bool clearDuration = false,
  AnimationLoopMode? loop,
  List<AnimationTrackSpec>? tracks,
  List<AnimationEventKey>? events,
}) => clip.copyWith(
  name: name,
  frameRate: frameRate,
  duration: duration,
  clearDuration: clearDuration,
  loop: loop,
  tracks: tracks,
  events: events,
);

AnimationTrackSpec _copyTrack(
  AnimationTrackSpec track, {
  LocalId? target,
  bool clearTarget = false,
  String? targetPath,
  bool? muted,
  bool? locked,
  AnimationTrackData? data,
}) => track.copyWith(
  target: target,
  clearTarget: clearTarget,
  targetPath: targetPath,
  muted: muted,
  locked: locked,
  data: data,
);

// Whether two tracks address the same node. Ids decide when both tracks
// carry one; otherwise the name paths do.
bool _sameTrackTarget(AnimationTrackSpec a, AnimationTrackSpec b) {
  if (a.target != null && b.target != null) return a.target == b.target;
  return a.targetPath == b.targetPath;
}

// Refuses a clip in which the track at [index] drives a property another
// track already drives.
void _rejectDoubleDriving(List<AnimationTrackSpec> tracks, int index) {
  final track = tracks[index];
  for (var i = 0; i < tracks.length; i++) {
    if (i == index) continue;
    final other = tracks[i];
    if (other.property != track.property) continue;
    if (!_sameTrackTarget(track, other)) continue;
    final where = track.targetPath.isEmpty ? 'the bind root' : track.targetPath;
    throw CommandException(
      'Track $i already drives ${track.property} on $where. A clip holds '
      'one track per property of a node.',
    );
  }
}

Transaction _replaceClip(
  String name,
  AnimationClipResource before,
  AnimationClipResource after,
) => Transaction(
  name: name,
  records: [
    ChangeRecord(
      targetId: before.id,
      slot: ChangeSlot.poolResource,
      oldValue: ResourceChange(before),
      newValue: ResourceChange(after),
    ),
  ],
);

// A frame number from a command param. JSON clients send whole doubles as
// readily as ints, so both are taken.
int _wholeFrame(Object? value, String what) {
  if (value is int) return value;
  if (value is double && value == value.roundToDouble()) return value.toInt();
  throw CommandException('$what must be a whole frame number, got $value');
}

int _keyFrame(Object? entry) {
  if (entry is! Map || !entry.containsKey('f')) {
    throw const CommandException(
      'A key needs "f", its frame on the clip\'s frame rate',
    );
  }
  final frame = _wholeFrame(entry['f'], 'A key\'s "f"');
  if (frame < 0) {
    throw const CommandException('A key cannot sit before frame 0');
  }
  return frame;
}

Set<int> _frameSet(Map<String, Object?> params) {
  final raw = params['frames'];
  if (raw is! List) throw const CommandException('frames must be a list');
  return {for (final f in raw) _wholeFrame(f, 'An entry of frames')};
}

FrameRate? _optionalFrameRate(Map<String, Object?> params) {
  final numerator = optionalInt(params, 'frameRate');
  final denominator = optionalInt(params, 'frameRateDenominator');
  if (numerator == null) {
    if (denominator == null) return null;
    throw const CommandException('frameRateDenominator needs frameRate');
  }
  if (numerator <= 0 || (denominator ?? 1) <= 0) {
    throw const CommandException('A frame rate must be positive');
  }
  return FrameRate(numerator, denominator ?? 1);
}

int? _optionalDuration(Map<String, Object?> params) {
  final duration = optionalInt(params, 'duration');
  if (duration != null && duration < 0) {
    throw const CommandException('A duration cannot be negative');
  }
  return duration;
}

// Moves [clip] onto [rate] with every key, event and the duration staying
// where it is in seconds. Fails when one of them falls between frames of the
// new grid.
AnimationClipResource _regrid(AnimationClipResource clip, FrameRate rate) {
  final from = clip.frameRate;
  if (rate == from) return clip;
  final up = rate.numerator * from.denominator;
  final down = rate.denominator * from.numerator;
  int move(int frame, String what) {
    final scaled = frame * up;
    if (scaled % down != 0) {
      throw CommandException(
        '$what at frame $frame ($from fps) falls between frames at $rate '
        'fps. Pick a rate that is a multiple of $from, or move it first.',
      );
    }
    return scaled ~/ down;
  }

  KeyTangent? handle(KeyTangent? t) =>
      t == null ? null : KeyTangent(t.df * up / down, t.dv);
  final tracks = <AnimationTrackSpec>[];
  for (var i = 0; i < clip.tracks.length; i++) {
    final track = clip.tracks[i];
    final data = track.data;
    if (data is! KeyframedTrackData) {
      tracks.add(track);
      continue;
    }
    final what = 'A key of track $i';
    tracks.add(
      _copyTrack(
        track,
        data: data.withLanes([
          for (final lane in data.lanes)
            switch (lane) {
              ScalarCurveLane() => lane.withKeys([
                for (final k in lane.keys)
                  k.copyWith(
                    frame: move(k.frame, what),
                    inTangent: handle(k.inTangent),
                    outTangent: handle(k.outTangent),
                  ),
              ]),
              RotationCurveLane() => lane.withKeys([
                for (final k in lane.keys)
                  k.copyWith(
                    frame: move(k.frame, what),
                    inTangent: handle(k.inTangent),
                    outTangent: handle(k.outTangent),
                  ),
              ]),
              DiscreteCurveLane() => lane.withKeys([
                for (final k in lane.keys)
                  k.copyWith(frame: move(k.frame, what)),
              ]),
            },
        ]),
      ),
    );
  }
  return clip.copyWith(
    frameRate: rate,
    duration: clip.duration == null
        ? null
        : move(clip.duration!, 'The duration'),
    tracks: tracks,
    events: [
      for (final e in clip.events)
        e.withFrame(move(e.frame, 'Event "${e.name}"')),
    ],
  );
}

AnimationKeyInterp _decodeInterp(Object? raw) => switch (raw) {
  null || 'auto' => AnimationKeyInterp.autoClamped,
  'linear' => AnimationKeyInterp.linear,
  'constant' => AnimationKeyInterp.constant,
  'bezier' => AnimationKeyInterp.bezier,
  _ => throw CommandException('Unknown key interpolation: $raw'),
};

KeyTangent? _decodeTangent(Object? raw) {
  if (raw == null) return null;
  if (raw is List && raw.length == 2 && raw[0] is num && raw[1] is num) {
    return KeyTangent((raw[0] as num).toDouble(), (raw[1] as num).toDouble());
  }
  throw const CommandException('A tangent is a [df, dv] pair');
}

ScalarKey _decodeScalarKey(Object? entry) {
  final map = entry as Map;
  final v = map['v'];
  if (v is! num) throw const CommandException('A scalar key needs numeric "v"');
  return ScalarKey(
    _keyFrame(entry),
    v.toDouble(),
    interp: _decodeInterp(map['i']),
    inTangent: _decodeTangent(map['tin']),
    outTangent: _decodeTangent(map['tout']),
  );
}

RotationKey _decodeRotationKey(Object? entry) {
  final map = entry as Map;
  final q = map['q'];
  if (q is! List || q.length != 4) {
    throw const CommandException('A rotation key needs "q": [x, y, z, w]');
  }
  return RotationKey(
    _keyFrame(entry),
    Quaternion(
      (q[0] as num).toDouble(),
      (q[1] as num).toDouble(),
      (q[2] as num).toDouble(),
      (q[3] as num).toDouble(),
    ),
    interp: _decodeInterp(map['i']),
    inTangent: _decodeTangent(map['tin']),
    outTangent: _decodeTangent(map['tout']),
  );
}

DiscreteKey _decodeDiscreteKey(Object? entry) {
  final map = entry as Map;
  return DiscreteKey(_keyFrame(entry), coercePropertyValue(map['v']));
}

List<T> _sortedKeys<T>(List<T> keys, int Function(T) time) {
  final sorted = List.of(keys)..sort((a, b) => time(a).compareTo(time(b)));
  return sorted;
}

// A lane holding [keys], keeping what the lane it replaces carries beyond
// its keys.
ScalarCurveLane _scalarLane(
  AnimationCurveLane? existing,
  String name,
  List<ScalarKey> keys,
) => existing is ScalarCurveLane
    ? existing.withKeys(keys)
    : ScalarCurveLane(name, keys: keys);

RotationCurveLane _rotationLane(
  AnimationCurveLane? existing,
  List<RotationKey> keys,
) => existing is RotationCurveLane
    ? existing.withKeys(keys)
    : RotationCurveLane(keys: keys);

DiscreteCurveLane _discreteLane(
  AnimationCurveLane? existing,
  List<DiscreteKey> keys,
) => existing is DiscreteCurveLane
    ? existing.withKeys(keys)
    : DiscreteCurveLane(keys: keys);

// Replaces (or creates) the named lane in a keyframed track's lane list.
String _laneName(AnimationCurveLane lane) => switch (lane) {
  ScalarCurveLane(:final lane) => lane,
  RotationCurveLane() => 'q',
  DiscreteCurveLane() => 'v',
};

const _scalarLaneNames = {'', 'x', 'y', 'z', 'w', 'r', 'g', 'b', 'a'};

// A sampled track holds imported payloads, which a key edit would throw
// away, so key edits take a keyframed track only.
KeyframedTrackData _requireKeyframed(AnimationTrackSpec track) {
  final data = track.data;
  if (data is KeyframedTrackData) return data;
  throw CommandException(
    'The ${track.property} track holds imported samples. Convert it with '
    'convertAnimationTrackToKeyframed before editing its keys.',
  );
}

// Refuses a lane the track cannot play. A quaternion is one lane, a stepped
// value one discrete lane, and anything else one scalar lane for each
// component, so the three kinds never share a track.
void _checkLane(AnimationTrackSpec track, String laneName) {
  final data = _requireKeyframed(track);
  final isRotation = track.property == AnimationTrackProperties.rotation;
  final isScalar =
      _scalarLaneNames.contains(laneName) || int.tryParse(laneName) != null;
  if (laneName != 'q' && laneName != 'v' && !isScalar) {
    throw CommandException(
      'Unknown lane "$laneName". A lane is "q" (a rotation), "v" (a stepped '
      'value), x, y, z, w, r, g, b, a, a morph target index, or empty for a '
      'plain number.',
    );
  }
  if (isRotation && laneName != 'q') {
    throw const CommandException(
      'A rotation track has one lane, "q", holding quaternion keys',
    );
  }
  String kind(String name) => name == 'q' || name == 'v' ? name : 'scalar';
  for (final lane in data.lanes) {
    final other = _laneName(lane);
    if (kind(other) != kind(laneName)) {
      throw CommandException(
        'The ${track.property} track already has lane "$other", which '
        'lane "$laneName" cannot share a track with',
      );
    }
  }
}

KeyframedTrackData _withLane(
  AnimationTrackSpec track,
  String laneName,
  AnimationCurveLane? Function(AnimationCurveLane? existing) build,
) {
  _checkLane(track, laneName);
  final data = track.data;
  final lanes = data is KeyframedTrackData
      ? List<AnimationCurveLane>.of(data.lanes)
      : <AnimationCurveLane>[];
  var index = -1;
  for (var i = 0; i < lanes.length; i++) {
    if (_laneName(lanes[i]) == laneName) {
      index = i;
      break;
    }
  }
  final built = build(index >= 0 ? lanes[index] : null);
  if (built == null) {
    if (index >= 0) lanes.removeAt(index);
  } else if (index >= 0) {
    lanes[index] = built;
  } else {
    lanes.add(built);
  }
  return data is KeyframedTrackData
      ? data.withLanes(lanes)
      : KeyframedTrackData(lanes: lanes);
}

final createAnimationClip = CommandEntry(
  name: 'createAnimationClip',
  doc: 'Create an animation clip resource.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'name', type: ParamType.string, label: 'Name'),
    ParamSpec(
      name: 'frameRate',
      type: ParamType.integer,
      label: 'Frame rate',
      description: 'The grid keys sit on, in frames a second (default 60)',
      required: false,
    ),
    ParamSpec(
      name: 'frameRateDenominator',
      type: ParamType.integer,
      label: 'Frame rate denominator',
      description: 'For a fractional rate, such as 30000 over 1001',
      required: false,
    ),
    ParamSpec(
      name: 'duration',
      type: ParamType.integer,
      label: 'Duration (frames)',
      required: false,
    ),
    ParamSpec(
      name: 'loop',
      type: ParamType.string,
      label: 'Loop (once|loop|pingPong)',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final loopName = optionalString(params, 'loop');
    final name = requireString(params, 'name');
    if (name.isEmpty) {
      throw const CommandException('A clip name cannot be empty.');
    }
    final clip = AnimationClipResource(
      ctx.document.newId(),
      name: name,
      frameRate: _optionalFrameRate(params) ?? FrameRate.fps60,
      duration: _optionalDuration(params),
      loop: loopName == null
          ? AnimationLoopMode.loop
          : AnimationLoopMode.values.asNameMap()[loopName] ??
                (throw CommandException('Unknown loop mode: $loopName')),
    );
    return Transaction(
      name: 'Create animation clip',
      records: [
        ChangeRecord(
          targetId: clip.id,
          slot: ChangeSlot.poolResource,
          oldValue: const ResourceChange(null),
          newValue: ResourceChange(clip),
        ),
      ],
    );
  },
);

final setAnimationClipMetadata = CommandEntry(
  name: 'setAnimationClipMetadata',
  doc:
      'Rename a clip or change its frame rate, duration or loop mode. A new '
      'frame rate keeps every key where it is in seconds, and is refused '
      'when a key would fall between frames.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(
      name: 'name',
      type: ParamType.string,
      label: 'Name',
      required: false,
    ),
    ParamSpec(
      name: 'frameRate',
      type: ParamType.integer,
      label: 'Frame rate',
      required: false,
    ),
    ParamSpec(
      name: 'frameRateDenominator',
      type: ParamType.integer,
      label: 'Frame rate denominator',
      required: false,
    ),
    ParamSpec(
      name: 'duration',
      type: ParamType.integer,
      label: 'Duration (frames)',
      description: 'Counted on the frame rate this call leaves the clip with',
      required: false,
    ),
    ParamSpec(
      name: 'clearDuration',
      type: ParamType.boolean,
      label: 'Clear duration',
      required: false,
    ),
    ParamSpec(
      name: 'loop',
      type: ParamType.string,
      label: 'Loop (once|loop|pingPong)',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final loopName = optionalString(params, 'loop');
    final name = optionalString(params, 'name');
    if (name != null && name.isEmpty) {
      throw const CommandException('A clip name cannot be empty.');
    }
    final rate = _optionalFrameRate(params);
    final clearDuration = optionalBool(params, 'clearDuration') ?? false;
    if (name == null &&
        rate == null &&
        loopName == null &&
        !clearDuration &&
        _optionalDuration(params) == null) {
      throw const CommandException(
        'Give a name, frameRate, duration, clearDuration or loop to change',
      );
    }
    final edit = _replaceClip(
      'Edit animation clip',
      clip,
      _copyClip(
        rate == null ? clip : _regrid(clip, rate),
        name: name,
        duration: _optionalDuration(params),
        clearDuration: clearDuration,
        loop: loopName == null
            ? null
            : AnimationLoopMode.values.asNameMap()[loopName] ??
                  (throw CommandException('Unknown loop mode: $loopName')),
      ),
    );
    if (name == null || name == clip.name) return edit;
    // A player autoplays by clip name, so a rename carries along every
    // player that lists this clip and autoplays it.
    return Transaction(
      name: 'Rename animation clip',
      records: [
        ...edit.records,
        for (final node in ctx.document.nodes.values)
          if (_renamedAutoplay(node, clip, name) case final components?)
            ChangeRecord(
              targetId: node.id,
              slot: ChangeSlot.components,
              oldValue: ComponentListChange(List.of(node.components)),
              newValue: ComponentListChange(components),
            ),
      ],
    );
  },
);

// [node]'s components with each player that lists [clip] and autoplays it
// switched to [name], or null when none does.
List<ComponentSpec>? _renamedAutoplay(
  NodeSpec node,
  AnimationClipResource clip,
  String name,
) {
  bool autoplaysClip(ComponentSpec component) {
    if (component.type != 'animationPlayer') return false;
    final autoplay = component.properties['autoplay'];
    final clips = component.properties['clips'];
    return autoplay is StringValue &&
        autoplay.value == clip.name &&
        clips is ListValue &&
        clips.values.any((v) => v is ResourceRefValue && v.id == clip.id);
  }

  if (!node.components.any(autoplaysClip)) return null;
  return [
    for (final component in node.components)
      if (autoplaysClip(component))
        ComponentSpec(
          component.type,
          properties: {...component.properties, 'autoplay': StringValue(name)},
          unknown: component.unknown,
        )
      else
        component,
  ];
}

final addAnimationTrack = CommandEntry(
  name: 'addAnimationTrack',
  doc:
      'Add an empty keyframed track to a clip. The property path is where '
      'the value sits on the node, "transform.trs.t", "transform.trs.r", '
      '"transform.trs.s", "visible", "weights", '
      '"components.<type>.<prop>", or "material.<key>".',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'property', type: ParamType.string, label: 'Property'),
    ParamSpec(
      name: 'target',
      type: ParamType.nodeRef,
      label: 'Target node',
      required: false,
    ),
    ParamSpec(
      name: 'path',
      type: ParamType.string,
      label: 'Target path',
      description: 'Name path from the playing node (empty = the node itself)',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final target = optionalNodeId(params, 'target');
    var path = optionalString(params, 'path') ?? '';
    if (target != null) {
      final node = ctx.document.node(target);
      if (node == null) {
        throw CommandException('Node not found: ${target.toToken()}');
      }
      if (path.isEmpty) path = node.name;
    }
    final property = requireString(params, 'property');
    if (AnimationTrackProperties.invalidReason(property) case final reason?) {
      throw CommandException(reason);
    }
    final tracks = List.of(clip.tracks)
      ..add(
        AnimationTrackSpec(
          target: target,
          targetPath: path,
          property: property,
          data: KeyframedTrackData(),
        ),
      );
    _rejectDoubleDriving(tracks, tracks.length - 1);
    return _replaceClip(
      'Add animation track',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final removeAnimationTrack = CommandEntry(
  name: 'removeAnimationTrack',
  doc: 'Remove a track (by index) from a clip.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    _requireTrack(clip, index);
    final tracks = List.of(clip.tracks)..removeAt(index);
    return _replaceClip(
      'Remove animation track',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final setAnimationTrackFlags = CommandEntry(
  name: 'setAnimationTrackFlags',
  doc: 'Mute or lock a track.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'muted',
      type: ParamType.boolean,
      label: 'Muted',
      required: false,
    ),
    ParamSpec(
      name: 'locked',
      type: ParamType.boolean,
      label: 'Locked',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    final muted = optionalBool(params, 'muted');
    final locked = optionalBool(params, 'locked');
    if (muted == null && locked == null) {
      throw const CommandException('Give muted, locked, or both');
    }
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, muted: muted, locked: locked);
    return _replaceClip(
      'Set track flags',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final setAnimationTrackBinding = CommandEntry(
  name: 'setAnimationTrackBinding',
  doc: 'Rebind a track to another target node or name path.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'target',
      type: ParamType.nodeRef,
      label: 'Target node',
      required: false,
    ),
    ParamSpec(
      name: 'clearTarget',
      type: ParamType.boolean,
      label: 'Clear target id',
      required: false,
    ),
    ParamSpec(
      name: 'path',
      type: ParamType.string,
      label: 'Target path',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    final target = optionalNodeId(params, 'target');
    if (target != null && ctx.document.node(target) == null) {
      throw CommandException('Node not found: ${target.toToken()}');
    }
    final clearTarget = optionalBool(params, 'clearTarget') ?? false;
    final path = optionalString(params, 'path');
    if (target == null && !clearTarget && path == null) {
      throw const CommandException('Give a target, a path, or clearTarget');
    }
    if (target != null && clearTarget) {
      throw const CommandException('Give a target or clearTarget, not both');
    }
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(
        track,
        target: target,
        clearTarget: clearTarget,
        targetPath: path,
      );
    _rejectDoubleDriving(tracks, index);
    return _replaceClip(
      'Rebind animation track',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

/// Lane names: `x`/`y`/`z`/`w` (vectors), `r`/`g`/`b`/`a` (colors), `''`
/// (scalars), a morph target index (`0`, `1`, ...), `q` (the rotation lane,
/// rotation keys), or `v` (the discrete lane, tagged property values).
final setAnimationKeys = CommandEntry(
  name: 'setAnimationKeys',
  doc:
      'Replace one lane\'s keys wholesale (insert, move, retime, and tangent '
      'edits all land through this). An empty list removes the lane.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'lane',
      type: ParamType.string,
      label: 'Lane',
      required: false,
    ),
    ParamSpec(name: 'keys', type: ParamType.jsonList, label: 'Keys'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final laneName = optionalString(params, 'lane') ?? '';
    final raw = params['keys'];
    if (raw is! List) {
      throw const CommandException('keys must be a list');
    }
    // TODO(animation-unknown-keys): a key this replaces loses fields the
    // engine does not know; carry them when the new key sits on its frame.
    final seen = <int>{};
    for (final entry in raw) {
      final frame = _keyFrame(entry);
      if (!seen.add(frame)) {
        throw CommandException('Two keys sit on frame $frame');
      }
    }
    AnimationCurveLane? build(AnimationCurveLane? existing) {
      if (raw.isEmpty) return null;
      if (laneName == 'q') {
        return _rotationLane(
          existing,
          _sortedKeys(raw.map(_decodeRotationKey).toList(), (k) => k.frame),
        );
      }
      if (laneName == 'v') {
        return _discreteLane(
          existing,
          _sortedKeys(raw.map(_decodeDiscreteKey).toList(), (k) => k.frame),
        );
      }
      return _scalarLane(
        existing,
        laneName,
        _sortedKeys(raw.map(_decodeScalarKey).toList(), (k) => k.frame),
      );
    }

    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: _withLane(track, laneName, build));
    return _replaceClip(
      'Set animation keys',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final insertAnimationKey = CommandEntry(
  name: 'insertAnimationKey',
  doc:
      'Insert (or replace) one key on a lane at its frame. The key shape '
      'matches setAnimationKeys entries.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'lane',
      type: ParamType.string,
      label: 'Lane',
      required: false,
    ),
    ParamSpec(name: 'key', type: ParamType.propertyMap, label: 'Key'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final laneName = optionalString(params, 'lane') ?? '';
    final raw = params['key'];
    if (raw is! Map) throw const CommandException('key must be an object');
    final frame = _keyFrame(raw);
    final data = _withLane(track, laneName, (existing) {
      if (laneName == 'q') {
        final keys = existing is RotationCurveLane
            ? List.of(existing.keys)
            : <RotationKey>[];
        keys.removeWhere((k) => k.frame == frame);
        keys.add(_decodeRotationKey(raw));
        return _rotationLane(existing, _sortedKeys(keys, (k) => k.frame));
      }
      if (laneName == 'v') {
        final keys = existing is DiscreteCurveLane
            ? List.of(existing.keys)
            : <DiscreteKey>[];
        keys.removeWhere((k) => k.frame == frame);
        keys.add(_decodeDiscreteKey(raw));
        return _discreteLane(existing, _sortedKeys(keys, (k) => k.frame));
      }
      final keys = existing is ScalarCurveLane
          ? List.of(existing.keys)
          : <ScalarKey>[];
      keys.removeWhere((k) => k.frame == frame);
      keys.add(_decodeScalarKey(raw));
      return _scalarLane(existing, laneName, _sortedKeys(keys, (k) => k.frame));
    });
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: data);
    return _replaceClip(
      'Insert animation key',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final deleteAnimationKeys = CommandEntry(
  name: 'deleteAnimationKeys',
  doc:
      'Delete the keys on the given frames, from one lane or, with no lane '
      'given, from every lane of the track. Each frame must hold a key.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'lane',
      type: ParamType.string,
      label: 'Lane',
      required: false,
    ),
    ParamSpec(name: 'frames', type: ParamType.jsonList, label: 'Frames'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final laneName = optionalString(params, 'lane');
    final frames = _frameSet(params);
    final data = _requireKeyframed(track);
    if (laneName != null) _checkLane(track, laneName);
    final hit = <int>{};
    List<T> kept<T>(List<T> keys, int Function(T) frameOf) {
      final out = <T>[];
      for (final key in keys) {
        if (frames.contains(frameOf(key))) {
          hit.add(frameOf(key));
        } else {
          out.add(key);
        }
      }
      return out;
    }

    final lanes = <AnimationCurveLane>[];
    for (final lane in data.lanes) {
      if (laneName != null && _laneName(lane) != laneName) {
        lanes.add(lane);
        continue;
      }
      final next = switch (lane) {
        ScalarCurveLane() => lane.withKeys(kept(lane.keys, (k) => k.frame)),
        RotationCurveLane() => lane.withKeys(kept(lane.keys, (k) => k.frame)),
        DiscreteCurveLane() => lane.withKeys(kept(lane.keys, (k) => k.frame)),
      };
      final empty = switch (next) {
        ScalarCurveLane(:final keys) => keys.isEmpty,
        RotationCurveLane(:final keys) => keys.isEmpty,
        DiscreteCurveLane(:final keys) => keys.isEmpty,
      };
      if (!empty) lanes.add(next);
    }
    _requireEveryFrameHit(frames, hit, index, laneName);
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: data.withLanes(lanes));
    return _replaceClip(
      'Delete animation keys',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

// A frame named by a caller that holds no key is a mistake to report, not a
// request that happens to change nothing.
void _requireEveryFrameHit(
  Set<int> frames,
  Set<int> hit,
  int track,
  String? laneName,
) {
  final missing = frames.difference(hit).toList()..sort();
  if (missing.isEmpty) return;
  throw CommandException(
    'No key on frame ${missing.join(', ')} of track $track'
    '${laneName == null ? '' : ', lane "$laneName"'}',
  );
}

// Inserts or replaces a scalar key at [frame] on [laneName], preserving
// nothing from any existing key on that frame.
ScalarCurveLane _keyedScalarLane(
  AnimationCurveLane? existing,
  String laneName,
  int frame,
  double value,
) {
  final keys = existing is ScalarCurveLane
      ? List.of(existing.keys)
      : <ScalarKey>[];
  keys.removeWhere((k) => k.frame == frame);
  keys.add(ScalarKey(frame, value));
  return _scalarLane(existing, laneName, _sortedKeys(keys, (k) => k.frame));
}

final keyAnimationValue = CommandEntry(
  name: 'keyAnimationValue',
  doc:
      'Key a whole property value on a frame, writing every lane it spans in '
      'one undoable step. The value shape follows the property: a number, '
      'a bool or string (discrete), `{x, y, z}`, `{x, y, z, w}` (a rotation '
      'quaternion on transform.trs.r, vec4 lanes otherwise), or '
      '`{r, g, b, a}`.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(name: 'frame', type: ParamType.integer, label: 'Frame'),
    ParamSpec(name: 'value', type: ParamType.propertyMap, label: 'Value'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final frame = requireInt(params, 'frame');
    if (frame < 0) {
      throw const CommandException('A key cannot sit before frame 0');
    }
    final value = params['value'];
    var data = _requireKeyframed(track);
    KeyframedTrackData scalarLanes(Map<String, double> components) {
      var next = data;
      for (final entry in components.entries) {
        next = _withLane(
          _copyTrack(track, data: next),
          entry.key,
          (existing) =>
              _keyedScalarLane(existing, entry.key, frame, entry.value),
        );
      }
      return next;
    }

    double component(Map<Object?, Object?> map, String key) {
      final v = map[key];
      if (v is! num) {
        throw CommandException('value needs numeric "$key"');
      }
      return v.toDouble();
    }

    switch (value) {
      case num():
        data = scalarLanes({'': value.toDouble()});
      case bool() || String():
        data = _withLane(track, 'v', (existing) {
          final keys = existing is DiscreteCurveLane
              ? List.of(existing.keys)
              : <DiscreteKey>[];
          keys.removeWhere((k) => k.frame == frame);
          keys.add(DiscreteKey(frame, coercePropertyValue(value)));
          return _discreteLane(existing, _sortedKeys(keys, (k) => k.frame));
        });
      case Map() when value.containsKey('r'):
        data = scalarLanes({
          'r': component(value, 'r'),
          'g': component(value, 'g'),
          'b': component(value, 'b'),
          if (value.containsKey('a')) 'a': component(value, 'a'),
        });
      case Map()
          when value.containsKey('w') &&
              track.property == AnimationTrackProperties.rotation:
        data = _withLane(track, 'q', (existing) {
          final keys = existing is RotationCurveLane
              ? List.of(existing.keys)
              : <RotationKey>[];
          keys.removeWhere((k) => k.frame == frame);
          keys.add(
            RotationKey(
              frame,
              Quaternion(
                component(value, 'x'),
                component(value, 'y'),
                component(value, 'z'),
                component(value, 'w'),
              ),
            ),
          );
          return _rotationLane(existing, _sortedKeys(keys, (k) => k.frame));
        });
      case Map() when value.containsKey('w'):
        data = scalarLanes({
          'x': component(value, 'x'),
          'y': component(value, 'y'),
          'z': component(value, 'z'),
          'w': component(value, 'w'),
        });
      case Map() when value.containsKey('z'):
        data = scalarLanes({
          'x': component(value, 'x'),
          'y': component(value, 'y'),
          'z': component(value, 'z'),
        });
      case Map() when value.containsKey('x'):
        data = scalarLanes({
          'x': component(value, 'x'),
          'y': component(value, 'y'),
        });
      default:
        throw const CommandException('Unsupported value shape for keying');
    }
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: data);
    return _replaceClip(
      'Key animation value',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final moveAnimationKeys = CommandEntry(
  name: 'moveAnimationKeys',
  doc:
      'Shift the keys on the given frames by a whole number of frames across '
      'every lane of a track, in one undoable step. A key lands no earlier '
      'than frame 0, and a moved key replaces one already on its new frame.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(name: 'frames', type: ParamType.jsonList, label: 'Frames'),
    ParamSpec(name: 'delta', type: ParamType.integer, label: 'Delta (frames)'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final frames = _frameSet(params);
    final delta = requireInt(params, 'delta');
    int shifted(int frame) {
      final next = frames.contains(frame) ? frame + delta : frame;
      return next < 0 ? 0 : next;
    }

    // Keys stay one to a frame. Where a moved key lands on another, the
    // moved one wins, and of two moved keys the later.
    final hit = <int>{};
    List<T> settle<T>(
      List<T> keys,
      int Function(T) frameOf,
      T Function(T) move,
    ) {
      final byFrame = <int, T>{};
      for (final key in keys) {
        if (!frames.contains(frameOf(key))) byFrame[frameOf(key)] = key;
      }
      for (final key in keys) {
        if (!frames.contains(frameOf(key))) continue;
        hit.add(frameOf(key));
        final moved = move(key);
        byFrame[frameOf(moved)] = moved;
      }
      return _sortedKeys(byFrame.values.toList(), frameOf);
    }

    final data = track.data;
    if (data is! KeyframedTrackData) {
      throw const CommandException('Only keyframed tracks support key moves');
    }
    final lanes = [
      for (final lane in data.lanes)
        switch (lane) {
          ScalarCurveLane() => lane.withKeys(
            settle(
              lane.keys,
              (k) => k.frame,
              (k) => k.copyWith(frame: shifted(k.frame)),
            ),
          ),
          RotationCurveLane() => lane.withKeys(
            settle(
              lane.keys,
              (k) => k.frame,
              (k) => k.copyWith(frame: shifted(k.frame)),
            ),
          ),
          DiscreteCurveLane() => lane.withKeys(
            settle(
              lane.keys,
              (k) => k.frame,
              (k) => k.copyWith(frame: shifted(k.frame)),
            ),
          ),
        },
    ];
    _requireEveryFrameHit(frames, hit, index, null);
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: data.withLanes(lanes));
    return _replaceClip(
      'Move animation keys',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final setAnimationEvents = CommandEntry(
  name: 'setAnimationEvents',
  doc:
      'Replace a clip\'s event markers wholesale '
      '(entries are `{f, name, payload?}`, `f` a whole frame).',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'events', type: ParamType.jsonList, label: 'Events'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final raw = params['events'];
    if (raw is! List) throw const CommandException('events must be a list');
    final events = _sortedKeys([
      for (final entry in raw)
        AnimationEventKey(
          _keyFrame(entry),
          (entry as Map)['name'] as String? ??
              (throw const CommandException('An event needs a "name"')),
          payload: entry['payload'] as String?,
        ),
    ], (e) => e.frame);
    return _replaceClip(
      'Set animation events',
      clip,
      _copyClip(clip, events: events),
    );
  },
);

Map<String, String> _stringEntries(Object? raw) {
  if (raw is! Map) {
    throw const CommandException('entries must be an object of strings');
  }
  return {
    for (final entry in raw.entries)
      '${entry.key}': entry.value is String
          ? entry.value as String
          : throw CommandException(
              'Entry "${entry.key}" must map to a node name, got '
              '${entry.value}',
            ),
  };
}

final createBoneMap = CommandEntry(
  name: 'createBoneMap',
  doc:
      'Create a bone map resource (source track names to this rig\'s node '
      'names) for retargeting clips authored against another rig.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'name', type: ParamType.string, label: 'Name'),
    ParamSpec(
      name: 'entries',
      type: ParamType.propertyMap,
      label: 'Entries (source name to target name)',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final map = BoneMapResource(
      ctx.document.newId(),
      name: requireString(params, 'name'),
      entries: params['entries'] == null
          ? {}
          : _stringEntries(params['entries']),
    );
    return Transaction(
      name: 'Create bone map',
      records: [
        ChangeRecord(
          targetId: map.id,
          slot: ChangeSlot.poolResource,
          oldValue: const ResourceChange(null),
          newValue: ResourceChange(map),
        ),
      ],
    );
  },
);

final setBoneMapEntries = CommandEntry(
  name: 'setBoneMapEntries',
  doc: 'Replace a bone map\'s entries (and optionally rename it).',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'boneMapId', type: ParamType.resourceRef, label: 'Map'),
    ParamSpec(
      name: 'entries',
      type: ParamType.propertyMap,
      label: 'Entries (source name to target name)',
    ),
    ParamSpec(
      name: 'name',
      type: ParamType.string,
      label: 'Name',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final id = requireResourceId(params, 'boneMapId');
    final existing = ctx.document.resource(id);
    if (existing is! BoneMapResource) {
      throw CommandException('Resource is not a bone map: ${id.toToken()}');
    }
    final replaced = BoneMapResource(
      id,
      name: optionalString(params, 'name') ?? existing.name,
      entries: _stringEntries(params['entries']),
      unknown: existing.unknown,
    );
    return Transaction(
      name: 'Edit bone map',
      records: [
        ChangeRecord(
          targetId: id,
          slot: ChangeSlot.poolResource,
          oldValue: ResourceChange(existing),
          newValue: ResourceChange(replaced),
        ),
      ],
    );
  },
);

// Parses the raw machine structure (the same shape the .fscene JSON uses,
// with clip references as resource id tokens) into the typed lists, with
// errors that name the offending state, parameter, or transition.
({
  List<MachineParameter> parameters,
  List<MachineState> states,
  List<MachineTransition> transitions,
  String defaultState,
})
_parseMachine(CommandContext ctx, Object? raw) {
  if (raw is! Map) {
    throw const CommandException('machine must be an object');
  }
  const parameterKinds = {'bool', 'number', 'trigger'};
  const ops = {'eq', 'ne', 'gt', 'lt', 'ge', 'le'};
  const switchModes = {'immediate', 'sync', 'atEnd'};

  PropertyValue conditionValue(Object? value) => switch (value) {
    bool v => BoolValue(v),
    num v => DoubleValue(v.toDouble()),
    _ => throw const CommandException(
      'A condition value must be a bool or a number',
    ),
  };

  final parameters = <MachineParameter>[];
  for (final entry in (raw['parameters'] as List? ?? const [])) {
    final map = entry as Map;
    final kind = map['kind'] as String? ?? 'number';
    if (!parameterKinds.contains(kind)) {
      throw CommandException(
        'Parameter "${map['name']}" has unknown kind "$kind"',
      );
    }
    parameters.add(
      MachineParameter(
        map['name'] as String,
        kind,
        defaultValue: map.containsKey('default')
            ? conditionValue(map['default'])
            : null,
      ),
    );
  }
  final parameterNames = {for (final p in parameters) p.name};

  final states = <MachineState>[];
  for (final entry in (raw['states'] as List? ?? const [])) {
    final map = entry as Map;
    final name = map['name'] as String?;
    if (name == null || name.isEmpty || name == '*') {
      throw const CommandException('Every state needs a non-empty name');
    }
    LocalId? clip;
    if (map['clip'] is String) {
      clip = LocalId.parse(map['clip'] as String);
      if (ctx.document.resource(clip) is! AnimationClipResource) {
        throw CommandException(
          'State "$name" references a missing clip: ${map['clip']}',
        );
      }
    }
    final parent = map['parent'];
    if (parent != null && parent is! String) {
      throw CommandException('State "$name" needs "parent" to be a state name');
    }
    states.add(
      MachineState(
        name,
        clip: clip,
        speed: (map['speed'] as num? ?? 1).toDouble(),
        parent: parent as String?,
      ),
    );
  }
  final stateNames = {for (final s in states) s.name};
  if (stateNames.length != states.length) {
    throw const CommandException('State names must be unique');
  }
  // A parent names another state, and following parents never comes back
  // around.
  final parentOf = {for (final s in states) s.name: s.parent};
  for (final state in states) {
    final seen = <String>{state.name};
    for (var up = state.parent; up != null; up = parentOf[up]) {
      if (!stateNames.contains(up)) {
        throw CommandException(
          'State "${state.name}" has an unknown parent "$up"',
        );
      }
      if (!seen.add(up)) {
        throw CommandException(
          'State "${state.name}" is its own ancestor through "$up"',
        );
      }
    }
  }

  final transitions = <MachineTransition>[];
  for (final entry in (raw['transitions'] as List? ?? const [])) {
    final map = entry as Map;
    final from = map['from'] as String? ?? '*';
    final to = map['to'] as String?;
    if (from != '*' && !stateNames.contains(from)) {
      throw CommandException('Transition from unknown state "$from"');
    }
    if (to == null || !stateNames.contains(to)) {
      throw CommandException('Transition to unknown state "$to"');
    }
    final switchMode = map['switch'] as String? ?? 'immediate';
    if (!switchModes.contains(switchMode)) {
      throw CommandException('Unknown switch mode "$switchMode"');
    }
    final conditions = <MachineCondition>[];
    for (final rawCondition in (map['conditions'] as List? ?? const [])) {
      final conditionMap = rawCondition as Map;
      final param = conditionMap['param'] as String?;
      if (param == null || !parameterNames.contains(param)) {
        throw CommandException('Condition on unknown parameter "$param"');
      }
      final op = conditionMap['op'] as String? ?? 'eq';
      if (!ops.contains(op)) {
        throw CommandException('Unknown condition op "$op"');
      }
      conditions.add(
        MachineCondition(param, op, conditionValue(conditionMap['value'])),
      );
    }
    transitions.add(
      MachineTransition(
        from: from,
        to: to,
        conditions: conditions,
        duration: (map['duration'] as num? ?? 0.25).toDouble(),
        switchMode: switchMode,
        exitTime: (map['exitTime'] as num?)?.toDouble(),
        priority: map['priority'] as int? ?? 0,
      ),
    );
  }

  final defaultState = raw['default'] as String? ?? '';
  if (defaultState.isNotEmpty && !stateNames.contains(defaultState)) {
    throw CommandException('Unknown default state "$defaultState"');
  }
  return (
    parameters: parameters,
    states: states,
    transitions: transitions,
    defaultState: defaultState,
  );
}

final createStateMachine = CommandEntry(
  name: 'createStateMachine',
  doc:
      'Create an animation state machine resource, optionally with its whole '
      'structure (parameters, states, transitions, default) in one step.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'name', type: ParamType.string, label: 'Name'),
    ParamSpec(
      name: 'machine',
      type: ParamType.propertyMap,
      label: 'Machine structure',
      description:
          'The machine as data: {parameters: [{name, kind: '
          'bool|number|trigger, default?}], states: [{name, clip?, speed?}], '
          'transitions: [{from (or *), to, conditions: [{param, op, value}], '
          'duration?, switch?, exitTime?, priority?}], default?}',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final parsed = _parseMachine(ctx, params['machine'] ?? const {});
    final machine = AnimationStateMachineResource(
      ctx.document.newId(),
      name: requireString(params, 'name'),
      parameters: parsed.parameters,
      states: parsed.states,
      transitions: parsed.transitions,
      defaultState: parsed.defaultState,
    );
    return Transaction(
      name: 'Create state machine',
      records: [
        ChangeRecord(
          targetId: machine.id,
          slot: ChangeSlot.poolResource,
          oldValue: const ResourceChange(null),
          newValue: ResourceChange(machine),
        ),
      ],
    );
  },
);

final setStateMachineData = CommandEntry(
  name: 'setStateMachineData',
  doc:
      'Replace a state machine\'s whole structure in one undoable step '
      '(the shape createStateMachine documents). Reading, modifying, and '
      'rewriting the structure is the intended editing loop.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'machineId', type: ParamType.resourceRef, label: 'Machine'),
    ParamSpec(
      name: 'machine',
      type: ParamType.propertyMap,
      label: 'Machine structure',
    ),
    ParamSpec(
      name: 'name',
      type: ParamType.string,
      label: 'Name',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final id = requireResourceId(params, 'machineId');
    final existing = ctx.document.resource(id);
    if (existing is! AnimationStateMachineResource) {
      throw CommandException(
        'Resource is not a state machine: ${id.toToken()}',
      );
    }
    final parsed = _parseMachine(ctx, params['machine']);
    final replaced = AnimationStateMachineResource(
      id,
      name: optionalString(params, 'name') ?? existing.name,
      parameters: parsed.parameters,
      states: parsed.states,
      transitions: parsed.transitions,
      defaultState: parsed.defaultState,
      // TODO(animation-unknown-keys): the states, transitions and parameters
      // are rebuilt from the params, so fields the engine does not know
      // survive only on the machine itself.
      unknown: existing.unknown,
    );
    return Transaction(
      name: 'Edit state machine',
      records: [
        ChangeRecord(
          targetId: id,
          slot: ChangeSlot.poolResource,
          oldValue: ResourceChange(existing),
          newValue: ResourceChange(replaced),
        ),
      ],
    );
  },
);

/// The animation command set, registered by `registerBuiltinCommands`.

/// Reads a payload chunk as float32s, tolerating an unaligned view.
Float32List _payloadFloats(SceneDocument document, LocalId id) {
  final bytes = document.payload(id)?.bytes;
  if (bytes == null) return Float32List(0);
  if (bytes.offsetInBytes % 4 == 0) {
    return bytes.buffer.asFloat32List(
      bytes.offsetInBytes,
      bytes.lengthInBytes ~/ 4,
    );
  }
  final aligned = Uint8List.fromList(bytes);
  return aligned.buffer.asFloat32List(0, aligned.lengthInBytes ~/ 4);
}

/// Indices to keep when decimating a polyline to [tolerance], by
/// Ramer-Douglas-Peucker against the chord. Endpoints are always kept, and a
/// tolerance at or below zero keeps everything.
List<int> _decimate(List<double> times, List<double> values, double tolerance) {
  final n = times.length;
  if (n <= 2 || tolerance <= 0) return [for (var i = 0; i < n; i++) i];
  final keep = List<bool>.filled(n, false);
  keep[0] = true;
  keep[n - 1] = true;
  final stack = <List<int>>[
    [0, n - 1],
  ];
  while (stack.isNotEmpty) {
    final [first, last] = stack.removeLast();
    if (last - first < 2) continue;
    final dt = times[last] - times[first];
    final dv = values[last] - values[first];
    var worst = -1;
    var worstError = tolerance;
    for (var i = first + 1; i < last; i++) {
      final predicted = dt == 0
          ? values[first]
          : values[first] + dv * (times[i] - times[first]) / dt;
      final error = (values[i] - predicted).abs();
      if (error > worstError) {
        worstError = error;
        worst = i;
      }
    }
    if (worst < 0) continue;
    keep[worst] = true;
    stack
      ..add([first, worst])
      ..add([worst, last]);
  }
  return [
    for (var i = 0; i < n; i++)
      if (keep[i]) i,
  ];
}

/// Indices to keep when decimating a rotation timeline to [tolerance]
/// radians. The error metric is the angle between the sample and the slerp of
/// the segment's endpoints, matching how the curve replays; measuring
/// component error instead would decimate against the wrong reconstruction.
List<int> _decimateRotations(
  List<double> times,
  List<Quaternion> values,
  double tolerance,
) {
  final n = times.length;
  if (n <= 2 || tolerance <= 0) return [for (var i = 0; i < n; i++) i];
  final keep = List<bool>.filled(n, false);
  keep[0] = true;
  keep[n - 1] = true;
  final stack = <List<int>>[
    [0, n - 1],
  ];
  while (stack.isNotEmpty) {
    final [first, last] = stack.removeLast();
    if (last - first < 2) continue;
    final span = times[last] - times[first];
    var worst = -1;
    var worstError = tolerance;
    for (var i = first + 1; i < last; i++) {
      final u = span == 0 ? 0.0 : (times[i] - times[first]) / span;
      final predicted = _slerp(values[first], values[last], u);
      final error = _angleBetween(predicted, values[i]);
      if (error > worstError) {
        worstError = error;
        worst = i;
      }
    }
    if (worst < 0) continue;
    keep[worst] = true;
    stack
      ..add([first, worst])
      ..add([worst, last]);
  }
  return [
    for (var i = 0; i < n; i++)
      if (keep[i]) i,
  ];
}

/// Shortest-arc slerp, taking the double cover into account.
Quaternion _slerp(Quaternion a, Quaternion b, double t) {
  var dot = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
  var end = b;
  if (dot < 0) {
    end = Quaternion(-b.x, -b.y, -b.z, -b.w);
    dot = -dot;
  }
  if (dot > 0.9995) {
    return Quaternion(
      a.x + (end.x - a.x) * t,
      a.y + (end.y - a.y) * t,
      a.z + (end.z - a.z) * t,
      a.w + (end.w - a.w) * t,
    )..normalize();
  }
  final theta = acos(dot.clamp(-1.0, 1.0));
  final sinTheta = sin(theta);
  final wa = sin((1 - t) * theta) / sinTheta;
  final wb = sin(t * theta) / sinTheta;
  return Quaternion(
    a.x * wa + end.x * wb,
    a.y * wa + end.y * wb,
    a.z * wa + end.z * wb,
    a.w * wa + end.w * wb,
  );
}

/// The rotation angle between two quaternions, in radians.
double _angleBetween(Quaternion a, Quaternion b) {
  final dot = (a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w).abs();
  return 2 * acos(dot.clamp(-1.0, 1.0));
}

final convertAnimationTrackToKeyframed = CommandEntry(
  name: 'convertAnimationTrackToKeyframed',
  doc:
      'Convert a sampled track to editable keyframe lanes, decimating keys '
      'within a tolerance. Imported tracks are sampled and cannot be curve '
      'edited until converted. Samples must sit on the clip\'s frame rate, '
      'unless snap moves them to the nearest frame.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'tolerance',
      type: ParamType.number,
      label: 'Tolerance',
      description: 'Max per-component error; 0 keeps every sample',
      required: false,
    ),
    ParamSpec(
      name: 'snap',
      type: ParamType.boolean,
      label: 'Snap to frames',
      description: 'Move samples that sit between frames to the nearest one',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    final data = track.data;
    if (data is! SampledTrackData) {
      throw CommandException('Track $index is already keyframed.');
    }
    // TODO(animation-path-keyframes): allow once keyframed path tracks have
    // an evaluator; converting one now would stop it animating.
    if (track.property.startsWith(AnimationTrackProperties.pathPrefix)) {
      throw CommandException(
        'Track $index drives a node property by path (${track.property}), '
        'which only plays as samples so far.',
      );
    }
    final tolerance = optionalDouble(params, 'tolerance') ?? 0.001;
    final times = _payloadFloats(ctx.document, data.timeline).toList();
    final values = _payloadFloats(ctx.document, data.keyframes);
    if (times.isEmpty || values.isEmpty) {
      throw CommandException('Track $index has no samples to convert.');
    }
    final stride = values.length ~/ times.length;
    if (stride < 1) {
      throw CommandException('Track $index has a malformed sample payload.');
    }
    final rate = clip.frameRate;
    if (!(optionalBool(params, 'snap') ?? false)) {
      final off = times.indexWhere((t) => !rate.isOnGrid(t));
      if (off >= 0) {
        final fits = FrameRate.fitting(times);
        throw CommandException(
          'Sample $off of track $index sits at ${times[off]} s, between '
          'frames at $rate fps. '
          '${fits == null ? '' : 'Set the clip\'s frame rate to $fits, or '}'
          '${fits == null ? 'Pass' : 'pass'} snap: true to move samples to '
          'the nearest frame.',
        );
      }
    }
    // Samples a snap puts on one frame collapse to the later one.
    List<T> onGrid<T>(Iterable<int> kept, T Function(int frame, int i) key) {
      final byFrame = <int, T>{};
      for (final i in kept) {
        final frame = rate.nearestFrame(times[i]);
        byFrame[frame] = key(frame, i);
      }
      return byFrame.values.toList();
    }

    // TODO(animation-cubic-convert): a cubic spline's tangents are dropped and
    // re-derived from the key mode; keep them as bezier handles for the keys
    // decimation leaves adjacent.
    final interp = switch (data.interpolation) {
      AnimationInterpolation.step => AnimationKeyInterp.constant,
      AnimationInterpolation.linear => AnimationKeyInterp.linear,
      AnimationInterpolation.cubicSpline => AnimationKeyInterp.autoClamped,
    };
    // Legacy left-handed samples reflect at playback; keyframes are stored
    // right-handed, so the conversion bakes that reflection in (z for a
    // translation, x and y for a rotation).
    final reflected = !data.legacyLeftHanded
        ? const <int>{}
        : switch (track.property) {
            AnimationTrackProperties.translation => const {2},
            AnimationTrackProperties.rotation => const {0, 1},
            _ => const <int>{},
          };
    double sample(int key, int component) {
      final value = values[key * stride + component];
      return reflected.contains(component) ? -value : value;
    }

    final isRotation = track.property == AnimationTrackProperties.rotation;
    final lanes = <AnimationCurveLane>[];
    if (isRotation && stride == 4) {
      final quaternions = [
        for (var i = 0; i < times.length; i++)
          Quaternion(sample(i, 0), sample(i, 1), sample(i, 2), sample(i, 3)),
      ];
      final keep = _decimateRotations(times, quaternions, tolerance);
      lanes.add(
        RotationCurveLane(
          keys: onGrid(
            keep,
            (frame, i) => RotationKey(frame, quaternions[i], interp: interp),
          ),
        ),
      );
    } else {
      const names = ['x', 'y', 'z', 'w'];
      for (var c = 0; c < stride; c++) {
        final lane = [for (var i = 0; i < times.length; i++) sample(i, c)];
        final keep = _decimate(times, lane, tolerance);
        lanes.add(
          ScalarCurveLane(
            stride == 1 ? '' : (c < names.length ? names[c] : '$c'),
            keys: onGrid(
              keep,
              (frame, i) => ScalarKey(frame, lane[i], interp: interp),
            ),
          ),
        );
      }
    }

    final tracks = List.of(clip.tracks)
      ..[index] = track.copyWith(data: KeyframedTrackData(lanes: lanes));
    return _replaceClip(
      'Convert track to keyframes',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

final List<CommandEntry> animationCommands = [
  createAnimationClip,
  setAnimationClipMetadata,
  addAnimationTrack,
  removeAnimationTrack,
  setAnimationTrackFlags,
  setAnimationTrackBinding,
  setAnimationKeys,
  insertAnimationKey,
  deleteAnimationKeys,
  keyAnimationValue,
  moveAnimationKeys,
  setAnimationEvents,
  createBoneMap,
  setBoneMapEntries,
  createStateMachine,
  setStateMachineData,
  convertAnimationTrackToKeyframed,
];
