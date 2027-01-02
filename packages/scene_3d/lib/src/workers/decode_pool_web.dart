import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:scene_core/src/base/foundation.dart';
import 'package:web/web.dart' as web;

import 'decode_task.dart';
import 'worker_wire.dart';

_Pool? _pool;

Future<R> runDecodeTask<M, R>(
  DecodeTask<M, R> task,
  M message, {
  String? debugLabel,
}) async {
  final pool = _pool;
  if (pool != null) {
    try {
      return task.decodeResult(
        await pool.run(task.name, task.encodeMessage(message)),
      );
    } on _WorkerFailure catch (failure) {
      // The work itself may be fine, so it runs here. A worker that could
      // not run it at all is not asked again.
      debugPrint(
        'Decode worker failed on ${task.name} (${failure.message}); '
        'running it on the main thread.',
      );
    }
  }
  return compute(task.run, message, debugLabel: debugLabel ?? task.name);
}

Future<bool> enableDecodeWorkers({
  required String scriptUrl,
  int? count,
}) async {
  disableDecodeWorkers();
  final cores = web.window.navigator.hardwareConcurrency;
  final limit = count ?? (cores - 1).clamp(1, 4);
  final pool = _Pool(scriptUrl, limit < 1 ? 1 : limit);
  if (!await pool.start()) {
    pool.dispose();
    return false;
  }
  _pool = pool;
  return true;
}

void disableDecodeWorkers() {
  _pool?.dispose();
  _pool = null;
}

bool get decodeWorkersEnabled => _pool != null;

class _WorkerFailure implements Exception {
  _WorkerFailure(this.message);

  final String message;
}

class _Pool {
  _Pool(this.scriptUrl, this.limit);

  final String scriptUrl;
  final int limit;
  final List<_Worker> _workers = [];

  /// Starts the first worker and waits for it to answer, which is how a
  /// missing script or a forbidden worker is found out.
  Future<bool> start() async {
    final _Worker worker;
    try {
      worker = _Worker(scriptUrl);
    } catch (_) {
      return false;
    }
    _workers.add(worker);
    try {
      await worker.run('ping', null).timeout(const Duration(seconds: 20));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Object?> run(String task, Object? message) {
    _workers.removeWhere((worker) => worker.dead);
    // The least busy worker, and a new one while every worker has work and
    // the pool has room.
    _Worker? chosen;
    for (final worker in _workers) {
      if (chosen == null || worker.pending < chosen.pending) chosen = worker;
    }
    if ((chosen == null || chosen.pending > 0) && _workers.length < limit) {
      try {
        chosen = _Worker(scriptUrl);
        _workers.add(chosen);
      } catch (_) {
        // Keep the one already chosen, if any.
      }
    }
    if (chosen == null) {
      return Future.error(_WorkerFailure('no worker could be started'));
    }
    return chosen.run(task, message);
  }

  void dispose() {
    for (final worker in _workers) {
      worker.dispose('the worker pool was stopped');
    }
    _workers.clear();
  }
}

class _Worker {
  _Worker(String scriptUrl) : _worker = web.Worker(scriptUrl.toJS) {
    _worker.onmessage = _onMessage.toJS;
    _worker.onerror = ((web.Event event) {
      final message = event.isA<web.ErrorEvent>()
          ? (event as web.ErrorEvent).message
          : 'the worker script failed to load';
      dispose(message);
    }).toJS;
  }

  final web.Worker _worker;
  final Map<int, Completer<Object?>> _calls = {};
  int _nextId = 0;
  bool dead = false;

  int get pending => _calls.length;

  Future<Object?> run(String task, Object? message) {
    if (dead) return Future.error(_WorkerFailure('the worker has stopped'));
    final id = _nextId++;
    final completer = Completer<Object?>();
    _calls[id] = completer;
    try {
      // Copied, not moved: the caller may still need what it sent.
      _worker.postMessage(
        JSObject()
          ..['id'] = id.toJS
          ..['task'] = task.toJS
          ..['message'] = toWire(message),
      );
    } catch (error) {
      _calls.remove(id);
      return Future.error(_WorkerFailure('$error'));
    }
    return completer.future;
  }

  void _onMessage(web.MessageEvent event) {
    final data = event.data as JSObject;
    final completer = _calls.remove((data['id'] as JSNumber).toDartInt);
    if (completer == null) return;
    final error = data['error'];
    if (error != null) {
      completer.completeError(_WorkerFailure((error as JSString).toDart));
      return;
    }
    completer.complete(fromWire(data['result']));
  }

  void dispose(String reason) {
    if (dead) return;
    dead = true;
    _worker.terminate();
    for (final completer in _calls.values) {
      completer.completeError(_WorkerFailure(reason));
    }
    _calls.clear();
  }
}
