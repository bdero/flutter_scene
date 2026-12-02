import 'dart:typed_data';

import 'package:flutter_scene/src/base/foundation.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// A typed, GPU-resident storage buffer for compute shaders and zero-copy
/// vertex, instance, or shader reads.
///
/// Wraps an underlying GPU buffer with 4-byte-aligned uploads and explicit
/// element stride metadata. Hand it directly to
/// `RenderPassContext.dispatchCompute`, `ShaderMaterial`, or `GpuReadbackRing`.
/// {@category Rendering}
class StorageBuffer {
  StorageBuffer._(
    this._buffer, {
    required this.byteLength,
    required this.elementStride,
    required this.hostVisible,
  });

  /// Allocates an uninitialized storage buffer of [byteLength] bytes (rounded
  /// up internally to a 4-byte multiple).
  factory StorageBuffer.allocate({
    required int byteLength,
    int elementStride = 4,
    bool hostVisible = true,
  }) {
    if (byteLength <= 0) {
      throw ArgumentError.value(byteLength, 'byteLength', 'must be positive');
    }
    if (elementStride < 0) {
      throw ArgumentError.value(
        elementStride,
        'elementStride',
        'must be non-negative',
      );
    }
    final alignedBytes = (byteLength + 3) & ~3;
    final buffer = gpu.createStorageDeviceBuffer(
      hostVisible ? gpu.StorageMode.hostVisible : gpu.StorageMode.devicePrivate,
      alignedBytes,
    );
    return StorageBuffer._(
      buffer,
      byteLength: byteLength,
      elementStride: elementStride,
      hostVisible: hostVisible,
    );
  }

  /// Allocates a host-visible storage buffer initialized with [data].
  factory StorageBuffer.fromData(TypedData data, {int elementStride = 4}) {
    final byteLength = data.lengthInBytes;
    if (byteLength <= 0) {
      throw ArgumentError.value(data, 'data', 'must be non-empty');
    }
    final storage = StorageBuffer.allocate(
      byteLength: byteLength,
      elementStride: elementStride,
      hostVisible: true,
    );
    storage.writeBytes(data);
    return storage;
  }

  final gpu.DeviceBuffer _buffer;
  bool _disposed = false;

  /// Logical size of the buffer in bytes.
  final int byteLength;

  /// Bytes per element (0 for unstructured raw byte storage).
  final int elementStride;

  /// Whether CPU writes via [writeBytes]/[writeFloat32]/[writeUint32] are
  /// permitted.
  final bool hostVisible;

  /// Number of whole elements fitting in [byteLength], or 0 when
  /// [elementStride] is 0.
  int get elementCount => elementStride > 0 ? byteLength ~/ elementStride : 0;

  /// Whether the underlying GPU buffer has not been disposed.
  bool get isValid => !_disposed;

  /// The backing GPU device buffer.
  @internal
  gpu.DeviceBuffer get deviceBuffer {
    _checkValid();
    return _buffer;
  }

  /// Returns a [gpu.BufferView] spanning `[offsetInBytes, offsetInBytes + lengthInBytes)`.
  ///
  /// When [lengthInBytes] is omitted, covers the remainder of [byteLength].
  @internal
  gpu.BufferView asBufferView({int offsetInBytes = 0, int? lengthInBytes}) {
    _checkValid();
    final length = lengthInBytes ?? (byteLength - offsetInBytes);
    if (offsetInBytes < 0 ||
        length <= 0 ||
        offsetInBytes + length > byteLength) {
      throw RangeError(
        'StorageBuffer view [$offsetInBytes, ${offsetInBytes + length}) '
        'is outside [0, $byteLength).',
      );
    }
    return gpu.BufferView(
      _buffer,
      offsetInBytes: offsetInBytes,
      lengthInBytes: length,
    );
  }

  /// Uploads raw bytes from [data] starting at [offsetInBytes].
  void writeBytes(TypedData data, {int offsetInBytes = 0}) {
    _checkValid();
    if (!hostVisible) {
      throw StateError(
        'Cannot write CPU data to a device-private StorageBuffer.',
      );
    }
    final length = data.lengthInBytes;
    if (offsetInBytes < 0 || offsetInBytes + length > byteLength) {
      throw RangeError(
        'Write of $length bytes at $offsetInBytes exceeds '
        'StorageBuffer size $byteLength.',
      );
    }
    if ((offsetInBytes & 3) != 0) {
      throw ArgumentError.value(
        offsetInBytes,
        'offsetInBytes',
        'must be 4-byte aligned',
      );
    }
    if ((length & 3) != 0) {
      throw ArgumentError.value(
        length,
        'data.lengthInBytes',
        'must be a multiple of 4',
      );
    }
    gpu.writeStorageData(
      _buffer,
      data,
      destinationOffsetInBytes: offsetInBytes,
    );
    _buffer.flush(offsetInBytes: offsetInBytes, lengthInBytes: length);
  }

  /// Uploads 32-bit float values starting at [offsetInBytes].
  void writeFloat32(Float32List values, {int offsetInBytes = 0}) =>
      writeBytes(values, offsetInBytes: offsetInBytes);

  /// Uploads 32-bit unsigned integer values starting at [offsetInBytes].
  void writeUint32(Uint32List values, {int offsetInBytes = 0}) =>
      writeBytes(values, offsetInBytes: offsetInBytes);

  /// Releases the underlying GPU buffer.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    gpu.gpuHost.releaseBuffer(_buffer);
  }

  void _checkValid() {
    if (_disposed) {
      throw StateError('StorageBuffer has been disposed.');
    }
  }
}
