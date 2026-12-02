import 'dart:async';
import 'dart:isolate';

Future<R> isolateCompute<M, R>(
  FutureOr<R> Function(M message) callback,
  M message, {
  String? debugLabel,
}) => Isolate.run(() => callback(message), debugName: debugLabel);
