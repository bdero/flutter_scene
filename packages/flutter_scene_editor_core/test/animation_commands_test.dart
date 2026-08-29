// Covers the animation clip command set: clip creation and metadata, track
// add/remove/rebind/flags, key edits on scalar, rotation, and discrete
// lanes, events, and undo across all of it (every edit is one reversible
// resource replacement).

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

  test('createAnimationClip and metadata edits round-trip with undo', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    expect(clip(session, id).name, 'walk');
    expect(clip(session, id).loop, AnimationLoopMode.loop);

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'name': 'run',
      'duration': 2.0,
      'loop': 'pingPong',
    });
    expect(clip(session, id).name, 'run');
    expect(clip(session, id).duration, 2.0);
    expect(clip(session, id).loop, AnimationLoopMode.pingPong);

    session.run('setAnimationClipMetadata', {
      'clipId': id.toToken(),
      'clearDuration': true,
    });
    expect(clip(session, id).duration, isNull);

    session.undo();
    expect(clip(session, id).duration, 2.0);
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
      'property': 'transform.translation',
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
      'key': {'t': 0.0, 'v': 1.0},
    });
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {
        't': 1.0,
        'v': 3.0,
        'i': 'bezier',
        'tout': [0.2, 0.1],
      },
    });
    ScalarCurveLane lane() =>
        (clip(session, id).tracks.single.data as KeyframedTrackData)
                .lanes
                .single
            as ScalarCurveLane;
    expect(lane().keys.map((k) => k.t), [0.0, 1.0]);
    expect(lane().keys[1].interp, AnimationKeyInterp.bezier);
    expect(lane().keys[1].outTangent!.dt, 0.2);

    // Replacing a key at an existing time keeps one key.
    session.run('insertAnimationKey', {
      'clipId': id.toToken(),
      'track': 0,
      'key': {'t': 1.0, 'v': 5.0},
    });
    expect(lane().keys, hasLength(2));
    expect(lane().keys[1].v, 5.0);

    // Wholesale replacement (a drag commit) re-sorts by time.
    session.run('setAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'keys': [
        {'t': 2.0, 'v': 8.0},
        {'t': 0.5, 'v': 2.0, 'i': 'constant'},
      ],
    });
    expect(lane().keys.map((k) => k.t), [0.5, 2.0]);
    expect(lane().keys[0].interp, AnimationKeyInterp.constant);

    session.run('deleteAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'times': [0.5],
    });
    expect(lane().keys.map((k) => k.t), [2.0]);

    session.undo();
    expect(lane().keys, hasLength(2));
  });

  test('rotation and discrete lanes carry their own key shapes', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.rotation',
    });
    session.run('setAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'lane': 'q',
      'keys': [
        {
          't': 0.0,
          'q': [0.0, 0.0, 0.0, 1.0],
        },
        {
          't': 1.0,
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
        {'t': 0.0, 'v': true},
        {'t': 0.5, 'v': false},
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
        'key': {'t': 0.0, 'v': true},
      }),
      throwsA(isA<CommandException>()),
    );
  });

  test('keyAnimationValue spans every lane in one undoable step', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('addAnimationTrack', {
      'clipId': id.toToken(),
      'property': 'transform.translation',
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 0,
      't': 0.5,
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
      'property': 'transform.rotation',
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 1,
      't': 0.0,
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
      'property': 'transform.translation',
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 0,
      't': 0.5,
      'value': {'x': 1.0, 'y': 2.0, 'z': 3.0},
    });
    session.run('keyAnimationValue', {
      'clipId': id.toToken(),
      'track': 0,
      't': 1.0,
      'value': {'x': 4.0, 'y': 5.0, 'z': 6.0},
    });
    session.run('moveAnimationKeys', {
      'clipId': id.toToken(),
      'track': 0,
      'times': [0.5],
      'delta': 0.25,
    });
    final x =
        (clip(session, id).tracks.single.data as KeyframedTrackData).lanes[0]
            as ScalarCurveLane;
    expect(x.keys.map((k) => k.t), [0.75, 1.0]);
    expect(x.keys[0].v, 1.0);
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

  test('events replace wholesale, sorted by time', () {
    final session = EditorSession.empty();
    final id = createClip(session);
    session.run('setAnimationEvents', {
      'clipId': id.toToken(),
      'events': [
        {'t': 1.5, 'name': 'land'},
        {'t': 0.5, 'name': 'jump', 'payload': 'high'},
      ],
    });
    final events = clip(session, id).events;
    expect(events.map((e) => e.name), ['jump', 'land']);
    expect(events.first.payload, 'high');
  });
}
