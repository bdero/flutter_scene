part of 'animation_commands.dart';

// Sequence commands. A sequence is edited the way a clip is, one command a
// change, each replacing the whole resource in one undoable record. Every
// edit ends in [_commitSequence], which resolves anchored times and refuses
// a sequence the edit left malformed.

SequenceResource _requireSequence(CommandContext ctx, LocalId id) {
  final resource = ctx.document.resource(id);
  if (resource is! SequenceResource) {
    throw CommandException('Resource is not a sequence: ${id.toToken()}');
  }
  return resource;
}

// Resolves [after]'s anchors, checks it, and records it in place of
// [before], or as a new resource when [before] is null. Problems the
// sequence already had are let through, so an old fault does not block an
// unrelated edit.
Transaction _commitSequence(
  CommandContext ctx,
  String label,
  SequenceResource? before,
  SequenceResource after,
) {
  final SequenceResource resolved;
  try {
    resolved = resolveSequenceTimes(after);
  } on SequenceAnchorException catch (e) {
    throw CommandException(e.message);
  }
  final known = before == null
      ? const <String>{}
      : validateSequence(before, document: ctx.document).toSet();
  final problems = [
    for (final problem in validateSequence(resolved, document: ctx.document))
      if (!known.contains(problem)) problem,
  ];
  if (problems.isNotEmpty) throw CommandException(problems.join('. '));
  return Transaction(
    name: label,
    records: [
      ChangeRecord(
        targetId: resolved.id,
        slot: ChangeSlot.poolResource,
        oldValue: ResourceChange(before),
        newValue: ResourceChange(resolved),
      ),
    ],
  );
}

// What a reader is told about a sequence beside its own data. Left out of
// what is written back, or each would be kept as a key the engine does not
// know.
const _readOnlySequenceKeys = {'id', 'durationFrames', 'problems', 'usedBy'};

// Reads a sequence in the document's own shape from a command param.
SequenceResource _parseSequence(LocalId id, Object? raw, String param) {
  if (raw is! Map) {
    throw CommandException(
      '$param must be an object, the shape describe_sequence returns',
    );
  }
  try {
    return decodeSequence(id, {
      for (final entry in raw.entries)
        if (!_readOnlySequenceKeys.contains(entry.key))
          '${entry.key}': entry.value,
    });
  } on FsceneFormatException catch (e) {
    throw CommandException(e.message);
  } on FsceneVersionException catch (e) {
    throw CommandException(e.message);
  } on FormatException catch (e) {
    throw CommandException('$param holds a malformed id: ${e.message}');
  }
}

SequenceBlockTrack _requireBlockTrack(SequenceResource sequence, int index) {
  if (index < 0 || index >= sequence.tracks.length) {
    throw CommandException(
      'Track index $index out of range (sequence "${sequence.name}" has '
      '${sequence.tracks.length})',
    );
  }
  final track = sequence.tracks[index];
  if (track is! SequenceBlockTrack) {
    throw CommandException(
      'Track $index holds keys, not blocks. Edit it with setSequenceKeys.',
    );
  }
  return track;
}

// Where the block [id] sits, as its track index and its index there.
(int, int) _requireBlock(SequenceResource sequence, String id) {
  for (var t = 0; t < sequence.tracks.length; t++) {
    final track = sequence.tracks[t];
    if (track is! SequenceBlockTrack) continue;
    for (var b = 0; b < track.blocks.length; b++) {
      if (track.blocks[b].id == id) return (t, b);
    }
  }
  throw CommandException('Sequence "${sequence.name}" has no block "$id"');
}

T _enumParam<T extends Enum>(
  Map<String, Object?> params,
  String key,
  List<T> values,
  T fallback,
) {
  final name = optionalString(params, key);
  if (name == null) return fallback;
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw CommandException(
    '$key is "$name", which is not one of '
    '${[for (final v in values) v.name].join(', ')}',
  );
}

const _sequenceIdParam = ParamSpec(
  name: 'sequenceId',
  type: ParamType.resourceRef,
  label: 'Sequence',
);

final createSequence = CommandEntry(
  name: 'createSequence',
  doc:
      'Create a sequence, a timeline that plays keys, clips, other '
      'sequences, camera cuts and markers together on the nodes its roles '
      'are bound to. Times are whole frames on its frame rate. Pass '
      '"sequence" to create it whole, in the shape describe_sequence '
      'returns, or build it up with the other sequence commands. A node '
      'plays it through a sequenceDirector component that lists it.',
  category: 'Sequence',
  paramSchema: const [
    ParamSpec(name: 'name', type: ParamType.string, label: 'Name'),
    ParamSpec(
      name: 'frameRate',
      type: ParamType.integer,
      label: 'Frame rate',
      description: 'The grid times sit on, in frames a second (default 60)',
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
      description: 'Left out, the sequence ends with its last content',
      required: false,
    ),
    ParamSpec(
      name: 'sequence',
      type: ParamType.propertyMap,
      label: 'Sequence structure',
      description:
          'roles, tracks, markers, parameters, transcript and outputs, as '
          'describe_sequence returns them',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final name = requireString(params, 'name');
    if (name.isEmpty) {
      throw const CommandException('A sequence name cannot be empty.');
    }
    final id = ctx.document.newId();
    final structure = params['sequence'];
    final parsed = structure == null
        ? SequenceResource(id)
        : _parseSequence(id, structure, 'sequence');
    return _commitSequence(
      ctx,
      'Create sequence',
      null,
      parsed.copyWith(
        name: name,
        frameRate: _optionalFrameRate(params),
        duration: _optionalDuration(params),
      ),
    );
  },
);

final setSequenceData = CommandEntry(
  name: 'setSequenceData',
  doc:
      'Replace a sequence\'s whole structure in one undoable step, in the '
      'shape describe_sequence returns. Reading, changing and rewriting it '
      'is the way to make a large edit. Anchored times are resolved, and '
      'the frame written beside an anchor is ignored.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(
      name: 'sequence',
      type: ParamType.propertyMap,
      label: 'Sequence structure',
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final parsed = _parseSequence(before.id, params['sequence'], 'sequence');
    return _commitSequence(
      ctx,
      'Edit sequence',
      before,
      // A structure with no name keeps the one the sequence has.
      parsed.name.isEmpty ? parsed.copyWith(name: before.name) : parsed,
    );
  },
);

final setSequenceMetadata = CommandEntry(
  name: 'setSequenceMetadata',
  doc:
      'Rename a sequence or set its length. A duration of 0 clears it, so '
      'the sequence ends with its last content.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(
      name: 'name',
      type: ParamType.string,
      label: 'Name',
      required: false,
    ),
    ParamSpec(
      name: 'duration',
      type: ParamType.integer,
      label: 'Duration (frames)',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final name = optionalString(params, 'name');
    if (name != null && name.isEmpty) {
      throw const CommandException('A sequence name cannot be empty.');
    }
    final duration = params['duration'] == null
        ? null
        : _wholeFrame(params['duration'], 'duration');
    if (name == null && duration == null) {
      throw const CommandException(
        'setSequenceMetadata needs a name or a duration',
      );
    }
    // TODO(sequence-regrid): change a sequence's frame rate, moving every
    // time onto the new grid when each lands on a frame.
    return _commitSequence(
      ctx,
      'Edit sequence',
      before,
      before.copyWith(
        name: name,
        duration: duration == 0 ? null : duration,
        clearDuration: duration == 0,
      ),
    );
  },
);

final addSequenceRole = CommandEntry(
  name: 'addSequenceRole',
  doc:
      'Declare a role, an actor a sequence\'s tracks drive. Bind it to a '
      'node here or with bindSequenceRole, or leave it for whoever plays '
      'the sequence to bind.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'name', type: ParamType.string, label: 'Role name'),
    ParamSpec(
      name: 'kind',
      type: ParamType.string,
      label: 'Kind (node|camera|audio)',
      required: false,
    ),
    ParamSpec(
      name: 'node',
      type: ParamType.nodeRef,
      label: 'Node',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final name = requireString(params, 'name');
    if (name.isEmpty) throw const CommandException('A role needs a name');
    return _commitSequence(
      ctx,
      'Add sequence role',
      before,
      before.copyWith(
        roles: [
          ...before.roles,
          SequenceRole(
            name,
            kind: optionalString(params, 'kind') ?? SequenceRoleKinds.node,
            node: optionalNodeId(params, 'node'),
          ),
        ],
      ),
    );
  },
);

final bindSequenceRole = CommandEntry(
  name: 'bindSequenceRole',
  doc:
      'Bind a role to a node, so the sequence plays on it by default. '
      'Leave "node" out to unbind the role.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'role', type: ParamType.string, label: 'Role'),
    ParamSpec(
      name: 'node',
      type: ParamType.nodeRef,
      label: 'Node',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final role = requireString(params, 'role');
    final node = optionalNodeId(params, 'node');
    final index = before.roles.indexWhere((r) => r.name == role);
    if (index < 0) {
      throw CommandException(
        'Sequence "${before.name}" has no role "$role". Its roles are '
        '${[for (final r in before.roles) r.name].join(', ')}',
      );
    }
    final roles = List.of(before.roles)
      ..[index] = before.roles[index].copyWith(
        node: node,
        clearNode: node == null,
      );
    return _commitSequence(
      ctx,
      'Bind sequence role',
      before,
      before.copyWith(roles: roles),
    );
  },
);

final removeSequenceRole = CommandEntry(
  name: 'removeSequenceRole',
  doc: 'Remove a role no track uses.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'role', type: ParamType.string, label: 'Role'),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final role = requireString(params, 'role');
    if (!before.roles.any((r) => r.name == role)) {
      throw CommandException('Sequence "${before.name}" has no role "$role"');
    }
    final users = [
      for (var i = 0; i < before.tracks.length; i++)
        if (before.tracks[i].role == role) i,
    ];
    if (users.isNotEmpty) {
      throw CommandException(
        'Role "$role" is used by track ${users.join(', ')}. Remove those '
        'first.',
      );
    }
    return _commitSequence(
      ctx,
      'Remove sequence role',
      before,
      before.copyWith(
        roles: [
          for (final r in before.roles)
            if (r.name != role) r,
        ],
      ),
    );
  },
);

final addSequenceTrack = CommandEntry(
  name: 'addSequenceTrack',
  doc:
      'Add a track to a sequence. The kind "curve" (the default) holds keys '
      'on a property of the role\'s node, or of a node under it named by '
      '"path", and takes "property" as addAnimationTrack does. The kinds '
      '"clip", "sequence", "camera", "component", "audio" and "footage" '
      'hold blocks. The track goes last unless "index" says where, and '
      'other commands name it by its index.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(
      name: 'role',
      type: ParamType.string,
      label: 'Role',
      description: 'May be left out for sequence, audio and footage tracks',
      required: false,
    ),
    ParamSpec(
      name: 'kind',
      type: ParamType.string,
      label: 'Kind',
      required: false,
    ),
    ParamSpec(
      name: 'property',
      type: ParamType.string,
      label: 'Property',
      description: 'For a curve track, such as "transform.trs.t"',
      required: false,
    ),
    ParamSpec(
      name: 'path',
      type: ParamType.string,
      label: 'Target path',
      description:
          'For a curve track, the name path from the role\'s node (empty '
          'for the node itself)',
      required: false,
    ),
    ParamSpec(
      name: 'name',
      type: ParamType.string,
      label: 'Label',
      required: false,
    ),
    ParamSpec(
      name: 'group',
      type: ParamType.string,
      label: 'Group',
      required: false,
    ),
    ParamSpec(
      name: 'index',
      type: ParamType.integer,
      label: 'Index',
      description: 'Where to insert it (default the end)',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final role = optionalString(params, 'role') ?? '';
    final kind = optionalString(params, 'kind') ?? 'curve';
    final name = optionalString(params, 'name') ?? '';
    final group = optionalString(params, 'group') ?? '';
    final SequenceTrack track;
    if (kind == 'curve') {
      final property = optionalString(params, 'property');
      if (property == null) {
        throw const CommandException('A curve track needs "property"');
      }
      if (AnimationTrackProperties.invalidReason(property) case final reason?) {
        throw CommandException(reason);
      }
      track = SequenceCurveTrack(
        role: role,
        name: name,
        group: group,
        spec: AnimationTrackSpec(
          targetPath: optionalString(params, 'path') ?? '',
          property: property,
          data: KeyframedTrackData(),
        ),
      );
    } else {
      if (params['property'] != null || params['path'] != null) {
        throw CommandException(
          'A $kind track holds blocks, so it takes no property or path',
        );
      }
      track = SequenceBlockTrack(
        role: role,
        kind: kind,
        name: name,
        group: group,
      );
    }
    final index = optionalInt(params, 'index') ?? before.tracks.length;
    if (index < 0 || index > before.tracks.length) {
      throw CommandException(
        'index $index is out of range (0 to ${before.tracks.length})',
      );
    }
    return _commitSequence(
      ctx,
      'Add sequence track',
      before,
      before.copyWith(
        tracks: List.of(before.tracks)..insert(index, track),
        groups: group.isEmpty || before.groups.contains(group)
            ? null
            : [...before.groups, group],
      ),
    );
  },
);

final removeSequenceTrack = CommandEntry(
  name: 'removeSequenceTrack',
  doc: 'Remove a track from a sequence, with its keys or blocks.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final index = requireInt(params, 'track');
    if (index < 0 || index >= before.tracks.length) {
      throw CommandException(
        'Track index $index out of range (sequence "${before.name}" has '
        '${before.tracks.length})',
      );
    }
    return _commitSequence(
      ctx,
      'Remove sequence track',
      before,
      before.copyWith(tracks: List.of(before.tracks)..removeAt(index)),
    );
  },
);

final setSequenceKeys = CommandEntry(
  name: 'setSequenceKeys',
  doc:
      'Replace one lane\'s keys on a curve track of a sequence, as '
      'setAnimationKeys does on a clip. Keys are {f, v} with "i" for the '
      'interpolation (auto, linear, constant, bezier). The lane is x, y or '
      'z, "q" for a rotation, "v" for a stepped value, or empty for a '
      'single number. An empty list removes the lane.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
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
    // TODO(sequence-key-commands): let insertAnimationKey, moveAnimationKeys,
    // deleteAnimationKeys and keyAnimationValue take a sequence track too.
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final index = requireInt(params, 'track');
    if (index < 0 || index >= before.tracks.length) {
      throw CommandException(
        'Track index $index out of range (sequence "${before.name}" has '
        '${before.tracks.length})',
      );
    }
    final track = before.tracks[index];
    if (track is! SequenceCurveTrack) {
      throw CommandException(
        'Track $index holds blocks, not keys. Edit it with '
        'insertSequenceBlock and setSequenceBlock.',
      );
    }
    final spec = track.spec;
    if (spec.locked) throw const CommandException('Track is locked');
    if (spec.data is! KeyframedTrackData) {
      throw const CommandException('Track holds sampled data, not keys');
    }
    final laneName = optionalString(params, 'lane') ?? '';
    final raw = params['keys'];
    if (raw is! List) throw const CommandException('keys must be a list');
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

    final tracks = List.of(before.tracks)
      ..[index] = track.copyWith(
        spec: _copyTrack(spec, data: _withLane(spec, laneName, build)),
      );
    return _commitSequence(
      ctx,
      'Set sequence keys',
      before,
      before.copyWith(tracks: tracks),
    );
  },
);

const _blockParams = [
  ParamSpec(
    name: 'duration',
    type: ParamType.integer,
    label: 'Duration (frames)',
    required: false,
  ),
  ParamSpec(
    name: 'sourceOffset',
    type: ParamType.integer,
    label: 'Source offset (frames)',
    description: 'How far into the source the block begins',
    required: false,
  ),
  ParamSpec(
    name: 'timeScale',
    type: ParamType.number,
    label: 'Time scale',
    required: false,
  ),
  ParamSpec(
    name: 'loop',
    type: ParamType.string,
    label: 'Loop (once|loop|pingPong|hold)',
    description: 'What happens when the block outlasts its source',
    required: false,
  ),
  ParamSpec(
    name: 'weight',
    type: ParamType.number,
    label: 'Weight',
    required: false,
  ),
  ParamSpec(
    name: 'fadeIn',
    type: ParamType.integer,
    label: 'Fade in (frames)',
    required: false,
  ),
  ParamSpec(
    name: 'fadeOut',
    type: ParamType.integer,
    label: 'Fade out (frames)',
    required: false,
  ),
];

// The time a block command names, under "start" as a frame or under "at"
// as an anchor with an "offset", or null when it names neither.
SequenceTime? _blockStart(Map<String, Object?> params) {
  final at = optionalString(params, 'at');
  if (at != null) {
    if (params['start'] != null) {
      throw const CommandException('Give "start" or "at", not both');
    }
    return SequenceTime(
      0,
      anchor: at,
      offset: optionalInt(params, 'offset') ?? 0,
    );
  }
  if (params['offset'] != null) {
    throw const CommandException('"offset" goes with "at"');
  }
  final start = params['start'];
  return start == null ? null : SequenceTime(_wholeFrame(start, 'start'));
}

const _timeParams = [
  ParamSpec(
    name: 'start',
    type: ParamType.integer,
    label: 'Start (frame)',
    required: false,
  ),
  ParamSpec(
    name: 'at',
    type: ParamType.string,
    label: 'Anchor',
    description:
        'What the time follows in place of a frame: marker:<name>, '
        'block:<id>.start or .end, cue:<id>.start or .end, or '
        'word:<cue id>.<index>.start or .end',
    required: false,
  ),
  ParamSpec(
    name: 'offset',
    type: ParamType.integer,
    label: 'Offset (frames)',
    description: 'Frames after the anchor, negative for before',
    required: false,
  ),
];

final insertSequenceBlock = CommandEntry(
  name: 'insertSequenceBlock',
  doc:
      'Place a block on a block track of a sequence. Its start is a frame '
      '("start") or follows something ("at" with "offset"), so it moves '
      'when that moves. A clip or sequence block names its "resource", a '
      'component block the "component" type on the role\'s node, an audio '
      'or footage block its "asset". Blocks that overlap on a track both '
      'contribute, and their fades are the crossfade. Give the block an '
      '"id" to name it in later commands and in anchors.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'track', type: ParamType.integer, label: 'Track index'),
    ParamSpec(
      name: 'id',
      type: ParamType.string,
      label: 'Block id',
      description: 'Unique in the sequence (default b1, b2 and so on)',
      required: false,
    ),
    ..._timeParams,
    ..._blockParams,
    ParamSpec(
      name: 'resource',
      type: ParamType.resourceRef,
      label: 'Clip or sequence',
      required: false,
    ),
    ParamSpec(
      name: 'asset',
      type: ParamType.string,
      label: 'Asset path',
      required: false,
    ),
    ParamSpec(
      name: 'component',
      type: ParamType.string,
      label: 'Component type',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final index = requireInt(params, 'track');
    final track = _requireBlockTrack(before, index);
    final start = _blockStart(params);
    if (start == null) {
      throw const CommandException('A block needs "start" or "at"');
    }
    final taken = {
      for (final t in before.tracks)
        if (t is SequenceBlockTrack)
          for (final b in t.blocks) b.id,
    };
    var id = optionalString(params, 'id');
    if (id == null) {
      var n = taken.length + 1;
      while (taken.contains('b$n')) {
        n++;
      }
      id = 'b$n';
    }
    final resource = optionalResourceId(params, 'resource');
    var duration = optionalInt(params, 'duration');
    if (duration == null) {
      // A clip or a sequence placed with no length lasts as long as it does.
      final placed = resource == null ? null : ctx.document.resource(resource);
      duration = switch (placed) {
        AnimationClipResource(:final duration?, :final frameRate) =>
          before.frameRate.nearestFrame(frameRate.secondsAt(duration)),
        SequenceResource() => before.frameRate.nearestFrame(
          placed.frameRate.secondsAt(sequenceDuration(placed)),
        ),
        _ => throw const CommandException(
          'A block needs "duration", unless it places a clip or a sequence '
          'that has one',
        ),
      };
    }
    final block = SequenceBlock(
      id: id,
      start: start,
      duration: duration,
      sourceOffset: optionalInt(params, 'sourceOffset') ?? 0,
      timeScale: optionalDouble(params, 'timeScale') ?? 1,
      loop: _enumParam(
        params,
        'loop',
        SequenceBlockLoop.values,
        SequenceBlockLoop.once,
      ),
      weight: optionalDouble(params, 'weight') ?? 1,
      fadeIn: optionalInt(params, 'fadeIn') ?? 0,
      fadeOut: optionalInt(params, 'fadeOut') ?? 0,
      resource: resource,
      asset: optionalString(params, 'asset'),
      component: optionalString(params, 'component'),
    );
    final tracks = List.of(before.tracks)
      ..[index] = track.copyWith(blocks: [...track.blocks, block]);
    return _commitSequence(
      ctx,
      'Insert sequence block',
      before,
      before.copyWith(tracks: tracks),
    );
  },
);

final setSequenceBlock = CommandEntry(
  name: 'setSequenceBlock',
  doc:
      'Change a block of a sequence, by its id. Only the fields given '
      'change. Move it with "start" or "at", trim it with "duration" and '
      '"sourceOffset", retime it with "timeScale", or move it to another '
      'track of the same kind with "track". Whatever is anchored to the '
      'block follows.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'block', type: ParamType.string, label: 'Block id'),
    ParamSpec(
      name: 'track',
      type: ParamType.integer,
      label: 'Track index',
      description: 'Moves the block to this track',
      required: false,
    ),
    ..._timeParams,
    ..._blockParams,
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final id = requireString(params, 'block');
    final (trackIndex, blockIndex) = _requireBlock(before, id);
    final track = before.tracks[trackIndex] as SequenceBlockTrack;
    final block = track.blocks[blockIndex];
    final loopName = optionalString(params, 'loop');
    final changed = block.copyWith(
      start: _blockStart(params),
      duration: optionalInt(params, 'duration'),
      sourceOffset: optionalInt(params, 'sourceOffset'),
      timeScale: optionalDouble(params, 'timeScale'),
      loop: loopName == null
          ? null
          : _enumParam(params, 'loop', SequenceBlockLoop.values, block.loop),
      weight: optionalDouble(params, 'weight'),
      fadeIn: optionalInt(params, 'fadeIn'),
      fadeOut: optionalInt(params, 'fadeOut'),
    );
    final tracks = List.of(before.tracks);
    final to = optionalInt(params, 'track') ?? trackIndex;
    if (to == trackIndex) {
      tracks[trackIndex] = track.copyWith(
        blocks: List.of(track.blocks)..[blockIndex] = changed,
      );
    } else {
      final target = _requireBlockTrack(before, to);
      if (target.kind != track.kind) {
        throw CommandException(
          'Block "$id" is on a ${track.kind} track and track $to holds '
          '${target.kind} blocks',
        );
      }
      tracks[trackIndex] = track.copyWith(
        blocks: List.of(track.blocks)..removeAt(blockIndex),
      );
      tracks[to] = target.copyWith(blocks: [...target.blocks, changed]);
    }
    return _commitSequence(
      ctx,
      'Edit sequence block',
      before,
      before.copyWith(tracks: tracks),
    );
  },
);

final removeSequenceBlock = CommandEntry(
  name: 'removeSequenceBlock',
  doc:
      'Remove a block from a sequence, by its id. Refused while something '
      'is anchored to it.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'block', type: ParamType.string, label: 'Block id'),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final id = requireString(params, 'block');
    final (trackIndex, blockIndex) = _requireBlock(before, id);
    final track = before.tracks[trackIndex] as SequenceBlockTrack;
    final tracks = List.of(before.tracks)
      ..[trackIndex] = track.copyWith(
        blocks: List.of(track.blocks)..removeAt(blockIndex),
      );
    return _commitSequence(
      ctx,
      'Remove sequence block',
      before,
      before.copyWith(tracks: tracks),
    );
  },
);

final setSequenceMarker = CommandEntry(
  name: 'setSequenceMarker',
  doc:
      'Add a marker to a sequence, or change the one of that name. An '
      '"event" marker tells listeners when the playhead crosses it, a '
      '"hold" stops the playhead until the sequence is resumed, and a '
      '"branch" moves it to the marker named by "target" while its '
      '"conditions" hold ({param, op, value} against the sequence\'s '
      'parameters). Its time is a frame ("start") or follows something '
      '("at" with "offset"). Other times can follow it as marker:<name>.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'name', type: ParamType.string, label: 'Marker name'),
    ..._timeParams,
    ParamSpec(
      name: 'kind',
      type: ParamType.string,
      label: 'Kind (event|hold|branch)',
      required: false,
    ),
    ParamSpec(
      name: 'payload',
      type: ParamType.string,
      label: 'Payload',
      required: false,
    ),
    ParamSpec(
      name: 'target',
      type: ParamType.string,
      label: 'Branch target',
      required: false,
    ),
    ParamSpec(
      name: 'conditions',
      type: ParamType.jsonList,
      label: 'Branch conditions',
      required: false,
    ),
    ParamSpec(
      name: 'skip',
      type: ParamType.string,
      label: 'Skip policy (fireAll|fireLast|none)',
      description: 'Whether an event fires when the playhead jumps over it',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final name = requireString(params, 'name');
    if (name.isEmpty) throw const CommandException('A marker needs a name');
    final index = before.markers.indexWhere((m) => m.name == name);
    final existing = index < 0 ? null : before.markers[index];
    final time = _blockStart(params) ?? existing?.time;
    if (time == null) {
      throw const CommandException('A new marker needs "start" or "at"');
    }
    final rawConditions = params['conditions'];
    if (rawConditions != null && rawConditions is! List) {
      throw const CommandException('conditions must be a list');
    }
    final marker = SequenceMarker(
      name,
      time,
      kind: _enumParam(
        params,
        'kind',
        SequenceMarkerKind.values,
        existing?.kind ?? SequenceMarkerKind.event,
      ),
      payload: optionalString(params, 'payload') ?? existing?.payload,
      target: optionalString(params, 'target') ?? existing?.target,
      conditions: rawConditions == null
          ? existing?.conditions
          : [
              for (final entry in rawConditions as List)
                switch (entry) {
                  {'param': final String param} => MachineCondition(
                    param,
                    entry['op'] as String? ?? 'eq',
                    switch (entry['value']) {
                      final bool value => BoolValue(value),
                      final num value => DoubleValue(value.toDouble()),
                      _ => const BoolValue(true),
                    },
                  ),
                  _ => throw const CommandException(
                    'A condition is {param, op, value}',
                  ),
                },
            ],
      skip: _enumParam(
        params,
        'skip',
        SequenceSkipPolicy.values,
        existing?.skip ?? SequenceSkipPolicy.fireAll,
      ),
      unknown: existing?.unknown ?? const {},
    );
    final markers = List.of(before.markers);
    if (index < 0) {
      markers.add(marker);
    } else {
      markers[index] = marker;
    }
    return _commitSequence(
      ctx,
      index < 0 ? 'Add sequence marker' : 'Edit sequence marker',
      before,
      before.copyWith(markers: markers),
    );
  },
);

final removeSequenceMarker = CommandEntry(
  name: 'removeSequenceMarker',
  doc:
      'Remove a marker from a sequence. Refused while something is '
      'anchored to it or branches to it.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'name', type: ParamType.string, label: 'Marker name'),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final name = requireString(params, 'name');
    if (!before.markers.any((m) => m.name == name)) {
      throw CommandException('Sequence "${before.name}" has no marker "$name"');
    }
    return _commitSequence(
      ctx,
      'Remove sequence marker',
      before,
      before.copyWith(
        markers: [
          for (final m in before.markers)
            if (m.name != name) m,
        ],
      ),
    );
  },
);

final setSequenceTranscript = CommandEntry(
  name: 'setSequenceTranscript',
  doc:
      'Replace a sequence\'s transcript, its spoken cues with their times '
      'in frames: {id, start, end, text, speaker, words} where each word is '
      '[text, start, end]. Every time anchored to a cue or a word moves to '
      'follow, so swapping a guide voice for a recorded take retimes '
      'whatever was cut to it.',
  category: 'Sequence',
  paramSchema: const [
    _sequenceIdParam,
    ParamSpec(name: 'cues', type: ParamType.jsonList, label: 'Cues'),
  ],
  execute: (ctx, params) {
    final before = _requireSequence(
      ctx,
      requireResourceId(params, 'sequenceId'),
    );
    final cues = params['cues'];
    if (cues is! List) throw const CommandException('cues must be a list');
    final parsed = _parseSequence(before.id, {'transcript': cues}, 'cues');
    return _commitSequence(
      ctx,
      'Set sequence transcript',
      before,
      before.copyWith(transcript: parsed.transcript),
    );
  },
);

/// The sequence command set, registered by `registerBuiltinCommands`.
final List<CommandEntry> sequenceCommands = [
  createSequence,
  setSequenceData,
  setSequenceMetadata,
  addSequenceRole,
  bindSequenceRole,
  removeSequenceRole,
  addSequenceTrack,
  removeSequenceTrack,
  setSequenceKeys,
  insertSequenceBlock,
  setSequenceBlock,
  removeSequenceBlock,
  setSequenceMarker,
  removeSequenceMarker,
  setSequenceTranscript,
];
