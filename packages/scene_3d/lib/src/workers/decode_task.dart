import 'dart:typed_data';

import 'decode_pool_stub.dart'
    if (dart.library.js_interop) 'decode_pool_web.dart'
    as platform;

/// A unit of decode work that runs off the main thread on every platform, on
/// an isolate where there are isolates and in a web worker on the web.
///
/// An isolate is handed Dart objects, but a worker is a separate program
/// that only receives what the browser can copy, so a task also says how its
/// message and result cross that boundary. The wire form is built from
/// null, booleans, numbers, strings, typed data, lists and string-keyed
/// maps. Numbers come back as `num`, never assumed to be `int`.
///
/// Tasks are const and stateless, and each has a [name] the worker finds it
/// by, so a task must also be listed in the worker's entry point.
abstract class DecodeTask<M, R> {
  /// Const so a task can be sent to an isolate.
  const DecodeTask();

  /// The name the worker looks the task up by. Unique among tasks.
  String get name;

  /// Does the work. Runs off the main thread, with no GPU.
  R run(M message);

  /// [message] in wire form.
  Object? encodeMessage(M message);

  /// The inverse of [encodeMessage].
  M decodeMessage(Object? wire);

  /// [result] in wire form. Typed data in it is moved to the main thread
  /// and not copied, so the worker must not need it afterwards.
  Object? encodeResult(R result);

  /// The inverse of [encodeResult].
  R decodeResult(Object? wire);
}

/// Runs [task] on [message] off the main thread and returns its result.
///
/// Natively this is an isolate. On the web it is a worker from the pool
/// [enableDecodeWorkers] started, and the main thread after a turn of the
/// event loop when no pool is running or the worker fails.
Future<R> runDecodeTask<M, R>(
  DecodeTask<M, R> task,
  M message, {
  String? debugLabel,
}) => platform.runDecodeTask(task, message, debugLabel: debugLabel);

/// Starts a pool of web workers for decode work, so loading a model or a
/// texture does not stall the page.
///
/// [scriptUrl] is the compiled worker script, which
/// `dart run flutter_scene:decode_worker` writes. Serve it beside the page.
/// [count] caps the workers, by default one less than the processor count
/// and at most four. Workers start as the work needs them.
///
/// Completes with whether the first worker started. When it did not (the
/// script is missing, or the page's content security policy forbids
/// workers) decode work stays on the main thread as before, and nothing
/// fails. Natively this does nothing and completes with false, since
/// decode work already runs on isolates there.
/// {@category Assets and loading}
Future<bool> enableDecodeWorkers({
  String scriptUrl = 'decode_worker.dart.js',
  int? count,
}) => platform.enableDecodeWorkers(scriptUrl: scriptUrl, count: count);

/// Stops the pool [enableDecodeWorkers] started. Work in flight finishes on
/// the main thread.
/// {@category Assets and loading}
void disableDecodeWorkers() => platform.disableDecodeWorkers();

/// Whether a worker pool is running.
/// {@category Assets and loading}
bool get decodeWorkersEnabled => platform.decodeWorkersEnabled;

/// [bytes] ready to send to a worker, copied first when it is a small view
/// of a large buffer.
///
/// A view sent to a worker takes its whole buffer along. That is fine for a
/// view covering most of the buffer, and a waste for a slice of a large
/// file, which is copied out here.
Uint8List tightBytes(Uint8List bytes) =>
    bytes.lengthInBytes * 2 >= bytes.buffer.lengthInBytes
    ? bytes
    : Uint8List.fromList(bytes);

/// Reads a wire number as an int, whichever numeric type it arrived as.
int wireInt(Object? value) => (value as num).toInt();

/// Reads wire typed data as bytes, whatever element type it arrived as.
Uint8List wireBytes(Object? value) {
  final data = value as TypedData;
  return data is Uint8List
      ? data
      : data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// Reads wire typed data as 32-bit floats.
Float32List wireFloats(Object? value) {
  final data = value as TypedData;
  return data is Float32List
      ? data
      : data.buffer.asFloat32List(data.offsetInBytes, data.lengthInBytes ~/ 4);
}
