@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/dev_client/daemon_protocol.dart';

void main() {
  // The shapes `flutter run --machine` prints, one JSON array per line.
  const start =
      '[{"event":"app.start","params":{"appId":"a1b2","deviceId":"macos",'
      '"directory":"/work/app","supportsRestart":true,"launchMode":"run",'
      '"mode":"debug"}}]';
  const debugPort =
      '[{"event":"app.debugPort","params":{"appId":"a1b2","port":51234,'
      '"wsUri":"ws://127.0.0.1:51234/abc=/ws",'
      '"baseUri":"file:///work/app/"}}]';
  const started = '[{"event":"app.started","params":{"appId":"a1b2"}}]';
  const log =
      '[{"event":"app.log","params":{"appId":"a1b2","log":"flutter: hi"}}]';
  const progress =
      '[{"event":"app.progress","params":{"appId":"a1b2","id":"0",'
      '"progressId":null,"message":"Building macOS application..."}}]';
  const stop = '[{"event":"app.stop","params":{"appId":"a1b2"}}]';
  const daemonLog =
      '[{"event":"daemon.logMessage","params":{"level":"error",'
      '"message":"Oops"}}]';
  const response = '[{"id":3,"result":{"code":0,"message":"ok"}}]';

  test('decodes each event the wrapper reads', () {
    final events = [
      for (final line in [
        start,
        debugPort,
        started,
        log,
        progress,
        stop,
        daemonLog,
      ])
        parseDaemonLine(line) as DaemonEvent,
    ];
    expect(events.map((e) => e.name), [
      'app.start',
      'app.debugPort',
      'app.started',
      'app.log',
      'app.progress',
      'app.stop',
      'daemon.logMessage',
    ]);
    expect(events[0].params['appId'], 'a1b2');
    expect(events[0].params['deviceId'], 'macos');
    expect(events[1].params['wsUri'], 'ws://127.0.0.1:51234/abc=/ws');
    expect(events[3].params['log'], 'flutter: hi');
    expect(events[4].params['message'], 'Building macOS application...');
    expect(events[6].params['level'], 'error');
  });

  test('decodes a response to a request', () {
    final message = parseDaemonLine(response) as DaemonResponse;
    expect(message.id, 3);
    expect(message.result, {'code': 0, 'message': 'ok'});
    expect(message.error, isNull);

    final failed =
        parseDaemonLine('[{"id":4,"error":"no app"}]') as DaemonResponse;
    expect(failed.error, 'no app');
  });

  test('treats anything that is not a daemon message as log text', () {
    for (final line in [
      'Launching lib/main.dart on macOS in debug mode...',
      '',
      '[{"event":"app.log","params":{', // Cut off JSON.
      '[1, 2]',
      '[{"note":"no event or id"}]',
      '{"event":"app.log"}',
    ]) {
      final message = parseDaemonLine(line);
      expect(message, isA<DaemonText>(), reason: line);
      expect((message as DaemonText).line, line);
    }
  });

  test('an event with no params has empty params', () {
    final message = parseDaemonLine('[{"event":"daemon.connected"}]');
    expect((message as DaemonEvent).params, isEmpty);
  });

  test('joins a line split across chunks', () async {
    final controller = StreamController<List<int>>();
    final messages = decodeDaemonOutput(controller.stream).toList();
    final bytes = utf8.encode('$start\nplain text\n$debugPort\n');
    // Cut in the middle of the first line and of the last.
    controller
      ..add(bytes.sublist(0, 25))
      ..add(bytes.sublist(25, bytes.length - 40))
      ..add(bytes.sublist(bytes.length - 40));
    await controller.close();
    final decoded = await messages;
    expect(decoded, hasLength(3));
    expect((decoded[0] as DaemonEvent).name, 'app.start');
    expect((decoded[1] as DaemonText).line, 'plain text');
    expect(
      (decoded[2] as DaemonEvent).params['wsUri'],
      'ws://127.0.0.1:51234/abc=/ws',
    );
  });

  test('joins a multi-byte character split across chunks', () async {
    const line =
        '[{"event":"app.log","params":{"appId":"a1b2","log":"caf\u00e9 \u{1F600} ok"}}]';
    final bytes = utf8.encode('$line\n');
    final accent = bytes.indexOf(0xc3);
    final emoji = bytes.indexOf(0xf0);
    expect(accent, greaterThan(0));
    expect(emoji, greaterThan(accent));
    final controller = StreamController<List<int>>();
    final messages = decodeDaemonOutput(controller.stream).toList();
    // One cut inside the two byte character, one inside the four byte one.
    controller
      ..add(bytes.sublist(0, accent + 1))
      ..add(bytes.sublist(accent + 1, emoji + 2))
      ..add(bytes.sublist(emoji + 2));
    await controller.close();
    final decoded = await messages;
    expect(decoded, hasLength(1));
    expect(
      (decoded.single as DaemonEvent).params['log'],
      'caf\u00e9 \u{1F600} ok',
    );
  });

  test('encodes a request as one bracketed line', () {
    final line = encodeDaemonRequest(7, 'app.restart', {
      'appId': 'a1b2',
      'fullRestart': false,
    });
    expect(line, startsWith('[{'));
    expect(line, isNot(contains('\n')));
    expect(jsonDecode(line), [
      {
        'id': 7,
        'method': 'app.restart',
        'params': {'appId': 'a1b2', 'fullRestart': false},
      },
    ]);
  });
}
