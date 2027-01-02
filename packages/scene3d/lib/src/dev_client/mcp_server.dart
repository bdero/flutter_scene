/// The dev tool as a Model Context Protocol server over stdio, for coding
/// agents. Messages are newline-delimited JSON-RPC 2.0, per the protocol's
/// stdio transport.
library;

import 'dart:async';
import 'dart:convert';

import 'dev_client.dart';
import 'errors.dart';
import 'format.dart';

/// The engine release this client ships with.
// TODO(dev-tools): generate this from pubspec.yaml at build time. Until then
// it is kept by hand and a test compares it with the pubspec.
const String devClientVersion = '0.25.3';

/// The protocol revisions the server speaks, oldest first.
const List<String> mcpProtocolVersions = [
  '2024-11-05',
  '2025-03-26',
  '2025-06-18',
];

const String _instructions =
    'Observes and drives a running flutter_scene app in a debug build. '
    'Start with app (action status), and app (action run) when nothing is '
    'running. tree prints node ids such as #12, which inspect, set, input '
    'and wait take as selectors, along with /Name/Child paths. snapshot '
    'waits for loading before it captures and says when it gave up. Node '
    'ids do not survive a hot restart.';

/// A tool argument object, read with typed getters that reject a wrong
/// type by name.
class _Args {
  _Args(this.tool, this.values);

  final String tool;
  final Map<String, Object?> values;

  Never _wrong(String name, String wanted) => throw DevToolException(
    DevErrorCode.badArgument,
    '$tool: "$name" must be $wanted, got ${jsonEncode(values[name])}.',
  );

  Object? raw(String name) => values[name];

  String? string(String name) {
    final value = values[name];
    if (value == null || value is String) return value as String?;
    _wrong(name, 'a string');
  }

  String need(String name) =>
      string(name) ??
      (throw DevToolException(
        DevErrorCode.badArgument,
        '$tool needs "$name".',
      ));

  int? integer(String name) {
    final value = values[name];
    if (value == null || value is int) return value as int?;
    if (value is double && value == value.roundToDouble()) return value.toInt();
    _wrong(name, 'a whole number');
  }

  double? number(String name) {
    final value = values[name];
    if (value == null) return null;
    if (value is num) return value.toDouble();
    _wrong(name, 'a number');
  }

  bool flag(String name) {
    final value = values[name];
    if (value == null) return false;
    if (value is bool) return value;
    _wrong(name, 'true or false');
  }

  List<String> strings(String name) {
    final value = values[name];
    if (value == null) return const [];
    if (value is List && value.every((item) => item is String)) {
      return value.cast<String>();
    }
    _wrong(name, 'a list of strings');
  }

  Map<String, Object?> object(String name) {
    final value = values[name];
    if (value == null) return const {};
    if (value is Map) return value.cast<String, Object?>();
    _wrong(name, 'an object');
  }

  /// The value of [name], which must be one of [allowed].
  String choice(String name, List<String> allowed, {String? fallback}) {
    final value = string(name) ?? fallback;
    if (value != null && allowed.contains(value)) return value;
    throw DevToolException(
      DevErrorCode.badArgument,
      '$tool: "$name" must be one of ${allowed.join(', ')}.',
    );
  }
}

typedef _Content = List<Map<String, Object?>>;

class _Tool {
  const _Tool(
    this.name,
    this.description,
    this.properties,
    this.run, {
    this.required = const [],
  });

  final String name;
  final String description;
  final Map<String, Object?> properties;
  final List<String> required;
  final Future<_Content> Function(DevClient client, _Args args) run;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'inputSchema': {
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
    },
  };
}

Map<String, Object?> _string(String description, [List<String>? choices]) => {
  'type': 'string',
  'description': description,
  'enum': ?choices,
};

Map<String, Object?> _integer(String description) => {
  'type': 'integer',
  'description': description,
};

Map<String, Object?> _number(String description) => {
  'type': 'number',
  'description': description,
};

Map<String, Object?> _boolean(String description) => {
  'type': 'boolean',
  'description': description,
};

_Content _text(String text) => [
  {'type': 'text', 'text': text},
];

_Content _result(Map<String, Object?> result) => _text(formatResult(result));

Duration? _seconds(double? seconds) =>
    seconds == null ? null : Duration(microseconds: (seconds * 1e6).round());

const String _selector = 'Selector, one of #12, /Name/Child or @0/3/1.';
const String _view = 'Index of a mounted view, from the scenes method.';

/// The largest snapshot edge returned unless the caller asks otherwise.
const int mcpDefaultSnapshotSize = 1024;

// TODO(dev-tools): every tool addresses the instance and scene the server
// was started with (--instance, --scene). Add optional `instance` and `scene`
// arguments per call, with one connection kept per instance.
final List<_Tool> _tools = [
  _Tool(
    'app',
    'Finds, starts and stops the app. status lists instances and whether '
        'the dev service answers. run starts it with flutter run and waits '
        'up to a minute. logs returns the last app log lines.',
    {
      'action': _string('What to do.', [
        'status',
        'run',
        'stop',
        'reload',
        'restart',
        'logs',
      ]),
      'args': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': 'For run. Arguments for flutter run, such as -d macos.',
      },
      'instance': _string('For run. A name for the new instance.'),
      'lines': _integer('For logs. How many lines, 100 by default.'),
      'grep': _string('For logs. A regular expression lines must match.'),
    },
    required: ['action'],
    (client, args) async {
      switch (args.choice('action', const [
        'status',
        'run',
        'stop',
        'reload',
        'restart',
        'logs',
      ])) {
        case 'status':
          return _text(formatStatus(await client.status()));
        case 'run':
          return _result(
            await client.startApp(
              arguments: args.strings('args'),
              name: args.string('instance'),
            ),
          );
        case 'stop':
          await client.stop();
          return _text('Stopped.');
        case 'reload':
          final reply = await client.reload();
          return _text('Reloaded in ${reply['elapsedMs']} ms.');
        case 'restart':
          final reply = await client.restart();
          return _text(
            'Restarted in ${reply['elapsedMs']} ms. Node ids are new.'
            '${reply['service'] == true ? '' : ' The dev service has not come back yet.'}',
          );
        default:
          final logs = await client.logs(
            lines: args.integer('lines') ?? 100,
            grep: args.string('grep'),
          );
          final lines = logs['lines']! as List;
          return _text(lines.isEmpty ? '(no lines)' : lines.join('\n'));
      }
    },
  ),
  _Tool(
    'snapshot',
    'An image of what a view shows, after waiting for loading. The text '
        'says whether it settled and which gates were still open.',
    {
      'target': _string('view (the default) or app, which includes the UI.', [
        'view',
        'app',
      ]),
      'view': _integer(_view),
      'maxSize': _integer(
        'Cap on the long edge in pixels, $mcpDefaultSnapshotSize by default.',
      ),
      'annotate': _boolean(
        'Draw a box and #id label over each visible mesh node.',
      ),
      'settle': _boolean(
        'Freeze time and render until two frames in a row match.',
      ),
      'out': _string('Also write the PNG to this file.'),
    },
    (client, args) async {
      final out = args.string('out');
      final snapshot = await client.snapshot(
        out: out,
        write: out != null,
        app:
            args.choice('target', const ['view', 'app'], fallback: 'view') ==
            'app',
        view: args.integer('view'),
        maxSize: args.integer('maxSize') ?? mcpDefaultSnapshotSize,
        annotate: args.flag('annotate'),
        settle: args.flag('settle'),
      );
      final png = snapshot.png;
      return [
        if (png != null)
          {'type': 'image', 'data': base64Encode(png), 'mimeType': 'image/png'},
        ..._text(formatSnapshot(snapshot.info)),
      ];
    },
  ),
  _Tool(
    'tree',
    'The node tree as indented text, with the id of every node.',
    {
      'root': _string('Selector of the node to start at.'),
      'depth': _integer('Levels below the start, 4 by default.'),
      'filter': _string(
        'Keep nodes whose name or component types contain this.',
      ),
      'visibleOnly': _boolean('Leave invisible nodes out.'),
      'limit': _integer('Most nodes to list, 500 by default.'),
    },
    (client, args) async => _result(
      await client.tree(
        root: args.string('root'),
        depth: args.integer('depth'),
        filter: args.string('filter'),
        hidden: args.flag('visibleOnly') ? false : null,
        limit: args.integer('limit'),
      ),
    ),
  ),
  _Tool(
    'inspect',
    'One node in full, its transform, bounds, flags and component '
        'properties.',
    {'node': _string(_selector)},
    required: ['node'],
    (client, args) async => _result(await client.inspect(args.need('node'))),
  ),
  _Tool(
    'set',
    'Sets a node property (name, visible, position, rotation, scale, '
        'layers, castsShadows, receivesShadows), or with component one '
        'property of a component.',
    {
      'node': _string(_selector),
      'property': _string('The property to set.'),
      'value': {'description': 'The new value, any JSON.'},
      'component': _string('A component type name on the node.'),
    },
    required: ['node', 'property', 'value'],
    (client, args) async => _result(
      await client.setProperty(
        args.need('node'),
        args.need('property'),
        args.raw('value'),
        component: args.raw('component'),
      ),
    ),
  ),
  _Tool(
    'time',
    'Reads or changes scene time. step pauses, then advances frames at a '
        'fixed delta.',
    {
      'action': _string('What to do.', [
        'get',
        'pause',
        'resume',
        'step',
        'scale',
      ]),
      'frames': _integer('For step. Frames to advance, 1 by default.'),
      'delta': _number('For step. Seconds per frame, 1/60 by default.'),
      'scale': _number('For scale. Multiplier on time, above 0.'),
    },
    required: ['action'],
    (client, args) async {
      switch (args.choice('action', const [
        'get',
        'pause',
        'resume',
        'step',
        'scale',
      ])) {
        case 'pause':
          return _result(await client.time(paused: true));
        case 'resume':
          return _result(await client.time(paused: false));
        case 'step':
          return _result(
            await client.time(
              step: args.integer('frames') ?? 1,
              delta: args.number('delta'),
            ),
          );
        case 'scale':
          final scale = args.number('scale');
          if (scale == null) {
            throw DevToolException(
              DevErrorCode.badArgument,
              'time needs "scale" for the scale action.',
            );
          }
          return _result(await client.time(scale: scale));
        default:
          return _result(await client.time());
      }
    },
  ),
  _Tool(
    'input',
    'Sends pointer and key input as a real device does, or picks the node '
        'under a position. Positions are logical pixels from the top left '
        'of a view.',
    {
      'action': _string('What to do.', [
        'tap',
        'drag',
        'scroll',
        'key',
        'pick',
      ]),
      'x': _number('Horizontal position.'),
      'y': _number('Vertical position.'),
      'node': _string('Aim at this node in place of x and y. $_selector'),
      'toX': _number('For drag. Where it ends.'),
      'toY': _number('For drag. Where it ends.'),
      'toNode': _string('For drag. The node it ends at.'),
      'dx': _number('For scroll. Horizontal distance.'),
      'dy': _number('For scroll. Vertical distance.'),
      'key': _string(
        'For key. A key or chord, modifiers first, such as space or ctrl+z.',
      ),
      'duration': _number('For drag. Seconds it takes, 0.3 by default.'),
      'view': _integer(_view),
      'global': _boolean(
        'Measure from the top left of the app, to reach the UI around a '
        'scene.',
      ),
    },
    required: ['action'],
    (client, args) async {
      final x = args.number('x');
      final y = args.number('y');
      final view = args.integer('view');
      final global = args.flag('global');
      switch (args.choice('action', const [
        'tap',
        'drag',
        'scroll',
        'key',
        'pick',
      ])) {
        case 'tap':
          return _result(
            await client.tap(
              x: x,
              y: y,
              node: args.string('node'),
              view: view,
              global: global,
            ),
          );
        case 'drag':
          return _result(
            await client.drag(
              x: x,
              y: y,
              node: args.string('node'),
              toX: args.number('toX'),
              toY: args.number('toY'),
              toNode: args.string('toNode'),
              durationSeconds: args.number('duration'),
              view: view,
              global: global,
            ),
          );
        case 'scroll':
          return _result(
            await client.scroll(
              x: x,
              y: y,
              node: args.string('node'),
              dx: args.number('dx') ?? 0,
              dy: args.number('dy') ?? 0,
              view: view,
              global: global,
            ),
          );
        case 'key':
          return _result(await client.key(args.need('key')));
        default:
          if (x == null || y == null) {
            throw DevToolException(
              DevErrorCode.badArgument,
              'input needs "x" and "y" for the pick action.',
            );
          }
          return _result(await client.pick(x, y, view: view));
      }
    },
  ),
  _Tool(
    'wait',
    'Waits for a condition, checked in the app once per frame, and fails '
        'with timeout when it does not arrive.',
    {
      'kind': _string(
        'node (a selector resolves), gone (it no longer does), property (a '
        'comparison holds), frames (that many ticks pass) or log (an app '
        'log line matches).',
        ['node', 'gone', 'property', 'frames', 'log'],
      ),
      'node': _string('For node, gone and property. $_selector'),
      'path': _string(
        'For property. Such as visible, position.y or '
        'PointLightComponent.intensity.',
      ),
      'op': _string('For property.', ['==', '!=', '<', '<=', '>', '>=']),
      'value': {'description': 'For property. What to compare with.'},
      'frames': _integer('For frames. How many ticks.'),
      'pattern': _string('For log. A regular expression.'),
      'new': _boolean('For log. Only lines logged after the wait began.'),
      'timeout': _number('Seconds to wait, 10 by default.'),
    },
    required: ['kind'],
    (client, args) async {
      final kind = args.choice('kind', const [
        'node',
        'gone',
        'property',
        'frames',
        'log',
      ]);
      final limit = _seconds(args.number('timeout'));
      if (kind == 'log') {
        return _result(
          await client.waitLog(
            args.need('pattern'),
            fresh: args.flag('new'),
            limit: limit,
          ),
        );
      }
      return _result(
        await client.waitFor(
          kind,
          node: args.string('node'),
          path: args.string('path'),
          op: args.string('op'),
          value: args.raw('value'),
          frames: args.integer('frames'),
          limit: limit,
        ),
      );
    },
  ),
  _Tool(
    'diagnose',
    'What the scene is doing. stats is the last frame per view and pass, '
        'quality reads or sets the tier and adaptive scaling, memory is what '
        'stays on the GPU, audit finds flickering and inside out surfaces, '
        'debug_view lists or shows a surface view, and animation is what '
        'plays and why each state machine is in its state.',
    {
      'action': _string('What to read.', [
        'stats',
        'quality',
        'memory',
        'audit',
        'debug_view',
        'animation',
      ]),
      'kinds': {
        'type': 'array',
        'items': {
          'type': 'string',
          'enum': ['coplanar_overlaps', 'inverted_meshes', 'depth_conflicts'],
        },
        'description':
            'For audit. Defaults to the first two. depth_conflicts renders.',
      },
      'view': _integer('For audit. $_view'),
      'node': _string(
        'For animation. Only what plays on this node and below it.',
      ),
      'id': _string(
        'For debug_view. The view to show, or none for the lit result.',
      ),
      'tier': _string('For quality. auto is the platform default.', [
        'low',
        'medium',
        'high',
        'auto',
      ]),
      'adaptive': _boolean(
        'For quality. Let the scene step its own quality from frame times.',
      ),
      'maxPixelRatio': _number(
        'For quality. Cap on the display pixel ratio, 0 to remove it.',
      ),
      'targetFrameRate': _number(
        'For quality. Frames per second adaptive scaling holds to.',
      ),
      'load': _number(
        'For quality. Test hook, milliseconds of synthetic CPU work added to '
        'every frame, 0 to remove it.',
      ),
    },
    required: ['action'],
    (client, args) async {
      switch (args.choice('action', const [
        'stats',
        'quality',
        'memory',
        'audit',
        'debug_view',
        'animation',
      ])) {
        case 'stats':
          return _result(await client.stats());
        case 'quality':
          return _result(
            await client.quality(
              tier: args.string('tier'),
              adaptive: args.raw('adaptive') == null
                  ? null
                  : args.flag('adaptive'),
              maxPixelRatio: args.number('maxPixelRatio'),
              targetFrameRate: args.number('targetFrameRate'),
              load: args.number('load'),
            ),
          );
        case 'animation':
          return _result(await client.animation(node: args.string('node')));
        case 'memory':
          return _result(await client.memory());
        case 'audit':
          return _result(
            await client.audit(
              kinds: args.strings('kinds'),
              view: args.integer('view'),
            ),
          );
        default:
          return _result(await client.debugView(args.string('id')));
      }
    },
  ),
  _Tool(
    'call',
    'Commands the app registered for tools, such as jumping to a named '
        'moment. list shows them, call runs one. methods lists every dev '
        'service method and method calls one by name.',
    {
      'action': _string('What to do.', ['list', 'call', 'methods', 'method']),
      'name': _string('For call and method. The command or method name.'),
      'args': {
        'type': 'object',
        'description': 'For call and method. The arguments.',
      },
    },
    required: ['action'],
    (client, args) async {
      switch (args.choice('action', const [
        'list',
        'call',
        'methods',
        'method',
      ])) {
        case 'list':
          final commands =
              ((await client.commands())['commands'] as List?) ?? const [];
          return _text(
            commands.isEmpty
                ? 'The app registered no commands.'
                : formatDescriptors(commands).trimRight(),
          );
        case 'call':
          return _result(
            await client.callCommand(args.need('name'), args.object('args')),
          );
        case 'methods':
          return _text(formatHello(await client.hello()));
        default:
          return _result(
            await client.invoke(args.need('name'), args.object('args')),
          );
      }
    },
  ),
];

/// The tool descriptors `tools/list` returns.
List<Map<String, Object?>> get mcpToolDescriptors => [
  for (final tool in _tools) tool.toJson(),
];

/// Serves the dev tool over one input and output stream pair.
class DevMcpServer {
  DevMcpServer(
    this.client, {
    required this.input,
    required this.out,
    StringSink? log,
  }) : _log = log;

  /// The one client, and so the one app connection, every tool call uses.
  final DevClient client;
  final Stream<List<int>> input;

  /// Carries protocol messages only, one JSON document per line.
  final StringSink out;
  final StringSink? _log;

  // Tool calls run in the order they arrive, so input lands before the
  // snapshot that follows it.
  Future<void> _calls = Future.value();

  /// Answers messages until [input] closes and the calls in flight finish.
  Future<void> serve() async {
    final lines = input
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    await for (final line in lines) {
      if (line.trim().isEmpty) continue;
      _handle(line);
    }
    await _calls;
  }

  void _send(Map<String, Object?> message) =>
      out.writeln(jsonEncode({'jsonrpc': '2.0', ...message}));

  void _reply(Object? id, Map<String, Object?> result) =>
      _send({'id': id, 'result': result});

  void _error(Object? id, int code, String message) => _send({
    'id': id,
    'error': {'code': code, 'message': message},
  });

  void _handle(String line) {
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      _error(null, -32700, 'Parse error');
      return;
    }
    if (decoded is! Map) {
      _error(null, -32600, 'Invalid request');
      return;
    }
    final message = decoded.cast<String, Object?>();
    final method = message['method'];
    final hasId = message.containsKey('id');
    final id = message['id'];
    if (method is! String) {
      // A reply to something the server never asked is dropped.
      if (message.containsKey('result') || message.containsKey('error')) return;
      _error(id, -32600, 'Invalid request');
      return;
    }
    if (!hasId) return;
    final params = message['params'];
    final arguments = params is Map
        ? params.cast<String, Object?>()
        : const <String, Object?>{};
    switch (method) {
      case 'initialize':
        _reply(id, _initialize(arguments));
      case 'ping':
        _reply(id, const {});
      case 'tools/list':
        _reply(id, {'tools': mcpToolDescriptors});
      case 'tools/call':
        _callTool(id, arguments);
      default:
        _error(id, -32601, 'Method not found: $method');
    }
  }

  static Map<String, Object?> _initialize(Map<String, Object?> params) {
    final asked = params['protocolVersion'];
    return {
      'protocolVersion': mcpProtocolVersions.contains(asked)
          ? asked
          : mcpProtocolVersions.last,
      'capabilities': {'tools': <String, Object?>{}},
      'serverInfo': {'name': 'flutter_scene_dev', 'version': devClientVersion},
      'instructions': _instructions,
    };
  }

  void _callTool(Object? id, Map<String, Object?> params) {
    final name = params['name'];
    final tool = _tools.where((tool) => tool.name == name).firstOrNull;
    if (tool == null) {
      _error(id, -32602, 'Unknown tool: $name');
      return;
    }
    final given = params['arguments'];
    final args = _Args(
      tool.name,
      given is Map ? given.cast<String, Object?>() : const {},
    );
    _calls = _calls.then((_) async {
      try {
        _reply(id, {'content': await tool.run(client, args), 'isError': false});
      } on DevToolException catch (e) {
        _reply(id, _failure(e));
      } catch (e, stack) {
        _log?.writeln('$name failed, $e\n$stack');
        _reply(
          id,
          _failure(
            DevToolException(DevErrorCode.internal, 'The dev tool failed, $e'),
          ),
        );
      }
    });
  }

  static Map<String, Object?> _failure(DevToolException error) {
    final text = StringBuffer('Error (${error.code}): ${error.describe()}');
    if (error.details.isNotEmpty) {
      text
        ..writeln()
        ..write(formatValue(error.details));
    }
    return {'content': _text(text.toString()), 'isError': true};
  }
}
