import 'dart:typed_data';

import 'package:flutter_scene/src/base/foundation.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/storage_buffer.dart';

/// 16-byte GPU indirect draw arguments (`vertexCount`, `instanceCount`,
/// `firstVertex`, `firstInstance`), matching Vulkan/Metal/WebGPU layouts.
class DrawIndirectArgs {
  const DrawIndirectArgs({
    required this.vertexCount,
    this.instanceCount = 1,
    this.firstVertex = 0,
    this.firstInstance = 0,
  });

  /// Byte size of one encoded struct.
  static const int byteSize = 16;

  final int vertexCount;
  final int instanceCount;
  final int firstVertex;
  final int firstInstance;

  /// Encodes this struct into little-endian bytes.
  Uint32List toUint32List() => Uint32List.fromList([
    vertexCount,
    instanceCount,
    firstVertex,
    firstInstance,
  ]);
}

/// 20-byte GPU indexed indirect draw arguments (`indexCount`, `instanceCount`,
/// `firstIndex`, `baseVertex`, `firstInstance`).
class DrawIndexedIndirectArgs {
  const DrawIndexedIndirectArgs({
    required this.indexCount,
    this.instanceCount = 1,
    this.firstIndex = 0,
    this.baseVertex = 0,
    this.firstInstance = 0,
  });

  /// Byte size of one encoded struct.
  static const int byteSize = 20;

  final int indexCount;
  final int instanceCount;
  final int firstIndex;
  final int baseVertex;
  final int firstInstance;

  /// Encodes this struct into little-endian bytes (`baseVertex` is signed int32).
  ByteData toByteData() => ByteData(byteSize)
    ..setUint32(0, indexCount, Endian.little)
    ..setUint32(4, instanceCount, Endian.little)
    ..setUint32(8, firstIndex, Endian.little)
    ..setInt32(12, baseVertex, Endian.little)
    ..setUint32(16, firstInstance, Endian.little);
}

/// 12-byte GPU indirect compute dispatch arguments (`workgroupCountX`,
/// `workgroupCountY`, `workgroupCountZ`).
/// {@category Rendering}
class DispatchIndirectArgs {
  const DispatchIndirectArgs({
    required this.workgroupCountX,
    this.workgroupCountY = 1,
    this.workgroupCountZ = 1,
  });

  /// Byte size of one encoded struct.
  static const int byteSize = 12;

  final int workgroupCountX;
  final int workgroupCountY;
  final int workgroupCountZ;

  /// Encodes this struct into little-endian bytes.
  Uint32List toUint32List() =>
      Uint32List.fromList([workgroupCountX, workgroupCountY, workgroupCountZ]);
}

/// A GPU storage buffer holding indirect compute dispatch (or internal indirect
/// draw) arguments.
///
/// Compute shaders can bind [storageBuffer] to update counts atomically on the
/// GPU, then pass [storageBuffer] to [ComputeDispatch.indirectBuffer] with zero
/// CPU readback.
/// {@category Rendering}
// TODO(indirect-draw-fallback-offset): internal direct-draw fallback currently
// caches only the record written at offset 0 and ignores indirectDrawOffset as
// well as firstVertex/firstIndex/baseVertex/firstInstance.
class IndirectDrawBuffer {
  IndirectDrawBuffer._(
    this.storageBuffer, {
    DrawIndirectArgs? drawArgs,
    DrawIndexedIndirectArgs? drawIndexedArgs,
    DispatchIndirectArgs? dispatchArgs,
  }) : _lastDrawArgs = drawArgs,
       _lastDrawIndexedArgs = drawIndexedArgs,
       _lastDispatchArgs = dispatchArgs;

  /// Allocates a buffer initialized with one [DrawIndirectArgs] record.
  @internal
  factory IndirectDrawBuffer.draw(DrawIndirectArgs args) =>
      IndirectDrawBuffer._(
        StorageBuffer.fromData(
          args.toUint32List(),
          elementStride: DrawIndirectArgs.byteSize,
        ),
        drawArgs: args,
      );

  /// Allocates a buffer initialized with one [DrawIndexedIndirectArgs] record.
  @internal
  factory IndirectDrawBuffer.drawIndexed(DrawIndexedIndirectArgs args) =>
      IndirectDrawBuffer._(
        StorageBuffer.fromData(
          args.toByteData(),
          elementStride: DrawIndexedIndirectArgs.byteSize,
        ),
        drawIndexedArgs: args,
      );

  /// Allocates a buffer initialized with one [DispatchIndirectArgs] record.
  factory IndirectDrawBuffer.dispatch(DispatchIndirectArgs args) =>
      IndirectDrawBuffer._(
        StorageBuffer.fromData(
          args.toUint32List(),
          elementStride: DispatchIndirectArgs.byteSize,
        ),
        dispatchArgs: args,
      );

  /// Underlying storage buffer bindable in compute passes and indirect calls.
  final StorageBuffer storageBuffer;

  DrawIndirectArgs? _lastDrawArgs;
  DrawIndexedIndirectArgs? _lastDrawIndexedArgs;
  DispatchIndirectArgs? _lastDispatchArgs;

  /// Most recent CPU-written non-indexed draw args (for direct-draw fallback).
  @internal
  DrawIndirectArgs? get lastDrawArgs => _lastDrawArgs;

  /// Most recent CPU-written indexed draw args (for direct-draw fallback).
  @internal
  DrawIndexedIndirectArgs? get lastDrawIndexedArgs => _lastDrawIndexedArgs;

  /// Most recent CPU-written dispatch args (for direct-dispatch fallback).
  @internal
  DispatchIndirectArgs? get lastDispatchArgs => _lastDispatchArgs;

  /// Backing GPU device buffer.
  @internal
  gpu.DeviceBuffer get deviceBuffer => storageBuffer.deviceBuffer;

  /// Overwrites a non-indexed indirect draw record at [offsetInBytes].
  @internal
  void resetDraw(DrawIndirectArgs args, {int offsetInBytes = 0}) {
    if (offsetInBytes == 0) _lastDrawArgs = args;
    storageBuffer.writeUint32(
      args.toUint32List(),
      offsetInBytes: offsetInBytes,
    );
  }

  /// Overwrites an indexed indirect draw record at [offsetInBytes].
  @internal
  void resetDrawIndexed(DrawIndexedIndirectArgs args, {int offsetInBytes = 0}) {
    if (offsetInBytes == 0) _lastDrawIndexedArgs = args;
    storageBuffer.writeBytes(args.toByteData(), offsetInBytes: offsetInBytes);
  }

  /// Overwrites an indirect compute dispatch record at [offsetInBytes].
  void resetDispatch(DispatchIndirectArgs args, {int offsetInBytes = 0}) {
    if (offsetInBytes == 0) _lastDispatchArgs = args;
    storageBuffer.writeUint32(
      args.toUint32List(),
      offsetInBytes: offsetInBytes,
    );
  }

  /// Releases the underlying GPU buffer.
  void dispose() => storageBuffer.dispose();
}
