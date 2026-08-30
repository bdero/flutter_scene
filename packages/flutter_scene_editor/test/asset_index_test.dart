// Covers reverse-dependency counting for embedded resources. The clip cases
// are regressions: a player's clips ride in a ListValue and a machine's
// clips are named by another resource, so a top-level-only scan reported
// both as unused and offered to delete them.

import 'package:scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

// ignore: implementation_imports
import 'package:flutter_scene_editor/src/assets/asset_index.dart';

void main() {
  EmbeddedResource resourceFor(SceneDocument document, LocalId id) =>
      embeddedResources(document).firstWhere((r) => r.id == id);

  test('a clip referenced from a player clip list counts as used', () {
    final document = SceneDocument();
    final clip = AnimationClipResource(document.newId(), name: 'walk');
    document.addResource(clip);
    document.addNode(
      NodeSpec(
        id: document.newId(),
        name: 'Hero',
        components: [
          ComponentSpec(
            'animationPlayer',
            properties: {
              'clips': ListValue([ResourceRefValue(clip.id)]),
            },
          ),
        ],
      ),
      root: true,
    );

    final entry = resourceFor(document, clip.id);
    expect(entry.kind, EmbeddedResourceKind.animationClip);
    expect(entry.label, 'walk');
    expect(entry.isUnused, isFalse, reason: 'a list ref is still a reference');
    expect(entry.usedBy, ['Hero']);
  });

  test('a clip named only by a state machine state counts as used', () {
    final document = SceneDocument();
    final clip = AnimationClipResource(document.newId(), name: 'idle');
    document.addResource(clip);
    document.addResource(
      AnimationStateMachineResource(
        document.newId(),
        name: 'Locomotion',
        states: [MachineState('idle', clip: clip.id)],
      ),
    );

    final entry = resourceFor(document, clip.id);
    expect(entry.isUnused, isFalse);
    expect(entry.usedBy, ['Locomotion']);
  });

  test('a clip nothing references is still reported unused', () {
    final document = SceneDocument();
    final clip = AnimationClipResource(document.newId(), name: 'orphan');
    document.addResource(clip);
    expect(resourceFor(document, clip.id).isUnused, isTrue);
  });

  test('bone maps and state machines get their own kinds', () {
    final document = SceneDocument();
    final boneMap = BoneMapResource(document.newId(), name: 'MixamoRig');
    final machine = AnimationStateMachineResource(document.newId());
    document
      ..addResource(boneMap)
      ..addResource(machine);
    expect(
      resourceFor(document, boneMap.id).kind,
      EmbeddedResourceKind.boneMap,
    );
    expect(resourceFor(document, boneMap.id).label, 'MixamoRig');
    expect(
      resourceFor(document, machine.id).kind,
      EmbeddedResourceKind.stateMachine,
    );
    expect(
      resourceFor(document, machine.id).label,
      startsWith('State machine'),
    );
  });
}
