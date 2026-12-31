// Covers the animation clip command set: clip creation and metadata, track
// add/remove/rebind/flags, key edits on scalar, rotation, and discrete
// lanes, events, and undo across all of it (every edit is one reversible
// resource replacement).

import 'dart:math';
import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:test/test.dart';

void main() {
  AnimationClipResource clip(EditorSession session, LocalId id) =>
      session.document.resources[id]! as AnimationClipResource;

  LocalId createClip(EditorSession session, {String name = 'walk'}) => session
      .run('createAnimationClip', {'name': name})
      .records
      .single
      .targetId;

  test('renaming a clip carries the autoplay of players listing it', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    final other = createClip(session, name: 'idle');
    ComponentSpec player(String autoplay, LocalId listed) => ComponentSpec(
      'animationPlayer',
      properties: {
        'clips': ListValue([ResourceRefValue(listed)]),
        'autoplay': StringValue(autoplay),
      },
    );
    final lists = session.document.createNode(name: 'a', root: true)
      ..components.add(player('walk', id));
    // Autoplays a different clip that happens to share the old name.
    final unrelated = session.document.createNode(name: 'b', root: true)
      ..components.add(player('walk', other));
    String autoplayOf(NodeSpec node) =>
        (node.components.single.properties['autoplay']! as StringValue).value;

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'name': 'stroll',
    });
    expect(clip(session, id).name, 'stroll');
    expect(autoplayOf(session.document.nodes[lists.id]!), 'stroll');
    expect(autoplayOf(session.document.nodes[unrelated.id]!), 'walk');

    session.undo();
    expect(clip(session, id).name, 'walk');
    expect(autoplayOf(session.document.nodes[lists.id]!), 'walk');
    expect(
      () => session.run('setAnimationClipMetadata', {
        'clipId': id.toToken(),
        'name': '',
      }),
      throwsA(isA<CommandException>()),
    );
  });

  test('createAnimationClip and metadata edits round-trip with undo', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    expect(clip(session, id).name, 'walk');
    expect(clip(session, id).loop, AnimationLoopMode.loop);

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'name': 'run',
      'duration': 120,
      'loop': 'pingPong',
    });
    expect(clip(session, id).name, 'run');
    expect(clip(session, id).duration, 120);
    expect(clip(session, id).durationSeconds, 2.0);
    expect(clip(session, id).loop, AnimationLoopMode.pingPong);

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'clearDuration': true,
    });
    expect(clip(session, id).duration, isNull);

    session.undo();
    expect(clip(session, id).duration, 120);
    session.undo();
    expect(clip(session, id).name, 'walk');
    session.undo();
    expect(session.document.resources[id], isNull);
  });

  test('tracks add, rebind, flag, and remove', () {
    final session = EditorSession.empty();
    final node = session.document.createNode(name: 'bone', root: true);
    final id = createClip(session);

    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.trs.t',
      'target': node.id.toToken(),
    });
    var track = clip(session, id).tracks.single;
    expect(track.target, node.id);
    expect(track.targetPath, 'bone');
    expect(track.property, AnimationTrackProperties.translation);

    session.run('setAnimationTrackBinding', {
      'clipId': id.toToken(),
      'track': 0,
      'clearTarget': true,
      'path': 'Hips/Spine',
    });
    track = clip(session, id).tracks.single;
    expect(track.target, isNull);
    expect(track.targetPath, 'Hips/Spine');

    session.run('setAnimationTrackFlags', {
      'clipId': id.toToken(),
      'track': 0,
      'muted': true,
    });
    expect(clip(session, id).tracks.single.muted, isTrue);

    session.run('removeAnimationTrack', {'clipId': id.toToken(), 'track': 0});
    expect(clip(session, id).tracks, isEmpty);
    session.undo();
    expect(clip(session, id).tracks.single.muted, isTrue);
  });

  test('a track property is spelled the way the document spells it', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    void add(String property) => session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': property,
      'path': 'bone',
    });

    // The path a prefab override uses for the same value.
    expect(AnimationTrackProperties.translation, 'transform.trs.t');
    expect(
      prefabOverrideAspect(AnimationTrackProperties.rotation),
      PrefabOverrideAspect.transform,
    );
    expect(
      prefabOverrideAspect(AnimationTrackProperties.visible),
      PrefabOverrideAspect.visible,
    );
    for (final property in [
      'transform.trs.t',
      'transform.trs.r',
      'transform.trs.s',
      'visible',
      'weights',
      'components.pointLight.intensity',
      'material.baseColorFactor',
    ]) {
      add(property);
    }
    expect(clip(session, id).tracks, hasLength(7));

    for (final property in [
      'transform.position',
      'transform.translation',
      'components.pointLight',
      'material.',
      'intensity',
      '',
    ]) {
      expect(
        () => add(property),
        throwsA(isA<CommandException>()),
        reason: '"$property"',
      );
    }
    expect(clip(session, id).tracks, hasLength(7));
  });

  test('a second track on the same property of a node is refused', () {
    final session = EditorSession.empty();
    final node = session.document.createNode(name: 'bone', root: true);
    final id = createClip(session);
    void add(Map<String, Object?> target, String property) => session.run(
      'addAnimationTrack',
      {'clipId': id.toToken(), 'property': property, ...target},
    );

    add({'target': node.id.toToken()}, 'transform.trs.t');
    expect(
      () => add({'target': node.id.toToken()}, 'transform.trs.t'),
      throwsA(isA<CommandException>()),
    );
    // A path-only track naming the same node collides with the bound one.
    expect(
      () => add({'path': 'bone'}, 'transform.trs.t'),
      throwsA(isA<CommandException>()),
    );
    expect(clip(session, id).tracks, hasLength(1));

    // Another property, or another node, is a different track.
    add({'target': node.id.toToken()}, 'transform.trs.s');
    add({'path': 'other'}, 'transform.trs.t');
    expect(clip(session, id).tracks, hasLength(3));

    // Rebinding onto a driven property is refused too.
    expect(
      () => session.run('setAnimationTrackBinding', {
        'clipId': id.toToken(),
        'track': 2,
        'target': node.id.toToken(),
      }),
      throwsA(isA<CommandException>()),
    );
    expect(clip(session, id).tracks[2].targetPath, 'other');
  });

  test('scalar keys insert, replace wholesale, and delete', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'components.pointLight.intensity',
    });

    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {'f': 0, 'v': 1.0},
    });
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {
        'f': 60,
        'v': 3.0,
        'i': 'bezier',
        'tout': [12.0, 0.1],
      },
    });
    ScalarCurveLane lane() =>
        (clip(session, id).tracks.single.data as KeyframedTrackData)
                .lanes
                .single
            as ScalarCurveLane;
    expect(lane().keys.map((k) => k.frame), [0, 60]);
    expect(lane().keys[1].interp, AnimationKeyInterp.bezier);
    expect(lane().keys[1].outTangent!.df, 12.0);

    // Replacing a key on an existing frame keeps one key.
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {'f': 60, 'v': 5.0},
    });
    expect(lane().keys, hasLength(2));
    expect(lane().keys[1].v, 5.0);

    // Wholesale replacement (a drag commit) re-sorts by time.
    session.run('setAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'keys': [
        {'f': 120, 'v': 8.0},
        {'f': 30, 'v': 2.0, 'i': 'constant'},
      ],
    });
    expect(lane().keys.map((k) => k.frame), [30, 120]);
    expect(lane().keys[0].interp, AnimationKeyInterp.constant);

    session.run('deleteAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [30],
    });
    expect(lane().keys.map((k) => k.frame), [120]);

    session.undo();
    expect(lane().keys, hasLength(2));
  });

  test('rotation and discrete lanes carry their own key shapes', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.trs.r',
    });
    session.run('setAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'lane': 'q',
      'keys': [
        {
          'f': 0,
          'q': [0.0, 0.0, 0.0, 1.0],
        },
        {
          'f': 60,
          'q': [0.0, 0.7071, 0.0, 0.7071],
          'i': 'linear',
        },
      ],
    });
    final rotation =
        (clip(session, id).tracks[0].data as KeyframedTrackData).lanes.single
            as RotationCurveLane;
    expect(rotation.keys[1].q.y, closeTo(0.7071, 1e-6));
    expect(rotation.keys[1].interp, AnimationKeyInterp.linear);

    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'visible',
    });
    session.run('setAnimationKeys', {
      'clipId': id.toToken(),
      'track': 1,
      'lane': 'v',
      'keys': [
        {'f': 0, 'v': true},
        {'f': 30, 'v': false},
      ],
    });
    final discrete =
        (clip(session, id).tracks[1].data as KeyframedTrackData).lanes.single
            as DiscreteCurveLane;
    expect((discrete.keys[1].value as BoolValue).value, isFalse);
  });

  test('locked tracks refuse key edits', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'visible',
    });
    session.run('setAnimationTrackFlags', {
      'clipId': id.toToken(),
      'track': 0,
      'locked': true,
    });
    expect(
      () => session.run('insertAnimationKey', {
        'clipId': id.toToken(),
        'track': 0,
        'lane': 'v',
        'key': {'f': 0, 'v': true},
      }),
      throwsA(isA<CommandException>()),
    );
  });

  test('keyAnimationValue spans every lane in one undoable step', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.trs.t',
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 0,
      'frame': 30,
      'value': {'x': 1.0, 'y': 2.0, 'z': 3.0},
    });
    KeyframedTrackData data() =>
        clip(session, id).tracks.single.data as KeyframedTrackData;
    expect(data().lanes, hasLength(3));
    final y = data().lanes[1] as ScalarCurveLane;
    expect(y.lane, 'y');
    expect(y.keys.single.v, 2.0);

    // A rotation value on a rotation track lands as one quaternion key.
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.trs.r',
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 1,
      'frame': 0,
      'value': {'x': 0.0, 'y': 0.0, 'z': 0.0, 'w': 1.0},
    });
    final rotation =
        (clip(session, id).tracks[1].data as KeyframedTrackData).lanes.single;
    expect(rotation, isA<RotationCurveLane>());

    // One undo removes all three lanes' keys at once.
    session.undo();
    session.undo(); // remove the rotation track add? no, the key edit.
    expect(data().lanes, hasLength(3));
    session.undo(); // the vector key edit
    expect(data().lanes, isEmpty);
  });

  test('moveAnimationKeys shifts every lane and clamps at zero', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.trs.t',
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 0,
      'frame': 30,
      'value': {'x': 1.0, 'y': 2.0, 'z': 3.0},
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 0,
      'frame': 60,
      'value': {'x': 4.0, 'y': 5.0, 'z': 6.0},
    });
    session.run('moveAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [30],
      'delta': 15,
    });
    final x =
        (clip(session, id).tracks.single.data as KeyframedTrackData).lanes[0]
            as ScalarCurveLane;
    expect(x.keys.map((k) => k.frame), [45, 60]);
    expect(x.keys[0].v, 1.0);

    // A move past the start stops at frame 0, and a key moved onto another
    // replaces it.
    session.run('moveAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [45],
      'delta': -100,
    });
    session.run('moveAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [0],
      'delta': 60,
    });
    final moved =
        (clip(session, id).tracks.single.data as KeyframedTrackData).lanes[0]
            as ScalarCurveLane;
    expect(moved.keys.map((k) => k.frame), [60]);
    expect(moved.keys.single.v, 1.0);
  });

  test('state machines create, validate, and replace wholesale', () {
    final session = EditorSession.empty();
    final clipId = createClip(session, name: 'idle');
    final machineId = session
        .run('createStateMachine', {
          'name': 'locomotion',
          'machine': {
            'parameters': [
              {'name': 'speed', 'kind': 'number', 'default': 0},
              {'name': 'jump', 'kind': 'trigger'},
            ],
            'states': [
              {'name': 'idle', 'clip': clipId.toToken()},
              {'name': 'run'},
            ],
            'transitions': [
              {
                'from': 'idle',
                'to': 'run',
                'conditions': [
                  {'param': 'speed', 'op': 'gt', 'value': 0.5},
                ],
                'switch': 'sync',
              },
            ],
            'default': 'idle',
          },
        })
        .records
        .single
        .targetId;

    AnimationStateMachineResource machine() =>
        session.document.resources[machineId]! as AnimationStateMachineResource;
    expect(machine().parameters, hasLength(2));
    expect(machine().states[0].clip, clipId);
    expect(machine().transitions.single.switchMode, 'sync');
    expect(machine().defaultState, 'idle');

    // Validation names the offender.
    expect(
      () => session.run('setStateMachineData', {
        'machineId': machineId.toToken(),
        'machine': {
          'states': [
            {'name': 'idle'},
          ],
          'transitions': [
            {'from': 'idle', 'to': 'sprint'},
          ],
        },
      }),
      throwsA(
        isA<CommandException>().having(
          (e) => e.message,
          'message',
          contains('sprint'),
        ),
      ),
    );

    session.run('setStateMachineData', {
      'machineId': machineId.toToken(),
      'machine': {
        'states': [
          {'name': 'only'},
        ],
        'default': 'only',
      },
    });
    expect(machine().states.single.name, 'only');
    session.undo();
    expect(machine().states, hasLength(2));
  });

  test('a state keeps a parent that names another state', () {
    final session = EditorSession.empty();
    LocalId create(List<Map<String, Object?>> states) => session
        .run('createStateMachine', {
          'name': 'nested',
          'machine': {'states': states},
        })
        .records
        .single
        .targetId;

    final id = create([
      {'name': 'grounded'},
      {'name': 'walk', 'parent': 'grounded'},
    ]);
    final machine =
        session.document.resources[id]! as AnimationStateMachineResource;
    expect(machine.states.map((s) => s.parent), [null, 'grounded']);

    // The parent survives the file.
    final restored =
        readFscene(writeFscene(session.document)).resources[id]!
            as AnimationStateMachineResource;
    expect(restored.states[1].parent, 'grounded');

    expect(
      () => create([
        {'name': 'walk', 'parent': 'nowhere'},
      ]),
      throwsA(isA<CommandException>()),
    );
    expect(
      () => create([
        {'name': 'a', 'parent': 'b'},
        {'name': 'b', 'parent': 'a'},
      ]),
      throwsA(isA<CommandException>()),
    );
  });

  test('events replace wholesale, sorted by time', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('setAnimationEvents', {
      'clipId': id.toToken(),
      'events': [
        {'f': 90, 'name': 'land'},
        {'f': 30, 'name': 'jump', 'payload': 'high'},
      ],
    });
    final events = clip(session, id).events;
    expect(events.map((e) => e.name), ['jump', 'land']);
    expect(events.first.payload, 'high');
  });
  LocalId floatsPayload(EditorSession session, List<double> values) {
    final floats = Float32List.fromList(values);
    return session.document
        .addPayload(
          PayloadSpec(
            session.document.newId(),
            encoding: PayloadEncoding.floats,
            length: floats.lengthInBytes,
            bytes: floats.buffer.asUint8List(
              floats.offsetInBytes,
              floats.lengthInBytes,
            ),
          ),
        )
        .id;
  }

  // Replaces the clip wholesale so the test can seed a sampled track, which
  // no command produces (they only author keyframed data).
  void seedSampledTrack(
    EditorSession session,
    LocalId clipId, {
    required String property,
    required List<double> times,
    required List<double> values,
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    List<double>? inTangents,
    List<double>? outTangents,
    bool legacyLeftHanded = false,
  }) {
    final existing = clip(session, clipId);
    session.document.addResource(
      existing.copyWith(
        tracks: [
          AnimationTrackSpec(
            targetPath: 'joint',
            property: property,
            data: SampledTrackData(
              timeline: floatsPayload(session, times),
              keyframes: floatsPayload(session, values),
              interpolation: interpolation,
              inTangents: inTangents == null
                  ? null
                  : floatsPayload(session, inTangents),
              outTangents: outTangents == null
                  ? null
                  : floatsPayload(session, outTangents),
              legacyLeftHanded: legacyLeftHanded,
            ),
          ),
        ],
      ),
    );
  }

  test('converting a sampled track decimates collinear samples away', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    // A straight ramp on x, a constant y, a constant z. Every interior
    // sample is predictable, so only the endpoints survive.
    seedSampledTrack(
      session,
      id,
      property: AnimationTrackProperties.translation,
      times: [0, 1, 2, 3, 4],
      values: [
        0, 5, 0, //
        1, 5, 0,
        2, 5, 0,
        3, 5, 0,
        4, 5, 0,
      ],
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0.001,
    });

    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    final lanes = data.lanes.cast<ScalarCurveLane>();
    expect(lanes.map((l) => l.lane), ['x', 'y', 'z']);
    for (final lane in lanes) {
      expect(lane.keys.length, 2, reason: 'lane ${lane.lane} should decimate');
      expect(lane.keys.first.frame, 0);
      expect(lane.keys.last.frame, 240);
    }
    expect(lanes[0].keys.last.v, 4);
    expect(lanes[1].keys.first.v, 5);
  });

  test('conversion keeps samples a tolerance cannot explain away', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    // A spike at t=2 that no chord predicts.
    seedSampledTrack(
      session,
      id,
      property: 'components.pointLight.intensity',
      times: [0, 1, 2, 3, 4],
      values: [0, 0, 10, 0, 0],
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0.001,
    });
    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    final lane = data.lanes.single as ScalarCurveLane;
    expect(lane.lane, '');
    expect(lane.keys.map((k) => k.frame), containsAll(<int>[0, 120, 240]));
    expect(lane.keys.firstWhere((k) => k.frame == 120).v, 10);
  });

  test('a zero tolerance keeps every sample, and undo restores the track', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    seedSampledTrack(
      session,
      id,
      property: AnimationTrackProperties.translation,
      times: [0, 1, 2],
      values: [0, 0, 0, 1, 1, 1, 2, 2, 2],
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0,
    });
    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    expect((data.lanes.first as ScalarCurveLane).keys.length, 3);

    session.undo();
    expect(clip(session, id).tracks.single.data, isA<SampledTrackData>());
  });

  test('a cubic spline converts its values, not its tangents', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    seedSampledTrack(
      session,
      id,
      property: 'components.pointLight.intensity',
      times: [0, 1, 2],
      values: [0, 10, 0],
      interpolation: AnimationInterpolation.cubicSpline,
      inTangents: [7, 7, 7],
      outTangents: [9, 9, 9],
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0,
    });
    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    final lane = data.lanes.single as ScalarCurveLane;
    expect(lane.keys.map((k) => k.v), [0, 10, 0]);
  });

  test('legacy left-handed samples convert reflected', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    seedSampledTrack(
      session,
      id,
      property: AnimationTrackProperties.translation,
      times: [0, 1],
      values: [1, 2, 3, 4, 5, 6],
      legacyLeftHanded: true,
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0,
    });
    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    final lanes = data.lanes.cast<ScalarCurveLane>();
    expect([for (final l in lanes) l.keys.first.v], [1, 2, -3]);
    expect([for (final l in lanes) l.keys.last.v], [4, 5, -6]);
  });

  // A yaw sweep sampled on the slerp path: every interior sample is exactly
  // what the two endpoints reconstruct, so slerp-aware decimation drops them.
  // Component-space decimation would not, since the components are sinusoids.
  List<double> yawSamples(List<double> angles) => [
    for (final angle in angles) ...[0.0, sin(angle / 2), 0.0, cos(angle / 2)],
  ];

  test('a rotation track decimates against slerp, not component error', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    seedSampledTrack(
      session,
      id,
      property: AnimationTrackProperties.rotation,
      times: [0, 1, 2, 3, 4],
      values: yawSamples([0, pi / 8, pi / 4, 3 * pi / 8, pi / 2]),
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0.001,
    });
    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    final lane = data.lanes.single as RotationCurveLane;
    expect(lane.keys.length, 2);
    expect(lane.keys.first.frame, 0);
    expect(lane.keys.last.frame, 240);
  });

  test('a rotation track keeps a sample the slerp path misses', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    // The midpoint doubles back, so no slerp of the endpoints reaches it.
    seedSampledTrack(
      session,
      id,
      property: AnimationTrackProperties.rotation,
      times: [0, 1, 2],
      values: yawSamples([0, -pi / 3, pi / 2]),
    );
    session.run('convertAnimationTrackToKeyframed', {
      'clipId': id.toToken(),
      'track': 0,
      'tolerance': 0.01,
    });
    final data = clip(session, id).tracks.single.data as KeyframedTrackData;
    final lane = data.lanes.single as RotationCurveLane;
    expect(lane.keys.length, 3);
  });

  test('converting a path track is refused', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    seedSampledTrack(
      session,
      id,
      property: AnimationTrackProperties.path('light/intensity'),
      times: [0, 1],
      values: [1, 2],
    );
    expect(
      () => session.run('convertAnimationTrackToKeyframed', {
        'clipId': id.toToken(),
        'track': 0,
      }),
      throwsA(isA<CommandException>()),
    );
    expect(clip(session, id).tracks.single.data, isA<SampledTrackData>());
  });

  test('converting an already-keyframed track is refused', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': AnimationTrackProperties.translation,
      'path': 'joint',
    });
    expect(
      () => session.run('convertAnimationTrackToKeyframed', {
        'clipId': id.toToken(),
        'track': 0,
      }),
      throwsA(isA<CommandException>()),
    );
  });

  test('samples between frames convert only on request', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    // 24 a second, which a 60 a second grid cannot hold.
    seedSampledTrack(
      session,
      id,
      property: 'components.pointLight.intensity',
      times: [0, 1 / 24, 2 / 24],
      values: [0, 10, 0],
    );
    Object? convert(Map<String, Object?> extra) => session.run(
      'convertAnimationTrackToKeyframed',
      {'clipId': id.toToken(), 'track': 0, 'tolerance': 0, ...extra},
    );
    expect(
      () => convert(const {}),
      throwsA(
        isA<CommandException>().having(
          (e) => e.message,
          'message',
          allOf(contains('between frames'), contains('frame rate to 24')),
        ),
      ),
    );
    expect(clip(session, id).tracks.single.data, isA<SampledTrackData>());

    // On the rate the samples were made at, every key lands on a frame.
    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'frameRate': 24,
    });
    convert(const {});
    final lane =
        (clip(session, id).tracks.single.data as KeyframedTrackData)
                .lanes
                .single
            as ScalarCurveLane;
    expect(lane.keys.map((k) => k.frame), [0, 1, 2]);

    session.undo();
    session.undo();
    convert(const {'snap': true});
    final snapped =
        (clip(session, id).tracks.single.data as KeyframedTrackData)
                .lanes
                .single
            as ScalarCurveLane;
    // 2.5 and 5 frames at 60 a second.
    expect(snapped.keys.map((k) => k.frame), [0, 3, 5]);
  });

  test('a new frame rate keeps keys where they are in time', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'components.pointLight.intensity',
    });
    session.run('setAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'keys': [
        {'f': 0, 'v': 0.0},
        {
          'f': 30,
          'v': 1.0,
          'i': 'bezier',
          'tout': [6.0, 0.5],
        },
      ],
    });
    session.run('setAnimationEvents', {
      'clipId': id.toToken(),
      'events': [
        {'f': 60, 'name': 'end'},
      ],
    });
    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'duration': 120,
    });

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'frameRate': 120,
    });
    var edited = clip(session, id);
    var lane =
        (edited.tracks.single.data as KeyframedTrackData).lanes.single
            as ScalarCurveLane;
    expect(edited.frameRate, const FrameRate(120));
    expect(lane.keys.map((k) => k.frame), [0, 60]);
    expect(lane.keys[1].outTangent!.df, 12.0);
    expect(edited.events.single.frame, 120);
    expect(edited.duration, 240);
    expect(edited.durationSeconds, 2.0);

    // 30 a second still holds every key.
    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'frameRate': 30,
    });
    edited = clip(session, id);
    lane =
        (edited.tracks.single.data as KeyframedTrackData).lanes.single
            as ScalarCurveLane;
    expect(lane.keys.map((k) => k.frame), [0, 15]);
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {'f': 1, 'v': 2.0},
    });
    expect(
      () => session.run('setAnimationClipMetadata', {
        'clipId': id.toToken(),
        'frameRate': 24,
      }),
      throwsA(
        isA<CommandException>().having(
          (e) => e.message,
          'message',
          contains('falls between frames'),
        ),
      ),
    );
    expect(clip(session, id).frameRate, const FrameRate(30));
  });

  test('a fractional frame rate is created and kept', () {
    final session = EditorSession.empty();
    final id = session
        .run('createAnimationClip', {
          'name': 'ntsc',
          'frameRate': 30000,
          'frameRateDenominator': 1001,
          'duration': 30,
        })
        .records
        .single
        .targetId;
    expect(clip(session, id).frameRate, const FrameRate(30000, 1001));
    expect(clip(session, id).durationSeconds, closeTo(1.001, 1e-12));
    expect(
      () => session.run('createAnimationClip', {'name': 'bad', 'frameRate': 0}),
      throwsA(isA<CommandException>()),
    );
  });

  test('a key between frames or before frame 0 is refused', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'components.pointLight.intensity',
    });
    for (final key in [
      {'f': 0.5, 'v': 1.0},
      {'f': -1, 'v': 1.0},
      {'t': 0.5, 'v': 1.0},
    ]) {
      expect(
        () => session.run('insertAnimationKey', {
          'clipId': id.toToken(),
          'track': 0,
          'key': key,
        }),
        throwsA(isA<CommandException>()),
        reason: '$key',
      );
    }
    // A whole number sent as a double is still a frame.
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {'f': 12.0, 'v': 1.0},
    });
    final lane =
        (clip(session, id).tracks.single.data as KeyframedTrackData)
                .lanes
                .single
            as ScalarCurveLane;
    expect(lane.keys.single.frame, 12);
  });

  test('edits keep fields the engine does not know', () {
    const extra = {'dev.example.note': 'kept'};
    final session = EditorSession.empty();
    final id = session.document.newId();
    session.document.addResource(
      AnimationClipResource(
        id,
        name: 'walk',
        unknown: extra,
        events: [AnimationEventKey(30, 'step', unknown: extra)],
        tracks: [
          AnimationTrackSpec(
            targetPath: 'lamp',
            property: 'components.pointLight.intensity',
            unknown: extra,
            data: KeyframedTrackData(
              unknown: extra,
              lanes: [
                ScalarCurveLane(
                  '',
                  unknown: extra,
                  keys: [
                    ScalarKey(0, 1, unknown: extra),
                    ScalarKey(30, 2, unknown: extra),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'name': 'stroll',
      'frameRate': 120,
    });
    session.run('setAnimationTrackFlags', {
      'clipId': id.toToken(),
      'track': 0,
      'muted': true,
    });
    session.run('moveAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [60],
      'delta': 10,
    });
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {'f': 100, 'v': 3.0},
    });
    session.run('deleteAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [100],
    });

    final edited = clip(session, id);
    expect(edited.name, 'stroll');
    expect(edited.unknown, extra);
    expect(edited.events.single.frame, 60);
    expect(edited.events.single.unknown, extra);
    final track = edited.tracks.single;
    expect(track.muted, isTrue);
    expect(track.unknown, extra);
    expect(track.data.unknown, extra);
    final lane =
        (track.data as KeyframedTrackData).lanes.single as ScalarCurveLane;
    expect(lane.unknown, extra);
    expect(lane.keys.map((k) => k.frame), [0, 70]);
    expect(lane.keys.map((k) => k.unknown), everyElement(extra));
  });

  group('a call that cannot do what it says fails', () {
    late EditorSession session;
    late LocalId id;
    setUp(() {
      session = EditorSession.empty();
      id = createClip(session);
      session.run('addAnimationTrack', {
        'clipId': id.toToken(),
        'property': 'components.pointLight.intensity',
      });
      session.run('setAnimationKeys', {
        'clipId': id.toToken(),
        'track': 0,
        'keys': [
          {'f': 0, 'v': 1.0},
          {'f': 30, 'v': 2.0},
        ],
      });
    });

    void refused(String command, Map<String, Object?> params, String says) {
      expect(
        () => session.run(command, {'clipId': id.toToken(), ...params}),
        throwsA(
          isA<CommandException>().having(
            (e) => e.message,
            'message',
            contains(says),
          ),
        ),
        reason: '$command $params',
      );
    }

    test('a param the command does not have', () {
      refused('setAnimationKeys', {
        'track': 0,
        'keys': const [],
        'times': const [],
      }, 'has no param "times"');
      refused('setAnimationClipMetadata', {'fps': 30}, 'has no param "fps"');
      // The same holds inside a batch, and nothing is left changed.
      expect(
        () => session.runAll([
          CommandCall('setAnimationTrackFlags', {
            'clipId': id.toToken(),
            'track': 0,
            'mute': true,
          }),
        ]),
        throwsA(isA<BatchException>()),
      );
      expect(clip(session, id).tracks.single.muted, isFalse);
    });

    test('an edit that names nothing to change', () {
      refused('setAnimationTrackFlags', {'track': 0}, 'muted, locked');
      refused('setAnimationTrackBinding', {'track': 0}, 'target, a path');
      refused('setAnimationClipMetadata', const {}, 'to change');
      expect(
        () => session.run('createAnimationClip', {'name': ''}),
        throwsA(isA<CommandException>()),
      );
    });

    test('a frame with no key on it', () {
      refused('deleteAnimationKeys', {
        'track': 0,
        'frames': [0, 12],
      }, 'No key on frame 12');
      refused('moveAnimationKeys', {
        'track': 0,
        'frames': [7],
        'delta': 1,
      }, 'No key on frame 7');
      final lane =
          (clip(session, id).tracks.single.data as KeyframedTrackData)
                  .lanes
                  .single
              as ScalarCurveLane;
      expect(lane.keys.map((k) => k.frame), [0, 30]);
    });

    test('two keys on one frame', () {
      refused('setAnimationKeys', {
        'track': 0,
        'keys': [
          {'f': 5, 'v': 1.0},
          {'f': 5, 'v': 2.0},
        ],
      }, 'Two keys sit on frame 5');
    });

    test('a lane the track cannot play', () {
      refused('setAnimationKeys', {
        'track': 0,
        'lane': 'bogus',
        'keys': [
          {'f': 0, 'v': 1.0},
        ],
      }, 'Unknown lane');
      // A stepped lane beside the number lane the track already has.
      refused('insertAnimationKey', {
        'track': 0,
        'lane': 'v',
        'key': {'f': 0, 'v': true},
      }, 'cannot share a track');
      session.run('addAnimationTrack', {
        'clipId': id.toToken(),
        'property': 'transform.trs.r',
        'path': 'bone',
      });
      refused('keyAnimationValue', {
        'track': 1,
        'frame': 0,
        'value': {'x': 0.0, 'y': 90.0, 'z': 0.0},
      }, 'A rotation track has one lane');
    });

    test('a key edit on imported samples', () {
      seedSampledTrack(
        session,
        id,
        property: 'components.pointLight.intensity',
        times: [0, 1],
        values: [1, 2],
      );
      final edits = <(String, Map<String, Object?>)>[
        ('setAnimationKeys', {'keys': const <Object?>[]}),
        (
          'insertAnimationKey',
          {
            'key': {'f': 0, 'v': 1.0},
          },
        ),
        (
          'deleteAnimationKeys',
          {
            'frames': [0],
          },
        ),
        ('keyAnimationValue', {'frame': 0, 'value': 1.0}),
      ];
      for (final (command, params) in edits) {
        refused(command, {'track': 0, ...params}, 'imported samples');
      }
      // The samples are still there.
      expect(clip(session, id).tracks.single.data, isA<SampledTrackData>());
    });

    test('a bone map entry that is not a name', () {
      expect(
        () => session.run('createBoneMap', {
          'name': 'rig',
          'entries': {'Hips': 3},
        }),
        throwsA(isA<CommandException>()),
      );
    });
  });

  test('deleting with no lane clears the frame on every lane at once', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.trs.t',
      'path': 'bone',
    });
    for (final frame in [0, 30]) {
      session.run('keyAnimationValue', {
        'clipId': id.toToken(),
        'track': 0,
        'frame': frame,
        'value': {'x': 1.0, 'y': 2.0, 'z': 3.0},
      });
    }
    session.run('deleteAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'frames': [30],
    });
    KeyframedTrackData data() =>
        clip(session, id).tracks.single.data as KeyframedTrackData;
    expect(data().lanes, hasLength(3));
    for (final lane in data().lanes) {
      expect((lane as ScalarCurveLane).keys.map((k) => k.frame), [0]);
    }
    // One step, so one undo brings all three keys back.
    session.undo();
    for (final lane in data().lanes) {
      expect((lane as ScalarCurveLane).keys.map((k) => k.frame), [0, 30]);
    }
  });
}
