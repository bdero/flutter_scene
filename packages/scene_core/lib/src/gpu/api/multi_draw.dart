part of '_gpu.dart';

/// A shared uint32 triangle index buffer and a dense list of indexed draws.
///
/// Each 20-byte record holds indexCount, instanceCount, firstIndex, signed
/// baseVertex and firstInstance. All offsets are in elements. If supplied,
/// the first uint32 of [count] selects the active prefix, clamped to
/// [capacity]. Without a count all records are active. Zero counts are legal.
///
/// Producers must keep referenced vertex and instance ranges in bounds.
/// All buffers are borrowed and must outlive the last submission.
final class IndexedDrawList {
  IndexedDrawList({
    required this.indices,
    required this.arguments,
    this.count,
  }) {
    _check(indices, 4);
    _check(arguments, stride);
    if (count != null) _check(count!, 4);
  }

  static const stride = 20;
  final BufferView indices;
  final BufferView arguments;
  final BufferView? count;
  int get capacity => arguments.lengthInBytes ~/ stride;

  static void _check(BufferView view, int unit) {
    if (!view.buffer.isValid) throw StateError('Released draw buffer');
    if (view.offsetInBytes < 0 ||
        view.offsetInBytes % 4 != 0 ||
        view.lengthInBytes <= 0 ||
        view.lengthInBytes % unit != 0 ||
        view.offsetInBytes + view.lengthInBytes > view.buffer.sizeInBytes) {
      throw ArgumentError(
        'Expected an aligned, in-bounds multiple of $unit bytes',
      );
    }
  }
}

/// Backend-specific resources for one indexed list. Reuse across frames on
/// the same ordered queue. Use separate objects for independent queues.
abstract base class GpuIndexedMultiDraw {
  /// Call after writing the arguments and before opening the render pass.
  /// Backends with a native packed draw API can leave this empty.
  void prepare(CommandBuffer commands) {}

  /// Issue the prepared triangle draws using the current pipeline, vertex
  /// streams and material bindings. The list supplies its own index buffer.
  void execute(RenderPass pass);

  /// Release backend scratch resources after the final submission completes.
  void dispose() {}
}

/// Whether the active backend can consume a GPU-sized indexed draw list.
bool get supportsIndexedMultiDraw => _backend.supportsIndexedMultiDraw;

GpuIndexedMultiDraw createIndexedMultiDraw(IndexedDrawList list) =>
    _backend.createIndexedMultiDraw(list);
