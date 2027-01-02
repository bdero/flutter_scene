/// The `dart run flutter_scene:dev` command line.
library;

import 'dart:async';
import 'dart:convert';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';

import 'dev_client.dart';
import 'errors.dart';
import 'format.dart';
import 'log_reader.dart';
import 'mcp_server.dart';
import 'run_session.dart';

/// Runs the dev tool on [arguments] and returns the process exit code.
Future<int> runDev(List<String> arguments, {DevHost? host}) async {
  final cli = DevCli(host ?? DevHost());
  try {
    return await cli.run(arguments);
  } finally {
    await cli.close();
  }
}

// A leading "-5" would parse as an option, so a number-like argument is
// marked with a space until its command reads it.
final RegExp _negativeNumber = RegExp(r'^-\.?\d');

String _guard(String argument) =>
    _negativeNumber.hasMatch(argument) ? ' $argument' : argument;

String _unguard(String argument) =>
    argument.startsWith(' -') ? argument.substring(1) : argument;

/// One invocation of the command line.
class DevCli {
  DevCli(this.host);

  final DevHost host;
  DevClient? _client;

  /// The client the global options describe, made on first use.
  DevClient clientFor(ArgResults global) => _client ??= DevClient(
    host,
    uri: global.option('uri'),
    instanceName: global.option('instance'),
    scene: DevClient.parseScene(global.option('scene')),
    timeout: _timeout(global.option('timeout')),
  );

  static Duration? _timeout(String? text) {
    if (text == null) return null;
    final seconds = double.tryParse(text.trim());
    if (seconds == null || !(seconds > 0) || !seconds.isFinite) {
      throw DevToolException(
        DevErrorCode.usage,
        '--timeout takes a number of seconds above 0, got "$text".',
      );
    }
    return Duration(microseconds: (seconds * 1e6).round());
  }

  Future<void> close() async {
    final client = _client;
    _client = null;
    try {
      await client?.close();
    } on Object {
      // The connection was already gone.
    }
  }

  Future<int> run(List<String> arguments) async {
    // The global flag may sit after the command, where a parse failure
    // would hide it.
    final terminator = arguments.indexOf('--');
    final json = (terminator < 0 ? arguments : arguments.sublist(0, terminator))
        .contains('--json');
    final runner = _DevRunner(this);
    try {
      return await runner.run(arguments.map(_guard)) ?? DevExit.ok;
    } on UsageException catch (e) {
      return _fail(
        DevToolException(
          DevErrorCode.usage,
          e.message,
          hint: 'Run dart run flutter_scene:dev --help for the commands.',
        ),
        json,
        usage: e.usage,
      );
    } on DevToolException catch (e) {
      return _fail(e, json);
    } catch (e, stack) {
      return _fail(
        DevToolException(
          DevErrorCode.internal,
          'The dev tool failed, $e',
          details: {'stack': stack.toString().split('\n').take(8).join('\n')},
          exitCode: DevExit.internal,
        ),
        json,
      );
    }
  }

  int _fail(DevToolException error, bool json, {String? usage}) {
    if (json) {
      host.out.writeln(encodeJson(error.toJson()));
      return error.exitCode;
    }
    host.err.writeln('Error (${error.code}): ${error.describe()}');
    final candidates = error.details['candidates'];
    if (candidates is List && candidates.isNotEmpty) {
      host.err.writeln(formatValue({'candidates': candidates}));
    }
    final log = error.details['log'];
    if (log is List && log.isNotEmpty) host.err.writeln(log.join('\n'));
    if (usage != null) host.err.writeln('\n$usage');
    return error.exitCode;
  }
}

class _DevRunner extends CommandRunner<int> {
  _DevRunner(this.cli)
    : super(
        'dart run flutter_scene:dev',
        'Observes and drives a running flutter_scene app in a debug build, '
            'from a terminal or a coding agent.',
      ) {
    argParser
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print one JSON document in place of text.',
      )
      ..addOption(
        'uri',
        valueHelp: 'ws uri',
        help:
            'The VM service of an app started another way. Overrides '
            'instance lookup.',
      )
      ..addOption(
        'instance',
        valueHelp: 'name',
        help: 'The instance to address. Defaults to the newest.',
      )
      ..addOption(
        'scene',
        valueHelp: 'index or #id',
        help: 'The scene to address. Defaults to the newest.',
      )
      ..addOption(
        'timeout',
        valueHelp: 'seconds',
        help: 'How long to wait for the app. Defaults to 30, or 10 for wait.',
      );
    for (final command in _commands(cli)) {
      addCommand(command);
    }
  }

  final DevCli cli;

  @override
  void printUsage() => cli.host.out.writeln(usage);
}

/// A command of the dev tool.
abstract class DevCommand extends Command<int> {
  DevCommand(this.cli);

  final DevCli cli;

  DevHost get host => cli.host;
  bool get json => globalResults!.flag('json');
  DevClient get client => cli.clientFor(globalResults!);

  /// The positional arguments, with number guards removed.
  List<String> get rest => [for (final arg in argResults!.rest) _unguard(arg)];

  String? option(String name) {
    final value = argResults!.option(name);
    return value == null ? null : _unguard(value);
  }

  @override
  void printUsage() => host.out.writeln(usage);

  /// The positional argument at [index], or a usage error naming [what].
  String positional(int index, String what) {
    final values = rest;
    if (index < values.length) return values[index];
    usageException('Missing $what.');
  }

  /// Rejects positional arguments past [count].
  void expectAtMost(int count) {
    final values = rest;
    if (values.length <= count) return;
    usageException('Unexpected argument "${values[count]}".');
  }

  int? intOption(String name) {
    final text = option(name);
    if (text == null) return null;
    return int.tryParse(text.trim()) ??
        usageException('--$name takes a whole number, got "$text".');
  }

  double? doubleOption(String name) {
    final text = option(name);
    if (text == null) return null;
    return parseNumber(text, '--$name');
  }

  double parseNumber(String text, String what) =>
      double.tryParse(text.trim()) ??
      usageException('$what takes a number, got "$text".');

  /// Reads `x,y`.
  (double, double) parsePoint(String text, String what) {
    final parts = text.split(',');
    if (parts.length != 2) {
      usageException('$what takes two numbers as x,y, got "$text".');
    }
    return (parseNumber(parts[0], what), parseNumber(parts[1], what));
  }

  /// Prints [result] as JSON or as [text] and returns [exit].
  int finish(
    Map<String, Object?> result, {
    String Function(Map<String, Object?> result) text = formatResult,
    int exit = DevExit.ok,
  }) {
    host.out.writeln(json ? encodeJson(result) : text(result));
    return exit;
  }
}

/// Reads a command line value as JSON, or as a plain string when it is not
/// JSON, so `Player` needs no quotes.
Object? parseJsonValue(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return text;
  }
}

typedef _Body = Future<int> Function(_Simple command);

// A command whose whole behavior is one function.
class _Simple extends DevCommand {
  _Simple(
    super.cli,
    this.name,
    this.category,
    this.description,
    this._body, {
    String arguments = '',
    void Function(ArgParser parser)? options,
  }) : _arguments = arguments {
    options?.call(argParser);
  }

  @override
  final String name;
  @override
  final String category;
  @override
  final String description;
  final String _arguments;
  final _Body _body;

  @override
  String get invocation {
    final base = super.invocation.replaceFirst(' [arguments]', '');
    return _arguments.isEmpty ? base : '$base $_arguments';
  }

  @override
  Future<int> run() => _body(this);
}

const String _lifecycle = 'Lifecycle';
const String _observe = 'Observe';
const String _control = 'Control';
const String _input = 'Input';
const String _flow = 'Flow';
const String _serve = 'Serve';

void _viewOption(ArgParser parser) => parser.addOption(
  'view',
  valueHelp: 'n',
  help: 'Index of a mounted view, from scenes.',
);

void _pointerOptions(ArgParser parser) {
  _viewOption(parser);
  parser.addFlag(
    'global',
    negatable: false,
    help:
        'Measure from the top left of the app, to reach the UI around a '
        'scene.',
  );
}

List<Command<int>> _commands(DevCli cli) => [
  _RunCommand(cli),
  _Simple(
    cli,
    'status',
    _lifecycle,
    'Lists the running instances and whether each dev service answers.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(await c.client.status(), text: formatStatus);
    },
  ),
  _Simple(cli, 'stop', _lifecycle, 'Stops the app.', (c) async {
    c.expectAtMost(0);
    return c.finish(await c.client.stop(), text: (_) => 'Stopped.');
  }),
  _Simple(cli, 'reload', _lifecycle, 'Hot reloads the app.', (c) async {
    c.expectAtMost(0);
    return c.finish(
      await c.client.reload(),
      text: (r) => 'Reloaded in ${r['elapsedMs']} ms.',
    );
  }),
  _Simple(
    cli,
    'restart',
    _lifecycle,
    'Hot restarts the app. Node ids do not survive it.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(
        await c.client.restart(),
        text: (r) =>
            'Restarted in ${r['elapsedMs']} ms.'
            '${r['service'] == true ? '' : ' The dev service has not come back yet.'}',
      );
    },
  ),
  _Simple(
    cli,
    'logs',
    _lifecycle,
    'Prints the app log of an instance.',
    _logs,
    options: (parser) => parser
      ..addOption(
        'lines',
        valueHelp: 'n',
        defaultsTo: '100',
        help: 'How many of the last lines to print.',
      )
      ..addFlag(
        'follow',
        negatable: false,
        help: 'Keep printing lines as they arrive, until interrupted.',
      )
      ..addOption(
        'grep',
        valueHelp: 'pattern',
        help: 'Only lines matching this regular expression.',
      ),
  ),
  _Simple(
    cli,
    'info',
    _observe,
    'The protocol and engine versions and every service method.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(await c.client.hello(), text: formatHello);
    },
  ),
  _Simple(
    cli,
    'scenes',
    _observe,
    'The live scenes and the views that show them.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(await c.client.scenes());
    },
  ),
  _Simple(
    cli,
    'tree',
    _observe,
    'The node tree as indented text. The ids it prints address nodes in '
        'every other command.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(
        await c.client.tree(
          root: c.option('root'),
          depth: c.intOption('depth'),
          filter: c.option('filter'),
          hidden: c.argResults!.flag('hidden') ? null : false,
          limit: c.intOption('limit'),
        ),
      );
    },
    options: (parser) => parser
      ..addOption(
        'root',
        valueHelp: 'node',
        help: 'Selector of the node to start at.',
      )
      ..addOption(
        'depth',
        valueHelp: 'n',
        help: 'Levels below the start to list.',
      )
      ..addOption(
        'filter',
        valueHelp: 'text',
        help: 'Keep nodes whose name or component types contain this.',
      )
      ..addFlag('hidden', defaultsTo: true, help: 'List invisible nodes too.')
      ..addOption(
        'limit',
        valueHelp: 'n',
        help: 'Most nodes to list. Defaults to 500.',
      ),
  ),
  _Simple(
    cli,
    'inspect',
    _observe,
    'One node in full. A selector is #12, /Name/Child or @0/3/1.',
    (c) async {
      c.expectAtMost(1);
      return c.finish(await c.client.inspect(c.positional(0, 'a node')));
    },
    arguments: '<node>',
  ),
  _Simple(
    cli,
    'snapshot',
    _observe,
    'Writes a PNG of what a view shows and says whether it settled.',
    (c) async {
      c.expectAtMost(0);
      final snapshot = await c.client.snapshot(
        out: c.option('out'),
        app: c.argResults!.flag('app'),
        view: c.intOption('view'),
        maxSize: c.intOption('max-size'),
        annotate: c.argResults!.flag('annotate'),
        settle: c.argResults!.flag('settle'),
      );
      return c.finish(snapshot.info, text: formatSnapshot);
    },
    options: (parser) {
      parser
        ..addOption(
          'out',
          valueHelp: 'file',
          help:
              'Where to write. Defaults to a new file under '
              '.dart_tool/flutter_scene/dev/snapshots/.',
        )
        ..addFlag(
          'app',
          negatable: false,
          help: 'Capture the whole app, UI included.',
        );
      _viewOption(parser);
      parser
        ..addOption('max-size', valueHelp: 'px', help: 'Cap on the long edge.')
        ..addFlag(
          'annotate',
          negatable: false,
          help: 'Draw a box and #id label over each visible mesh node.',
        )
        ..addFlag(
          'settle',
          negatable: false,
          help: 'Freeze time and render until two frames in a row match.',
        );
    },
  ),
  _Simple(
    cli,
    'stats',
    _observe,
    'The last rendered frame, per view and pass, the frame rate and CPU '
        'frame time.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(await c.client.stats());
    },
  ),
  _Simple(
    cli,
    'animation',
    _observe,
    'What plays, with weights, parameters and the state every state machine '
        'is in, and which conditions hold for each way out.',
    (c) async {
      c.expectAtMost(1);
      return c.finish(await c.client.animation(node: c.rest.firstOrNull));
    },
    arguments: '[node]',
  ),
  _Simple(
    cli,
    'quality',
    _observe,
    'The quality tier, adaptive scaling and frame rate, and sets what is '
        'given.',
    (c) async {
      c.expectAtMost(0);
      final args = c.argResults!;
      return c.finish(
        await c.client.quality(
          tier: c.option('tier'),
          adaptive: args.wasParsed('adaptive') ? args.flag('adaptive') : null,
          maxPixelRatio: c.doubleOption('max-pixel-ratio'),
          targetFrameRate: c.doubleOption('target'),
          load: c.doubleOption('load'),
        ),
      );
    },
    options: (parser) => parser
      ..addOption(
        'tier',
        allowed: ['low', 'medium', 'high', 'auto'],
        help: 'auto is the platform default.',
      )
      ..addFlag(
        'adaptive',
        help: 'Let the scene step its own quality from frame times.',
      )
      ..addOption(
        'max-pixel-ratio',
        valueHelp: 'ratio',
        help: 'Cap on the display pixel ratio. 0 removes it.',
      )
      ..addOption(
        'target',
        valueHelp: 'fps',
        help: 'Frames per second adaptive scaling holds to.',
      )
      ..addOption(
        'load',
        valueHelp: 'ms',
        help:
            'Test hook. Synthetic CPU work added to every frame. 0 removes '
            'it.',
      ),
  ),
  _Simple(
    cli,
    'memory',
    _observe,
    'What the engine keeps resident on the GPU, by category.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(await c.client.memory());
    },
  ),
  _Simple(
    cli,
    'audit',
    _observe,
    'Checks the scene for surfaces that flicker against each other and '
        'meshes wound inside out. Kinds are coplanar_overlaps, '
        'inverted_meshes and depth_conflicts.',
    (c) async => c.finish(
      await c.client.audit(kinds: c.rest, view: c.intOption('view')),
    ),
    arguments: '[kinds...]',
    options: _viewOption,
  ),
  _Simple(
    cli,
    'debug-view',
    _observe,
    'Lists the surface debug views, or shows one. "none" restores the lit '
        'result.',
    (c) async {
      c.expectAtMost(1);
      final values = c.rest;
      return c.finish(
        await c.client.debugView(values.isEmpty ? null : values.first),
      );
    },
    arguments: '[id]',
  ),
  _Simple(cli, 'pause', _control, 'Pauses scene time.', (c) async {
    c.expectAtMost(0);
    return c.finish(await c.client.time(paused: true));
  }),
  _Simple(cli, 'resume', _control, 'Resumes scene time.', (c) async {
    c.expectAtMost(0);
    return c.finish(await c.client.time(paused: false));
  }),
  _Simple(
    cli,
    'step',
    _control,
    'Pauses, then advances a number of frames at a fixed delta.',
    (c) async {
      c.expectAtMost(0);
      return c.finish(
        await c.client.time(
          step: c.intOption('frames') ?? 1,
          delta: c.doubleOption('delta'),
        ),
      );
    },
    options: (parser) => parser
      ..addOption('frames', valueHelp: 'n', help: 'Defaults to 1.')
      ..addOption(
        'delta',
        valueHelp: 'seconds',
        help: 'Time each frame advances. Defaults to 1/60.',
      ),
  ),
  _Simple(
    cli,
    'timescale',
    _control,
    'Sets the multiplier on scene time, above 0.',
    (c) async {
      c.expectAtMost(1);
      return c.finish(
        await c.client.time(
          scale: c.parseNumber(c.positional(0, 'a value'), 'timescale'),
        ),
      );
    },
    arguments: '<value>',
  ),
  _Simple(
    cli,
    'set',
    _control,
    'Sets a node property, or with --component a component property. The '
        'value is JSON, and text that is not JSON is taken as a string.',
    (c) async {
      c.expectAtMost(3);
      final component = c.option('component');
      return c.finish(
        await c.client.setProperty(
          c.positional(0, 'a node'),
          c.positional(1, 'a property'),
          parseJsonValue(c.positional(2, 'a value')),
          component: component == null ? null : parseJsonValue(component),
        ),
      );
    },
    arguments: '<node> <property> <json value>',
    options: (parser) => parser.addOption(
      'component',
      valueHelp: 'type',
      help: 'A component type name, or its index on the node.',
    ),
  ),
  _Simple(
    cli,
    'tap',
    _input,
    'Taps at a position in a view, in logical pixels, or at a node.',
    (c) async {
      c.expectAtMost(1);
      final node = c.option('node');
      final values = c.rest;
      if ((node == null) == values.isEmpty) {
        c.usageException('Pass either <x,y> or --node.');
      }
      final point = node == null ? c.parsePoint(values.first, 'tap') : null;
      return c.finish(
        await c.client.tap(
          x: point?.$1,
          y: point?.$2,
          node: node,
          view: c.intOption('view'),
          count: c.intOption('count'),
          button: c.option('button'),
          global: c.argResults!.flag('global'),
        ),
      );
    },
    arguments: '<x,y>',
    options: (parser) {
      parser
        ..addOption(
          'node',
          valueHelp: 'selector',
          help: 'Tap where this node shows, in place of <x,y>.',
        )
        ..addOption('count', valueHelp: 'n', help: 'Taps in a row.')
        ..addOption(
          'button',
          allowed: ['primary', 'secondary', 'middle'],
          help: 'Defaults to primary.',
        );
      _pointerOptions(parser);
    },
  ),
  _Simple(
    cli,
    'drag',
    _input,
    'Drags from one position to another.',
    (c) async {
      c.expectAtMost(2);
      final from = c.parsePoint(c.positional(0, 'a start <x,y>'), 'drag');
      final to = c.parsePoint(c.positional(1, 'an end <x,y>'), 'drag');
      return c.finish(
        await c.client.drag(
          x: from.$1,
          y: from.$2,
          toX: to.$1,
          toY: to.$2,
          durationSeconds: c.doubleOption('duration'),
          view: c.intOption('view'),
          button: c.option('button'),
          global: c.argResults!.flag('global'),
        ),
      );
    },
    arguments: '<x,y> <x,y>',
    options: (parser) {
      parser
        ..addOption(
          'duration',
          valueHelp: 'seconds',
          help: 'How long the drag takes. Defaults to 0.3.',
        )
        ..addOption(
          'button',
          allowed: ['primary', 'secondary', 'middle'],
          help: 'Defaults to primary.',
        );
      _pointerOptions(parser);
    },
  ),
  _Simple(
    cli,
    'scroll',
    _input,
    'Scrolls at a position.',
    (c) async {
      c.expectAtMost(1);
      final at = c.parsePoint(c.positional(0, 'a position <x,y>'), 'scroll');
      final by = c.option('by') ?? c.usageException('Missing --by <dx,dy>.');
      final delta = c.parsePoint(by, '--by');
      return c.finish(
        await c.client.scroll(
          x: at.$1,
          y: at.$2,
          dx: delta.$1,
          dy: delta.$2,
          view: c.intOption('view'),
          global: c.argResults!.flag('global'),
        ),
      );
    },
    arguments: '<x,y> --by <dx,dy>',
    options: (parser) {
      parser.addOption('by', valueHelp: 'dx,dy', help: 'How far to scroll.');
      _pointerOptions(parser);
    },
  ),
  _Simple(
    cli,
    'key',
    _input,
    'Presses a key or a chord such as ctrl+z, modifiers first.',
    (c) async {
      c.expectAtMost(1);
      return c.finish(
        await c.client.key(
          c.positional(0, 'a key'),
          action: c.option('action'),
        ),
      );
    },
    arguments: '<key>[+<key>...]',
    options: (parser) => parser.addOption(
      'action',
      allowed: ['tap', 'press', 'release'],
      help: 'Defaults to tap, a press then a release.',
    ),
  ),
  _Simple(
    cli,
    'pick',
    _input,
    'The node drawn under a position in a view.',
    (c) async {
      c.expectAtMost(1);
      final at = c.parsePoint(c.positional(0, 'a position <x,y>'), 'pick');
      return c.finish(
        await c.client.pick(at.$1, at.$2, view: c.intOption('view')),
      );
    },
    arguments: '<x,y>',
    options: _viewOption,
  ),
  _WaitCommand(cli),
  _Simple(cli, 'commands', _flow, 'Lists the commands the app registered.', (
    c,
  ) async {
    c.expectAtMost(0);
    return c.finish(
      await c.client.commands(),
      text: (r) {
        final commands = (r['commands'] as List?) ?? const [];
        if (commands.isEmpty) return 'The app registered no commands.';
        return formatDescriptors(commands).trimRight();
      },
    );
  }),
  _Simple(
    cli,
    'call',
    _flow,
    'Runs a command the app registered.',
    (c) async {
      c.expectAtMost(1);
      final args = <String, Object?>{};
      for (final pair in c.argResults!.multiOption('arg')) {
        final split = pair.indexOf('=');
        if (split <= 0) c.usageException('--arg takes key=json, got "$pair".');
        args[pair.substring(0, split)] = parseJsonValue(
          pair.substring(split + 1),
        );
      }
      return c.finish(
        await c.client.callCommand(c.positional(0, 'a command name'), args),
      );
    },
    arguments: '<name>',
    options: (parser) => parser.addMultiOption(
      'arg',
      valueHelp: 'key=json',
      splitCommas: false,
      help: 'One argument of the command. Repeat for more.',
    ),
  ),
  _Simple(
    cli,
    'call-method',
    _flow,
    'Calls any dev service method by name, as info lists them.',
    (c) async {
      c.expectAtMost(1);
      final text = c.option('args');
      Object? args = const <String, Object?>{};
      if (text != null) {
        try {
          args = jsonDecode(text);
        } on FormatException catch (e) {
          c.usageException('--args is not JSON (${e.message}).');
        }
      }
      if (args is! Map) c.usageException('--args takes a JSON object.');
      return c.finish(
        await c.client.invoke(
          c.positional(0, 'a method name'),
          args.cast<String, Object?>(),
        ),
      );
    },
    arguments: '<method>',
    options: (parser) => parser.addOption(
      'args',
      valueHelp: 'json',
      help: 'The method arguments, a JSON object.',
    ),
  ),
  _Simple(
    cli,
    'diff',
    _flow,
    'Compares two PNG files of the same size. Exits 1 when the changed '
        'fraction is above the threshold.',
    (c) async {
      c.expectAtMost(2);
      final threshold = c.doubleOption('threshold') ?? 0;
      if (threshold < 0 || threshold > 1) {
        c.usageException('--threshold takes a fraction from 0 to 1.');
      }
      final tolerance = c.intOption('tolerance') ?? 0;
      if (tolerance < 0 || tolerance > 255) {
        c.usageException('--tolerance takes a whole number from 0 to 255.');
      }
      final result = diffImages(
        c.positional(0, 'a first image'),
        c.positional(1, 'a second image'),
        out: c.option('out'),
        threshold: threshold,
        tolerance: tolerance,
      );
      return c.finish(
        result,
        text: formatDiff,
        exit: result['pass'] == true ? DevExit.ok : DevExit.checkFailed,
      );
    },
    arguments: '<a.png> <b.png>',
    options: (parser) => parser
      ..addOption(
        'out',
        valueHelp: 'file',
        help: 'Write an image that marks the changed pixels.',
      )
      ..addOption(
        'threshold',
        valueHelp: '0..1',
        defaultsTo: '0',
        help: 'The changed fraction that still passes.',
      )
      ..addOption(
        'tolerance',
        valueHelp: '0..255',
        defaultsTo: '0',
        help: 'How far a channel may differ before its pixel counts.',
      ),
  ),
  _Simple(
    cli,
    'mcp',
    _serve,
    'Serves these commands as Model Context Protocol tools over stdio.',
    (c) async {
      c.expectAtMost(0);
      await DevMcpServer(
        c.client,
        input: c.host.input,
        out: c.host.out,
        log: c.host.err,
      ).serve();
      return DevExit.ok;
    },
  ),
];

Future<int> _logs(_Simple c) async {
  c.expectAtMost(0);
  final lines = c.intOption('lines') ?? 100;
  if (lines < 0) c.usageException('--lines takes 0 or more.');
  final grep = c.option('grep');
  final follow = c.argResults!.flag('follow');
  if (!follow) {
    return c.finish(
      await c.client.logs(lines: lines, grep: grep),
      text: (r) => (r['lines'] as List).join('\n'),
    );
  }
  if (c.json) c.usageException('--follow cannot be combined with --json.');
  final reader = LogReader(await c.client.logFile());
  final existing = filterLogLines(reader.readNew(), grep);
  final start = existing.length > lines ? existing.length - lines : 0;
  existing.skip(start).forEach(c.host.out.writeln);
  var stopped = false;
  final signals = c.host.stopSignals.listen((_) => stopped = true);
  try {
    // The log is removed when its app exits.
    while (!stopped && reader.exists) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      filterLogLines(reader.readNew(), grep).forEach(c.host.out.writeln);
    }
  } finally {
    await signals.cancel();
  }
  return DevExit.ok;
}

class _RunCommand extends DevCommand {
  _RunCommand(super.cli);

  @override
  final ArgParser argParser = ArgParser.allowAnything();

  @override
  String get name => 'run';

  @override
  String get category => _lifecycle;

  @override
  String get description =>
      'Runs the app with flutter run and stays in the foreground, so the '
      'other commands can find it.';

  @override
  String get invocation =>
      'dart run flutter_scene:dev run [--instance <name>] '
      '[flutter run arguments]';

  @override
  String get usage =>
      '$description\n\n'
      'Usage: $invocation\n'
      '    --instance <name>    The name other commands address this app '
      'by. Defaults to the device id.\n\n'
      'Every other argument goes to flutter run. --enable-flutter-gpu is '
      'added for a device that is not a browser. The app log is printed '
      'here and kept for the logs command.';

  @override
  Future<int> run() async {
    final arguments = rest;
    if (arguments.contains('-h') || arguments.contains('--help')) {
      printUsage();
      return DevExit.ok;
    }
    final session = DevRunSession(
      options: parseRunArguments(arguments),
      workingDirectory: host.workingDirectory,
      out: host.out,
      startProcess: host.startProcess,
      stopSignals: host.stopSignals,
      now: host.now,
    );
    return session.run();
  }
}

class _WaitCommand extends DevCommand {
  _WaitCommand(super.cli) {
    addSubcommand(
      _Simple(cli, 'node', '', 'Waits until a selector resolves to a node.', (
        c,
      ) async {
        c.expectAtMost(1);
        return c.finish(
          await c.client.waitFor('node', node: c.positional(0, 'a node')),
        );
      }, arguments: '<node>'),
    );
    addSubcommand(
      _Simple(cli, 'gone', '', 'Waits until a selector no longer resolves.', (
        c,
      ) async {
        c.expectAtMost(1);
        return c.finish(
          await c.client.waitFor('gone', node: c.positional(0, 'a node')),
        );
      }, arguments: '<node>'),
    );
    addSubcommand(
      _Simple(
        cli,
        'property',
        '',
        'Waits until a comparison holds. A path is a node property such as '
            'position.y, or <Component>.<property>. An op is one of ==, !=, '
            '<, <=, > and >=.',
        (c) async {
          c.expectAtMost(4);
          return c.finish(
            await c.client.waitFor(
              'property',
              node: c.positional(0, 'a node'),
              path: c.positional(1, 'a property path'),
              op: c.positional(2, 'an op'),
              value: parseJsonValue(c.positional(3, 'a value')),
            ),
          );
        },
        arguments: '<node> <path> <op> <json value>',
      ),
    );
    addSubcommand(
      _Simple(cli, 'frames', '', 'Waits for a number of scene ticks.', (
        c,
      ) async {
        c.expectAtMost(1);
        final text = c.positional(0, 'a frame count');
        final frames =
            int.tryParse(text.trim()) ??
            c.usageException('frames takes a whole number, got "$text".');
        return c.finish(await c.client.waitFor('frames', frames: frames));
      }, arguments: '<n>'),
    );
    addSubcommand(
      _Simple(
        cli,
        'log',
        '',
        'Waits for an app log line matching a regular expression. Lines '
            'already logged count unless --new is given.',
        (c) async {
          c.expectAtMost(1);
          return c.finish(
            await c.client.waitLog(
              c.positional(0, 'a pattern'),
              fresh: c.argResults!.flag('new'),
            ),
            text: (r) => '${r['line']}',
          );
        },
        arguments: '<pattern>',
        options: (parser) => parser.addFlag(
          'new',
          negatable: false,
          help: 'Only lines logged after the wait began.',
        ),
      ),
    );
  }

  @override
  String get name => 'wait';

  @override
  String get category => _flow;

  @override
  String get description =>
      'Waits for a condition, checked in the app once per frame. Exits 75 '
      'when --timeout passes first.';
}
