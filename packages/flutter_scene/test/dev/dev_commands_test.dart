import 'dart:convert';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  final registered = <String>[];
  void register(SceneDevCommand command) {
    SceneDevCommands.register(command);
    registered.add(command.name);
  }

  tearDown(() {
    registered
      ..forEach(SceneDevCommands.unregister)
      ..clear();
  });

  test('a registered command is listed with its arguments', () async {
    register(
      SceneDevCommand(
        'game.goto',
        summary: 'Jumps to a named moment.',
        arguments: const [
          SceneDevArgument(
            'moment',
            SceneDevArgumentType.string,
            required: true,
            summary: 'One of intro or boss.',
          ),
          SceneDevArgument('fade', SceneDevArgumentType.number),
        ],
        handler: (args) => null,
      ),
    );
    final commands = (await dev.call('commands'))['commands']! as List;
    expect(commands, [
      {
        'name': 'game.goto',
        'summary': 'Jumps to a named moment.',
        'args': [
          {
            'name': 'moment',
            'type': 'string',
            'required': true,
            'summary': 'One of intro or boss.',
          },
          {'name': 'fade', 'type': 'number', 'required': false, 'summary': ''},
        ],
      },
    ]);
    expect(SceneDevCommands.unregister('game.goto'), isTrue);
    expect(SceneDevCommands.unregister('game.goto'), isFalse);
    expect((await dev.call('commands'))['commands'], isEmpty);
  });

  test(
    'call runs the handler with its arguments and returns its result',
    () async {
      Map<String, Object?>? seen;
      register(
        SceneDevCommand(
          'game.grant',
          arguments: const [
            SceneDevArgument(
              'item',
              SceneDevArgumentType.string,
              required: true,
            ),
            SceneDevArgument('count', SceneDevArgumentType.integer),
          ],
          handler: (args) async {
            seen = args;
            return {'granted': args['item'], 'total': 5};
          },
        ),
      );
      final result = await dev.call('call', {
        'name': 'game.grant',
        'args': {'item': 'key', 'count': 2},
      });
      expect(seen, {'item': 'key', 'count': 2});
      expect(result, {
        'result': {'granted': 'key', 'total': 5},
      });

      // The same call as a generic VM service client makes it.
      final response = await dev.handleExtension('call', {
        'args': jsonEncode({
          'name': 'game.grant',
          'args': {'item': 'map'},
        }),
      });
      expect(jsonDecode(response.result!), {
        'type': 'Success',
        'result': {'granted': 'map', 'total': 5},
      });
    },
  );

  test('call checks arguments against the declaration', () async {
    register(
      SceneDevCommand(
        'game.grant',
        arguments: const [
          SceneDevArgument('item', SceneDevArgumentType.string, required: true),
          SceneDevArgument('count', SceneDevArgumentType.integer),
          SceneDevArgument('rare', SceneDevArgumentType.boolean),
        ],
        handler: (args) => fail('The handler must not run.'),
      ),
    );
    for (final args in [
      <String, Object?>{},
      {'item': 3},
      {'item': 'key', 'count': 1.5},
      {'item': 'key', 'rare': 'yes'},
      {'item': 'key', 'colour': 'red'},
    ]) {
      await expectLater(
        dev.call('call', {'name': 'game.grant', 'args': args}),
        throwsDev(SceneDevException.invalidArgument),
        reason: '$args',
      );
    }
    await expectLater(
      dev.call('call', {'name': 'game.grant', 'args': 'key'}),
      throwsDev(SceneDevException.invalidArgument),
    );
  });

  test('an unknown command names the ones there are', () async {
    await expectLater(
      dev.call('call', {'name': 'game.nope'}),
      throwsA(
        isA<SceneDevException>()
            .having((e) => e.code, 'code', SceneDevException.notFound)
            .having((e) => e.hint, 'hint', contains('SceneDevCommands')),
      ),
    );
    register(SceneDevCommand('game.one', handler: (_) => 1));
    await expectLater(
      dev.call('call', {'name': 'game.nope'}),
      throwsA(
        isA<SceneDevException>().having(
          (e) => e.hint,
          'hint',
          contains('game.one'),
        ),
      ),
    );
  });

  test(
    'a handler failure is an error, typed when the handler says so',
    () async {
      register(
        SceneDevCommand(
          'game.typed',
          handler: (_) {
            throw const SceneDevException(
              SceneDevException.notReady,
              'The level is still loading.',
            );
          },
        ),
      );
      register(
        SceneDevCommand(
          'game.broken',
          handler: (_) => throw StateError('boom'),
        ),
      );
      await expectLater(
        dev.call('call', {'name': 'game.typed'}),
        throwsDev(SceneDevException.notReady),
      );
      await expectLater(
        dev.call('call', {'name': 'game.broken'}),
        throwsA(
          isA<SceneDevException>()
              .having((e) => e.code, 'code', SceneDevException.failed)
              .having((e) => e.message, 'message', contains('boom')),
        ),
      );
      final response = await dev.handleExtension('call', {
        'args': '{"name": "game.broken"}',
      });
      expect(response.result, isNull);
      expect((jsonDecode(response.errorDetail!) as Map)['code'], 'failed');
    },
  );

  test('a result JSON cannot hold is an error, not a crash', () async {
    register(SceneDevCommand('game.object', handler: (_) => Scene));
    final response = await dev.handleExtension('call', {
      'args': '{"name": "game.object"}',
    });
    expect(response.result, isNull);
    expect((jsonDecode(response.errorDetail!) as Map)['code'], 'failed');
  });

  test('a name that collides with a built-in method is rejected', () {
    for (final name in ['tree', 'snapshot', 'call', 'hello']) {
      expect(
        () => SceneDevCommands.register(
          SceneDevCommand(name, handler: (_) => null),
        ),
        throwsArgumentError,
        reason: name,
      );
    }
  });

  test('a malformed name is rejected', () {
    for (final name in ['', 'Game.goto', 'game goto', '.goto', 'game.', '9x']) {
      expect(
        () => SceneDevCommands.register(
          SceneDevCommand(name, handler: (_) => null),
        ),
        throwsArgumentError,
        reason: name,
      );
    }
    register(SceneDevCommand('game.go_to.v2', handler: (_) => null));
  });

  test('registering a name again replaces the command', () async {
    register(SceneDevCommand('game.value', handler: (_) => 1));
    register(SceneDevCommand('game.value', handler: (_) => 2));
    expect(await dev.call('call', {'name': 'game.value'}), {'result': 2});
    expect((await dev.call('commands'))['commands'], hasLength(1));
  });
}
