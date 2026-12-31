import '../importer/src/gltf/pack_document.dart';
import '../splats/splat_container_formats.dart';
import '../splats/splat_decode_task.dart';
import '../texture/basisu/basis_ktx2_task.dart';
import 'decode_task.dart';

/// Every task a decode worker can run, found by [DecodeTask.name].
///
/// A task used with `runDecodeTask` must be listed here, or the worker
/// answers that it does not know it and the work runs on the main thread.
const List<DecodeTask<Object?, Object?>> decodeWorkerTasks = [
  _Erased(GltfPackTask()),
  _Erased(StandardKtx2Task()),
  _Erased(SplatDecodeTask()),
  _Erased(ContainerSplatDecodeTask()),
];

// Lets tasks of different message and result types share one list.
class _Erased<M, R> extends DecodeTask<Object?, Object?> {
  const _Erased(this.task);

  final DecodeTask<M, R> task;

  @override
  String get name => task.name;

  @override
  Object? run(Object? message) => task.run(message as M);

  @override
  Object? encodeMessage(Object? message) => task.encodeMessage(message as M);

  @override
  Object? decodeMessage(Object? wire) => task.decodeMessage(wire);

  @override
  Object? encodeResult(Object? result) => task.encodeResult(result as R);

  @override
  Object? decodeResult(Object? wire) => task.decodeResult(wire);
}
