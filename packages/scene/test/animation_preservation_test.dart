// Animation data this build does not understand must survive a load, a save,
// and the copies an edit makes, at every level of a clip, a state machine and
// a bone map.
import 'dart:convert';

import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:test/test.dart';

const _extra = {
  'dev.example.note': {'by': 'someone'},
};

SceneDocument _document() {
  final doc = SceneDocument();
  doc.createNode(name: 'root', root: true);
  final timeline = doc.addPayload(
    PayloadSpec(doc.newId(), encoding: PayloadEncoding.floats, length: 0),
  );
  final clip = doc.addResource(
    AnimationClipResource(
      doc.newId(),
      name: 'walk',
      events: [AnimationEventKey(30, 'step')],
      tracks: [
        AnimationTrackSpec(
          targetPath: 'lamp',
          property: 'components.pointLight.intensity',
          data: KeyframedTrackData(
            lanes: [
              ScalarCurveLane('', keys: [ScalarKey(0, 1), ScalarKey(60, 2)]),
            ],
          ),
        ),
        AnimationTrackSpec(
          targetPath: 'lamp',
          property: AnimationTrackProperties.rotation,
          data: KeyframedTrackData(
            lanes: [
              RotationCurveLane(keys: [RotationKey(0, Quaternion.identity())]),
            ],
          ),
        ),
        AnimationTrackSpec(
          targetPath: 'lamp',
          property: 'visible',
          data: KeyframedTrackData(
            lanes: [
              DiscreteCurveLane(keys: [DiscreteKey(0, const BoolValue(true))]),
            ],
          ),
        ),
        AnimationTrackSpec(
          targetPath: 'lamp',
          property: AnimationTrackProperties.translation,
          data: SampledTrackData(timeline: timeline.id, keyframes: timeline.id),
        ),
      ],
    ),
  );
  doc.addResource(
    AnimationStateMachineResource(
      doc.newId(),
      name: 'locomotion',
      parameters: [MachineParameter('speed', 'number')],
      states: [
        MachineState('idle', clip: clip.id),
        MachineState('run'),
      ],
      transitions: [
        MachineTransition(
          from: 'idle',
          to: 'run',
          conditions: [MachineCondition('speed', 'gt', const DoubleValue(0.5))],
        ),
      ],
    ),
  );
  doc.addResource(BoneMapResource(doc.newId(), entries: {'Hips': 'Pelvis'}));
  return doc;
}

Map<String, dynamic> _resource(Map<String, dynamic> json, String kind) =>
    (json['resources'] as Map).values.firstWhere(
          (r) => (r as Map)['kind'] == kind,
        )
        as Map<String, dynamic>;

// Every object of the animation resources, the resources included. A key's
// tagged value and a bone map's entries are data, not places for extra keys.
Iterable<Map<String, dynamic>> _objects(Object? node) sync* {
  if (node is Map<String, dynamic>) {
    yield node;
    for (final entry in node.entries) {
      if (entry.key == 'v' || entry.key == 'entries') continue;
      yield* _objects(entry.value);
    }
  } else if (node is List) {
    yield* node.expand(_objects);
  }
}

Map<String, dynamic> _marked() {
  final json = jsonDecode(writeFscene(_document())) as Map<String, dynamic>;
  for (final kind in ['animationClip', 'stateMachine', 'boneMap']) {
    for (final object in _objects(_resource(json, kind)).toList()) {
      object.addAll(_extra);
    }
  }
  return json;
}

int _marks(Map<String, dynamic> json) => [
  for (final kind in ['animationClip', 'stateMachine', 'boneMap'])
    ..._objects(_resource(json, kind)),
].where((object) => object.containsKey(_extra.keys.single)).length;

void main() {
  test('a clean document writes no extra keys', () {
    final text = writeFscene(_document());
    expect(writeFscene(readFscene(text)), text);
  });

  test('unknown keys survive a load and save at every level', () {
    final marked = _marked();
    // The clip, 4 tracks with their data, 3 lanes, 4 keys and the event,
    // then the machine with a parameter, 2 states, a transition and its
    // condition, then the bone map.
    expect(_marks(marked), 1 + 4 + 4 + 3 + 4 + 1 + 1 + 1 + 2 + 1 + 1 + 1);

    final text = const JsonEncoder.withIndent('  ').convert(marked);
    final rewritten =
        jsonDecode(writeFscene(readFscene(text))) as Map<String, dynamic>;
    expect(_marks(rewritten), _marks(marked));
    expect(rewritten, marked);
  });

  test('a copy through a remap keeps them', () {
    final text = const JsonEncoder.withIndent('  ').convert(_marked());
    final doc = readFscene(text);
    final clip = doc.resources.values.whereType<AnimationClipResource>().single;
    final machine = doc.resources.values
        .whereType<AnimationStateMachineResource>()
        .single;

    final copy = remapAnimationClip(clip, (id) => id);
    expect(copy.unknown, _extra);
    expect(copy.events.single.unknown, _extra);
    for (final track in copy.tracks) {
      expect(track.unknown, _extra);
      expect(track.data.unknown, _extra);
      if (track.data case KeyframedTrackData(:final lanes)) {
        expect(lanes.single.unknown, _extra);
        final keys = switch (lanes.single) {
          ScalarCurveLane(:final keys) => keys.map((k) => k.unknown),
          RotationCurveLane(:final keys) => keys.map((k) => k.unknown),
          DiscreteCurveLane(:final keys) => keys.map((k) => k.unknown),
        };
        expect(keys, everyElement(_extra));
      }
    }

    final machineCopy = remapStateMachine(machine, (id) => id);
    expect(machineCopy.unknown, _extra);
    expect(machineCopy.states.map((s) => s.unknown), everyElement(_extra));
    expect(machineCopy.transitions.single.unknown, _extra);
    expect(machineCopy.transitions.single.conditions.single.unknown, _extra);
    expect(machineCopy.parameters.single.unknown, _extra);

    // A field edit through copyWith is a copy too.
    final renamed = clip.copyWith(name: 'stroll');
    expect(renamed.unknown, _extra);
    expect(renamed.tracks.first.copyWith(muted: true).unknown, _extra);
  });
}
