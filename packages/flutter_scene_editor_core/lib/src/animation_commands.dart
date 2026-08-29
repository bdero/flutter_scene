/// The animation clip command set.
///
/// Every edit replaces the whole clip resource in one [ChangeRecord]
/// (old spec to new spec), so any keyframe edit, however bulky, is one
/// reversible step. Key lists ride [ParamType.jsonList] in the same shapes
/// the `.fscene` JSON uses (`{t, v, i, tin, tout}` scalar keys,
/// `{t, q, i, tin, tout}` rotation keys, `{t, v: <tagged value>}` discrete
/// keys, `{t, name, payload}` events).
library;

import 'package:scene/scene.dart' hide NodeChange;
import 'package:vector_math/vector_math.dart';

import 'change.dart';
import 'command.dart';
import 'params.dart';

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
  double? duration,
  bool clearDuration = false,
  AnimationLoopMode? loop,
  List<AnimationTrackSpec>? tracks,
  List<AnimationEventKey>? events,
}) => AnimationClipResource(
  clip.id,
  name: name ?? clip.name,
  duration: clearDuration ? null : (duration ?? clip.duration),
  loop: loop ?? clip.loop,
  tracks: tracks ?? List.of(clip.tracks),
  events: events ?? List.of(clip.events),
);

AnimationTrackSpec _copyTrack(
  AnimationTrackSpec track, {
  LocalId? target,
  bool clearTarget = false,
  String? targetPath,
  bool? muted,
  bool? locked,
  AnimationTrackData? data,
}) => AnimationTrackSpec(
  target: clearTarget ? null : (target ?? track.target),
  targetPath: targetPath ?? track.targetPath,
  property: track.property,
  muted: muted ?? track.muted,
  locked: locked ?? track.locked,
  data: data ?? track.data,
);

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

double _keyTime(Object? entry) {
  if (entry is Map && entry['t'] is num) return (entry['t'] as num).toDouble();
  throw const CommandException('A key needs a numeric "t"');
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
  throw const CommandException('A tangent is a [dt, dv] pair');
}

ScalarKey _decodeScalarKey(Object? entry) {
  final map = entry as Map;
  final v = map['v'];
  if (v is! num) throw const CommandException('A scalar key needs numeric "v"');
  return ScalarKey(
    _keyTime(entry),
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
    _keyTime(entry),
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
  return DiscreteKey(_keyTime(entry), coercePropertyValue(map['v']));
}

List<T> _sortedKeys<T>(List<T> keys, double Function(T) time) {
  final sorted = List.of(keys)..sort((a, b) => time(a).compareTo(time(b)));
  return sorted;
}

// Replaces (or creates) the named lane in a keyframed track's lane list.
KeyframedTrackData _withLane(
  AnimationTrackSpec track,
  String laneName,
  AnimationCurveLane? Function(AnimationCurveLane? existing) build,
) {
  final data = track.data;
  final lanes = data is KeyframedTrackData
      ? List<AnimationCurveLane>.of(data.lanes)
      : <AnimationCurveLane>[];
  var index = -1;
  for (var i = 0; i < lanes.length; i++) {
    final lane = lanes[i];
    final name = switch (lane) {
      ScalarCurveLane(:final lane) => lane,
      RotationCurveLane() => 'q',
      DiscreteCurveLane() => 'v',
    };
    if (name == laneName) {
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
  return KeyframedTrackData(lanes: lanes);
}

final createAnimationClip = CommandEntry(
  name: 'createAnimationClip',
  doc: 'Create an animation clip resource.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'name', type: ParamType.string, label: 'Name'),
    ParamSpec(
      name: 'duration',
      type: ParamType.number,
      label: 'Duration (s)',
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
    final clip = AnimationClipResource(
      ctx.document.newId(),
      name: requireString(params, 'name'),
      duration: optionalDouble(params, 'duration'),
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
  doc: 'Rename a clip or change its duration or loop mode.',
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
      name: 'duration',
      type: ParamType.number,
      label: 'Duration (s)',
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
    return _replaceClip(
      'Edit animation clip',
      clip,
      _copyClip(
        clip,
        name: optionalString(params, 'name'),
        duration: optionalDouble(params, 'duration'),
        clearDuration: optionalBool(params, 'clearDuration') ?? false,
        loop: loopName == null
            ? null
            : AnimationLoopMode.values.asNameMap()[loopName] ??
                  (throw CommandException('Unknown loop mode: $loopName')),
      ),
    );
  },
);

final addAnimationTrack = CommandEntry(
  name: 'addAnimationTrack',
  doc:
      'Add an empty keyframed track to a clip. The property path is '
      '"transform.translation", "transform.rotation", "transform.scale", '
      '"weights", "visible", or "components.<type>.<prop>".',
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
    final tracks = List.of(clip.tracks)
      ..add(
        AnimationTrackSpec(
          target: target,
          targetPath: path,
          property: requireString(params, 'property'),
          data: KeyframedTrackData(),
        ),
      );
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
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(
        track,
        muted: optionalBool(params, 'muted'),
        locked: optionalBool(params, 'locked'),
      );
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
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(
        track,
        target: target,
        clearTarget: optionalBool(params, 'clearTarget') ?? false,
        targetPath: optionalString(params, 'path'),
      );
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
    final AnimationCurveLane? lane;
    if (raw.isEmpty) {
      lane = null;
    } else if (laneName == 'q') {
      lane = RotationCurveLane(
        keys: _sortedKeys(raw.map(_decodeRotationKey).toList(), (k) => k.t),
      );
    } else if (laneName == 'v') {
      lane = DiscreteCurveLane(
        keys: _sortedKeys(raw.map(_decodeDiscreteKey).toList(), (k) => k.t),
      );
    } else {
      lane = ScalarCurveLane(
        laneName,
        keys: _sortedKeys(raw.map(_decodeScalarKey).toList(), (k) => k.t),
      );
    }
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(
        track,
        data: _withLane(track, laneName, (_) => lane),
      );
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
      'Insert (or replace) one key on a lane at its time. The key shape '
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
    final t = _keyTime(raw);
    final data = _withLane(track, laneName, (existing) {
      if (laneName == 'q') {
        final keys = existing is RotationCurveLane
            ? List.of(existing.keys)
            : <RotationKey>[];
        keys.removeWhere((k) => k.t == t);
        keys.add(_decodeRotationKey(raw));
        return RotationCurveLane(keys: _sortedKeys(keys, (k) => k.t));
      }
      if (laneName == 'v') {
        final keys = existing is DiscreteCurveLane
            ? List.of(existing.keys)
            : <DiscreteKey>[];
        keys.removeWhere((k) => k.t == t);
        keys.add(_decodeDiscreteKey(raw));
        return DiscreteCurveLane(keys: _sortedKeys(keys, (k) => k.t));
      }
      final keys = existing is ScalarCurveLane
          ? List.of(existing.keys)
          : <ScalarKey>[];
      keys.removeWhere((k) => k.t == t);
      keys.add(_decodeScalarKey(raw));
      return ScalarCurveLane(laneName, keys: _sortedKeys(keys, (k) => k.t));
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
  doc: 'Delete keys at the given times from a lane.',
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
    ParamSpec(name: 'times', type: ParamType.jsonList, label: 'Times'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final laneName = optionalString(params, 'lane') ?? '';
    final raw = params['times'];
    if (raw is! List) throw const CommandException('times must be a list');
    final times = {for (final t in raw) (t as num).toDouble()};
    final data = _withLane(track, laneName, (existing) {
      switch (existing) {
        case ScalarCurveLane():
          final keys = existing.keys.where((k) => !times.contains(k.t));
          return keys.isEmpty
              ? null
              : ScalarCurveLane(existing.lane, keys: List.of(keys));
        case RotationCurveLane():
          final keys = existing.keys.where((k) => !times.contains(k.t));
          return keys.isEmpty ? null : RotationCurveLane(keys: List.of(keys));
        case DiscreteCurveLane():
          final keys = existing.keys.where((k) => !times.contains(k.t));
          return keys.isEmpty ? null : DiscreteCurveLane(keys: List.of(keys));
        case null:
          return null;
      }
    });
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: data);
    return _replaceClip(
      'Delete animation keys',
      clip,
      _copyClip(clip, tracks: tracks),
    );
  },
);

// Inserts or replaces a scalar key at [t] on [laneName], preserving nothing
// from any existing key at that time.
ScalarCurveLane _keyedScalarLane(
  AnimationCurveLane? existing,
  String laneName,
  double t,
  double value,
) {
  final keys = existing is ScalarCurveLane
      ? List.of(existing.keys)
      : <ScalarKey>[];
  keys.removeWhere((k) => k.t == t);
  keys.add(ScalarKey(t, value));
  return ScalarCurveLane(laneName, keys: _sortedKeys(keys, (k) => k.t));
}

final keyAnimationValue = CommandEntry(
  name: 'keyAnimationValue',
  doc:
      'Key a whole property value at a time, writing every lane it spans in '
      'one undoable step. The value shape follows the property: a number, '
      'a bool or string (discrete), `{x, y, z}`, `{x, y, z, w}` (a rotation '
      'quaternion on transform.rotation, vec4 lanes otherwise), or '
      '`{r, g, b, a}`.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(name: 't', type: ParamType.number, label: 'Time (s)'),
    ParamSpec(name: 'value', type: ParamType.propertyMap, label: 'Value'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final t = requireDouble(params, 't');
    final value = params['value'];
    var data = track.data is KeyframedTrackData
        ? track.data as KeyframedTrackData
        : KeyframedTrackData();
    KeyframedTrackData scalarLanes(Map<String, double> components) {
      var next = data;
      for (final entry in components.entries) {
        next = _withLane(
          _copyTrack(track, data: next),
          entry.key,
          (existing) => _keyedScalarLane(existing, entry.key, t, entry.value),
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
          keys.removeWhere((k) => k.t == t);
          keys.add(DiscreteKey(t, coercePropertyValue(value)));
          return DiscreteCurveLane(keys: _sortedKeys(keys, (k) => k.t));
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
          keys.removeWhere((k) => k.t == t);
          keys.add(
            RotationKey(
              t,
              Quaternion(
                component(value, 'x'),
                component(value, 'y'),
                component(value, 'z'),
                component(value, 'w'),
              ),
            ),
          );
          return RotationCurveLane(keys: _sortedKeys(keys, (k) => k.t));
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
      'Shift the keys at the given times by a delta (seconds) across every '
      'lane of a track, in one undoable step.',
  category: 'Animation',
  paramSchema: const [
    ParamSpec(name: 'clipId', type: ParamType.resourceRef, label: 'Clip'),
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(name: 'times', type: ParamType.jsonList, label: 'Times'),
    ParamSpec(name: 'delta', type: ParamType.number, label: 'Delta (s)'),
  ],
  execute: (ctx, params) {
    final clip = _requireClip(ctx, requireResourceId(params, 'clipId'));
    final index = requireInt(params, 'track');
    final track = _requireTrack(clip, index);
    if (track.locked) {
      throw const CommandException('Track is locked');
    }
    final raw = params['times'];
    if (raw is! List) throw const CommandException('times must be a list');
    final times = {for (final t in raw) (t as num).toDouble()};
    final delta = requireDouble(params, 'delta');
    double shifted(double t) {
      final next = times.contains(t) ? t + delta : t;
      return next < 0 ? 0 : next;
    }

    final data = track.data;
    if (data is! KeyframedTrackData) {
      throw const CommandException('Only keyframed tracks support key moves');
    }
    final lanes = [
      for (final lane in data.lanes)
        switch (lane) {
          ScalarCurveLane() => ScalarCurveLane(
            lane.lane,
            keys: _sortedKeys([
              for (final k in lane.keys)
                ScalarKey(
                  shifted(k.t),
                  k.v,
                  interp: k.interp,
                  inTangent: k.inTangent,
                  outTangent: k.outTangent,
                ),
            ], (k) => k.t),
          ),
          RotationCurveLane() => RotationCurveLane(
            keys: _sortedKeys([
              for (final k in lane.keys)
                RotationKey(
                  shifted(k.t),
                  k.q,
                  interp: k.interp,
                  inTangent: k.inTangent,
                  outTangent: k.outTangent,
                ),
            ], (k) => k.t),
          ),
          DiscreteCurveLane() => DiscreteCurveLane(
            keys: _sortedKeys([
              for (final k in lane.keys) DiscreteKey(shifted(k.t), k.value),
            ], (k) => k.t),
          ),
        },
    ];
    final tracks = List.of(clip.tracks)
      ..[index] = _copyTrack(track, data: KeyframedTrackData(lanes: lanes));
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
      '(entries are `{t, name, payload?}`).',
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
          _keyTime(entry),
          (entry as Map)['name'] as String? ??
              (throw const CommandException('An event needs a "name"')),
          payload: entry['payload'] as String?,
        ),
    ], (e) => e.t);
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
      if (entry.value is String) '${entry.key}': entry.value as String,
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
    states.add(
      MachineState(
        name,
        clip: clip,
        speed: (map['speed'] as num? ?? 1).toDouble(),
      ),
    );
  }
  final stateNames = {for (final s in states) s.name};
  if (stateNames.length != states.length) {
    throw const CommandException('State names must be unique');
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
];
