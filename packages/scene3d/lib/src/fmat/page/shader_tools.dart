import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// The listing `dart run scene3d:shader_tools` writes beside what it
/// publishes.
const String shaderToolsListingFileName = 'shader_tools.json';

/// The engine's shader includes, in one file.
const String shaderToolsIncludesFileName = 'includes.json';

/// The shader tools could not be fetched or started.
/// {@category Materials}
final class ShaderToolsException implements Exception {
  /// A failure described by [message].
  ShaderToolsException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'ShaderToolsException: $message';
}

/// What a tool did with one job.
typedef ShaderToolResult = ({
  int code,
  String log,
  Map<String, Uint8List> outputs,
});

/// The shader tools served from a directory, run in workers.
///
/// Each tool is fetched the first time it runs.
final class ShaderTools {
  ShaderTools(this.base);

  /// The directory the tools are served from, with a trailing slash.
  final Uri base;

  Future<Map<String, Object?>>? _listing;
  Future<Map<String, String>>? _includes;
  final Map<String, _ToolPool> _pools = {};

  /// Names the tools and the includes, so that what they compiled can be kept
  /// under it.
  Future<String> get identity async => (await _list())['identity']! as String;

  Future<Map<String, Object?>> _list() => _listing ??= _retryable(
    () async =>
        jsonDecode(await _text(shaderToolsListingFileName))
            as Map<String, Object?>,
    () => _listing = null,
  );

  // The engine's includes, as files for a tool.
  Future<Map<String, String>> _includeFiles() => _includes ??= _retryable(
    () async => {
      for (final MapEntry(:key, :value)
          in (jsonDecode(await _text(shaderToolsIncludesFileName)) as Map)
              .entries)
        '/include/$key': value as String,
    },
    () => _includes = null,
  );

  Future<T> _retryable<T>(Future<T> Function() load, void Function() forget) {
    final result = load();
    result.ignore();
    unawaited(result.then((_) {}, onError: (_) => forget()));
    return result;
  }

  Future<String> _text(String path) async {
    final url = '${base.resolve(path)}';
    final web.Response response;
    try {
      response = await web.window.fetch(url.toJS).toDart;
    } catch (error) {
      throw ShaderToolsException('Could not fetch $url. $error');
    }
    if (!response.ok) {
      throw ShaderToolsException(
        'Could not fetch $url (HTTP ${response.status}). Publish the tools '
        'with `dart run scene3d:shader_tools`.',
      );
    }
    return (await response.text().toDart).toDart;
  }

  /// Runs [tool] over [files] with [args] and returns the files at [outputs].
  /// The engine's includes are under `/include`.
  Future<ShaderToolResult> run(
    String tool, {
    required Map<String, Object> files,
    required List<String> args,
    required List<String> outputs,
  }) async {
    final pool = _pools[tool] ??= _ToolPool(
      base.resolve('shader_tool_worker.js'),
      base.resolve('$tool.js'),
      // The translator reads no includes.
      tool == 'scenec' ? await _includeFiles() : const {},
    );
    return pool.run(files, args, outputs);
  }

  /// Stops every worker.
  void dispose() {
    for (final pool in _pools.values) {
      pool.dispose();
    }
    _pools.clear();
  }
}

final class _ToolPool {
  _ToolPool(this.worker, this.module, this.files);

  final Uri worker;
  final Uri module;
  final Map<String, String> files;
  final List<_ToolWorker> _workers = [];

  // Half the cores, since a page has other work, and a worker holds an
  // instance of its own.
  static final int _limit = math.min(
    4,
    math.max(1, web.window.navigator.hardwareConcurrency ~/ 2),
  );

  Future<ShaderToolResult> run(
    Map<String, Object> files,
    List<String> args,
    List<String> outputs,
  ) {
    _workers.removeWhere((worker) => worker.dead);
    // The least busy worker, or a new one while all have work and there is
    // room.
    _ToolWorker? chosen;
    for (final worker in _workers) {
      if (chosen == null || worker.pending < chosen.pending) chosen = worker;
    }
    if (chosen == null || (chosen.pending > 0 && _workers.length < _limit)) {
      _workers.add(chosen = _ToolWorker(worker, module, this.files));
    }
    return chosen.run(files, args, outputs);
  }

  void dispose() {
    for (final worker in _workers) {
      worker.stop('The shader tools were disposed.');
    }
  }
}

extension type _Message._(JSObject _) implements JSObject {
  external factory _Message({
    String? type,
    int id,
    String? module,
    JSAny files,
    JSArray<JSString>? args,
    JSArray<JSString>? outputs,
  });
}

extension type _Answer._(JSObject _) implements JSObject {
  external int get id;
  external int get code;
  external String get log;
  external JSObject get outputs;
}

final class _ToolWorker {
  _ToolWorker(Uri script, Uri module, Map<String, String> files)
    : _worker = _start(script) {
    _worker.onmessage = ((web.MessageEvent event) {
      final answer = event.data as _Answer;
      _calls.remove(answer.id)?.complete(answer);
    }).toJS;
    _worker.onerror = ((web.Event event) {
      stop('The shader tool worker failed to load.');
    }).toJS;
    _ready = _post(
      (id) => _Message(
        type: 'start',
        id: id,
        module: '$module',
        files: files.jsify()!,
      ),
    );
    _ready.ignore();
  }

  // A worker's script has to come from the page's own origin. One served
  // from elsewhere is imported by a script of the page's own.
  static web.Worker _start(Uri script) {
    final options = web.WorkerOptions(type: 'module');
    if (script.origin == web.window.location.origin) {
      return web.Worker('$script'.toJS, options);
    }
    final source = web.Blob(
      <JSAny>['import ${jsonEncode('$script')};'.toJS].toJS,
      web.BlobPropertyBag(type: 'text/javascript'),
    );
    return web.Worker(web.URL.createObjectURL(source).toJS, options);
  }

  final web.Worker _worker;
  late final Future<_Answer> _ready;
  final Map<int, Completer<_Answer>> _calls = {};
  int _nextId = 0;
  bool dead = false;

  int get pending => _calls.length;

  Future<_Answer> _post(_Message Function(int id) message) {
    if (dead) throw ShaderToolsException('The shader tool worker stopped.');
    final id = _nextId++;
    final call = _calls[id] = Completer<_Answer>();
    _worker.postMessage(message(id));
    return call.future;
  }

  Future<ShaderToolResult> run(
    Map<String, Object> files,
    List<String> args,
    List<String> outputs,
  ) async {
    // Queued behind the start, which the worker answers first.
    final job = _post(
      (id) => _Message(
        id: id,
        files: files.jsify()!,
        args: [for (final arg in args) arg.toJS].toJS,
        outputs: [for (final path in outputs) path.toJS].toJS,
      ),
    );
    job.ignore();
    final started = await _ready;
    if (started.code != 0) {
      stop(started.log);
      throw ShaderToolsException('A shader tool did not start. ${started.log}');
    }
    final answer = await job;
    return (
      code: answer.code,
      log: answer.log,
      outputs: {
        for (final MapEntry(:key, :value)
            in (answer.outputs.dartify()! as Map).entries)
          key as String: value as Uint8List,
      },
    );
  }

  void stop(String reason) {
    if (dead) return;
    dead = true;
    _worker.terminate();
    for (final call in _calls.values) {
      call
        ..future.ignore()
        ..completeError(ShaderToolsException(reason));
    }
    _calls.clear();
  }
}
