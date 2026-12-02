import 'dart:async';

/// No isolates here, so the work runs after a turn of the event loop.
Future<R> isolateCompute<M, R>(
  FutureOr<R> Function(M message) callback,
  M message, {
  String? debugLabel,
}) async {
  await null;
  return callback(message);
}
