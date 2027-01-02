import 'dart:convert';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/dev/dev_service.dart';
import 'package:vector_math/vector_math.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  setUp(() => dev.host = null);

  test('hello describes every method and its arguments', () async {
    final hello = await dev.call('hello');
    expect(hello['protocol'], SceneDevService.protocol);
    expect(hello['engine'], sceneDevEngineVersion);
    expect(hello['host'], isFalse);

    final methods = (hello['methods']! as List).cast<Map<String, Object?>>();
    final names = [for (final method in methods) method['name']];
    expect(names, [
      'hello',
      'scenes',
      'tree',
      'inspect',
      'set',
      'stats',
      'animation',
      'memory',
      'audit',
      'debug_view',
      'quality',
      'time',
      'wait',
      'snapshot',
      'pointer',
      'key',
      'pick',
      'commands',
      'call',
    ]);
    for (final method in methods) {
      expect(method['summary'], isA<String>());
      expect(method['summary'], isNotEmpty, reason: '${method['name']}');
      for (final arg in (method['args']! as List).cast<Map>()) {
        expect(arg.keys, containsAll(['name', 'type', 'required', 'summary']));
        expect(
          SceneDevArgumentType.values.map((type) => type.name),
          contains(arg['type']),
        );
        expect(arg['summary'], isNotEmpty, reason: '${method['name']}');
      }
    }
    final inspect = methods.firstWhere((m) => m['name'] == 'inspect');
    final node = (inspect['args']! as List).cast<Map>().firstWhere(
      (arg) => arg['name'] == 'node',
    );
    expect(node['required'], isTrue);
    expect(node['type'], 'string');
    // The schema is what a client sends back, so it has to be plain JSON.
    expect(jsonDecode(jsonEncode(hello)), isA<Map>());
  });

  test('an unknown method names the ones there are', () async {
    await expectLater(
      dev.call('nope'),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.notFound)
            .having((e) => e.hint, 'hint', contains('tree')),
      ),
    );
  });

  test('a misspelled or mistyped argument is rejected', () async {
    final scene = Scene();
    addTearDown(scene.dispose);
    await expectLater(
      dev.call('tree', {'dept': 2}),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.invalidArgument)
            .having((e) => e.hint, 'hint', contains('depth')),
      ),
    );
    await expectLater(
      dev.call('tree', {'depth': 'deep'}),
      throwsDev(SceneDevException.invalidArgument),
    );
    await expectLater(
      dev.call('inspect'),
      throwsDev(SceneDevException.invalidArgument),
    );
  });

  test('host methods fail with no_host until a view mounts', () async {
    final scene = Scene();
    addTearDown(scene.dispose);
    for (final (method, args) in [
      ('snapshot', <String, Object?>{}),
      ('pointer', {'x': 1, 'y': 1}),
      ('key', {'chord': 'space'}),
      ('pick', {'x': 1, 'y': 1}),
    ]) {
      await expectLater(
        dev.call(method, args),
        throwsA(
          isA<SceneDevException>()
              .having((e) => e.code, 'code', SceneDevException.noHost)
              .having((e) => e.hint, 'hint', contains('SceneView')),
        ),
        reason: method,
      );
    }
  });

  group('the extension wrapper', () {
    test('answers success as one JSON object', () async {
      final response = await dev.handleExtension('hello', {});
      expect(response.errorCode, isNull);
      final result = jsonDecode(response.result!) as Map<String, Object?>;
      expect(result['type'], 'Success');
      expect(result['protocol'], SceneDevService.protocol);
      expect(result.containsKey('error'), isFalse);
    });

    test('reads the args parameter as a JSON object', () async {
      final scene = Scene();
      addTearDown(scene.dispose);
      scene.add(Node(name: 'Crate'));
      final response = await dev.handleExtension('tree', {
        'args': '{"depth": 1}',
        'isolateId': 'isolates/1',
      });
      final result = jsonDecode(response.result!) as Map<String, Object?>;
      expect(result['text'], contains('Crate'));
    });

    test('reads loose string parameters when args is absent', () async {
      final scene = Scene();
      addTearDown(scene.dispose);
      scene.add(Node(name: 'Crate')..add(Node(name: 'Lid')));
      final response = await dev.handleExtension('tree', {
        'depth': '1',
        'filter': 'crate',
      });
      final result = jsonDecode(response.result!) as Map<String, Object?>;
      expect(result['text'], contains('Crate'));
      expect(result['text'], isNot(contains('Lid')));
    });

    test('answers failure as an extension error, never a result', () async {
      final response = await dev.handleExtension('inspect', {
        'args': '{"node": "/Missing"}',
      });
      expect(response.result, isNull);
      expect(response.errorCode, -32000);
      final detail = jsonDecode(response.errorDetail!) as Map<String, Object?>;
      expect(detail['code'], SceneDevException.notFound);
      expect(detail['message'], isA<String>());
    });

    test('rejects args that are not a JSON object', () async {
      for (final args in ['[1, 2]', '{nope']) {
        final response = await dev.handleExtension('hello', {'args': args});
        expect(response.result, isNull);
        final detail = jsonDecode(response.errorDetail!) as Map;
        expect(detail['code'], SceneDevException.invalidArgument);
      }
    });

    test('spells numbers JSON cannot hold', () async {
      final scene = Scene();
      addTearDown(scene.dispose);
      scene.add(Node(name: 'Far')..position = Vector3(double.infinity, 0, 0));
      final response = await dev.handleExtension('inspect', {
        'args': '{"node": "/Far"}',
      });
      final result = jsonDecode(response.result!) as Map<String, Object?>;
      expect((result['position']! as List).first, 'Infinity');
    });
  });

  test('scenes lists the live scenes and drops disposed ones', () async {
    final first = Scene();
    final second = Scene()..add(Node(name: 'A'));
    addTearDown(second.dispose);
    var scenes = ((await dev.call('scenes'))['scenes']! as List).cast<Map>();
    final firstId = dev.ids.ofScene(first);
    final secondId = dev.ids.ofScene(second);
    expect(firstId, isNot(secondId));
    expect(scenes.map((s) => s['id']), containsAll([firstId, secondId]));
    expect(scenes.last['id'], secondId);
    expect(scenes.last['nodes'], 2);
    expect(scenes.last['ready'], isFalse);

    first.dispose();
    scenes = ((await dev.call('scenes'))['scenes']! as List).cast<Map>();
    expect(scenes.map((s) => s['id']), isNot(contains(firstId)));
    expect(dev.ids.ofScene(second), secondId);
  });

  test('scene picks by index or id and defaults to the newest', () async {
    final older = Scene()..add(Node(name: 'Old'));
    final newer = Scene()..add(Node(name: 'New'));
    addTearDown(older.dispose);
    addTearDown(newer.dispose);
    expect((await dev.call('tree'))['text'], contains('New'));
    final id = dev.ids.ofScene(older);
    expect(
      (await dev.call('tree', {'scene': '#$id'}))['text'],
      contains('Old'),
    );
    final index = dev.scenes.indexOf(older);
    expect((await dev.call('tree', {'scene': index}))['text'], contains('Old'));
    await expectLater(
      dev.call('tree', {'scene': 9999}),
      throwsDev(SceneDevException.notFound),
    );
    await expectLater(
      dev.call('tree', {'scene': '#9999'}),
      throwsDev(SceneDevException.notFound),
    );
  });

  test('stats, memory and debug_view answer before any frame', () async {
    final scene = Scene();
    addTearDown(scene.dispose);
    final stats = await dev.call('stats');
    expect(stats['frameCount'], 0);
    expect(stats['latest'], isNull);
    expect((stats['history']! as Map)['frames'], 0);
    expect(stats['framesPerSecond'], isNull);
    expect((stats['history']! as Map)['medianPeriodMicros'], isNull);

    final view = await dev.call('debug_view');
    expect(view['active'], 'none');
    final ids = [
      for (final entry in view['views']! as List) (entry as Map)['id'],
    ];
    expect(ids, contains('none'));
    final other = ids.firstWhere((id) => id != 'none');
    expect((await dev.call('debug_view', {'id': other}))['active'], other);
    expect(scene.debugViewId, other);
    await expectLater(
      dev.call('debug_view', {'id': 'no_such_view'}),
      throwsDev(SceneDevException.notFound),
    );

    final audit = await dev.call('audit');
    expect(audit['coplanarOverlaps'], isEmpty);
    expect(audit['invertedMeshes'], isEmpty);
    expect(audit.containsKey('depthConflicts'), isFalse);
    await expectLater(
      dev.call('audit', {
        'kinds': ['depth_conflicts'],
      }),
      throwsDev(SceneDevException.notReady),
    );
    await expectLater(
      dev.call('audit', {
        'kinds': ['nope'],
      }),
      throwsDev(SceneDevException.invalidArgument),
    );
  });
}
