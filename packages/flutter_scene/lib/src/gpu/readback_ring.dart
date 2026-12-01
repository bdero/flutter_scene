import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ErrorDescription, FlutterError, FlutterErrorDetails, internal;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/storage_buffer.dart';

/// Callback invoked when a non-blocking GPU readback finishes.
/// {@category Rendering}
typedef GpuReadbackCallback = void Function(Uint8List bytes, int frameIndex);

/// Callback invoked when a non-blocking GPU readback fails.
/// {@category Rendering}
typedef GpuReadbackErrorCallback =
    void Function(Object error, StackTrace stackTrace, int frameIndex);

/// Triple-buffered (configurable) non-blocking GPU buffer readback ring.
///
/// Designed for continuous per-frame readbacks (such as GPU picking results or
/// streaming GPU-synthesized PCM audio) without stalling the render loop: when
/// all [maxInFlight] slots are busy, new requests drop cleanly and increment
/// [droppedCount] instead of queuing unboundedly.
/// {@category Rendering}
class GpuReadbackRing {
  /// Creates a readback ring for chunks of [byteLength] bytes with up to
  /// [maxInFlight] concurrent async readbacks (defaults to 3).
  GpuReadbackRing({
    required this.byteLength,
    this.maxInFlight = 3,
    this.onData,
    this.onError,
  }) {
    if (byteLength <= 0) {
      throw ArgumentError.value(byteLength, 'byteLength', 'must be positive');
    }
    if (maxInFlight <= 0) {
      throw ArgumentError.value(maxInFlight, 'maxInFlight', 'must be positive');
    }
  }

  /// Bytes read per request.
  final int byteLength;

  /// Maximum concurrent in-flight readbacks before dropping new requests.
  final int maxInFlight;

  /// Optional callback invoked whenever a newer frame's bytes arrive.
  final GpuReadbackCallback? onData;

  /// Optional callback invoked when a readback throws synchronously or
  /// asynchronously. When null, failures are reported through
  /// [FlutterError.reportError] instead of being swallowed silently.
  final GpuReadbackErrorCallback? onError;

  int _inFlight = 0;
  int _droppedCount = 0;
  int _completedCount = 0;
  int _errorCount = 0;
  int _latestFrame = -1;
  Uint8List? _latestBytes;
  bool _disposed = false;

  /// Number of readbacks currently awaiting GPU completion.
  int get inFlightCount => _inFlight;

  /// Number of requests skipped because [maxInFlight] slots were busy.
  int get droppedCount => _droppedCount;

  /// Total completed readbacks delivered to this ring.
  int get completedCount => _completedCount;

  /// Total readbacks that failed with an error.
  int get errorCount => _errorCount;

  /// Frame index of [latestBytes], or `-1` before any readback finishes.
  int get latestFrame => _latestFrame;

  /// Most recently completed readback bytes, or null before the first arrives.
  Uint8List? get latestBytes => _latestBytes;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  /// Requests an async readback from [source] at [offsetInBytes] tagged with
  /// [frameIndex]. Returns true if scheduled, or false if all slots are busy
  /// (or if the ring is disposed).
  bool request(
    StorageBuffer source, {
    int offsetInBytes = 0,
    int frameIndex = 0,
  }) => requestBuffer(
    source.deviceBuffer,
    offsetInBytes: offsetInBytes,
    frameIndex: frameIndex,
  );

  /// Requests an async readback of [texture] at [mipLevel] and [slice] tagged
  /// with [frameIndex].
  bool requestTexture(
    gpu.Texture texture, {
    int mipLevel = 0,
    int slice = 0,
    int frameIndex = 0,
  }) => requestCustom(
    () => gpu.readTextureAsync(texture, mipLevel: mipLevel, slice: slice),
    frameIndex: frameIndex,
  );

  /// Requests an async readback directly from a raw [gpu.DeviceBuffer].
  @internal
  bool requestBuffer(
    gpu.DeviceBuffer buffer, {
    int offsetInBytes = 0,
    int frameIndex = 0,
  }) => requestCustom(
    () => gpu.readBufferAsync(
      buffer,
      offsetInBytes: offsetInBytes,
      lengthInBytes: byteLength,
    ),
    frameIndex: frameIndex,
  );

  /// Requests an async readback from a custom reader closure (such as a
  /// texture readback or multi-slice staging copy) tagged with [frameIndex].
  bool requestCustom(Future<Uint8List> Function() read, {int frameIndex = 0}) {
    if (_disposed) return false;
    if (_inFlight >= maxInFlight) {
      _droppedCount++;
      return false;
    }
    _inFlight++;
    unawaited(
      Future<Uint8List>.sync(read).then(
        (bytes) {
          _inFlight--;
          if (_disposed) return;
          _completedCount++;
          if (frameIndex >= _latestFrame) {
            _latestFrame = frameIndex;
            _latestBytes = bytes;
            onData?.call(bytes, frameIndex);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          _inFlight--;
          if (_disposed) return;
          _errorCount++;
          final handler = onError;
          if (handler != null) {
            handler(error, stackTrace, frameIndex);
          } else {
            FlutterError.reportError(
              FlutterErrorDetails(
                exception: error,
                stack: stackTrace,
                library: 'flutter_scene',
                context: ErrorDescription(
                  'during async GPU readback for frame $frameIndex',
                ),
              ),
            );
          }
        },
      ),
    );
    return true;
  }

  /// Stops accepting new requests and ignores late completions.
  void dispose() {
    _disposed = true;
    _latestBytes = null;
  }
}
