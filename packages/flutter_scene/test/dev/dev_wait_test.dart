import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;
  late Node player;

  setUp(() {
    dev.host = null;
    scene = Scene();
    addTearDown(scene.dispose);
    player = Node(name: 'Player');
    scene.add(player);
  });

  // Lets a completed wait deliver its result.
  Future<void> turn() => Future<void>.delayed(Duration.zero);

  test('frames resolves on the tick that reaches the count', () async {
    Map<String, Object?>? result;
    dev.call('wait', {'kind': 'frames', 'frames': 3}).then((r) => result = r);
    await turn();
    scene.update(0.016);
    scene.update(0.016);
    await turn();
    expect(result, isNull);
    scene.update(0.016);
    await turn();
    expect(result!['met'], isTrue);
    expect(result!['frames'], 3);
    expect(result!['elapsedMs'], isA<int>());
  });

  test('node resolves at once when the node is there', () async {
    final result = await dev.call('wait', {'kind': 'node', 'node': '/Player'});
    expect(result, containsPair('met', true));
    expect(result['frames'], 0);
  });

  test('node resolves on the tick after the node appears', () async {
    Map<String, Object?>? result;
    dev.call('wait', {'kind': 'node', 'node': '/Boss'}).then((r) => result = r);
    scene.update(0.016);
    await turn();
    expect(result, isNull);
    scene.add(Node(name: 'Boss'));
    await turn();
    // Checked from the tick, not when the scene changes.
    expect(result, isNull);
    scene.update(0.016);
    await turn();
    expect(result!['met'], isTrue);
    expect(result!['frames'], 2);
  });

  test('gone resolves once the node leaves the scene', () async {
    final id = dev.ids.of(player);
    Map<String, Object?>? result;
    dev.call('wait', {'kind': 'gone', 'node': '#$id'}).then((r) => result = r);
    scene.update(0.016);
    await turn();
    expect(result, isNull);
    scene.remove(player);
    scene.update(0.016);
    await turn();
    expect(result!['met'], isTrue);
  });

  test('property compares a node value each tick', () async {
    Map<String, Object?>? result;
    dev
        .call('wait', {
          'kind': 'property',
          'node': '/Player',
          'path': 'position.y',
          'op': '>=',
          'value': 2,
        })
        .then((r) => result = r);
    for (var i = 1; i <= 3; i++) {
      player.position = Vector3(0, i.toDouble(), 0);
      scene.update(0.016);
      await turn();
      expect(result == null, i < 2, reason: 'frame $i');
    }
    // The tick that first sees y = 2 is the second.
    expect(result!['frames'], 2);
  });

  test('property reads strings, booleans and component values', () async {
    final light = PointLightComponent(PointLight(intensity: 1));
    player.addComponent(light);
    Future<Map<String, Object?>> wait(String path, String op, Object? value) =>
        dev.call('wait', {
          'kind': 'property',
          'node': '/Player',
          'path': path,
          'op': op,
          'value': value,
          'timeoutMs': 20,
        });
    expect((await wait('visible', '==', true))['met'], isTrue);
    expect((await wait('name', '!=', 'Enemy'))['met'], isTrue);
    expect((await wait('scale', '==', [1, 1, 1]))['met'], isTrue);
    expect((await wait('rotation.w', '==', 1))['met'], isTrue);
    expect(
      (await wait('PointLightComponent.intensity', '<', 1.5))['met'],
      isTrue,
    );
    expect((await wait('pointLight.color.x', '==', 1))['met'], isTrue);
    expect((await wait('pointLight.enabled', '==', true))['met'], isTrue);

    await expectLater(
      wait('visible', '<', true),
      throwsDev(SceneDevException.invalidArgument),
    );
    await expectLater(
      wait('position.y', '~', 1),
      throwsDev(SceneDevException.invalidArgument),
    );
    await expectLater(
      wait('position.q', '==', 1),
      throwsDev(SceneDevException.notFound),
    );
    await expectLater(
      wait('PointLightComponent.nope', '==', 1),
      throwsDev(SceneDevException.notFound),
    );
  });

  test('a timeout says what was last seen', () async {
    final pending = dev.call('wait', {
      'kind': 'property',
      'node': '/Player',
      'path': 'position.y',
      'op': '>',
      'value': 5,
      'timeoutMs': 60,
    });
    scene.update(0.016);
    scene.update(0.016);
    await expectLater(
      pending,
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.timeout)
            .having((e) => e.hint, 'hint', contains('position.y = 0'))
            .having((e) => e.details!['frames'], 'frames', 2),
      ),
    );
    // The listener is gone, so later ticks check nothing.
    scene.update(0.016);
  });

  test('a timeout with no ticks says the scene is not rendering', () async {
    await expectLater(
      dev.call('wait', {'kind': 'frames', 'frames': 1, 'timeoutMs': 20}),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.timeout)
            .having((e) => e.hint, 'hint', contains('did not tick')),
      ),
    );
  });

  test('a wait still resolves while the clock is paused', () async {
    scene.devClock.paused = true;
    Map<String, Object?>? result;
    dev.call('wait', {'kind': 'frames', 'frames': 2}).then((r) => result = r);
    scene.debugTickFrame();
    scene.debugTickFrame();
    await turn();
    expect(result!['met'], isTrue);
  });

  test('rejects a wait that is missing what its kind needs', () async {
    for (final args in [
      {'kind': 'sometime'},
      {'kind': 'node'},
      {'kind': 'frames'},
      {'kind': 'frames', 'frames': 0},
      {'kind': 'property', 'node': '/Player'},
      {'kind': 'property', 'node': '/Player', 'path': 'position.y'},
    ]) {
      await expectLater(
        dev.call('wait', args),
        throwsDev(SceneDevException.invalidArgument),
        reason: '$args',
      );
    }
  });
}
