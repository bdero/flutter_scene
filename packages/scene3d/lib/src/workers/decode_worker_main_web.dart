import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'decode_task.dart';
import 'decode_worker_tasks.dart';
import 'worker_wire.dart';

/// Answers decode requests from the page that started this worker.
///
/// A request is `{id, task, message}` and its answer `{id, result}` or
/// `{id, error}`. The result's typed data is moved to the page, not copied.
void runDecodeWorker() {
  final tasks = {for (final task in decodeWorkerTasks) task.name: task};
  globalContext['onmessage'] = ((JSObject event) {
    final data = event['data'] as JSObject;
    final id = data['id'];
    final name = (data['task'] as JSString).toDart;
    final reply = JSObject()..['id'] = id;
    var transfer = <JSObject>[].toJS;
    try {
      // The page asks this once, to learn that the script loaded.
      if (name != 'ping') {
        final task = tasks[name];
        if (task == null) throw StateError('no decode task named "$name"');
        final wire = toWire(_run(task, fromWire(data['message'])));
        reply['result'] = wire;
        transfer = transferables(wire);
      }
    } catch (error) {
      reply['error'] = '$error'.toJS;
    }
    globalContext.callMethod<JSAny?>('postMessage'.toJS, reply, transfer);
  }).toJS;
}

Object? _run(DecodeTask<Object?, Object?> task, Object? wire) =>
    task.encodeResult(task.run(task.decodeMessage(wire)));
