import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_identity.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;
  late Node player, arm, enemyA, enemyB, unnamed;

  setUp(() {
    scene = Scene();
    addTearDown(scene.dispose);
    player = Node(name: 'Player');
    arm = Node(name: 'Arm');
    enemyA = Node(name: 'Enemy');
    enemyB = Node(name: 'Enemy');
    unnamed = Node();
    player.add(arm);
    enemyB.add(Node(name: 'Arm'));
    scene.addAll([player, enemyA, enemyB, unnamed]);
  });

  Node resolve(String selector) =>
      resolveNodeSelector(selector, scene.root, dev.ids);

  test('an id is assigned once and never reused', () {
    final id = dev.ids.of(arm);
    expect(dev.ids.of(arm), id);
    expect(dev.ids.of(player), isNot(id));
    expect(dev.ids.node(id), same(arm));

    final next = dev.ids.of(Node());
    player.remove(arm);
    final later = dev.ids.of(Node());
    expect(later, greaterThan(next));
    expect(dev.ids.of(arm), id);
  });

  test('#id resolves inside the scene only', () {
    expect(resolve('#${dev.ids.of(arm)}'), same(arm));
    expect(resolve(' #${dev.ids.of(scene.root)} '), same(scene.root));

    final loose = Node(name: 'Loose');
    expect(
      () => resolve('#${dev.ids.of(loose)}'),
      throwsDev(SceneDevException.notFound),
    );
    player.remove(arm);
    expect(
      () => resolve('#${dev.ids.of(arm)}'),
      throwsDev(SceneDevException.notFound),
    );
    expect(() => resolve('#999999'), throwsDev(SceneDevException.notFound));
    expect(() => resolve('#x'), throwsDev(SceneDevException.invalidArgument));
  });

  test('a name path walks children by name', () {
    expect(resolve('/'), same(scene.root));
    expect(resolve('/Player'), same(player));
    expect(resolve('/Player/Arm'), same(arm));
    expect(
      () => resolve('/Player/Leg'),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.notFound)
            .having((e) => e.hint, 'hint', contains('Arm')),
      ),
    );
  });

  test('an ambiguous name lists the candidates with their ids', () {
    expect(
      () => resolve('/Enemy'),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.ambiguous)
            .having((e) => e.details!['candidates'], 'candidates', [
              {'id': dev.ids.of(enemyA), 'path': '/Enemy[0]'},
              {'id': dev.ids.of(enemyB), 'path': '/Enemy[1]'},
            ])
            .having((e) => e.hint, 'hint', contains('#${dev.ids.of(enemyB)}')),
      ),
    );
  });

  test('a bracket suffix picks among siblings of one name', () {
    expect(resolve('/Enemy[0]'), same(enemyA));
    expect(resolve('/Enemy[1]'), same(enemyB));
    expect(resolve('/Enemy[1]/Arm'), same(enemyB.children.single));
    expect(() => resolve('/Enemy[2]'), throwsDev(SceneDevException.notFound));

    // A literal name wins over the suffix reading.
    final literal = Node(name: 'Enemy[1]');
    scene.add(literal);
    expect(resolve('/Enemy[1]'), same(literal));
  });

  test('an index path walks children by position', () {
    expect(resolve('@'), same(scene.root));
    expect(resolve('@0'), same(player));
    expect(resolve('@0/0'), same(arm));
    expect(resolve('@3'), same(unnamed));
    expect(() => resolve('@0/4'), throwsDev(SceneDevException.notFound));
    expect(() => resolve('@a'), throwsDev(SceneDevException.invalidArgument));
  });

  test('a selector with no known form says which forms there are', () {
    expect(
      () => resolve('Player'),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.invalidArgument)
            .having((e) => e.hint, 'hint', contains('@0/3/1')),
      ),
    );
  });

  test('paths written for a node resolve back to it', () {
    for (final node in [scene.root, player, arm, enemyA, enemyB]) {
      expect(resolve(namePathOf(scene.root, node)!), same(node));
      expect(resolve(indexPathOf(scene.root, node)!), same(node));
    }
    expect(namePathOf(scene.root, enemyB), '/Enemy[1]');
    expect(namePathOf(scene.root, arm), '/Player/Arm');
    // No name path can address an unnamed node, so only the index path does.
    expect(namePathOf(scene.root, unnamed), isNull);
    expect(indexPathOf(scene.root, unnamed), '@3');
    expect(indexPathOf(scene.root, Node()), isNull);
  });

  test('an id finds its own scene when the call names none', () async {
    final other = Scene()..add(Node(name: 'Elsewhere'));
    addTearDown(other.dispose);
    // The newest scene is the default, and this id is in the older one.
    final result = await dev.call('inspect', {'node': '#${dev.ids.of(arm)}'});
    expect(result['name'], 'Arm');
    expect(result['scene'], dev.ids.ofScene(scene));
    await expectLater(
      dev.call('inspect', {
        'node': '#${dev.ids.of(arm)}',
        'scene': '#${dev.ids.ofScene(other)}',
      }),
      throwsDev(SceneDevException.notFound),
    );
  });
}
