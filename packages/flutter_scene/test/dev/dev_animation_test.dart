import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/animation_poses.dart';
import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;

  setUp(() {
    dev.host = null;
    scene = Scene();
    addTearDown(scene.dispose);
  });

  test('a scene that plays nothing has no sources', () async {
    expect(await dev.call('animation'), {'sources': [], 'modifiers': []});
  });

  test('every source says what it plays, a graph why it is there', () async {
    final (hero, _) = slideRig();
    hero.name = 'hero';
    final (crate, _) = slideRig();
    crate.name = 'crate';
    scene.root
      ..add(hero)
      ..add(crate);
    final graph = AnimationGraph();
    final jump = graph.trigger('jump');
    graph.root = AnimationStateMachineNode(
      states: [
        AnimationGraphState('walk', AnimationClipNode(holdClip('walk', 1))),
        AnimationGraphState('leap', AnimationClipNode(holdClip('leap', 2))),
      ],
      transitions: [
        AnimationGraphTransition(from: 'walk', to: 'leap', when: [jump.fired]),
      ],
    );
    hero
      ..addComponent(AnimationGraphComponent(graph, layer: 3))
      ..addComponent(LookAtComponent(hero.children.single, weight: 0.5));
    crate.createAnimationClip(slideClip('open', 0, 1)).play();
    await pumpEventQueue();
    scene.debugTickFrame();

    final all = await dev.call('animation');
    final sources = (all['sources']! as List).cast<Map<String, Object?>>();
    expect([for (final s in sources) s['kind']], ['graph', 'clips']);
    expect(sources[0], containsPair('layer', 3));
    expect(sources[0]['parameters'], {'jump': false});
    final machine = sources[0]['root']! as Map<String, Object?>;
    expect(machine['state'], 'walk');
    expect(machine['next'], [
      {
        'to': 'leap',
        'when': {'jump fired': false},
      },
    ]);
    final modifiers = (all['modifiers']! as List).cast<Map<String, Object?>>();
    expect(modifiers.single, containsPair('kind', 'LookAtComponent'));
    expect(modifiers.single, containsPair('weight', 0.5));

    final one = await dev.call('animation', {'node': '/crate'});
    final clips = (one['sources']! as List).cast<Map<String, Object?>>();
    expect(
      (clips.single['clips']! as List).single,
      containsPair('clip', 'open'),
    );
    expect(one['modifiers'], isEmpty);
  });
}
