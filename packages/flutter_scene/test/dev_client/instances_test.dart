@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/dev_client/control_channel.dart';
import 'package:scene_3d/src/dev_client/errors.dart';
import 'package:scene_3d/src/dev_client/instances.dart';

void main() {
  late Directory root;
  late InstanceStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dev_instances_test');
    File('${root.path}/pubspec.yaml').writeAsStringSync('name: app\n');
    store = InstanceStore(root);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  DevInstance instance(
    String id, {
    String name = 'macos',
    int port = 1,
    String token = 'secret',
    DateTime? startedAt,
    String? wsUri = 'ws://127.0.0.1:1/ws',
  }) => DevInstance(
    id: id,
    name: name,
    pid: 100,
    device: 'macos',
    wsUri: wsUri,
    controlPort: port,
    token: token,
    startedAt: startedAt ?? DateTime.utc(2026, 1, 1),
    projectRoot: store.projectRoot.path,
  );

  group('project root', () {
    test('is the nearest ancestor with a pubspec', () {
      final nested = Directory('${root.path}/lib/src/deep')
        ..createSync(recursive: true);
      expect(findProjectRoot(nested).path, store.projectRoot.path);
    });

    test('prefers a nearer pubspec', () {
      final inner = Directory('${root.path}/packages/inner')
        ..createSync(recursive: true);
      File('${inner.path}/pubspec.yaml').writeAsStringSync('name: inner\n');
      expect(
        findProjectRoot(Directory('${inner.path}/lib')..createSync()).path,
        inner.resolveSymbolicLinksSync(),
      );
    });
  });

  group('instance files', () {
    test('are written whole under the documented path', () {
      store.create(instance('a1'));
      final directory = Directory(
        '${store.projectRoot.path}/.dart_tool/flutter_scene/dev/instances/a1',
      );
      expect(directory.existsSync(), isTrue);
      final record =
          jsonDecode(File('${directory.path}/instance.json').readAsStringSync())
              as Map<String, Object?>;
      expect(record.keys, [
        'id',
        'name',
        'pid',
        'device',
        'wsUri',
        'controlPort',
        'token',
        'startedAt',
        'projectRoot',
      ]);
      expect(record['id'], 'a1');
      expect(record['name'], 'macos');
      expect(record['pid'], 100);
      expect(record['wsUri'], 'ws://127.0.0.1:1/ws');
      expect(record['projectRoot'], store.projectRoot.path);
      expect(File('${directory.path}/log').readAsStringSync(), isEmpty);
      // The temporary directory was renamed, not copied.
      expect(
        store.instancesDirectory.listSync().map(
          (e) => e.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
        ),
        ['a1'],
      );
    });

    test('round trip, and update replaces the record', () {
      store.create(instance('a1', wsUri: null));
      expect(store.read('a1')!.wsUri, isNull);
      store.update(store.read('a1')!.copyWith(wsUri: 'ws://x', name: 'named'));
      final read = store.read('a1')!;
      expect(read.wsUri, 'ws://x');
      expect(read.name, 'named');
      expect(read.token, 'secret');
      expect(read.startedAt, DateTime.utc(2026, 1, 1));
      expect(
        File('${store.directoryOf('a1').path}/instance.json.tmp').existsSync(),
        isFalse,
      );
    });

    test('list newest first and skip half-written and broken records', () {
      store.create(instance('old', startedAt: DateTime.utc(2026, 1, 1)));
      store.create(instance('new', startedAt: DateTime.utc(2026, 1, 3)));
      store.create(instance('mid', startedAt: DateTime.utc(2026, 1, 2)));
      Directory('${store.instancesDirectory.path}/.tmp-partial').createSync();
      File(
        '${store.instancesDirectory.path}/.tmp-partial/instance.json',
      ).writeAsStringSync(jsonEncode(instance('partial').toJson()));
      Directory('${store.instancesDirectory.path}/broken').createSync();
      File(
        '${store.instancesDirectory.path}/broken/instance.json',
      ).writeAsStringSync('{"id": 5');
      expect(store.list().map((i) => i.id), ['new', 'mid', 'old']);
    });

    test('the public form leaves the token out', () {
      expect(instance('a1').toPublicJson().containsKey('token'), isFalse);
    });
  });

  group('discovery', () {
    Map<String, Object?> statusOf(DevInstance i) => {
      'ok': true,
      'id': i.id,
      'projectRoot': i.projectRoot,
      'state': 'running',
      'wsUri': i.wsUri,
    };

    test('keeps answering instances and removes stale directories', () async {
      store.create(instance('dead', startedAt: DateTime.utc(2026, 1, 3)));
      store.create(instance('live', startedAt: DateTime.utc(2026, 1, 2)));
      store.create(instance('other', startedAt: DateTime.utc(2026, 1, 1)));
      final asked = <String>[];
      Future<Map<String, Object?>> control(
        DevInstance i,
        String request, {
        Duration timeout = Duration.zero,
      }) async {
        asked.add('${i.id}:$request');
        if (i.id == 'dead') throw const ControlUnreachable('refused');
        // Something else answers on the recorded port.
        if (i.id == 'other') return {...statusOf(i), 'id': 'someone-else'};
        return statusOf(i);
      }

      final live = await liveInstances(store, control: control);
      expect(live.map((l) => l.instance.id), ['live']);
      expect(live.single.state, 'running');
      expect(asked, ['dead:status', 'live:status', 'other:status']);
      expect(store.directoryOf('dead').existsSync(), isFalse);
      expect(store.directoryOf('other').existsSync(), isFalse);
      expect(store.directoryOf('live').existsSync(), isTrue);
    });

    test('a rejected token or another project root is stale', () async {
      store.create(instance('badtoken'));
      store.create(instance('moved'));
      Future<Map<String, Object?>> control(
        DevInstance i,
        String request, {
        Duration timeout = Duration.zero,
      }) async => i.id == 'badtoken'
          ? {
              'ok': false,
              'error': {'code': 'forbidden', 'message': 'no'},
            }
          : {...statusOf(i), 'projectRoot': '/somewhere/else'};

      expect(await liveInstances(store, control: control), isEmpty);
      expect(store.list(), isEmpty);
    });

    test('a wrapper too busy to answer is kept', () async {
      store.create(instance('busy'));
      Future<Map<String, Object?>> control(
        DevInstance i,
        String request, {
        Duration timeout = Duration.zero,
      }) => throw TimeoutException('slow');

      final live = await liveInstances(store, control: control);
      expect(live.single.instance.id, 'busy');
      expect(live.single.state, 'busy');
      expect(store.directoryOf('busy').existsSync(), isTrue);
    });

    test('takes the service URI the wrapper reports over the record', () async {
      store.create(instance('a1', wsUri: null));
      Future<Map<String, Object?>> control(
        DevInstance i,
        String request, {
        Duration timeout = Duration.zero,
      }) async => {...statusOf(i), 'wsUri': 'ws://fresh'};

      final found = await findInstance(store, control: control);
      expect(found.instance.wsUri, 'ws://fresh');
    });

    test('finds the newest, or one by name or id', () async {
      store.create(
        instance('a', name: 'macos', startedAt: DateTime.utc(2026, 1, 1)),
      );
      store.create(
        instance('b', name: 'phone', startedAt: DateTime.utc(2026, 1, 2)),
      );
      Future<Map<String, Object?>> control(
        DevInstance i,
        String request, {
        Duration timeout = Duration.zero,
      }) async => statusOf(i);

      expect((await findInstance(store, control: control)).instance.id, 'b');
      expect(
        (await findInstance(
          store,
          name: 'macos',
          control: control,
        )).instance.id,
        'a',
      );
      expect(
        (await findInstance(store, name: 'b', control: control)).instance.id,
        'b',
      );
      await expectLater(
        findInstance(store, name: 'tablet', control: control),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.code, 'code', 'no_instance')
              .having((e) => e.exitCode, 'exitCode', 69)
              .having((e) => e.hint, 'hint', contains('phone')),
        ),
      );
    });

    test('no instance is a clear error naming both ways out', () async {
      await expectLater(
        findInstance(store),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.code, 'code', 'no_app')
              .having((e) => e.exitCode, 'exitCode', 69)
              .having(
                (e) => e.hint,
                'hint',
                allOf(
                  contains('dart run flutter_scene:dev run'),
                  contains('--uri'),
                ),
              ),
        ),
      );
    });

    test('a record whose port has no listener is removed', () async {
      // Bind and close to get a port nothing listens on.
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      store.create(instance('gone', port: port));
      expect(await liveInstances(store), isEmpty);
      expect(store.directoryOf('gone').existsSync(), isFalse);
    });
  });

  group('control channel', () {
    late ControlServer server;
    final handled = <String>[];

    Future<void> bind(ControlHandler handler) async {
      server = await ControlServer.bind(token: 'secret', handler: handler);
      addTearDown(server.close);
    }

    setUp(handled.clear);

    test('answers a request that carries the token', () async {
      await bind((request, message) async {
        handled.add(request);
        return {'state': 'running'};
      });
      final reply = await sendControlRequest(
        port: server.port,
        token: 'secret',
        request: 'status',
      );
      expect(reply, {'ok': true, 'state': 'running'});
      expect(handled, ['status']);
    });

    test('rejects a wrong token without running the handler', () async {
      await bind((request, message) async {
        handled.add(request);
        return {};
      });
      final reply = await sendControlRequest(
        port: server.port,
        token: 'guess',
        request: 'stop',
      );
      expect(reply['ok'], isFalse);
      expect((reply['error'] as Map)['code'], 'forbidden');
      expect(handled, isEmpty);
      expect(
        () => throwIfControlFailed(reply),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.code, 'code', 'forbidden')
              .having((e) => e.exitCode, 'exitCode', 69),
        ),
      );
    });

    Future<Map<String, Object?>> raw(String line) async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      socket.write('$line\n');
      await socket.flush();
      final reply = await utf8.decoder
          .bind(socket)
          .transform(const LineSplitter())
          .first;
      socket.destroy();
      return (jsonDecode(reply) as Map).cast<String, Object?>();
    }

    test('rejects a missing token, bad JSON and a missing name', () async {
      await bind((request, message) async {
        handled.add(request);
        return {};
      });
      final noToken = await raw('{"request":"status"}');
      expect((noToken['error'] as Map)['code'], 'forbidden');
      final notJson = await raw('hello there');
      expect(notJson['ok'], isFalse);
      expect((notJson['error'] as Map)['code'], 'bad_data');
      final noName = await raw('{"token":"secret"}');
      expect((noName['error'] as Map)['code'], 'bad_argument');
      expect(handled, isEmpty);
    });

    test('reports a handler failure with its code', () async {
      await bind(
        (request, message) async =>
            throw DevToolException('not_ready', 'Still building.'),
      );
      final reply = await sendControlRequest(
        port: server.port,
        token: 'secret',
        request: 'reload',
      );
      expect(reply['ok'], isFalse);
      expect(reply['error'], containsPair('code', 'not_ready'));
      expect(reply['error'], containsPair('message', 'Still building.'));
    });

    test('runs one request at a time, and status at once', () async {
      final gate = Completer<void>();
      var running = 0;
      var most = 0;
      await bind((request, message) async {
        if (request == 'status') return {'running': running};
        running++;
        if (running > most) most = running;
        handled.add('$request start');
        await gate.future;
        handled.add('$request end');
        running--;
        return {};
      });
      Future<Map<String, Object?>> send(String request) => sendControlRequest(
        port: server.port,
        token: 'secret',
        request: request,
      );
      final first = send('reload');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final second = send('restart');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(handled, ['reload start']);
      expect(await send('status'), {'ok': true, 'running': 1});
      gate.complete();
      await Future.wait([first, second]);
      expect(handled, [
        'reload start',
        'reload end',
        'restart start',
        'restart end',
      ]);
      expect(most, 1);
    });

    test('a port with no listener is unreachable', () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      await expectLater(
        sendControlRequest(port: port, token: 'secret', request: 'status'),
        throwsA(isA<ControlUnreachable>()),
      );
    });

    test('tokens are long and differ', () {
      final a = newControlToken();
      final b = newControlToken();
      expect(a, hasLength(32));
      expect(a, isNot(b));
    });
  });
}
