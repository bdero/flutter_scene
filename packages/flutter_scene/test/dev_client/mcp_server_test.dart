@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene3d/src/dev_client/control_channel.dart';
import 'package:scene3d/src/dev_client/dev_client.dart';
import 'package:scene3d/src/dev_client/errors.dart';
import 'package:scene3d/src/dev_client/instances.dart';
import 'package:scene3d/src/dev_client/mcp_server.dart';

import 'fakes.dart';

/// Drives the server through in-memory streams.
class Session {
  Session(this.harness, {String? uri = 'ws://fake'}) {
    client = DevClient(harness.host, uri: uri);
    server = DevMcpServer(
      client,
      input: input.stream,
      out: out,
      log: harness.err,
    );
    done = server.serve();
  }

  final Harness harness;
  final StreamController<List<int>> input = StreamController<List<int>>();
  final StringBuffer out = StringBuffer();
  late final DevClient client;
  late final DevMcpServer server;
  late final Future<void> done;
  int _id = 0;

  void sendRaw(String line) => input.add(utf8.encode('$line\n'));

  int request(String method, [Map<String, Object?>? params]) {
    final id = ++_id;
    sendRaw(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': ?params,
      }),
    );
    return id;
  }

  int call(String tool, [Map<String, Object?> arguments = const {}]) =>
      request('tools/call', {'name': tool, 'arguments': arguments});

  void notify(String method) =>
      sendRaw(jsonEncode({'jsonrpc': '2.0', 'method': method}));

  /// Closes the input and returns every message the server wrote.
  Future<List<Map<String, Object?>>> finish() async {
    await input.close();
    await done;
    await client.close();
    return [
      for (final line in const LineSplitter().convert(out.toString()))
        (jsonDecode(line) as Map).cast<String, Object?>(),
    ];
  }
}

Map<String, Object?> resultOf(List<Map<String, Object?>> messages, int id) =>
    (messages.singleWhere((m) => m['id'] == id)['result']! as Map)
        .cast<String, Object?>();

String textOf(Map<String, Object?> result) => [
  for (final block in result['content']! as List)
    if ((block as Map)['type'] == 'text') block['text'],
].join('\n');

void main() {
  test('initialize echoes a version it speaks', () async {
    for (final version in mcpProtocolVersions) {
      final session = Session(Harness());
      final id = session.request('initialize', {
        'protocolVersion': version,
        'capabilities': <String, Object?>{},
        'clientInfo': {'name': 'test', 'version': '1'},
      });
      final messages = await session.finish();
      expect(messages, hasLength(1));
      expect(messages.single['jsonrpc'], '2.0');
      final result = resultOf(messages, id);
      expect(result['protocolVersion'], version);
      expect(result['capabilities'], {'tools': <String, Object?>{}});
      expect(result['serverInfo'], {
        'name': 'flutter_scene_dev',
        'version': devClientVersion,
      });
      expect(result['instructions'], isA<String>());
    }
  });

  test('initialize answers the newest version to one it does not', () async {
    final session = Session(Harness());
    final unknown = session.request('initialize', {
      'protocolVersion': '1999-01-01',
    });
    final missing = session.request('initialize');
    final messages = await session.finish();
    expect(resultOf(messages, unknown)['protocolVersion'], '2025-06-18');
    expect(resultOf(messages, missing)['protocolVersion'], '2025-06-18');
  });

  test('the version matches the package it ships in', () {
    final pubspec = File('../scene3d/pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(devClientVersion, version);
  });

  test('notifications get no reply, and ping gets an empty result', () async {
    final session = Session(Harness());
    session.notify('notifications/initialized');
    session.notify('notifications/cancelled');
    session.sendRaw('');
    final id = session.request('ping');
    final messages = await session.finish();
    expect(messages, [
      {'jsonrpc': '2.0', 'id': id, 'result': <String, Object?>{}},
    ]);
  });

  test('tools/list names the tools, each with a schema', () async {
    final session = Session(Harness());
    final id = session.request('tools/list');
    final tools = resultOf(await session.finish(), id)['tools']! as List;
    expect(tools.map((t) => (t as Map)['name']), [
      'app',
      'snapshot',
      'tree',
      'inspect',
      'set',
      'time',
      'input',
      'wait',
      'diagnose',
      'call',
    ]);
    for (final tool in tools.cast<Map<String, Object?>>()) {
      expect(tool['description'], isA<String>());
      expect((tool['description']! as String).length, lessThan(320));
      final schema = tool['inputSchema']! as Map;
      expect(schema['type'], 'object');
      final properties = schema['properties']! as Map;
      for (final name in (schema['required'] as List?) ?? const []) {
        expect(properties.containsKey(name), isTrue, reason: '$name');
      }
    }
    final app = tools.cast<Map<String, Object?>>().first;
    expect(
      (((app['inputSchema']! as Map)['properties']! as Map)['action']!
          as Map)['enum'],
      ['status', 'run', 'stop', 'reload', 'restart', 'logs'],
    );
    // No tool call was made, so nothing connected.
    expect(session.harness.connected, isEmpty);
  });

  test('snapshot returns an image block and a text block', () async {
    final harness = Harness();
    harness.link.results['snapshot'] = <String, Object?>{
      'png': base64Encode(solidPng(80, 60)),
      'width': 80,
      'height': 60,
      'pixelRatio': 1.0,
      'settled': false,
      'pending': ['radiance_prefilter'],
      'annotations': [
        {
          'id': 12,
          'name': 'Lamp',
          'box': [20.0, 30.0, 60.0, 50.0],
        },
      ],
    };
    final session = Session(harness);
    final id = session.call('snapshot', {'annotate': true});
    final result = resultOf(await session.finish(), id);
    expect(result['isError'], isFalse);
    final content = (result['content']! as List).cast<Map<String, Object?>>();
    expect(content.map((b) => b['type']), ['image', 'text']);
    expect(content[0]['mimeType'], 'image/png');
    final image = img.decodePng(base64Decode(content[0]['data']! as String))!;
    expect(image.width, 80);
    expect(image.height, 60);
    // The label was drawn into the returned image.
    final corner = image.getPixel(20, 30);
    expect([corner.r, corner.g, corner.b], isNot([120, 120, 120]));
    expect(
      content[1]['text'],
      '80x60 at 1.0x, not settled (pending radiance_prefilter)\n'
      '  #12 Lamp [20.0, 30.0, 60.0, 50.0]',
    );
    expect(harness.link.last.method, 'snapshot');
    expect(harness.link.last.args, {'maxSize': 1024, 'annotate': true});
    // Nothing is written unless a file is asked for.
    expect(
      InstanceStore(harness.directory).snapshotsDirectory.existsSync(),
      isFalse,
    );
  });

  test('snapshot takes a size, a target and a file to also write', () async {
    final harness = Harness();
    harness.link.results['snapshot'] = <String, Object?>{
      'png': base64Encode(solidPng(8, 6)),
      'width': 8,
      'height': 6,
      'settled': true,
    };
    final out = '${harness.directory.path}/shot.png';
    final session = Session(harness);
    final id = session.call('snapshot', {
      'target': 'app',
      'maxSize': 256,
      'settle': true,
      'out': out,
    });
    final result = resultOf(await session.finish(), id);
    expect(harness.link.last.args, {
      'target': 'app',
      'maxSize': 256,
      'settle': true,
    });
    expect(File(out).existsSync(), isTrue);
    expect(textOf(result), '$out\n8x6, settled');
  });

  test('a failing call is isError with the code, message and hint', () async {
    final harness = Harness();
    harness.link.results['inspect'] = DevToolException(
      'ambiguous',
      'Selector "/A" matches 2 nodes.',
      hint: 'Use an id.',
      details: {
        'candidates': ['#3', '#4'],
      },
    );
    final session = Session(harness);
    final id = session.call('inspect', {'node': '/A'});
    final messages = await session.finish();
    // A tool failure is a result, not a protocol error.
    expect(messages.single.containsKey('error'), isFalse);
    final result = resultOf(messages, id);
    expect(result['isError'], isTrue);
    expect(
      textOf(result),
      'Error (ambiguous): Selector "/A" matches 2 nodes.\n'
      'Use an id.\n'
      'candidates: [#3, #4]',
    );
  });

  test('a missing or mistyped argument is isError before any call', () async {
    final harness = Harness();
    final session = Session(harness);
    final missing = session.call('inspect');
    final mistyped = session.call('tree', {'depth': 'deep'});
    final badChoice = session.call('time', {'action': 'rewind'});
    final messages = await session.finish();
    for (final id in [missing, mistyped, badChoice]) {
      final result = resultOf(messages, id);
      expect(result['isError'], isTrue);
      expect(textOf(result), startsWith('Error (bad_argument)'));
    }
    expect(textOf(resultOf(messages, missing)), contains('"node"'));
    expect(textOf(resultOf(messages, badChoice)), contains('get, pause'));
    expect(harness.link.calls, isEmpty);
  });

  test('an unknown method is a JSON-RPC error', () async {
    final session = Session(Harness());
    final id = session.request('resources/list');
    final messages = await session.finish();
    expect(messages.single['id'], id);
    expect(messages.single.containsKey('result'), isFalse);
    expect((messages.single['error']! as Map)['code'], -32601);
  });

  test(
    'an unknown tool, bad JSON and a non-object are protocol errors',
    () async {
      final session = Session(Harness());
      final id = session.call('teleport');
      session.sendRaw('{not json');
      session.sendRaw('[1, 2]');
      session.sendRaw('{"jsonrpc":"2.0","id":99}');
      final messages = await session.finish();
      expect(
        (messages.singleWhere((m) => m['id'] == id)['error']! as Map)['code'],
        -32602,
      );
      expect(
        messages
            .where((m) => m['id'] == null)
            .map((m) => (m['error']! as Map)['code']),
        [-32700, -32600],
      );
      expect(
        (messages.singleWhere((m) => m['id'] == 99)['error']! as Map)['code'],
        -32600,
      );
    },
  );

  test('every line written is one protocol message', () async {
    final harness = Harness();
    harness.link.results['tree'] = <String, Object?>{
      'text': '#1 Root\n  #2 Lamp',
    };
    final session = Session(harness);
    session.request('initialize', {'protocolVersion': '2025-06-18'});
    session.call('tree');
    session.call('inspect');
    final messages = await session.finish();
    expect(messages, hasLength(3));
    for (final message in messages) {
      expect(message['jsonrpc'], '2.0');
    }
    // Diagnostics never reach the protocol stream.
    expect(harness.out.toString(), isEmpty);
  });

  group('tools call what the commands call', () {
    final cases =
        <(String, Map<String, Object?>, String, Map<String, Object?>)>[
          ('tree', {}, 'tree', {}),
          (
            'tree',
            {'root': '/World', 'depth': 2, 'filter': 'light'},
            'tree',
            {'root': '/World', 'depth': 2, 'filter': 'light'},
          ),
          (
            'tree',
            {'visibleOnly': true, 'limit': 50},
            'tree',
            {'hidden': false, 'limit': 50},
          ),
          ('inspect', {'node': '#12'}, 'inspect', {'node': '#12'}),
          (
            'set',
            {
              'node': '#3',
              'property': 'position',
              'value': [1, -2, 3],
            },
            'set',
            {
              'node': '#3',
              'property': 'position',
              'value': [1, -2, 3],
            },
          ),
          (
            'set',
            {
              'node': '#3',
              'component': 'PointLightComponent',
              'property': 'intensity',
              'value': 5,
            },
            'set',
            {
              'node': '#3',
              'component': 'PointLightComponent',
              'property': 'intensity',
              'value': 5,
            },
          ),
          ('time', {'action': 'get'}, 'time', {}),
          ('time', {'action': 'pause'}, 'time', {'paused': true}),
          ('time', {'action': 'resume'}, 'time', {'paused': false}),
          ('time', {'action': 'step'}, 'time', {'step': 1}),
          (
            'time',
            {'action': 'step', 'frames': 5, 'delta': 0.1},
            'time',
            {'step': 5, 'delta': 0.1},
          ),
          ('time', {'action': 'scale', 'scale': 0.5}, 'time', {'scale': 0.5}),
          (
            'input',
            {'action': 'tap', 'x': -5, 'y': 10},
            'pointer',
            {'action': 'tap', 'x': -5, 'y': 10},
          ),
          (
            'input',
            {'action': 'tap', 'node': '#4', 'view': 1},
            'pointer',
            {'action': 'tap', 'node': '#4', 'view': 1},
          ),
          (
            'input',
            {
              'action': 'drag',
              'x': 1,
              'y': 2,
              'toX': 30,
              'toY': 40,
              'duration': 0.5,
            },
            'pointer',
            {
              'action': 'drag',
              'x': 1,
              'y': 2,
              'toX': 30,
              'toY': 40,
              'durationMs': 500,
            },
          ),
          (
            'input',
            {'action': 'drag', 'node': '#4', 'toNode': '#5'},
            'pointer',
            {'action': 'drag', 'node': '#4', 'toNode': '#5'},
          ),
          (
            'input',
            {'action': 'scroll', 'x': 5, 'y': 6, 'dy': -120, 'global': true},
            'pointer',
            {
              'action': 'scroll',
              'x': 5,
              'y': 6,
              'dx': 0,
              'dy': -120,
              'global': true,
            },
          ),
          (
            'input',
            {'action': 'key', 'key': 'ctrl+z'},
            'key',
            {'chord': 'ctrl+z'},
          ),
          (
            'input',
            {'action': 'pick', 'x': 3, 'y': 4},
            'pick',
            {'x': 3, 'y': 4},
          ),
          (
            'wait',
            {'kind': 'node', 'node': '/World/Boss'},
            'wait',
            {'kind': 'node', 'node': '/World/Boss', 'timeoutMs': 10000},
          ),
          (
            'wait',
            {
              'kind': 'property',
              'node': '#3',
              'path': 'position.y',
              'op': '>',
              'value': 2,
              'timeout': 1.5,
            },
            'wait',
            {
              'kind': 'property',
              'node': '#3',
              'path': 'position.y',
              'op': '>',
              'value': 2,
              'timeoutMs': 1500,
            },
          ),
          (
            'wait',
            {'kind': 'frames', 'frames': 3},
            'wait',
            {'kind': 'frames', 'frames': 3, 'timeoutMs': 10000},
          ),
          ('diagnose', {'action': 'stats'}, 'stats', {}),
          ('diagnose', {'action': 'quality'}, 'quality', {}),
          (
            'diagnose',
            {
              'action': 'quality',
              'tier': 'high',
              'adaptive': false,
              'maxPixelRatio': 2,
              'targetFrameRate': 60,
              'load': 0,
            },
            'quality',
            {
              'tier': 'high',
              'adaptive': false,
              'maxPixelRatio': 2,
              'targetFrameRate': 60,
              'load': 0,
            },
          ),
          ('diagnose', {'action': 'memory'}, 'memory', {}),
          ('diagnose', {'action': 'audit'}, 'audit', {}),
          (
            'diagnose',
            {
              'action': 'audit',
              'kinds': ['depth_conflicts'],
              'view': 0,
            },
            'audit',
            {
              'kinds': ['depth_conflicts'],
              'view': 0,
            },
          ),
          (
            'diagnose',
            {'action': 'animation', 'node': '#3'},
            'animation',
            {'node': '#3'},
          ),
          ('diagnose', {'action': 'debug_view'}, 'debug_view', {}),
          (
            'diagnose',
            {'action': 'debug_view', 'id': 'normals'},
            'debug_view',
            {'id': 'normals'},
          ),
          ('call', {'action': 'list'}, 'commands', {}),
          (
            'call',
            {
              'action': 'call',
              'name': 'game.goto',
              'args': {'moment': 'boss'},
            },
            'call',
            {
              'name': 'game.goto',
              'args': {'moment': 'boss'},
            },
          ),
          ('call', {'action': 'methods'}, 'hello', {}),
          (
            'call',
            {
              'action': 'method',
              'name': 'future_method',
              'args': {'a': 1},
            },
            'future_method',
            {'a': 1},
          ),
        ];

    for (final (tool, arguments, method, args) in cases) {
      test('$tool ${jsonEncode(arguments)}', () async {
        final harness = Harness();
        final session = Session(harness);
        final id = session.call(tool, arguments);
        final result = resultOf(await session.finish(), id);
        expect(result['isError'], isFalse, reason: textOf(result));
        expect(harness.link.calls, hasLength(1));
        expect(harness.link.last.method, method);
        expect(harness.link.last.args, args);
      });
    }
  });

  test('one connection serves every call, in the order they arrive', () async {
    final harness = Harness();
    final session = Session(harness);
    session.call('input', {'action': 'tap', 'x': 1, 'y': 2});
    session.call('tree');
    session.call('diagnose', {'action': 'stats'});
    final messages = await session.finish();
    expect(messages.map((m) => m['id']), [1, 2, 3]);
    expect(harness.connected, ['ws://fake']);
    expect(harness.link.calls.map((c) => c.method), [
      'pointer',
      'tree',
      'stats',
    ]);
  });

  test('a restarted app gets a new connection', () async {
    final harness = Harness();
    final session = Session(harness);
    session.call('tree');
    await settle();
    harness.link.alive = false;
    session.call('tree');
    await session.finish();
    expect(harness.connected, ['ws://fake', 'ws://fake']);
  });

  group('app', () {
    DevInstance write(Harness harness, {String? wsUri = 'ws://instance'}) {
      final store = InstanceStore(harness.directory);
      final instance = DevInstance(
        id: 'a',
        name: 'macos',
        pid: 1,
        device: 'macos',
        wsUri: wsUri,
        controlPort: 1,
        token: 't',
        startedAt: DateTime.utc(2026, 1, 1),
        projectRoot: store.projectRoot.path,
      );
      store.create(instance);
      store.logFileOf('a').writeAsStringSync('one\ntwo\n');
      return instance;
    }

    test('status with nothing running says so', () async {
      final session = Session(Harness(), uri: null);
      final id = session.call('app', {'action': 'status'});
      final result = resultOf(await session.finish(), id);
      expect(result['isError'], isFalse);
      expect(textOf(result), 'No running instances.');
    });

    test('a tool with no app to reach is isError with the way out', () async {
      final session = Session(Harness(), uri: null);
      final id = session.call('tree');
      final result = resultOf(await session.finish(), id);
      expect(result['isError'], isTrue);
      expect(textOf(result), startsWith('Error (no_app)'));
      expect(textOf(result), contains('dart run flutter_scene:dev run'));
    });

    test(
      'run starts a wrapper and reports the service once it answers',
      () async {
        final harness = Harness();
        final started = <List<String>>[];
        harness.startDetachedRun =
            (arguments, {required workingDirectory}) async {
              started.add([...arguments, 'in', workingDirectory]);
              write(harness, wsUri: null);
            };
        var polls = 0;
        harness.control =
            (instance, request, {timeout = Duration.zero}) async => {
              'ok': true,
              'id': instance.id,
              'projectRoot': instance.projectRoot,
              'state': 'running',
              // The service URI shows up on the second look.
              'wsUri': ++polls > 1 ? 'ws://started' : null,
            };
        harness.link.results['hello'] = <String, Object?>{
          'protocol': 1,
          'engine': '0.25.0',
          'host': true,
          'methods': <Object?>[],
        };
        final client = DevClient(harness.host);
        final result = await client.startApp(
          arguments: ['-d', 'macos'],
          name: 'game',
          wait: const Duration(seconds: 5),
        );
        expect(started, [
          ['--instance', 'game', '-d', 'macos', 'in', harness.directory.path],
        ]);
        expect(result['state'], 'running');
        expect((result['instance']! as Map)['wsUri'], 'ws://started');
        expect((result['instance']! as Map).containsKey('token'), isFalse);
        expect((result['service']! as Map)['available'], isTrue);
        expect(harness.connected, ['ws://started']);
      },
    );

    test('run that is still building is not an error', () async {
      final harness = Harness();
      harness.startDetachedRun =
          (arguments, {required workingDirectory}) async {
            write(harness, wsUri: null);
          };
      harness.control = (instance, request, {timeout = Duration.zero}) async =>
          {
            'ok': true,
            'id': instance.id,
            'projectRoot': instance.projectRoot,
            'state': 'starting',
          };
      final client = DevClient(harness.host);
      final result = await client.startApp(
        wait: const Duration(milliseconds: 600),
      );
      expect(result['state'], 'starting');
      expect(result['message'], contains('still starting'));
      expect((result['instance']! as Map)['id'], 'a');
    });

    test('run whose app exits early fails with the log', () async {
      final harness = Harness();
      harness.startDetachedRun =
          (arguments, {required workingDirectory}) async {
            write(harness, wsUri: null);
          };
      harness.control = (instance, request, {timeout = Duration.zero}) =>
          throw const ControlUnreachable('refused');
      final client = DevClient(harness.host);
      await expectLater(
        client.startApp(wait: const Duration(seconds: 5)),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.code, 'code', 'run_failed')
              .having((e) => e.exitCode, 'exitCode', 69)
              .having((e) => e.details['log'], 'log', ['one', 'two']),
        ),
      );
      expect(InstanceStore(harness.directory).list(), isEmpty);
    });

    test('logs returns the tail of the app log', () async {
      final harness = Harness();
      write(harness);
      harness.control = (instance, request, {timeout = Duration.zero}) async =>
          {
            'ok': true,
            'id': instance.id,
            'projectRoot': instance.projectRoot,
            'state': 'running',
            'elapsedMs': 7,
          };
      final session = Session(harness, uri: null);
      final logs = session.call('app', {'action': 'logs', 'lines': 1});
      final reload = session.call('app', {'action': 'reload'});
      final messages = await session.finish();
      expect(textOf(resultOf(messages, logs)), 'two');
      expect(textOf(resultOf(messages, reload)), 'Reloaded in 7 ms.');
    });
  });
}
