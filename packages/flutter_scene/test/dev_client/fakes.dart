// Stand-ins for the app, the wrapper and the terminal.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene_3d/src/dev_client/cli.dart';
import 'package:scene_3d/src/dev_client/dev_client.dart';
import 'package:scene_3d/src/dev_client/dev_link.dart';
import 'package:scene_3d/src/dev_client/errors.dart';
import 'package:scene_3d/src/dev_client/instances.dart';
import 'package:scene_3d/src/dev_client/run_session.dart';

typedef RecordedCall = ({
  String method,
  Map<String, Object?> args,
  Duration? timeout,
});

/// Records every call and plays back a result per method.
class FakeDevLink implements DevLink {
  final List<RecordedCall> calls = [];

  /// A result map, a [DevToolException] to throw, or a function of the
  /// arguments returning either.
  final Map<String, Object> results = {};
  bool alive = true;
  int closed = 0;

  @override
  bool get isAlive => alive;

  @override
  Future<Map<String, Object?>> call(
    String method, {
    Map<String, Object?> args = const {},
    Duration? timeout,
  }) async {
    calls.add((method: method, args: args, timeout: timeout));
    var result = results[method];
    if (result is Function) result = (result as dynamic)(args) as Object;
    if (result is DevToolException) throw result;
    return Map<String, Object?>.of(
      (result as Map<String, Object?>?) ?? const {},
    );
  }

  @override
  Future<void> close() async {
    closed++;
    alive = false;
  }

  RecordedCall get last => calls.last;
}

/// One command line run against a [FakeDevLink].
class Harness {
  Harness() {
    directory = Directory.systemTemp.createTempSync('dev_client_test');
    File('${directory.path}/pubspec.yaml').writeAsStringSync('name: app\n');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
  }

  final FakeDevLink link = FakeDevLink();
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final List<String> connected = [];
  late final Directory directory;
  ControlRequester? control;
  DetachedRunStarter? startDetachedRun;
  Stream<List<int>>? input;

  DevHost get host => DevHost(
    out: out,
    err: err,
    workingDirectory: directory,
    connect: (wsUri, {required timeout}) async {
      connected.add(wsUri);
      link.alive = true;
      return link;
    },
    control: control,
    startDetachedRun: startDetachedRun,
    input: input ?? const Stream.empty(),
    stopSignals: const Stream.empty(),
    now: () => DateTime.utc(2026, 1, 2, 3, 4, 5),
  );

  /// Runs the tool against `ws://fake` and returns the exit code.
  Future<int> run(List<String> arguments) =>
      runDev(['--uri', 'ws://fake', ...arguments], host: host);

  /// Runs the tool with no `--uri`, so it looks for an instance.
  Future<int> runBare(List<String> arguments) => runDev(arguments, host: host);

  /// The single JSON document on stdout.
  Object? get json {
    final lines = const LineSplitter().convert(out.toString());
    expect(lines, hasLength(1), reason: 'stdout was "$out"');
    return jsonDecode(lines.single);
  }
}

/// A solid [width] by [height] PNG.
Uint8List solidPng(
  int width,
  int height, {
  int r = 120,
  int g = 120,
  int b = 120,
}) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(r, g, b, 255));
  return img.encodePng(image);
}

/// A child process the test scripts line by line.
class FakeRunProcess implements RunProcess {
  final StreamController<List<int>> out = StreamController<List<int>>();
  final StreamController<List<int>> err = StreamController<List<int>>();
  final Completer<int> exit = Completer<int>();
  final List<String> written = [];
  final List<ProcessSignal> kills = [];

  /// Called with each line written to stdin.
  void Function(String line)? onWrite;

  /// Whether a kill ends the process.
  bool diesWhenKilled = true;

  @override
  int get pid => 4242;
  @override
  Stream<List<int>> get stdout => out.stream;
  @override
  Stream<List<int>> get stderr => err.stream;
  @override
  Future<int> get exitCode => exit.future;

  @override
  void writeLine(String line) {
    written.add(line);
    onWrite?.call(line);
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills.add(signal);
    if (diesWhenKilled) finish(-15);
    return true;
  }

  /// Sends one daemon line.
  void emit(String line) => out.add(utf8.encode('$line\n'));

  /// Sends one daemon event.
  void event(String name, Map<String, Object?> params) =>
      emit('[${jsonEncode({'event': name, 'params': params})}]');

  /// Ends the process with [code].
  void finish(int code) {
    if (exit.isCompleted) return;
    out.close();
    err.close();
    exit.complete(code);
  }
}

/// Lets queued stream events and timers run.
Future<void> settle([int milliseconds = 30]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));
