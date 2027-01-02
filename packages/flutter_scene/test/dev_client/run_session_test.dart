@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/dev_client/control_channel.dart';
import 'package:scene_3d/src/dev_client/errors.dart';
import 'package:scene_3d/src/dev_client/instances.dart';
import 'package:scene_3d/src/dev_client/run_session.dart';

import 'fakes.dart';

void main() {
  group('run arguments', () {
    test('add the GPU flag for a device that is not a browser', () {
      expect(parseRunArguments(['-d', 'macos']).flutterArguments, [
        '--enable-flutter-gpu',
        '-d',
        'macos',
      ]);
      expect(parseRunArguments([]).flutterArguments, ['--enable-flutter-gpu']);
      expect(
        parseRunArguments([
          '--device-id=emulator-5554',
          '--profile',
        ]).flutterArguments,
        ['--enable-flutter-gpu', '--device-id=emulator-5554', '--profile'],
      );
    });

    test('leave it off for web devices', () {
      for (final arguments in [
        ['-d', 'chrome'],
        ['-d', 'edge'],
        ['-d', 'web-server'],
        ['--device-id', 'chrome'],
        ['--device-id=web-server'],
        ['-dchrome'],
        ['-d', 'Chrome'],
      ]) {
        final options = parseRunArguments(arguments);
        expect(options.flutterArguments, arguments, reason: '$arguments');
        expect(options.targetsWeb, isTrue, reason: '$arguments');
      }
    });

    test('keep the choice the user made', () {
      expect(
        parseRunArguments([
          '-d',
          'macos',
          '--enable-flutter-gpu',
        ]).flutterArguments,
        ['-d', 'macos', '--enable-flutter-gpu'],
      );
      expect(parseRunArguments(['--no-enable-flutter-gpu']).flutterArguments, [
        '--no-enable-flutter-gpu',
      ]);
    });

    test('take --instance for the wrapper and pass the rest through', () {
      final spaced = parseRunArguments([
        '--instance',
        'game',
        '-d',
        'macos',
        '--dart-define=A=1',
        '-t',
        'lib/alt.dart',
      ]);
      expect(spaced.instanceName, 'game');
      expect(spaced.device, 'macos');
      expect(spaced.flutterArguments, [
        '--enable-flutter-gpu',
        '-d',
        'macos',
        '--dart-define=A=1',
        '-t',
        'lib/alt.dart',
      ]);
      expect(parseRunArguments(['--instance=b']).instanceName, 'b');
      expect(
        () => parseRunArguments(['--instance']),
        throwsA(
          isA<DevToolException>().having((e) => e.exitCode, 'exitCode', 64),
        ),
      );
    });
  });

  group('session', () {
    late Directory root;
    late FakeRunProcess process;
    late StringBuffer out;
    late List<String> spawned;
    late StreamController<void> signals;

    setUp(() {
      root = Directory.systemTemp.createTempSync('dev_run_test');
      File('${root.path}/pubspec.yaml').writeAsStringSync('name: app\n');
      process = FakeRunProcess();
      out = StringBuffer();
      spawned = [];
      signals = StreamController<void>();
    });

    tearDown(() {
      process.finish(0);
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    DevRunSession session(
      List<String> arguments, {
      Duration killAfter = const Duration(seconds: 5),
    }) => DevRunSession(
      options: parseRunArguments(arguments),
      workingDirectory: root,
      out: out,
      startProcess: (executable, arguments, {required workingDirectory}) async {
        spawned = [executable, ...arguments, 'in', workingDirectory];
        return process;
      },
      stopSignals: signals.stream,
      now: () => DateTime.utc(2026, 1, 2, 3, 4, 5),
      killAfter: killAfter,
    );

    Future<Map<String, Object?>> control(
      DevInstance instance,
      String request, {
      String? token,
    }) => sendControlRequest(
      port: instance.controlPort,
      token: token ?? instance.token,
      request: request,
    );

    void start() {
      process
        ..event('app.start', {'appId': 'a1b2', 'deviceId': 'macos'})
        ..event('app.debugPort', {
          'appId': 'a1b2',
          'wsUri': 'ws://127.0.0.1:5000/x=/ws',
        })
        ..event('app.started', {'appId': 'a1b2'});
    }

    test('records the instance, logs the app and cleans up on stop', () async {
      final running = session(['-d', 'macos']);
      final done = running.run();
      final instance = await running.ready;

      expect(spawned, [
        'flutter',
        'run',
        '--machine',
        '--enable-flutter-gpu',
        '-d',
        'macos',
        'in',
        root.path,
      ]);
      final store = running.store;
      expect(store.directoryOf(instance.id).existsSync(), isTrue);
      expect(instance.name, 'macos');
      expect(instance.wsUri, isNull);
      expect(instance.pid, pid);
      expect(instance.token, hasLength(32));
      expect(instance.projectRoot, store.projectRoot.path);
      expect(instance.startedAt, DateTime.utc(2026, 1, 2, 3, 4, 5));
      expect((await control(instance, 'status'))['state'], 'starting');

      process.emit('Launching lib/main.dart on macOS in debug mode...');
      process.event('app.progress', {
        'appId': 'a1b2',
        'message': 'Building macOS application...',
      });
      process.event('app.progress', {'appId': 'a1b2', 'finished': true});
      start();
      process.event('app.log', {'appId': 'a1b2', 'log': 'flutter: ready'});
      process.event('daemon.logMessage', {'level': 'error', 'message': 'Oops'});
      process.event('daemon.logMessage', {
        'level': 'trace',
        'message': 'Noise',
      });
      await settle();
      process.err.add(utf8.encode('a warning on stderr\n'));
      await settle();

      expect(store.read(instance.id)!.wsUri, 'ws://127.0.0.1:5000/x=/ws');
      final log = store.logFileOf(instance.id).readAsLinesSync();
      expect(log, [
        'Launching lib/main.dart on macOS in debug mode...',
        'Building macOS application...',
        'The app started.',
        'flutter: ready',
        'Oops',
        'a warning on stderr',
      ]);
      expect(const LineSplitter().convert(out.toString()), log);

      final status = await control(instance, 'status');
      expect(status['ok'], isTrue);
      expect(status['state'], 'running');
      expect(status['id'], instance.id);
      expect(status['wsUri'], 'ws://127.0.0.1:5000/x=/ws');
      expect(status['appId'], 'a1b2');
      expect(status['projectRoot'], store.projectRoot.path);
      expect(status.containsKey('token'), isFalse);

      final live = await liveInstances(store);
      expect(live.single.instance.id, instance.id);
      expect(live.single.state, 'running');

      // The app obeys app.stop.
      process.onWrite = (line) {
        final request = (jsonDecode(line) as List).single as Map;
        if (request['method'] == 'app.stop') process.finish(0);
      };
      final stopped = await control(instance, 'stop');
      expect(stopped['ok'], isTrue);
      expect(await done, 0);
      expect(jsonDecode(process.written.single), [
        {
          'id': 1,
          'method': 'app.stop',
          'params': {'appId': 'a1b2'},
        },
      ]);
      expect(process.kills, isEmpty);
      expect(store.directoryOf(instance.id).existsSync(), isFalse);
      expect(store.list(), isEmpty);
    });

    test('reload and restart send app.restart and report the result', () async {
      final running = session(['--instance', 'game']);
      final done = running.run();
      final instance = await running.ready;
      expect(instance.name, 'game');

      final early = await control(instance, 'reload');
      expect(early['ok'], isFalse);
      expect((early['error'] as Map)['code'], 'not_ready');

      start();
      await settle();
      // An explicit name is kept when the device reports in.
      expect(running.store.read(instance.id)!.name, 'game');
      expect(running.store.read(instance.id)!.device, 'macos');

      var fail = false;
      process.onWrite = (line) {
        final request = (jsonDecode(line) as List).single as Map;
        if (request['method'] != 'app.restart') return;
        process.emit(
          jsonEncode([
            {
              'id': request['id'],
              'result': fail
                  ? {'code': 1, 'message': 'lib/main.dart:3: Error: nope'}
                  : {'code': 0, 'message': 'ok'},
            },
          ]),
        );
      };

      final reloaded = await control(instance, 'reload');
      expect(reloaded['ok'], isTrue);
      expect(reloaded['elapsedMs'], isA<int>());
      final restarted = await control(instance, 'restart');
      expect(restarted['ok'], isTrue);
      expect(
        [for (final line in process.written) (jsonDecode(line) as List).single],
        [
          {
            'id': 1,
            'method': 'app.restart',
            'params': {
              'appId': 'a1b2',
              'fullRestart': false,
              'pause': false,
              'reason': 'manual',
            },
          },
          {
            'id': 2,
            'method': 'app.restart',
            'params': {
              'appId': 'a1b2',
              'fullRestart': true,
              'pause': false,
              'reason': 'manual',
            },
          },
        ],
      );

      fail = true;
      final failed = await control(instance, 'reload');
      expect(failed['ok'], isFalse);
      expect((failed['error'] as Map)['code'], 'reload_failed');
      expect((failed['error'] as Map)['message'], contains('nope'));
      expect((await control(instance, 'status'))['state'], 'running');

      final forbidden = await control(instance, 'restart', token: 'wrong');
      expect((forbidden['error'] as Map)['code'], 'forbidden');
      final unknown = await control(instance, 'dance');
      expect((unknown['error'] as Map)['code'], 'bad_argument');
      expect(process.written, hasLength(3));

      process.finish(0);
      expect(await done, 0);
    });

    test('the device names an instance started without -d', () async {
      final running = session([]);
      final done = running.run();
      final instance = await running.ready;
      expect(instance.name, 'app');
      start();
      await settle();
      final read = running.store.read(instance.id)!;
      expect(read.name, 'macos');
      expect(read.device, 'macos');
      process.finish(0);
      await done;
    });

    test('a signal stops the app, and a deaf app is killed', () async {
      final running = session([
        '-d',
        'macos',
      ], killAfter: const Duration(milliseconds: 60));
      final done = running.run();
      final instance = await running.ready;
      start();
      await settle();

      signals.add(null);
      expect(await done, 0);
      expect(
        ((jsonDecode(process.written.single) as List).single as Map)['method'],
        'app.stop',
      );
      expect(process.kills, [ProcessSignal.sigterm]);
      expect(running.store.directoryOf(instance.id).existsSync(), isFalse);
    });

    test(
      'a failed run reports its exit code and leaves a stale record',
      () async {
        final running = session(['-d', 'nope']);
        final done = running.run();
        final instance = await running.ready;
        process.emit(
          'No supported devices found with name or id matching nope.',
        );
        await settle();
        process.finish(1);
        expect(await done, 1);

        final store = running.store;
        // The log survives for whoever asks why, until discovery sweeps it.
        expect(
          store.logFileOf(instance.id).readAsStringSync(),
          contains('No supported devices'),
        );
        expect(await liveInstances(store), isEmpty);
        expect(store.directoryOf(instance.id).existsSync(), isFalse);
      },
    );

    test('a missing flutter is a clear error', () async {
      final running = DevRunSession(
        options: parseRunArguments([]),
        workingDirectory: root,
        out: out,
        startProcess: (executable, arguments, {required workingDirectory}) =>
            throw const ProcessException('flutter', [], 'not found', 2),
      );
      await expectLater(
        running.run(),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.exitCode, 'exitCode', 69)
              .having((e) => e.hint, 'hint', contains('PATH')),
        ),
      );
      expect(running.store.list(), isEmpty);
    });
  });
}
