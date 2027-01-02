@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/dev_client/dev_link.dart';
import 'package:scene_3d/src/dev_client/errors.dart';
import 'package:scene_3d/src/dev_client/vm_service_link.dart';

/// A VM service that answers from a table of isolates.
class FakeVm implements VmServiceSocket {
  final StreamController<dynamic> _toClient = StreamController<dynamic>();
  final List<Map<String, Object?>> requests = [];

  /// Isolate id to the extensions it registered.
  Map<String, List<String>> isolates = {
    'isolates/1': ['ext.flutter_scene.dev.hello', 'ext.flutter_scene.dev.tree'],
  };

  /// Answers an extension call, or returns null to stay silent.
  Map<String, Object?>? Function(String method, Map<String, Object?> params)
  onExtension = (method, params) => {
    'result': {'type': 'Success'},
  };

  @override
  Stream<dynamic> get messages => _toClient.stream;

  @override
  void send(String text) {
    final request = (jsonDecode(text) as Map).cast<String, Object?>();
    requests.add(request);
    final method = request['method']! as String;
    final params = (request['params']! as Map).cast<String, Object?>();
    final Map<String, Object?>? answer;
    switch (method) {
      case 'getVM':
        answer = {
          'result': {
            'type': 'VM',
            'isolates': [
              for (final id in isolates.keys) {'type': '@Isolate', 'id': id},
            ],
          },
        };
      case 'getIsolate':
        final rpcs = isolates[params['isolateId']];
        answer = rpcs == null
            ? {
                'result': {'type': 'Sentinel', 'kind': 'Collected'},
              }
            : {
                'result': {'type': 'Isolate', 'extensionRPCs': rpcs},
              };
      default:
        if (!isolates.containsKey(params['isolateId'])) {
          answer = {
            'result': {'type': 'Sentinel', 'kind': 'Collected'},
          };
        } else {
          answer = onExtension(method, params);
        }
    }
    if (answer == null) return;
    scheduleMicrotask(
      () => _toClient.add(
        jsonEncode({'jsonrpc': '2.0', 'id': request['id'], ...answer!}),
      ),
    );
  }

  @override
  Future<void> close() => _toClient.close();

  List<String> get methods => [
    for (final r in requests) r['method']! as String,
  ];
}

Map<String, Object?> extensionError(Object detail, {int code = -32000}) => {
  'error': {
    'code': code,
    'message': 'Server error',
    'data': {'details': detail is String ? detail : jsonEncode(detail)},
  },
};

void main() {
  late FakeVm vm;

  Future<VmDevLink> connect({Duration timeout = const Duration(seconds: 5)}) =>
      VmDevLink.connect(
        'ws://fake',
        timeout: timeout,
        connector: (_) async => vm,
      );

  setUp(() => vm = FakeVm());

  test('finds the isolate with the service and passes args as JSON', () async {
    vm.isolates = {
      'isolates/7': ['ext.dart.io.getOpenFiles'],
      'isolates/9': ['ext.flutter_scene.dev.hello'],
    };
    vm.onExtension = (method, params) => {
      'result': {'type': 'Success', 'text': '#1 Root', 'nodes': 1},
    };
    final link = await connect();
    final result = await link.call('tree', args: {'depth': 2, 'root': '/A'});
    expect(result, {'text': '#1 Root', 'nodes': 1});
    final call = vm.requests.last;
    expect(call['method'], 'ext.flutter_scene.dev.tree');
    final params = call['params']! as Map;
    expect(params['isolateId'], 'isolates/9');
    expect(params.keys, unorderedEquals(['isolateId', 'args']));
    expect(jsonDecode(params['args'] as String), {'depth': 2, 'root': '/A'});
    await link.close();
  });

  test('resolves the isolate once while it stays valid', () async {
    final link = await connect();
    await link.call('hello');
    await link.call('hello');
    expect(vm.methods.where((m) => m == 'getVM'), hasLength(1));
    await link.close();
  });

  test('finds the new isolate after a hot restart and calls again', () async {
    final link = await connect();
    await link.call('hello');
    vm.isolates = {
      'isolates/2': ['ext.flutter_scene.dev.hello'],
    };
    vm.onExtension = (method, params) => {
      'result': {'type': 'Success', 'isolate': params['isolateId']},
    };
    expect(await link.call('hello'), {'isolate': 'isolates/2'});
    expect(vm.methods.where((m) => m == 'getVM'), hasLength(2));
    // The stale isolate answered once, then the new one.
    expect(
      vm.requests
          .where((r) => r['method'] == 'ext.flutter_scene.dev.hello')
          .map((r) => (r['params']! as Map)['isolateId']),
      ['isolates/1', 'isolates/1', 'isolates/2'],
    );
    await link.close();
  });

  test('an app error keeps its code, hint, details and exit code', () async {
    vm.onExtension = (method, params) => extensionError({
      'code': 'ambiguous',
      'message': 'Selector "/A" matches 2 nodes.',
      'hint': 'Use an id.',
      'candidates': ['#3', '#4'],
    });
    final link = await connect();
    await expectLater(
      link.call('inspect', args: {'node': '/A'}),
      throwsA(
        isA<DevToolException>()
            .having((e) => e.code, 'code', 'ambiguous')
            .having((e) => e.message, 'message', contains('matches 2'))
            .having((e) => e.hint, 'hint', 'Use an id.')
            .having((e) => e.details, 'details', {
              'candidates': ['#3', '#4'],
            })
            .having((e) => e.exitCode, 'exitCode', 65),
      ),
    );
    // An error the app raised is never sent twice.
    expect(
      vm.methods.where((m) => m == 'ext.flutter_scene.dev.inspect'),
      hasLength(1),
    );
    await link.close();
  });

  test('a method the app lacks is unknown_method', () async {
    vm.onExtension = (method, params) => {
      'error': {'code': -32601, 'message': 'Method not found'},
    };
    final link = await connect();
    await expectLater(
      link.call('future_method'),
      throwsA(
        isA<DevToolException>()
            .having((e) => e.code, 'code', 'unknown_method')
            .having((e) => e.exitCode, 'exitCode', 69),
      ),
    );
    await link.close();
  });

  test('a handler that threw is an internal error', () async {
    vm.onExtension = (method, params) => extensionError('Bad state: boom');
    final link = await connect();
    await expectLater(
      link.call('stats'),
      throwsA(
        isA<DevToolException>()
            .having((e) => e.code, 'code', 'internal')
            .having((e) => e.message, 'message', contains('boom'))
            .having((e) => e.exitCode, 'exitCode', 70),
      ),
    );
    await link.close();
  });

  test('no isolate with the service is service_unavailable', () async {
    vm.isolates = {
      'isolates/1': ['ext.flutter.reassemble'],
    };
    final link = await connect();
    await expectLater(
      link.call('hello'),
      throwsA(
        isA<DevToolException>()
            .having((e) => e.code, 'code', 'service_unavailable')
            .having((e) => e.exitCode, 'exitCode', 69)
            .having((e) => e.hint, 'hint', contains('debug')),
      ),
    );
    await link.close();
  });

  test('an app that does not answer times out', () async {
    vm.onExtension = (method, params) => null;
    final link = await connect();
    final watch = Stopwatch()..start();
    await expectLater(
      link.call('snapshot', timeout: const Duration(milliseconds: 80)),
      throwsA(
        isA<DevToolException>()
            .having((e) => e.code, 'code', 'timeout')
            .having((e) => e.exitCode, 'exitCode', 75)
            .having((e) => e.message, 'message', contains('snapshot')),
      ),
    );
    expect(watch.elapsedMilliseconds, lessThan(2000));
    await link.close();
  });

  test('a dropped connection fails calls in flight and after', () async {
    vm.onExtension = (method, params) => null;
    final link = await connect();
    final pending = link.call('wait', timeout: const Duration(seconds: 5));
    final expectation = expectLater(
      pending,
      throwsA(
        isA<DevToolException>().having(
          (e) => e.code,
          'code',
          'connection_closed',
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await vm.close();
    await expectation;
    expect(link.isAlive, isFalse);
    await expectLater(
      link.call('hello'),
      throwsA(
        isA<DevToolException>().having(
          (e) => e.code,
          'code',
          'connection_closed',
        ),
      ),
    );
  });

  test('a refused connection is connection_failed', () async {
    await expectLater(
      VmDevLink.connect(
        'ws://fake',
        connector: (_) async => throw const FormatException('refused'),
      ),
      throwsA(
        isA<DevToolException>()
            .having((e) => e.code, 'code', 'connection_failed')
            .having((e) => e.exitCode, 'exitCode', 69),
      ),
    );
  });
}
