@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene3d/src/dev_client/control_channel.dart';
import 'package:scene3d/src/dev_client/dev_client.dart';
import 'package:scene3d/src/dev_client/errors.dart';
import 'package:scene3d/src/dev_client/image_tools.dart';
import 'package:scene3d/src/dev_client/instances.dart';

import 'fakes.dart';

void main() {
  group('exit codes', () {
    test('the sysexits values', () {
      expect(DevExit.ok, 0);
      expect(DevExit.checkFailed, 1);
      expect(DevExit.usage, 64);
      expect(DevExit.badData, 65);
      expect(DevExit.unavailable, 69);
      expect(DevExit.internal, 70);
      expect(DevExit.timeout, 75);
    });

    test('one table maps client and app error codes', () {
      const expected = {
        // Client side.
        'usage': 64,
        'bad_argument': 65,
        'bad_data': 65,
        'size_mismatch': 65,
        'reload_failed': 65,
        'no_app': 69,
        'no_instance': 69,
        'service_unavailable': 69,
        'connection_failed': 69,
        'connection_closed': 69,
        'unknown_method': 69,
        'forbidden': 69,
        'run_failed': 69,
        'internal': 70,
        // What the app reports.
        'invalid_argument': 65,
        'not_found': 65,
        'ambiguous': 65,
        'unsupported': 69,
        'no_host': 69,
        'not_ready': 69,
        'failed': 70,
        'timeout': 75,
      };
      expect(devExitCodes, expected);
      for (final entry in expected.entries) {
        expect(exitCodeForError(entry.key), entry.value, reason: entry.key);
        expect(DevToolException(entry.key, 'm').exitCode, entry.value);
      }
    });

    test('an unknown code is an internal error', () {
      expect(exitCodeForError('something_new'), 70);
    });
  });

  group('arguments sent to the app', () {
    // Each row is a command line, the method it calls and its exact args.
    final cases = <(List<String>, String, Map<String, Object?>)>[
      (['info'], 'hello', {}),
      (['scenes'], 'scenes', {}),
      (['tree'], 'tree', {}),
      (
        [
          'tree',
          '--root',
          '/World/Player',
          '--depth',
          '2',
          '--filter',
          'light',
        ],
        'tree',
        {'root': '/World/Player', 'depth': 2, 'filter': 'light'},
      ),
      (
        ['tree', '--no-hidden', '--limit', '50'],
        'tree',
        {'hidden': false, 'limit': 50},
      ),
      (['--scene', '1', 'tree'], 'tree', {'scene': 1}),
      (['tree', '--scene', '#2'], 'tree', {'scene': '#2'}),
      (['inspect', '#12'], 'inspect', {'node': '#12'}),
      (['inspect', '@0/3/1'], 'inspect', {'node': '@0/3/1'}),
      (['stats'], 'stats', {}),
      (['--scene', '0', 'stats'], 'stats', {'scene': 0}),
      (['animation'], 'animation', {}),
      (['animation', '#12'], 'animation', {'node': '#12'}),
      (['quality'], 'quality', {}),
      (['--scene', '1', 'quality'], 'quality', {'scene': 1}),
      (['quality', '--tier', 'low'], 'quality', {'tier': 'low'}),
      (['quality', '--adaptive'], 'quality', {'adaptive': true}),
      (['quality', '--no-adaptive'], 'quality', {'adaptive': false}),
      (
        [
          'quality',
          '--tier',
          'auto',
          '--max-pixel-ratio',
          '1.5',
          '--target',
          '30',
          '--load',
          '25',
        ],
        'quality',
        {
          'tier': 'auto',
          'maxPixelRatio': 1.5,
          'targetFrameRate': 30.0,
          'load': 25.0,
        },
      ),
      (['quality', '--max-pixel-ratio', '0'], 'quality', {'maxPixelRatio': 0}),
      (['memory'], 'memory', {}),
      // memory takes no scene, and the app rejects arguments it lacks.
      (['--scene', '0', 'memory'], 'memory', {}),
      (['audit'], 'audit', {}),
      (
        ['audit', 'coplanar_overlaps', 'depth_conflicts', '--view', '1'],
        'audit',
        {
          'kinds': ['coplanar_overlaps', 'depth_conflicts'],
          'view': 1,
        },
      ),
      (['debug-view'], 'debug_view', {}),
      (['debug-view', 'normals'], 'debug_view', {'id': 'normals'}),
      (['pause'], 'time', {'paused': true}),
      (['resume'], 'time', {'paused': false}),
      (['step'], 'time', {'step': 1}),
      (
        ['step', '--frames', '5', '--delta', '0.1'],
        'time',
        {'step': 5, 'delta': 0.1},
      ),
      (['timescale', '0.25'], 'time', {'scale': 0.25}),
      (
        ['set', '#3', 'visible', 'false'],
        'set',
        {'node': '#3', 'property': 'visible', 'value': false},
      ),
      (
        ['set', '#3', 'name', 'Player'],
        'set',
        {'node': '#3', 'property': 'name', 'value': 'Player'},
      ),
      (
        ['set', '#3', 'position', '[1, -2, 3.5]'],
        'set',
        {
          'node': '#3',
          'property': 'position',
          'value': [1, -2, 3.5],
        },
      ),
      (
        ['set', '#3', 'layers', '-5'],
        'set',
        {'node': '#3', 'property': 'layers', 'value': -5},
      ),
      (
        ['set', '#3', '--component', 'PointLightComponent', 'intensity', '5'],
        'set',
        {
          'node': '#3',
          'component': 'PointLightComponent',
          'property': 'intensity',
          'value': 5,
        },
      ),
      (
        ['set', '/A/B', 'enabled', 'true', '--component', '1'],
        'set',
        {'node': '/A/B', 'component': 1, 'property': 'enabled', 'value': true},
      ),
      (['tap', '10,20'], 'pointer', {'action': 'tap', 'x': 10, 'y': 20}),
      (
        [
          'tap',
          '10.5,20',
          '--view',
          '1',
          '--count',
          '2',
          '--button',
          'secondary',
        ],
        'pointer',
        {
          'action': 'tap',
          'x': 10.5,
          'y': 20,
          'view': 1,
          'count': 2,
          'button': 'secondary',
        },
      ),
      (['tap', '--node', '#4'], 'pointer', {'action': 'tap', 'node': '#4'}),
      (
        ['tap', '4,5', '--global'],
        'pointer',
        {'action': 'tap', 'x': 4, 'y': 5, 'global': true},
      ),
      (
        ['drag', '1,2', '30,40', '--duration', '0.5'],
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
        ['scroll', '5,6', '--by', '0,120'],
        'pointer',
        {'action': 'scroll', 'x': 5, 'y': 6, 'dx': 0, 'dy': 120},
      ),
      (['key', 'space'], 'key', {'chord': 'space'}),
      (
        ['key', 'ctrl+shift+z', '--action', 'press'],
        'key',
        {'chord': 'ctrl+shift+z', 'action': 'press'},
      ),
      (['pick', '3,4'], 'pick', {'x': 3, 'y': 4}),
      (['pick', '3,4', '--view', '2'], 'pick', {'x': 3, 'y': 4, 'view': 2}),
      (
        ['wait', 'node', '/World/Boss'],
        'wait',
        {'kind': 'node', 'node': '/World/Boss', 'timeoutMs': 10000},
      ),
      (
        ['wait', 'gone', '#9'],
        'wait',
        {'kind': 'gone', 'node': '#9', 'timeoutMs': 10000},
      ),
      (
        ['wait', 'property', '#3', 'position.y', '>', '2.5'],
        'wait',
        {
          'kind': 'property',
          'node': '#3',
          'path': 'position.y',
          'op': '>',
          'value': 2.5,
          'timeoutMs': 10000,
        },
      ),
      (
        ['wait', 'property', '#3', 'name', '==', 'Boss'],
        'wait',
        {
          'kind': 'property',
          'node': '#3',
          'path': 'name',
          'op': '==',
          'value': 'Boss',
          'timeoutMs': 10000,
        },
      ),
      (
        ['wait', 'frames', '5', '--timeout', '2'],
        'wait',
        {'kind': 'frames', 'frames': 5, 'timeoutMs': 2000},
      ),
      (['commands'], 'commands', {}),
      (['call', 'game.reset'], 'call', {'name': 'game.reset'}),
      (
        [
          'call',
          'game.goto',
          '--arg',
          'moment=boss',
          '--arg',
          'count=3',
          '--arg',
          'at=[1,2]',
          '--arg',
          'note=a=b, c',
        ],
        'call',
        {
          'name': 'game.goto',
          'args': {
            'moment': 'boss',
            'count': 3,
            'at': [1, 2],
            'note': 'a=b, c',
          },
        },
      ),
      (['call-method', 'future_method'], 'future_method', {}),
      (
        ['call-method', 'future_method', '--args', '{"a": 1, "b": [true]}'],
        'future_method',
        {
          'a': 1,
          'b': [true],
        },
      ),
    ];

    for (final (arguments, method, args) in cases) {
      test(arguments.join(' '), () async {
        final harness = Harness();
        final code = await harness.run(arguments);
        expect(code, 0, reason: '${harness.err}');
        expect(harness.link.calls, hasLength(1));
        expect(harness.link.last.method, method);
        expect(harness.link.last.args, args);
        // What goes over the wire is the same JSON.
        expect(jsonDecode(jsonEncode(harness.link.last.args)), args);
        expect(harness.connected, ['ws://fake']);
        expect(harness.link.closed, 1);
      });
    }
  });

  group('negative coordinates', () {
    final cases = <(List<String>, Map<String, Object?>)>[
      (['tap', '-5,10'], {'action': 'tap', 'x': -5, 'y': 10}),
      (['tap', '-5,-10.5'], {'action': 'tap', 'x': -5, 'y': -10.5}),
      (['tap', '-.5,3'], {'action': 'tap', 'x': -0.5, 'y': 3}),
      (
        ['drag', '-1,-2', '-3,-4'],
        {'action': 'drag', 'x': -1, 'y': -2, 'toX': -3, 'toY': -4},
      ),
      (
        ['scroll', '5,5', '--by', '-3,-120'],
        {'action': 'scroll', 'x': 5, 'y': 5, 'dx': -3, 'dy': -120},
      ),
      (
        ['scroll', '-5,-5', '--by=-3,-120', '--view', '1'],
        {'action': 'scroll', 'x': -5, 'y': -5, 'dx': -3, 'dy': -120, 'view': 1},
      ),
    ];
    for (final (arguments, args) in cases) {
      test(arguments.join(' '), () async {
        final harness = Harness();
        expect(await harness.run(arguments), 0, reason: '${harness.err}');
        expect(harness.link.last.method, 'pointer');
        expect(harness.link.last.args, args);
      });
    }

    test('pick -3,-4', () async {
      final harness = Harness();
      expect(await harness.run(['pick', '-3,-4']), 0);
      expect(harness.link.last.args, {'x': -3, 'y': -4});
    });

    test('timescale rejects nothing itself, the app judges -1', () async {
      final harness = Harness();
      expect(await harness.run(['timescale', '-1']), 0);
      expect(harness.link.last.args, {'scale': -1});
    });
  });

  group('timeouts', () {
    test('default to 30 s, and --timeout overrides', () async {
      final harness = Harness();
      await harness.run(['scenes']);
      expect(harness.link.last.timeout, const Duration(seconds: 30));
      await harness.run(['--timeout', '2.5', 'scenes']);
      expect(harness.link.last.timeout, const Duration(milliseconds: 2500));
    });

    test('a wait gives the app time to report its own expiry', () async {
      final harness = Harness();
      await harness.run(['wait', 'frames', '3']);
      expect(harness.link.last.timeout, const Duration(seconds: 15));
      await harness.run(['wait', 'frames', '3', '--timeout', '2']);
      expect(harness.link.last.timeout, const Duration(seconds: 7));
    });

    test('a rate with too few frames says so', () async {
      final harness = Harness();
      harness.link.results['quality'] = <String, Object?>{
        'renderSize': null,
        'maxPixelRatio': null,
        'frameRateCap': null,
        'framesPerSecond': null,
      };
      harness.link.results['stats'] = <String, Object?>{
        'framesPerSecond': null,
        'history': {'medianPeriodMicros': null, 'p95PeriodMicros': null},
      };
      expect(await harness.run(['quality']), 0);
      expect(await harness.run(['stats']), 0);
      final text = harness.out.toString();
      expect(text, contains('framesPerSecond: not enough frames yet'));
      expect(text, contains('p95PeriodMicros: not enough frames yet'));
      expect(text, isNot(contains('null')));
    });

    test('a bad --timeout is a usage error', () async {
      final harness = Harness();
      expect(await harness.run(['--timeout', 'soon', 'scenes']), 64);
      expect(harness.link.calls, isEmpty);
    });
  });

  group('usage errors', () {
    final cases = <List<String>>[
      ['inspect'],
      ['inspect', '#1', '#2'],
      ['tap'],
      ['tap', '1,2', '--node', '#3'],
      ['tap', '1'],
      ['tap', 'a,b'],
      ['drag', '1,2'],
      ['scroll', '1,2'],
      ['set', '#3', 'visible'],
      ['timescale'],
      ['timescale', 'fast'],
      ['step', '--frames', 'many'],
      ['wait', 'frames', 'x'],
      ['wait', 'property', '#3', 'position.y', '>'],
      ['call', 'x', '--arg', 'novalue'],
      ['call-method', 'm', '--args', '[1]'],
      ['call-method', 'm', '--args', '{oops'],
      ['key', 'a', '--action', 'smash'],
      ['tree', '--depth', 'deep'],
      ['nonsense'],
      ['tree', '--nonsense'],
      ['logs', '--follow', '--json'],
    ];
    for (final arguments in cases) {
      test(arguments.join(' '), () async {
        final harness = Harness();
        expect(await harness.run(arguments), 64);
        expect(harness.link.calls, isEmpty);
        if (arguments.contains('--json')) return;
        expect(harness.out.toString(), isEmpty);
        expect(harness.err.toString(), contains('Error (usage)'));
      });
    }

    test('print one error document under --json', () async {
      final harness = Harness();
      expect(await harness.run(['--json', 'inspect']), 64);
      final error = (harness.json! as Map)['error'] as Map;
      expect(error['code'], 'usage');
      expect(error['message'], contains('Missing a node'));
      expect(harness.err.toString(), isEmpty);
    });
  });

  group('output', () {
    test('--json success is the result object alone', () async {
      final harness = Harness();
      harness.link.results['scenes'] = <String, Object?>{
        'scenes': [
          {'index': 0, 'id': 1, 'nodes': 12},
        ],
        'host': true,
      };
      expect(await harness.run(['--json', 'scenes']), 0);
      expect(harness.json, {
        'scenes': [
          {'index': 0, 'id': 1, 'nodes': 12},
        ],
        'host': true,
      });
      expect(harness.err.toString(), isEmpty);
    });

    test('--json may follow the command', () async {
      final harness = Harness();
      harness.link.results['memory'] = <String, Object?>{'totalBytes': 5};
      expect(await harness.run(['memory', '--json']), 0);
      expect(harness.json, {'totalBytes': 5});
    });

    test('--json failure is an error object and a nonzero exit', () async {
      final harness = Harness();
      harness.link.results['inspect'] = DevToolException(
        'ambiguous',
        'Selector "/A" matches 2 nodes.',
        hint: 'Use an id.',
        details: {
          'candidates': ['#3', '#4'],
        },
      );
      expect(await harness.run(['--json', 'inspect', '/A']), 65);
      expect(harness.json, {
        'error': {
          'candidates': ['#3', '#4'],
          'code': 'ambiguous',
          'message': 'Selector "/A" matches 2 nodes.',
          'hint': 'Use an id.',
        },
      });
      expect((harness.json! as Map).keys, ['error']);
      expect(harness.err.toString(), isEmpty);
    });

    test('a failure with no hint still has the key', () async {
      final harness = Harness();
      harness.link.results['stats'] = DevToolException('failed', 'It threw.');
      expect(await harness.run(['--json', 'stats']), 70);
      expect(harness.json, {
        'error': {'code': 'failed', 'message': 'It threw.', 'hint': null},
      });
    });

    test('each error code exits with its mapped value', () async {
      for (final (code, exit) in [
        ('not_found', 65),
        ('no_host', 69),
        ('failed', 70),
        ('timeout', 75),
      ]) {
        final harness = Harness();
        harness.link.results['stats'] = DevToolException(code, 'm');
        expect(await harness.run(['stats']), exit, reason: code);
        expect(await harness.run(['--json', 'stats']), exit, reason: code);
      }
    });

    test('text failures go to stderr with the hint', () async {
      final harness = Harness();
      harness.link.results['inspect'] = DevToolException(
        'not_found',
        'No node #99 in the scene.',
        hint: 'Ids come from tree.',
      );
      expect(await harness.run(['inspect', '#99']), 65);
      expect(harness.out.toString(), isEmpty);
      expect(
        harness.err.toString(),
        'Error (not_found): No node #99 in the scene.\nIds come from tree.\n',
      );
    });

    test('tree prints the text the app wrote', () async {
      final harness = Harness();
      harness.link.results['tree'] = <String, Object?>{
        'scene': 1,
        'root': {'id': 1, 'name': 'Root'},
        'nodes': 2,
        'truncated': false,
        'text': '#1 Root (1 child)\n  #2 Lamp [PointLightComponent]',
      };
      expect(await harness.run(['tree']), 0);
      expect(
        harness.out.toString(),
        '#1 Root (1 child)\n  #2 Lamp [PointLightComponent]\n',
      );
      harness.out.clear();
      expect(await harness.run(['tree', '--json']), 0);
      expect((harness.json! as Map)['nodes'], 2);
    });

    test('other results print as short indented text', () async {
      final harness = Harness();
      harness.link.results['inspect'] = <String, Object?>{
        'id': 3,
        'name': 'Lamp',
        'position': [0.0, 2.5, -1.0],
        'worldBounds': null,
        'shadows': {'casting': 'on', 'receives': true},
        'components': [
          {
            'type': 'PointLightComponent',
            'properties': {'intensity': 5.0},
          },
        ],
      };
      expect(await harness.run(['inspect', '#3']), 0);
      expect(
        harness.out.toString(),
        'id: 3\n'
        'name: Lamp\n'
        'position: [0.0, 2.5, -1.0]\n'
        'worldBounds: null\n'
        'shadows:\n'
        '  casting: on\n'
        '  receives: true\n'
        'components:\n'
        '  - type: PointLightComponent\n'
        '    properties:\n'
        '      intensity: 5.0\n',
      );
    });

    test('info lists the methods hello describes', () async {
      final harness = Harness();
      harness.link.results['hello'] = <String, Object?>{
        'protocol': 1,
        'engine': '0.25.0',
        'host': true,
        'methods': [
          {
            'name': 'inspect',
            'summary': 'One node in full.',
            'args': [
              {
                'name': 'node',
                'type': 'string',
                'required': true,
                'summary': 'A selector.',
              },
            ],
          },
        ],
      };
      expect(await harness.run(['info']), 0);
      expect(
        harness.out.toString(),
        'protocol: 1\n'
        'engine: 0.25.0\n'
        'host: true\n'
        'methods:\n'
        '  inspect  One node in full.\n'
        '    node (string, required)  A selector.\n',
      );
    });

    test('--help lists every command', () async {
      final harness = Harness();
      expect(await harness.runBare(['--help']), 0);
      final help = harness.out.toString();
      for (final command in [
        'run',
        'status',
        'stop',
        'reload',
        'restart',
        'logs',
        'info',
        'scenes',
        'tree',
        'inspect',
        'snapshot',
        'stats',
        'animation',
        'quality',
        'memory',
        'audit',
        'debug-view',
        'pause',
        'resume',
        'step',
        'timescale',
        'set',
        'tap',
        'drag',
        'scroll',
        'key',
        'pick',
        'wait',
        'commands',
        'call',
        'call-method',
        'diff',
        'mcp',
      ]) {
        expect(help, contains(RegExp('^  $command +\\S', multiLine: true)));
      }
      for (final option in ['--json', '--uri', '--instance', '--timeout']) {
        expect(help, contains(option));
      }
    });
  });

  group('snapshot', () {
    Map<String, Object?> result({
      List<Object?>? annotations,
      bool settled = true,
    }) => {
      'png': base64Encode(solidPng(80, 60)),
      'bytes': 123,
      'width': 80,
      'height': 60,
      'pixelRatio': 2.0,
      'target': 'view',
      'view': 0,
      'settled': settled,
      if (!settled) 'pending': ['deferred_resources', 'frame'],
      'annotations': ?annotations,
    };

    test('writes a new file under the snapshot directory', () async {
      final harness = Harness();
      harness.link.results['snapshot'] = result();
      expect(await harness.run(['--json', 'snapshot']), 0);
      expect(harness.link.last.args, isEmpty);
      final info = harness.json! as Map;
      expect(info.containsKey('png'), isFalse);
      expect(info['width'], 80);
      expect(info['settled'], isTrue);
      final path = info['path'] as String;
      final snapshots = InstanceStore(harness.directory).snapshotsDirectory;
      expect(path, startsWith(snapshots.path));
      expect(path, endsWith('.png'));
      expect(File(path).readAsBytesSync(), solidPng(80, 60));

      // The same clock reading still gets a file of its own.
      harness.out.clear();
      expect(await harness.run(['--json', 'snapshot']), 0);
      final second = (harness.json! as Map)['path'] as String;
      expect(second, isNot(path));
      expect(snapshots.listSync(), hasLength(2));
    });

    test('passes its options and writes to --out', () async {
      final harness = Harness();
      harness.link.results['snapshot'] = result();
      final out = '${harness.directory.path}/shots/a.png';
      expect(
        await harness.run([
          'snapshot',
          '--out',
          out,
          '--app',
          '--view',
          '1',
          '--max-size',
          '512',
          '--annotate',
          '--settle',
        ]),
        0,
      );
      expect(harness.link.last.args, {
        'target': 'app',
        'view': 1,
        'maxSize': 512,
        'annotate': true,
        'settle': true,
      });
      expect(File(out).existsSync(), isTrue);
      expect(harness.out.toString(), '$out\n80x60 at 2.0x, settled\n');
    });

    test('says which gates were open when it did not settle', () async {
      final harness = Harness();
      harness.link.results['snapshot'] = result(settled: false);
      final out = '${harness.directory.path}/b.png';
      expect(await harness.run(['snapshot', '--out', out]), 0);
      expect(
        harness.out.toString(),
        '$out\n'
        '80x60 at 2.0x, not settled (pending deferred_resources, frame)\n',
      );
    });

    test('--annotate draws the boxes the app reported', () async {
      final harness = Harness();
      harness.link.results['snapshot'] = result(
        annotations: [
          {
            'id': 12,
            'name': 'Lamp',
            'box': [20.0, 30.0, 60.0, 50.0],
          },
        ],
      );
      final out = '${harness.directory.path}/c.png';
      expect(await harness.run(['snapshot', '--annotate', '--out', out]), 0);
      final image = img.decodePng(File(out).readAsBytesSync())!;
      final color = annotationColor(0);
      final corner = image.getPixel(20, 30);
      expect([corner.r, corner.g, corner.b], [color.r, color.g, color.b]);
      final inside = image.getPixel(40, 40);
      expect([inside.r, inside.g, inside.b], [120, 120, 120]);
      expect(
        harness.out.toString(),
        contains('#12 Lamp [20.0, 30.0, 60.0, 50.0]'),
      );
    });

    test(
      'without --annotate the image is written as the app sent it',
      () async {
        final harness = Harness();
        harness.link.results['snapshot'] = result(
          annotations: [
            {
              'id': 12,
              'name': 'Lamp',
              'box': [20.0, 30.0, 60.0, 50.0],
            },
          ],
        );
        final out = '${harness.directory.path}/d.png';
        expect(await harness.run(['snapshot', '--out', out]), 0);
        expect(File(out).readAsBytesSync(), solidPng(80, 60));
      },
    );

    test('a snapshot that is not base64 is bad data', () async {
      final harness = Harness();
      harness.link.results['snapshot'] = <String, Object?>{'png': '!!'};
      expect(await harness.run(['--json', 'snapshot']), 65);
      expect(((harness.json! as Map)['error'] as Map)['code'], 'bad_data');
    });
  });

  group('diff', () {
    late Directory directory;
    late String a;
    late String same;
    late String patched;
    late String other;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('dev_diff_test');
      addTearDown(() => directory.deleteSync(recursive: true));
      a = '${directory.path}/a.png';
      same = '${directory.path}/same.png';
      patched = '${directory.path}/patched.png';
      other = '${directory.path}/other.png';
      File(a).writeAsBytesSync(solidPng(20, 10));
      File(same).writeAsBytesSync(solidPng(20, 10));
      final image = img.Image(width: 20, height: 10, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(120, 120, 120, 255));
      for (var y = 2; y < 6; y++) {
        for (var x = 4; x < 9; x++) {
          image.setPixelRgba(x, y, 200, 0, 0, 255);
        }
      }
      File(patched).writeAsBytesSync(img.encodePng(image));
      File(other).writeAsBytesSync(solidPng(10, 20));
    });

    test('equal images pass', () async {
      final harness = Harness();
      expect(await harness.runBare(['diff', a, same, '--json']), 0);
      expect(harness.json, {
        'changed': 0,
        'changedPixels': 0,
        'totalPixels': 200,
        'width': 20,
        'height': 10,
        'box': null,
        'threshold': 0,
        'pass': true,
        'out': null,
      });
      harness.out.clear();
      expect(await harness.runBare(['diff', a, same]), 0);
      expect(harness.out.toString(), 'The images match.\n');
    });

    test('different images exit 1 with the fraction and box', () async {
      final harness = Harness();
      final out = '${directory.path}/out/diff.png';
      expect(
        await harness.runBare(['--json', 'diff', a, patched, '--out', out]),
        1,
      );
      final result = harness.json! as Map;
      // A failed check is a result, not an error.
      expect(result.containsKey('error'), isFalse);
      expect(result['changed'], closeTo(0.1, 1e-9));
      expect(result['changedPixels'], 20);
      expect(result['box'], [4, 2, 9, 6]);
      expect(result['pass'], isFalse);
      expect(result['out'], out);
      expect(img.decodePng(File(out).readAsBytesSync())!.width, 20);

      harness.out.clear();
      expect(await harness.runBare(['diff', a, patched]), 1);
      expect(
        harness.out.toString(),
        '10.000% of pixels changed (20 of 200), inside [4, 2, 9, 6].\n'
        'Over the threshold of 0.0.\n',
      );
    });

    test('a threshold above the change passes', () async {
      final harness = Harness();
      expect(
        await harness.runBare(['diff', a, patched, '--threshold', '0.1']),
        0,
      );
      expect(
        await harness.runBare(['diff', a, patched, '--threshold', '0.09']),
        1,
      );
      expect(
        await harness.runBare(['diff', a, patched, '--threshold', '2']),
        64,
      );
    });

    test('images of different sizes are refused', () async {
      final harness = Harness();
      expect(await harness.runBare(['--json', 'diff', a, other]), 65);
      final error = (harness.json! as Map)['error'] as Map;
      expect(error['code'], 'size_mismatch');
      expect(error['message'], contains('20x10'));
      expect(error['message'], contains('10x20'));
    });

    test('a missing file is bad data', () async {
      final harness = Harness();
      expect(
        await harness.runBare([
          '--json',
          'diff',
          a,
          '${directory.path}/no.png',
        ]),
        65,
      );
      expect(((harness.json! as Map)['error'] as Map)['code'], 'bad_data');
    });
  });

  group('finding the app', () {
    DevInstance write(
      Harness harness,
      String id, {
      String name = 'macos',
      String? wsUri = 'ws://instance',
      DateTime? startedAt,
    }) {
      final store = InstanceStore(harness.directory);
      final instance = DevInstance(
        id: id,
        name: name,
        pid: 1,
        device: 'macos',
        wsUri: wsUri,
        controlPort: 1,
        token: 't',
        startedAt: startedAt ?? DateTime.utc(2026, 1, 1),
        projectRoot: store.projectRoot.path,
      );
      store.create(instance);
      store.logFileOf(id).writeAsStringSync('one\ntwo error\nthree\n');
      return instance;
    }

    ControlRequester answering(
      List<String> requests, {
      Set<String> dead = const {},
    }) => (instance, request, {timeout = Duration.zero}) async {
      requests.add('${instance.id}:$request');
      if (dead.contains(instance.id)) {
        throw const ControlUnreachable('refused');
      }
      return {
        'ok': true,
        'id': instance.id,
        'projectRoot': instance.projectRoot,
        'state': 'running',
        'wsUri': instance.wsUri,
        'elapsedMs': 42,
      };
    };

    test('no instance and no --uri says how to start one', () async {
      final harness = Harness();
      expect(await harness.runBare(['--json', 'tree']), 69);
      final error = (harness.json! as Map)['error'] as Map;
      expect(error['code'], 'no_app');
      expect(error['hint'], contains('dart run flutter_scene:dev run'));
      expect(error['hint'], contains('--uri'));
      expect(harness.connected, isEmpty);
    });

    test(
      'the newest live instance is used, and stale ones are removed',
      () async {
        final harness = Harness();
        write(harness, 'old', wsUri: 'ws://old');
        write(harness, 'crashed', startedAt: DateTime.utc(2026, 1, 3));
        write(
          harness,
          'new',
          wsUri: 'ws://new',
          startedAt: DateTime.utc(2026, 1, 2),
        );
        final requests = <String>[];
        harness.control = answering(requests, dead: {'crashed'});
        expect(await harness.runBare(['scenes']), 0);
        expect(harness.connected, ['ws://new']);
        expect(InstanceStore(harness.directory).list().map((i) => i.id), [
          'new',
          'old',
        ]);
      },
    );

    test('--instance picks by name and --uri wins over both', () async {
      final harness = Harness();
      write(harness, 'a', name: 'phone', wsUri: 'ws://phone');
      write(
        harness,
        'b',
        name: 'desk',
        wsUri: 'ws://desk',
        startedAt: DateTime.utc(2026, 1, 2),
      );
      harness.control = answering([]);
      expect(await harness.runBare(['--instance', 'phone', 'scenes']), 0);
      expect(
        await harness.runBare([
          '--uri',
          'ws://given',
          '--instance',
          'phone',
          'scenes',
        ]),
        0,
      );
      expect(harness.connected, ['ws://phone', 'ws://given']);
      harness.out.clear();
      expect(
        await harness.runBare(['--instance', 'tv', '--json', 'scenes']),
        69,
      );
      expect(((harness.json! as Map)['error'] as Map)['code'], 'no_instance');
    });

    test('an app still building has no service yet', () async {
      final harness = Harness();
      write(harness, 'a', wsUri: null);
      harness.control = answering([]);
      expect(await harness.runBare(['--json', 'tree']), 69);
      expect(
        ((harness.json! as Map)['error'] as Map)['code'],
        'service_unavailable',
      );
    });

    test('reload, restart and stop go to the wrapper', () async {
      final harness = Harness();
      write(harness, 'a');
      final requests = <String>[];
      harness.control = answering(requests);
      expect(await harness.runBare(['reload']), 0);
      expect(harness.out.toString(), 'Reloaded in 42 ms.\n');
      expect(requests, ['a:status', 'a:reload']);
      expect(harness.link.calls, isEmpty);

      requests.clear();
      harness.out.clear();
      expect(await harness.runBare(['--json', 'restart']), 0);
      expect(requests, ['a:status', 'a:restart', 'a:status']);
      final restarted = harness.json! as Map;
      expect(restarted['service'], isTrue);
      expect(restarted.containsKey('token'), isFalse);
      expect(restarted.containsKey('ok'), isFalse);
      expect(harness.link.last.method, 'hello');

      requests.clear();
      harness.out.clear();
      expect(await harness.runBare(['stop']), 0);
      expect(requests, ['a:status', 'a:stop']);
      expect(harness.out.toString(), 'Stopped.\n');
    });

    test('a wrapper failure keeps its code', () async {
      final harness = Harness();
      write(harness, 'a');
      harness.control = (instance, request, {timeout = Duration.zero}) async {
        if (request == 'status') {
          return {
            'ok': true,
            'id': instance.id,
            'projectRoot': instance.projectRoot,
            'state': 'running',
          };
        }
        return {
          'ok': false,
          'error': {
            'code': 'reload_failed',
            'message': 'Hot reload failed, a compile error',
            'hint': 'The log command shows the compiler output.',
          },
        };
      };
      expect(await harness.runBare(['--json', 'reload']), 65);
      expect(((harness.json! as Map)['error'] as Map)['code'], 'reload_failed');
    });

    test('lifecycle commands need a wrapper, which --uri lacks', () async {
      for (final command in ['reload', 'restart', 'stop', 'logs']) {
        final harness = Harness();
        expect(await harness.run(['--json', command]), 69, reason: command);
        expect(((harness.json! as Map)['error'] as Map)['code'], 'no_instance');
      }
    });

    test('status reports each instance and its service', () async {
      final harness = Harness();
      write(harness, 'a', wsUri: 'ws://a');
      write(
        harness,
        'b',
        name: 'building',
        wsUri: null,
        startedAt: DateTime.utc(2026, 1, 2),
      );
      harness.control = answering([]);
      harness.link.results['hello'] = <String, Object?>{
        'protocol': 1,
        'engine': '0.25.0',
        'host': false,
        'methods': [
          {'name': 'hello'},
          {'name': 'tree'},
        ],
      };
      expect(await harness.runBare(['--json', 'status']), 0);
      final instances = (harness.json! as Map)['instances'] as List;
      expect(instances.map((i) => (i as Map)['id']), ['b', 'a']);
      expect(
        (instances[0] as Map)['service'],
        containsPair('available', false),
      );
      expect((instances[1] as Map)['service'], {
        'available': true,
        'protocol': 1,
        'engine': '0.25.0',
        'host': false,
        'methods': 2,
        'compatible': true,
      });
      expect((instances[1] as Map)['state'], 'running');
      expect((instances[1] as Map).containsKey('token'), isFalse);

      harness.out.clear();
      expect(await harness.runBare(['status']), 0);
      expect(
        harness.out.toString(),
        contains(
          'service: protocol 1, engine 0.25.0, 2 methods, no view mounted',
        ),
      );
      expect(harness.out.toString(), contains('service: not answering'));
    });

    test('status with nothing running is not an error', () async {
      final harness = Harness();
      expect(await harness.runBare(['status']), 0);
      expect(harness.out.toString(), 'No running instances.\n');
      harness.out.clear();
      expect(await harness.runBare(['--json', 'status']), 0);
      expect(harness.json, {'instances': <Object?>[]});
    });

    test('status of a --uri app asks only its service', () async {
      final harness = Harness();
      harness.link.results['hello'] = DevToolException(
        'service_unavailable',
        'The app has no flutter_scene dev service.',
      );
      expect(await harness.run(['--json', 'status']), 0);
      expect(harness.json, {
        'uri': 'ws://fake',
        'instances': <Object?>[],
        'service': {
          'available': false,
          'code': 'service_unavailable',
          'message': 'The app has no flutter_scene dev service.',
        },
      });
    });

    test('logs prints the tail, filtered by --grep', () async {
      final harness = Harness();
      write(harness, 'a');
      harness.control = answering([]);
      expect(await harness.runBare(['logs']), 0);
      expect(harness.out.toString(), 'one\ntwo error\nthree\n');
      harness.out.clear();
      expect(await harness.runBare(['logs', '--lines', '2']), 0);
      expect(harness.out.toString(), 'two error\nthree\n');
      harness.out.clear();
      expect(
        await harness.runBare([
          '--json',
          'logs',
          '--grep',
          'err|thr',
          '--lines',
          '1',
        ]),
        0,
      );
      expect((harness.json! as Map)['lines'], ['three']);
      harness.out.clear();
      expect(await harness.runBare(['--json', 'logs', '--grep', '(']), 65);
    });

    test('wait log matches a line already logged', () async {
      final harness = Harness();
      write(harness, 'a');
      harness.control = answering([]);
      expect(await harness.runBare(['wait', 'log', r'two \w+']), 0);
      expect(harness.out.toString(), 'two error\n');
    });

    test('wait log --new waits for a line logged later', () async {
      final harness = Harness();
      write(harness, 'a');
      harness.control = answering([]);
      final log = InstanceStore(harness.directory).logFileOf('a');
      final done = harness.runBare(['--json', 'wait', 'log', 'error', '--new']);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      log.writeAsStringSync('late err', mode: FileMode.append);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      log.writeAsStringSync('or arrives\n', mode: FileMode.append);
      expect(await done, 0);
      expect((harness.json! as Map)['line'], 'late error arrives');
    });

    test('wait log exits 75 when nothing matches in time', () async {
      final harness = Harness();
      write(harness, 'a');
      harness.control = answering([]);
      expect(
        await harness.runBare([
          '--json',
          '--timeout',
          '0.3',
          'wait',
          'log',
          'never',
        ]),
        75,
      );
      expect(((harness.json! as Map)['error'] as Map)['code'], 'timeout');
    });
  });

  group('client', () {
    test('keeps one connection and reconnects when it drops', () async {
      final harness = Harness();
      final client = DevClient(harness.host, uri: 'ws://fake');
      await client.scenes();
      await client.stats();
      expect(harness.connected, hasLength(1));
      harness.link.alive = false;
      await client.scenes();
      expect(harness.connected, hasLength(2));
      await client.close();
    });

    test('a protocol mismatch explains a rejected call', () async {
      final harness = Harness();
      harness.link.results['tree'] = DevToolException(
        'invalid_argument',
        'tree has no argument "filter".',
        hint: 'It takes scene, root.',
      );
      harness.link.results['hello'] = <String, Object?>{'protocol': 2};
      expect(await harness.run(['--json', 'tree', '--filter', 'x']), 65);
      final error = (harness.json! as Map)['error'] as Map;
      expect(error['code'], 'invalid_argument');
      expect(error['message'], 'tree has no argument "filter".');
      expect(error['hint'], contains('protocol 2'));
      expect(harness.link.calls.map((c) => c.method), ['tree', 'hello']);

      // The same protocol leaves the app's own hint alone.
      harness.out.clear();
      harness.link.results['hello'] = <String, Object?>{'protocol': 1};
      expect(await harness.run(['--json', 'tree']), 65);
      expect(
        ((harness.json! as Map)['error'] as Map)['hint'],
        'It takes scene, root.',
      );
    });

    test('set refuses a null value before calling the app', () async {
      final harness = Harness();
      expect(await harness.run(['--json', 'set', '#3', 'name', 'null']), 65);
      expect(harness.link.calls, isEmpty);
    });
  });
}
