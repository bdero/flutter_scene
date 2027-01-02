/// What the dev tool can do to a running app. Shell commands and the tool
/// server both call these functions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'control_channel.dart';
import 'dev_link.dart';
import 'errors.dart';
import 'image_tools.dart';
import 'instances.dart';
import 'log_reader.dart';
import 'run_session.dart';

/// The dev service protocol this client speaks.
const int devProtocolVersion = 1;

/// Starts `dev run` as its own process with no stdin, so it outlives the
/// caller.
typedef DetachedRunStarter =
    Future<void> Function(
      List<String> runArguments, {
      required String workingDirectory,
    });

/// Everything the dev tool reaches outside itself, so tests can stand in
/// for the app, the wrapper and the terminal.
class DevHost {
  DevHost({
    StringSink? out,
    StringSink? err,
    Directory? workingDirectory,
    DevLinkConnector? connect,
    ControlRequester? control,
    RunProcessStarter? startProcess,
    DetachedRunStarter? startDetachedRun,
    Stream<List<int>>? input,
    Stream<void>? stopSignals,
    DateTime Function()? now,
  }) : out = out ?? stdout,
       err = err ?? stderr,
       workingDirectory = workingDirectory ?? Directory.current,
       connect = connect ?? _connectVm,
       control = control ?? requestInstanceControl,
       startProcess = startProcess ?? startRunProcess,
       startDetachedRun = startDetachedRun ?? startDetachedDevRun,
       input = input ?? stdin,
       stopSignals = stopSignals ?? terminationSignals(),
       now = now ?? DateTime.now;

  final StringSink out;
  final StringSink err;
  final Directory workingDirectory;
  final DevLinkConnector connect;
  final ControlRequester control;
  final RunProcessStarter startProcess;
  final DetachedRunStarter startDetachedRun;

  /// Where the tool server reads its messages.
  final Stream<List<int>> input;

  /// Fires when the process is asked to stop.
  final Stream<void> stopSignals;
  final DateTime Function() now;

  static Future<DevLink> _connectVm(
    String wsUri, {
    required Duration timeout,
  }) => VmDevLink.connect(wsUri, timeout: timeout);
}

/// The default [DetachedRunStarter], which runs this same program again
/// with the package configuration it was started with.
Future<void> startDetachedDevRun(
  List<String> runArguments, {
  required String workingDirectory,
}) async {
  final script = Platform.script;
  final List<String> arguments;
  if (script.isScheme('file')) {
    final config = Platform.packageConfig;
    final configUri = config == null ? null : Uri.tryParse(config);
    arguments = [
      if (configUri != null && configUri.isScheme('file'))
        '--packages=${configUri.toFilePath()}'
      else if (config != null)
        '--packages=$config',
      script.toFilePath(),
      'run',
    ];
  } else {
    arguments = ['run', 'flutter_scene:dev', 'run'];
  }
  await Process.start(
    Platform.resolvedExecutable,
    [...arguments, ...runArguments],
    workingDirectory: workingDirectory,
    mode: ProcessStartMode.detached,
  );
}

/// A snapshot's description and, unless the app wrote the file itself, its
/// PNG bytes.
class SnapshotResult {
  const SnapshotResult(this.info, this.png);

  /// `path`, `width`, `height`, `pixelRatio`, `settled`, `pending` and
  /// `annotations`.
  final Map<String, Object?> info;
  final Uint8List? png;
}

/// Finds one running app and calls its dev service.
///
/// It keeps one connection for its lifetime and opens a new one when the
/// app has restarted.
class DevClient {
  DevClient(
    this.host, {
    this.uri,
    this.instanceName,
    this.scene,
    Duration? timeout,
  }) : timeout = timeout ?? defaultCallTimeout,
       timeoutGiven = timeout != null;

  final DevHost host;

  /// A VM service websocket URI that overrides instance lookup.
  final String? uri;

  /// The instance to address, by name or id.
  final String? instanceName;

  /// The scene methods address, an index or an id such as `#2`.
  final Object? scene;

  /// How long one call may take.
  final Duration timeout;

  /// Whether the user chose [timeout].
  final bool timeoutGiven;

  late final InstanceStore store = InstanceStore(host.workingDirectory);
  DevLink? _link;

  /// Reads a scene selector, a whole number or an id.
  static Object? parseScene(String? text) =>
      text == null ? null : int.tryParse(text) ?? text;

  // Connection.

  /// The instance commands address. Fails when only a URI is known.
  Future<LiveInstance> instance() =>
      findInstance(store, name: instanceName, control: host.control);

  Future<String> _serviceUri() async {
    final given = uri;
    if (given != null) return given;
    final live = await instance();
    final wsUri = live.instance.wsUri;
    if (wsUri != null) return wsUri;
    throw DevToolException(
      DevErrorCode.serviceUnavailable,
      'The app "${live.instance.name}" is ${live.state} and has no VM '
      'service yet.',
      hint: 'The logs command shows how far the build has come.',
    );
  }

  Future<DevLink> _connected() async {
    final current = _link;
    if (current != null && current.isAlive) return current;
    if (current != null) {
      _link = null;
      unawaited(current.close().catchError((Object _) {}));
    }
    return _link = await host.connect(await _serviceUri(), timeout: timeout);
  }

  /// Calls service [method] with [args], dropping null arguments.
  // TODO(dev-tools): an explicit JSON null cannot be sent, so a wait that
  // compares a property with null is rejected by the app. Mark such a value
  // as present so it survives this filter.
  Future<Map<String, Object?>> invoke(
    String method, [
    Map<String, Object?> args = const {},
    Duration? timeout,
  ]) async {
    final link = await _connected();
    try {
      return await link.call(
        method,
        args: {
          for (final entry in args.entries)
            if (entry.value != null) entry.key: entry.value,
        },
        timeout: timeout ?? this.timeout,
      );
    } on DevToolException catch (e) {
      if (!_protocolSuspects.contains(e.code) || method == 'hello') rethrow;
      final theirs = await _protocolOf(link);
      if (theirs == null || theirs == devProtocolVersion) rethrow;
      throw DevToolException(
        e.code,
        e.message,
        hint:
            'The app speaks dev protocol $theirs and this tool speaks '
            '$devProtocolVersion, so run the tool from the app\'s own '
            'project to match its engine.',
        details: e.details,
        exitCode: e.exitCode,
      );
    }
  }

  // The failures a client and an app on different protocols produce.
  static const Set<String> _protocolSuspects = {
    'invalid_argument',
    DevErrorCode.unknownMethod,
  };

  static Future<Object?> _protocolOf(DevLink link) async {
    try {
      final hello = await link.call(
        'hello',
        timeout: const Duration(seconds: 3),
      );
      return hello['protocol'];
    } on DevToolException {
      return null;
    }
  }

  Future<void> close() async {
    final link = _link;
    _link = null;
    await link?.close();
  }

  // Observe.

  Future<Map<String, Object?>> hello() => invoke('hello');

  Future<Map<String, Object?>> scenes() => invoke('scenes');

  /// The node tree. [hidden] false leaves invisible nodes out, and [limit]
  /// caps how many nodes are listed.
  Future<Map<String, Object?>> tree({
    String? root,
    int? depth,
    String? filter,
    bool? hidden,
    int? limit,
  }) => invoke('tree', {
    'scene': scene,
    'root': root,
    'depth': depth,
    'filter': filter,
    'hidden': hidden,
    'limit': limit,
  });

  Future<Map<String, Object?>> inspect(String node) =>
      invoke('inspect', {'scene': scene, 'node': node});

  Future<Map<String, Object?>> stats() => invoke('stats', {'scene': scene});

  /// What plays in the scene, or on [node] and below it.
  Future<Map<String, Object?>> animation({String? node}) =>
      invoke('animation', {'scene': scene, 'node': node});

  /// Reads how the scene scales its quality, and sets what is given. [tier]
  /// is low, medium, high or auto. A [maxPixelRatio] of 0 removes the cap.
  /// [load] is milliseconds of synthetic CPU work added to every frame.
  Future<Map<String, Object?>> quality({
    String? tier,
    bool? adaptive,
    double? maxPixelRatio,
    double? targetFrameRate,
    double? load,
  }) => invoke('quality', {
    'scene': scene,
    'tier': tier,
    'adaptive': adaptive,
    'maxPixelRatio': maxPixelRatio,
    'targetFrameRate': targetFrameRate,
    'load': load,
  });

  Future<Map<String, Object?>> memory() => invoke('memory');

  Future<Map<String, Object?>> audit({
    List<String> kinds = const [],
    int? view,
  }) => invoke('audit', {
    'scene': scene,
    'kinds': kinds.isEmpty ? null : kinds,
    'view': view,
  });

  /// Reads the debug view, or shows [id] when given.
  Future<Map<String, Object?>> debugView([String? id]) =>
      invoke('debug_view', {'scene': scene, 'id': id});

  // Control.

  Future<Map<String, Object?>> time({
    bool? paused,
    double? scale,
    int? step,
    double? delta,
  }) => invoke('time', {
    'scene': scene,
    'paused': paused,
    'scale': scale,
    'step': step,
    'delta': delta,
  });

  /// Sets a node property, or with [component] a property of one of the
  /// node's components.
  Future<Map<String, Object?>> setProperty(
    String node,
    String property,
    Object? value, {
    Object? component,
  }) {
    if (value == null) {
      throw DevToolException(
        DevErrorCode.badArgument,
        'set needs a value, and null is not one.',
      );
    }
    return invoke('set', {
      'scene': scene,
      'node': node,
      'component': component,
      'property': property,
      'value': value,
    });
  }

  // Input. Positions are logical pixels from the top left of a view, or of
  // the whole app with `global`.

  Future<Map<String, Object?>> tap({
    double? x,
    double? y,
    String? node,
    int? view,
    int? count,
    String? button,
    bool global = false,
  }) => invoke('pointer', {
    'scene': scene,
    'action': 'tap',
    'x': x,
    'y': y,
    'node': node,
    'view': view,
    'count': count,
    'button': button,
    'global': global ? true : null,
  });

  /// Drags from a position or [node] to a position or [toNode].
  Future<Map<String, Object?>> drag({
    double? x,
    double? y,
    String? node,
    double? toX,
    double? toY,
    String? toNode,
    double? durationSeconds,
    int? view,
    String? button,
    bool global = false,
  }) => invoke('pointer', {
    'scene': scene,
    'action': 'drag',
    'x': x,
    'y': y,
    'node': node,
    'toX': toX,
    'toY': toY,
    'toNode': toNode,
    'durationMs': durationSeconds == null
        ? null
        : (durationSeconds * 1000).round(),
    'view': view,
    'button': button,
    'global': global ? true : null,
  });

  Future<Map<String, Object?>> scroll({
    double? x,
    double? y,
    String? node,
    required double dx,
    required double dy,
    int? view,
    bool global = false,
  }) => invoke('pointer', {
    'scene': scene,
    'action': 'scroll',
    'x': x,
    'y': y,
    'node': node,
    'dx': dx,
    'dy': dy,
    'view': view,
    'global': global ? true : null,
  });

  /// Sends a chord such as `ctrl+z`. [action] is `tap`, `press` or
  /// `release`.
  Future<Map<String, Object?>> key(String chord, {String? action}) =>
      invoke('key', {'chord': chord, 'action': action});

  Future<Map<String, Object?>> pick(double x, double y, {int? view}) =>
      invoke('pick', {'scene': scene, 'x': x, 'y': y, 'view': view});

  // Flow.

  /// How long a wait lasts unless the user chose a timeout.
  static const Duration defaultWaitTimeout = Duration(seconds: 10);

  Duration get _waitTimeout => timeoutGiven ? timeout : defaultWaitTimeout;

  /// Waits in the app for a condition of [kind], one of `node`, `gone`,
  /// `property` and `frames`, for [limit] or the client's timeout.
  Future<Map<String, Object?>> waitFor(
    String kind, {
    String? node,
    String? path,
    String? op,
    Object? value,
    int? frames,
    Duration? limit,
  }) {
    limit ??= _waitTimeout;
    return invoke(
      'wait',
      {
        'scene': scene,
        'kind': kind,
        'node': node,
        'path': path,
        'op': op,
        'value': value,
        'frames': frames,
        'timeoutMs': limit.inMilliseconds,
      },
      // The app reports its own expiry, so give it time to answer.
      limit + const Duration(seconds: 5),
    );
  }

  /// Waits for an app log line matching the regular expression [pattern].
  /// With [fresh], lines already logged do not count.
  Future<Map<String, Object?>> waitLog(
    String pattern, {
    bool fresh = false,
    Duration? limit,
  }) async {
    final RegExp expression;
    try {
      expression = RegExp(pattern);
    } on FormatException catch (e) {
      throw DevToolException(
        DevErrorCode.badArgument,
        '"$pattern" is not a regular expression (${e.message}).',
      );
    }
    final live = await _logInstance('wait log');
    final reader = LogReader(store.logFileOf(live.instance.id));
    if (fresh) reader.skipToEnd();
    limit ??= _waitTimeout;
    final watch = Stopwatch()..start();
    while (true) {
      for (final line in reader.readNew()) {
        if (!expression.hasMatch(line)) continue;
        return {'line': line, 'elapsedMs': watch.elapsedMilliseconds};
      }
      if (watch.elapsed >= limit) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw DevToolException(
      DevErrorCode.timeout,
      'No log line matched "$pattern" within '
      '${limit.inMilliseconds / 1000} s.',
      hint: 'The logs command shows what the app printed.',
    );
  }

  Future<Map<String, Object?>> commands() => invoke('commands');

  /// Runs the app command [name].
  Future<Map<String, Object?>> callCommand(
    String name, [
    Map<String, Object?> args = const {},
  ]) => invoke('call', {'name': name, 'args': args.isEmpty ? null : args});

  // Snapshot.

  /// Captures a frame. The image is drawn over with node labels when
  /// [annotate] is set, and written to [out], or to a new file under the
  /// project's snapshot directory, when [write] is set.
  Future<SnapshotResult> snapshot({
    String? out,
    bool write = true,
    bool app = false,
    int? view,
    int? maxSize,
    bool annotate = false,
    bool settle = false,
  }) async {
    final result = await invoke('snapshot', {
      'scene': scene,
      'target': app ? 'app' : null,
      'view': view,
      'maxSize': maxSize,
      'annotate': annotate ? true : null,
      'settle': settle ? true : null,
    });
    final info = <String, Object?>{
      for (final entry in result.entries)
        if (entry.key != 'png') entry.key: entry.value,
    };
    final encoded = result['png'];
    if (encoded is! String) return SnapshotResult(info, null);

    Uint8List png;
    try {
      png = base64Decode(encoded);
    } on FormatException {
      throw DevToolException(
        DevErrorCode.badData,
        'The app sent a snapshot that is not base64.',
      );
    }
    if (annotate) {
      png = annotatePng(
        png,
        SnapshotAnnotation.listFromJson(result['annotations']),
      );
    }
    if (write) {
      final file = out == null ? _newSnapshotFile() : File(out);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(png);
      info['path'] = file.path;
    }
    return SnapshotResult(info, png);
  }

  File _newSnapshotFile() {
    final stamp = host
        .now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-')
        .replaceFirst('T', '_');
    final directory = store.snapshotsDirectory.path;
    var file = File(joinPath(directory, 'snapshot_$stamp.png'));
    for (var i = 2; file.existsSync(); i++) {
      file = File(joinPath(directory, 'snapshot_${stamp}_$i.png'));
    }
    return file;
  }

  // Lifecycle.

  Future<LiveInstance> _logInstance(String what) {
    if (uri != null && instanceName == null) {
      throw DevToolException(
        DevErrorCode.noInstance,
        '$what needs an app started with dart run flutter_scene:dev run.',
        hint: 'An app addressed by --uri has no wrapper to ask.',
      );
    }
    return instance();
  }

  Future<Map<String, Object?>> _control(String request, Duration limit) async {
    final live = await _logInstance(request);
    final Map<String, Object?> reply;
    try {
      reply = await host.control(live.instance, request, timeout: limit);
    } on ControlUnreachable {
      throw DevToolException(
        DevErrorCode.noApp,
        'The wrapper of "${live.instance.name}" stopped answering.',
        hint: 'The app may have exited. Run the status command.',
      );
    } on TimeoutException {
      throw DevToolException(
        DevErrorCode.timeout,
        'The wrapper did not finish $request within ${limit.inSeconds} s.',
      );
    }
    throwIfControlFailed(reply);
    return reply
      ..remove('ok')
      ..remove('token');
  }

  /// Hot reloads the app.
  Future<Map<String, Object?>> reload() =>
      _control('reload', timeoutGiven ? timeout : const Duration(seconds: 150));

  /// Hot restarts the app, then waits a moment for the service to return.
  Future<Map<String, Object?>> restart() async {
    final reply = await _control(
      'restart',
      timeoutGiven ? timeout : const Duration(seconds: 150),
    );
    await _link?.close();
    _link = null;
    reply['service'] = await waitForService(const Duration(seconds: 15));
    return reply;
  }

  Future<Map<String, Object?>> stop() async {
    final reply = await _control('stop', const Duration(seconds: 15));
    await close();
    return reply;
  }

  /// Starts the app in a wrapper of its own and waits up to [wait] for its
  /// dev service. The result's `state` is `running`, or `starting` when the
  /// service has not answered yet, which a slow build makes normal.
  Future<Map<String, Object?>> startApp({
    List<String> arguments = const [],
    String? name,
    Duration wait = const Duration(seconds: 60),
  }) async {
    final before = {for (final instance in store.list()) instance.id};
    await host.startDetachedRun([
      if (name != null) ...['--instance', name],
      ...arguments,
    ], workingDirectory: host.workingDirectory.path);

    final watch = Stopwatch()..start();
    DevInstance? started;
    while (watch.elapsed < wait) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      started ??= store
          .list()
          .where((instance) => !before.contains(instance.id))
          .firstOrNull;
      final instance = started;
      if (instance == null) continue;
      final Map<String, Object?> reply;
      try {
        reply = await host.control(
          instance,
          'status',
          timeout: const Duration(seconds: 2),
        );
      } on TimeoutException {
        continue;
      } on ControlUnreachable {
        // A failed run leaves its log behind, and a clean exit does not.
        final log = LogReader(store.logFileOf(instance.id)).readNew();
        store.remove(instance.id);
        throw DevToolException(
          DevErrorCode.runFailed,
          'The app exited before its dev service answered.',
          hint: 'Check the device and the build output in the log.',
          details: {
            'log': log.length > 40 ? log.sublist(log.length - 40) : log,
          },
        );
      }
      final wsUri = reply['wsUri'];
      if (wsUri is! String) continue;
      final service = await _serviceSummary(wsUri);
      if (service['available'] != true) continue;
      return {
        'state': 'running',
        'instance': instance.copyWith(wsUri: wsUri).toPublicJson(),
        'service': service,
      };
    }
    return {
      'state': 'starting',
      'message':
          'The app is still starting. Ask for status or logs to follow it.',
      'instance': started?.toPublicJson(),
    };
  }

  /// Whether the dev service answers within [limit], asking repeatedly.
  Future<bool> waitForService(Duration limit) async {
    final watch = Stopwatch()..start();
    while (true) {
      try {
        await invoke('hello', const {}, const Duration(seconds: 5));
        return true;
      } on DevToolException {
        if (watch.elapsed >= limit) return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  Future<Map<String, Object?>> _serviceSummary(String wsUri) async {
    DevLink? link;
    final limit = timeoutGiven ? timeout : const Duration(seconds: 5);
    try {
      link = await host.connect(wsUri, timeout: limit);
      final hello = await link.call('hello', timeout: limit);
      return {
        'available': true,
        'protocol': hello['protocol'],
        'engine': hello['engine'] ?? hello['version'],
        'host': hello['host'],
        'methods': (hello['methods'] as List?)?.length ?? 0,
        'compatible': hello['protocol'] == devProtocolVersion,
      };
    } on DevToolException catch (e) {
      return {'available': false, 'code': e.code, 'message': e.message};
    } finally {
      await link?.close();
    }
  }

  /// The running instances and whether each one's service answers.
  Future<Map<String, Object?>> status() async {
    final given = uri;
    if (given != null) {
      return {
        'uri': given,
        'instances': const <Object?>[],
        'service': await _serviceSummary(given),
      };
    }
    final live = await liveInstances(store, control: host.control);
    final wanted = instanceName;
    return {
      'instances': [
        for (final entry in live)
          if (wanted == null ||
              entry.instance.name == wanted ||
              entry.instance.id == wanted)
            {
              ...entry.instance.toPublicJson(),
              'state': entry.state,
              'service': entry.instance.wsUri == null
                  ? {
                      'available': false,
                      'code': DevErrorCode.serviceUnavailable,
                      'message': 'no VM service yet',
                    }
                  : await _serviceSummary(entry.instance.wsUri!),
            },
      ],
    };
  }

  /// The last [lines] lines of the app log, keeping only lines that match
  /// the regular expression [grep] when given.
  Future<Map<String, Object?>> logs({int lines = 100, String? grep}) async {
    final live = await _logInstance('logs');
    final file = store.logFileOf(live.instance.id);
    final all = LogReader(file).readNew();
    final kept = filterLogLines(all, grep);
    return {
      'instance': live.instance.name,
      'path': file.path,
      'lines': kept.length > lines ? kept.sublist(kept.length - lines) : kept,
    };
  }

  /// The log file of the addressed instance, for following.
  Future<File> logFile() async =>
      store.logFileOf((await _logInstance('logs')).instance.id);
}

/// Keeps the lines matching the regular expression [grep], or all of them.
List<String> filterLogLines(List<String> lines, String? grep) {
  if (grep == null) return lines;
  final RegExp expression;
  try {
    expression = RegExp(grep);
  } on FormatException catch (e) {
    throw DevToolException(
      DevErrorCode.badArgument,
      '"$grep" is not a regular expression (${e.message}).',
    );
  }
  return [
    for (final line in lines)
      if (expression.hasMatch(line)) line,
  ];
}

/// Compares the PNG files at [a] and [b]. The result's `pass` is false when
/// the changed fraction is above [threshold].
Map<String, Object?> diffImages(
  String a,
  String b, {
  String? out,
  double threshold = 0,
  int tolerance = 0,
}) {
  Uint8List read(String path) {
    try {
      return File(path).readAsBytesSync();
    } on FileSystemException catch (e) {
      throw DevToolException(
        DevErrorCode.badData,
        'Could not read $path (${e.osError?.message ?? e.message}).',
      );
    }
  }

  final diff = diffPngs(
    read(a),
    read(b),
    tolerance: tolerance,
    render: out != null,
  );
  if (out != null) {
    final file = File(out);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(diff.png!);
  }
  return {
    'changed': diff.fraction,
    'changedPixels': diff.changedPixels,
    'totalPixels': diff.totalPixels,
    'width': diff.width,
    'height': diff.height,
    'box': diff.box,
    'threshold': threshold,
    'pass': diff.fraction <= threshold,
    'out': out,
  };
}
