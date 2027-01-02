import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_json.dart';
import 'package:vector_math/vector_math.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;
  late Node player, lamp, hidden;
  late PointLightComponent light;

  setUp(() {
    scene = Scene();
    addTearDown(scene.dispose);
    player = Node(name: 'Player');
    lamp = Node(name: 'Lamp');
    light = PointLightComponent(PointLight(intensity: 3));
    lamp.addComponent(light);
    hidden = Node(name: 'Ghost')..visible = false;
    player.add(Node(name: 'Arm')..add(Node(name: 'Hand')..add(Node())));
    scene.addAll([player, lamp, hidden]);
  });

  int id(Node node) => dev.ids.of(node);

  group('tree', () {
    test(
      'prints one indented line per node with the same ids as the JSON',
      () async {
        final tree = await dev.call('tree');
        final hand = player.children.single.children.single;
        expect(
          tree['text'],
          '#${id(scene.root)} root (3 children)\n'
          '  #${id(player)} Player (1 child)\n'
          '    #${id(player.children.single)} Arm (1 child)\n'
          '      #${id(hand)} Hand (1 child)\n'
          '        #${id(hand.children.single)} (unnamed)\n'
          '  #${id(lamp)} Lamp [PointLightComponent]\n'
          '  #${id(hidden)} Ghost (hidden)',
        );
        final root = tree['root']! as Map;
        expect(root['id'], id(scene.root));
        expect(root['childCount'], 3);
        final children = (root['children']! as List).cast<Map>();
        expect(children.map((c) => c['name']), ['Player', 'Lamp', 'Ghost']);
        expect(children[1]['components'], ['PointLightComponent']);
        expect(children[2]['visible'], isFalse);
        expect(tree['nodes'], 7);
        expect(tree['truncated'], isFalse);
      },
    );

    test('depth cuts the listing and keeps the child count', () async {
      final tree = await dev.call('tree', {'depth': 1});
      expect(tree['text'], isNot(contains('Arm')));
      expect(tree['text'], contains('Player (1 child)'));
      final playerJson = ((tree['root']! as Map)['children']! as List).first;
      expect(playerJson, isNot(contains('children')));
      expect((playerJson as Map)['childCount'], 1);
    });

    test('root starts the listing at a node', () async {
      final tree = await dev.call('tree', {'root': '/Player/Arm'});
      expect((tree['text']! as String).split('\n').first, contains('Arm'));
      expect(tree['text'], isNot(contains('Lamp')));
    });

    test('filter matches names and component types, any case', () async {
      final byName = await dev.call('tree', {'filter': 'hAnD'});
      expect(
        (byName['text']! as String).split('\n').map((line) => line.trim()),
        [
          startsWith('#${id(scene.root)} root'),
          startsWith('#${id(player)} Player'),
          contains('Arm'),
          contains('Hand'),
        ],
      );
      final byType = await dev.call('tree', {'filter': 'pointlight'});
      expect(byType['text'], contains('Lamp'));
      expect(byType['text'], isNot(contains('Player')));
      expect(byType['nodes'], 2);
      final none = await dev.call('tree', {'filter': 'zzz'});
      expect(none['root'], isNull);
      expect(none['text'], isEmpty);
    });

    test('hidden false leaves invisible subtrees out', () async {
      final tree = await dev.call('tree', {'hidden': false});
      expect(tree['text'], isNot(contains('Ghost')));
      expect(tree['text'], contains('Lamp'));
    });

    test('limit truncates and says so', () async {
      final tree = await dev.call('tree', {'limit': 3});
      expect(tree['nodes'], 3);
      expect(tree['truncated'], isTrue);
      expect((tree['text']! as String).split('\n'), hasLength(3));
    });
  });

  group('inspect', () {
    test('reports identity, transform and flags', () async {
      final arm = player.children.single;
      arm.position = Vector3(1, 2, 3);
      arm.scale = Vector3(2, 2, 2);
      arm.rotation = quaternionFromEulerDegrees(Vector3(10, 20, 30));
      player.position = Vector3(10, 0, 0);
      final result = await dev.call('inspect', {'node': '/Player/Arm'});
      expect(result['id'], id(arm));
      expect(result['name'], 'Arm');
      expect(result['path'], '/Player/Arm');
      expect(result['indexPath'], '@0/0');
      expect(result['parent'], id(player));
      expect(result['childCount'], 1);
      expect(result['visible'], isTrue);
      expect(result['position'], [1, 2, 3]);
      expect(result['scale'], [2, 2, 2]);
      expect(result['worldPosition'], [11, 2, 3]);
      final rotation = result['rotation']! as Map;
      expect(rotation['quaternion'], hasLength(4));
      final euler = (rotation['eulerDegrees']! as List).cast<double>();
      expect(euler[0], closeTo(10, 1e-3));
      expect(euler[1], closeTo(20, 1e-3));
      expect(euler[2], closeTo(30, 1e-3));
      expect(result['worldBounds'], isNull);
      expect(result['layers'], arm.layers);
      expect(result['shadows'], {
        'casting': 'on',
        'receives': true,
        'static': false,
      });
      expect(result['components'], isEmpty);
    });

    test('visibleInTree follows hidden ancestors', () async {
      player.visible = false;
      final result = await dev.call('inspect', {'node': '/Player/Arm'});
      expect(result['visible'], isTrue);
      expect(result['visibleInTree'], isFalse);
    });

    test(
      'serializes a component through its codec, defaults included',
      () async {
        final result = await dev.call('inspect', {'node': '/Lamp'});
        final component = (result['components']! as List).single as Map;
        expect(component['index'], 0);
        expect(component['type'], 'PointLightComponent');
        expect(component['schema'], 'pointLight');
        expect(component['enabled'], isTrue);
        final properties = component['properties']! as Map;
        expect(properties['intensity'], {'d': 3.0});
        // Left at its default, which a saved document would leave out.
        expect(properties['range'], {'d': 0.0});
        expect(properties['color'], {
          'v3': [1.0, 1.0, 1.0],
        });
      },
    );

    test('reports a component with no codec as not reflectable', () async {
      lamp.addComponent(_Custom());
      final result = await dev.call('inspect', {'node': '/Lamp'});
      expect((result['components']! as List).last, {
        'index': 1,
        'type': '_Custom',
        'enabled': true,
        'reflectable': false,
      });
    });
  });

  group('set', () {
    test('round trips node properties through the node setters', () async {
      Future<Map<String, Object?>> set(String property, Object? value) async =>
          (await dev.call('set', {
                'node': '/Player',
                'property': property,
                'value': value,
              }))['node']!
              as Map<String, Object?>;

      expect((await set('position', [1, 2.5, -3]))['position'], [1, 2.5, -3]);
      expect(player.position, Vector3(1, 2.5, -3));

      expect((await set('scale', 2))['scale'], [2, 2, 2]);
      expect((await set('scale', [1, 2, 3]))['scale'], [1, 2, 3]);
      // Setting one part of the transform leaves the others alone.
      expect(player.position, Vector3(1, 2.5, -3));

      await set('rotation', [0, 90, 0]);
      // A quarter turn about +Y carries +Z to +X.
      final turned =
          (player.localTransform.clone()..setTranslationRaw(0, 0, 0)).rotated3(
            Vector3(0, 0, 1),
          )..normalize();
      expect(turned.x, closeTo(1, 1e-6));
      expect(turned.z, closeTo(0, 1e-6));
      final q = Quaternion.axisAngle(Vector3(1, 0, 0), 0.5);
      await set('rotation', [q.x, q.y, q.z, q.w]);
      expect(player.rotation.x, closeTo(q.x, 1e-6));
      expect(player.rotation.w, closeTo(q.w, 1e-6));
      await set('rotation', {
        'eulerDegrees': [0, 0, 45],
      });
      expect(eulerDegreesJson(player.rotation)[2], closeTo(45, 1e-3));

      expect((await set('visible', false))['visible'], isFalse);
      expect(player.visible, isFalse);
      expect((await set('name', 'Hero'))['name'], 'Hero');
      expect(player.name, 'Hero');
      await dev.call('set', {
        'node': '/Hero',
        'property': 'shadowCastingMode',
        'value': 'off',
      });
      expect(player.shadowCastingMode, ShadowCastingMode.off);
    });

    test('a moved node is walked again by the scene pre-pass', () async {
      scene.update(0);
      final before = Node.debugPrePassVisits;
      scene.update(0);
      final settled = Node.debugPrePassVisits - before;
      await dev.call('set', {
        'node': '/Player/Arm/Hand',
        'property': 'position',
        'value': [0, 1, 0],
      });
      final mark = Node.debugPrePassVisits;
      scene.update(0);
      expect(Node.debugPrePassVisits - mark, greaterThan(settled));
    });

    test('rejects values of the wrong shape and unknown properties', () async {
      for (final (property, value) in [
        ('position', [1, 2]),
        ('position', 'here'),
        ('rotation', [1, 2]),
        ('rotation', [0, 0, 0, 0]),
        ('visible', 'yes'),
        ('name', 3),
        ('shadowCastingMode', 'sometimes'),
      ]) {
        await expectLater(
          dev.call('set', {
            'node': '/Player',
            'property': property,
            'value': value,
          }),
          throwsDev(SceneDevException.invalidArgument),
          reason: '$property = $value',
        );
      }
      await expectLater(
        dev.call('set', {'node': '/Player', 'property': 'mass', 'value': 1}),
        throwsDev(SceneDevException.notFound),
      );
    });

    test('writes a component property through its codec', () async {
      final result = await dev.call('set', {
        'node': '/Lamp',
        'component': 'PointLightComponent',
        'property': 'intensity',
        'value': 7.5,
      });
      expect(light.light.intensity, 7.5);
      final component =
          ((result['node']! as Map)['components']! as List).single as Map;
      expect((component['properties']! as Map)['intensity'], {'d': 7.5});

      // The schema name, an index, a whole number and the tagged form all
      // address the same property.
      await dev.call('set', {
        'node': '/Lamp',
        'component': 'pointlight',
        'property': 'intensity',
        'value': 2,
      });
      expect(light.light.intensity, 2.0);
      await dev.call('set', {
        'node': '/Lamp',
        'component': 0,
        'property': 'color',
        'value': {
          'v3': [1, 0, 0],
        },
      });
      expect(light.light.color, Vector3(1, 0, 0));
      await dev.call('set', {
        'node': '/Lamp',
        'component': 0,
        'property': 'color',
        'value': [0, 1, 0],
      });
      expect(light.light.color, Vector3(0, 1, 0));

      await dev.call('set', {
        'node': '/Lamp',
        'component': 0,
        'property': 'enabled',
        'value': false,
      });
      expect(light.enabled, isFalse);
    });

    test('names what is wrong with a component write', () async {
      Future<void> set(Object component, String property, Object? value) =>
          dev.call('set', {
            'node': '/Lamp',
            'component': component,
            'property': property,
            'value': value,
          });
      await expectLater(
        set('PointLightComponent', 'brightness', 1),
        throwsA(
          isA<SceneDevException>()
              .having((e) => e.code, 'code', SceneDevException.notFound)
              .having((e) => e.hint, 'hint', contains('intensity')),
        ),
      );
      await expectLater(
        set('PointLightComponent', 'intensity', 'bright'),
        throwsDev(SceneDevException.invalidArgument),
      );
      await expectLater(
        set('SpotLightComponent', 'intensity', 1),
        throwsDev(SceneDevException.notFound),
      );
      await expectLater(
        set(4, 'intensity', 1),
        throwsDev(SceneDevException.notFound),
      );
      lamp.addComponent(_Custom());
      await expectLater(
        set('_Custom', 'anything', 1),
        throwsDev(SceneDevException.unsupported),
      );
      lamp.addComponent(PointLightComponent(PointLight()));
      await expectLater(
        set('PointLightComponent', 'intensity', 1),
        throwsDev(SceneDevException.ambiguous),
      );
    });
  });

  test('Euler degrees round trip through a quaternion', () {
    for (final degrees in [
      Vector3(0, 0, 0),
      Vector3(10, 20, 30),
      Vector3(-45, 170, -100),
      Vector3(89, -30, 60),
      Vector3(90, 40, 0),
      Vector3(-90, -120, 0),
    ]) {
      final euler = eulerDegreesJson(quaternionFromEulerDegrees(degrees));
      final again = quaternionFromEulerDegrees(
        Vector3(euler[0], euler[1], euler[2]),
      );
      final original = quaternionFromEulerDegrees(degrees);
      final dot =
          (original.x * again.x +
                  original.y * again.y +
                  original.z * again.z +
                  original.w * again.w)
              .abs();
      expect(dot, closeTo(1, 1e-5), reason: '$degrees');
      if (degrees.x.abs() < 89.5) {
        expect(euler[0], closeTo(degrees.x, 1e-3), reason: '$degrees');
        expect(euler[1], closeTo(degrees.y, 1e-3), reason: '$degrees');
        expect(euler[2], closeTo(degrees.z, 1e-3), reason: '$degrees');
      }
    }
  });
}

class _Custom extends Component {}
