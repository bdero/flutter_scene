// TODO(dev-tools): share with the editor's copy in flutter_scene_editor
// (the daemon session in lib/src/project/app_session.dart).

/// The `dev run` wrapper. It owns one `flutter run --machine` process,
/// records an instance file for it, and serves the control channel.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'control_channel.dart';
import 'daemon_protocol.dart';
import 'errors.dart';
import 'instances.dart';

/// Device ids that run the app in a browser.
const Set<String> webDeviceIds = {'chrome', 'edge', 'web-server'};

/// What `dev run` was asked to do.
class RunOptions {
  const RunOptions({
    required this.flutterArguments,
    this.instanceName,
    this.device,
  });

  /// The arguments after `flutter run --machine`.
  final List<String> flutterArguments;

  /// The `--instance` name, when given.
  final String? instanceName;

  /// The `-d` device, when given.
  final String? device;

  bool get targetsWeb => webDeviceIds.contains(device?.toLowerCase());
}

/// Splits the wrapper's own `--instance` option from the arguments passed
/// through to `flutter run`, and adds `--enable-flutter-gpu` for a device
/// that is not a browser unless the user already chose.
// TODO(dev-tools): with no -d the device is whatever flutter run picks, so a
// machine whose only device is a browser still gets the flag. Ask
// `flutter devices --machine` first and decide from its answer.
RunOptions parseRunArguments(List<String> arguments) {
  final passed = <String>[];
  String? instanceName;
  String? device;
  var choseGpu = false;
  for (var i = 0; i < arguments.length; i++) {
    final argument = arguments[i];
    if (argument == '--instance') {
      if (i + 1 >= arguments.length) {
        throw DevToolException(
          DevErrorCode.usage,
          'Missing a name after --instance.',
        );
      }
      instanceName = arguments[++i];
      continue;
    }
    if (argument.startsWith('--instance=')) {
      instanceName = argument.substring('--instance='.length);
      continue;
    }
    passed.add(argument);
    if (argument == '-d' || argument == '--device-id') {
      if (i + 1 < arguments.length) device = arguments[i + 1];
    } else if (argument.startsWith('--device-id=')) {
      device = argument.substring('--device-id='.length);
    } else if (argument.startsWith('-d') && !argument.startsWith('--')) {
      device = argument.substring(2);
    } else if (argument == '--enable-flutter-gpu' ||
        argument == '--no-enable-flutter-gpu') {
      choseGpu = true;
    }
  }
  final web = webDeviceIds.contains(device?.toLowerCase());
  return RunOptions(
    flutterArguments: [
      if (!choseGpu && !web) '--enable-flutter-gpu',
      ...passed,
    ],
    instanceName: instanceName,
    device: device,
  );
}

/// The child process a [DevRunSession] drives.
abstract interface class RunProcess {
  int get pid;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;

  /// Writes [line] and a line ending to the child's stdin.
  void writeLine(String line);
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]);
}

/// Starts the child process, so tests can drive the session with a fake.
typedef RunProcessStarter =
    Future<RunProcess> Function(
      String executable,
      List<String> arguments, {
      required String workingDirectory,
    });

class _IoRunProcess implements RunProcess {
  _IoRunProcess(this._process) {
    // A child that exits first closes its stdin under a pending write.
    _process.stdin.done.catchError((Object _) {});
  }

  final Process _process;

  @override
  int get pid => _process.pid;
  @override
  Stream<List<int>> get stdout => _process.stdout;
  @override
  Stream<List<int>> get stderr => _process.stderr;
  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void writeLine(String line) {
    try {
      _process.stdin.writeln(line);
    } on Object {
      // The child has exited.
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      _process.kill(signal);
}

/// The default [RunProcessStarter].
// TODO(dev-tools): not yet run on Windows, where flutter is a batch file
// started through a shell and there is no SIGTERM to watch or send. Run the
// lifecycle commands there and fix what stop and Ctrl+C leave behind.
Future<RunProcess> startRunProcess(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
}) async => _IoRunProcess(
  await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    runInShell: Platform.isWindows,
  ),
);

/// SIGINT and SIGTERM, where the platform delivers them.
Stream<void> terminationSignals() {
  final controller = StreamController<void>();
  final subscriptions = <StreamSubscription<ProcessSignal>>[];
  controller.onListen = () {
    for (final signal in [
      ProcessSignal.sigint,
      if (!Platform.isWindows) ProcessSignal.sigterm,
    ]) {
      subscriptions.add(signal.watch().listen((_) => controller.add(null)));
    }
  };
  controller.onCancel = () async {
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  };
  return controller.stream;
}

/// One run of the wrapper, from spawning the app to its exit.
class DevRunSession {
  DevRunSession({
    required this.options,
    required this.workingDirectory,
    required this.out,
    RunProcessStarter? startProcess,
    Stream<void>? stopSignals,
    DateTime Function()? now,
    this.flutterExecutable = 'flutter',
    this.killAfter = const Duration(seconds: 5),
    this.daemonTimeout = const Duration(minutes: 2),
  }) : _startProcess = startProcess ?? startRunProcess,
       _stopSignals = stopSignals,
       _now = now ?? DateTime.now,
       store = InstanceStore(workingDirectory);

  final RunOptions options;
  final Directory workingDirectory;

  /// Where log lines are printed as they arrive.
  final StringSink out;
  final String flutterExecutable;

  /// How long a stop waits for the app before killing the process.
  final Duration killAfter;

  /// How long a reload or restart may take.
  final Duration daemonTimeout;
  final InstanceStore store;

  final RunProcessStarter _startProcess;
  final Stream<void>? _stopSignals;
  final DateTime Function() _now;

  final Completer<DevInstance> _ready = Completer<DevInstance>();
  final Completer<void> _exited = Completer<void>();
  final Map<int, Completer<DaemonResponse>> _pending = {};
  RunProcess? _process;
  DevInstance? _instance;
  RandomAccessFile? _log;
  String? _appId;
  String _state = 'starting';
  Future<void>? _stopping;
  int _requestId = 0;

  /// The instance record, once it is written.
  Future<DevInstance> get ready => _ready.future;

  /// Runs the app to its exit and returns the exit code to report.
  Future<int> run() async {
    final token = newControlToken();
    final control = await ControlServer.bind(
      token: token,
      handler: _handleControl,
      immediate: const {'status', 'stop'},
    );
    final RunProcess process;
    try {
      process = await _startProcess(flutterExecutable, [
        'run',
        '--machine',
        ...options.flutterArguments,
      ], workingDirectory: workingDirectory.path);
    } on ProcessException catch (e) {
      await control.close();
      throw DevToolException(
        DevErrorCode.noApp,
        'Could not start $flutterExecutable (${e.message}).',
        hint: 'Check that Flutter is on PATH.',
      );
    }
    _process = process;

    final started = _now();
    final instance = DevInstance(
      id: InstanceStore.newId(started, pid),
      name: options.instanceName ?? options.device ?? 'app',
      pid: pid,
      device: options.device,
      wsUri: null,
      controlPort: control.port,
      token: token,
      startedAt: started,
      projectRoot: store.projectRoot.path,
    );
    store.create(instance);
    _instance = instance;
    _log = store.logFileOf(instance.id).openSync(mode: FileMode.append);
    _ready.complete(instance);

    final signals = _stopSignals?.listen((_) => unawaited(_stop()));
    // Output still buffered when the process exits is read before the log
    // closes.
    final outputDone = Completer<void>();
    final errorsDone = Completer<void>();
    final output = decodeDaemonOutput(
      process.stdout,
    ).listen(_onMessage, onDone: outputDone.complete);
    final errors = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_logLine, onDone: errorsDone.complete);

    final exitCode = await process.exitCode;
    await Future.wait([
      outputDone.future,
      errorsDone.future,
    ]).timeout(const Duration(seconds: 1), onTimeout: () => const []);
    await output.cancel();
    await errors.cancel();
    await signals?.cancel();
    for (final pending in _pending.values) {
      pending.complete(const DaemonResponse(0, null, 'the app exited'));
    }
    _pending.clear();

    final stopped = _stopping != null;
    final clean = stopped || exitCode == 0;
    _logLine('The app exited with code $exitCode.');
    _log?.closeSync();
    _log = null;
    // A failed run keeps its directory so the log can still be read. The
    // next command to look for instances removes it as stale.
    if (clean) store.remove(instance.id);
    _state = 'exited';
    _exited.complete();
    await control.close();
    return stopped ? DevExit.ok : exitCode;
  }

  void _logLine(String line) {
    out.writeln(line);
    try {
      _log?.writeStringSync('$line\n');
    } on FileSystemException {
      // The project directory went away under the app.
    }
  }

  void _updateInstance(DevInstance instance) {
    _instance = instance;
    store.update(instance);
  }

  void _onMessage(DaemonMessage message) {
    switch (message) {
      case DaemonText(:final line):
        if (line.trim().isNotEmpty) _logLine(line);
      case DaemonResponse(:final id):
        _pending.remove(id)?.complete(message);
      case DaemonEvent(:final name, :final params):
        _onEvent(name, params);
    }
  }

  void _onEvent(String name, Map<String, Object?> params) {
    final instance = _instance;
    if (instance == null) return;
    switch (name) {
      case 'app.start':
        _appId = params['appId'] as String?;
        final device = params['deviceId'];
        if (device is! String || device == instance.device) return;
        _updateInstance(
          instance.copyWith(
            device: device,
            name: options.instanceName == null && options.device == null
                ? device
                : null,
          ),
        );
      case 'app.debugPort':
        final wsUri = params['wsUri'];
        if (wsUri is String) _updateInstance(instance.copyWith(wsUri: wsUri));
      case 'app.started':
        if (_state == 'starting') _state = 'running';
        _logLine('The app started.');
      case 'app.progress':
        final text = params['message'];
        if (text is String && text.isNotEmpty && params['finished'] != true) {
          _logLine(text);
        }
      case 'app.log':
        final text = params['log'];
        if (text is String && text.isNotEmpty) _logLine(text);
        final stackTrace = params['stackTrace'];
        if (stackTrace is String && stackTrace.isNotEmpty) {
          _logLine(stackTrace);
        }
      case 'app.stop':
        final error = params['error'];
        if (error is String && error.isNotEmpty) _logLine(error);
      case 'daemon.logMessage':
        final text = params['message'];
        if (text is! String || text.isEmpty) return;
        if (params['level'] == 'trace') return;
        _logLine(text);
    }
  }

  Future<DaemonResponse> _request(String method, Map<String, Object?> params) {
    final process = _process;
    if (process == null || _state == 'exited') {
      return Future.value(const DaemonResponse(0, null, 'the app exited'));
    }
    final id = ++_requestId;
    final completer = Completer<DaemonResponse>();
    _pending[id] = completer;
    process.writeLine(encodeDaemonRequest(id, method, params));
    return completer.future;
  }

  Map<String, Object?> _status() {
    final instance = _instance;
    return {...?instance?.toPublicJson(), 'appId': _appId, 'state': _state};
  }

  Future<Map<String, Object?>> _handleControl(
    String request,
    Map<String, Object?> message,
  ) async {
    switch (request) {
      case 'status':
        return _status();
      case 'reload':
        return _restart(fullRestart: false);
      case 'restart':
        return _restart(fullRestart: true);
      case 'stop':
        await _stop();
        await _exited.future;
        return {'state': _state};
    }
    throw DevToolException(
      DevErrorCode.badArgument,
      'Unknown control request "$request".',
      hint: 'Requests are reload, restart, stop and status.',
    );
  }

  Future<Map<String, Object?>> _restart({required bool fullRestart}) async {
    final label = fullRestart ? 'Hot restart' : 'Hot reload';
    final appId = _appId;
    if (appId == null || _state != 'running') {
      throw DevToolException(
        'not_ready',
        '$label needs a started app, and this one is $_state.',
        hint: 'Wait until the status command reports running.',
      );
    }
    _state = 'restarting';
    final watch = Stopwatch()..start();
    final DaemonResponse response;
    try {
      response = await _request('app.restart', {
        'appId': appId,
        'fullRestart': fullRestart,
        'pause': false,
        'reason': 'manual',
      }).timeout(daemonTimeout);
    } on TimeoutException {
      throw DevToolException(
        DevErrorCode.timeout,
        '$label did not finish within ${daemonTimeout.inSeconds} s.',
      );
    } finally {
      if (_state == 'restarting') _state = 'running';
    }
    final result = response.result;
    if (result is Map && result['code'] == 0) {
      _logLine('$label finished in ${watch.elapsedMilliseconds} ms.');
      return {'elapsedMs': watch.elapsedMilliseconds, ..._status()};
    }
    final reason = result is Map
        ? result['message'] ?? result
        : response.error ?? 'no result';
    _logLine('$label failed, $reason');
    throw DevToolException(
      DevErrorCode.reloadFailed,
      '$label failed, $reason',
      hint: 'The log command shows the compiler output.',
    );
  }

  /// Asks the app to stop, and kills the process when it does not.
  Future<void> _stop() => _stopping ??= _stopOnce();

  Future<void> _stopOnce() async {
    final process = _process;
    if (process == null || _state == 'exited') return;
    _state = 'stopping';
    final appId = _appId;
    if (appId == null) {
      process.kill();
    } else {
      unawaited(_request('app.stop', {'appId': appId}));
    }
    final exited = await _exitedWithin(process, killAfter);
    if (exited) return;
    process.kill();
    if (await _exitedWithin(process, const Duration(seconds: 2))) return;
    process.kill(ProcessSignal.sigkill);
  }

  static Future<bool> _exitedWithin(RunProcess process, Duration limit) =>
      process.exitCode.then((_) => true).timeout(limit, onTimeout: () => false);
}
