import 'package:scene_core/src/base/foundation.dart';

import 'decode_task.dart';

Future<R> runDecodeTask<M, R>(
  DecodeTask<M, R> task,
  M message, {
  String? debugLabel,
}) => compute(_run<M, R>, (task, message), debugLabel: debugLabel ?? task.name);

// Top level, so an isolate can be handed it.
R _run<M, R>((DecodeTask<M, R>, M) call) => call.$1.run(call.$2);

Future<bool> enableDecodeWorkers({
  required String scriptUrl,
  int? count,
}) async => false;

void disableDecodeWorkers() {}

bool get decodeWorkersEnabled => false;
