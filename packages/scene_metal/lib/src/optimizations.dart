part of '../scene_metal.dart';

/// Switches for comparing the macOS paths on the same command stream.
enum MetalOptimization {
  /// Ask macOS for interactive priority during synchronous frame production.
  qos,

  /// Keep discardable depth and multisample attachments in tile memory.
  memoryless,

  /// Retire an empty fence with the preceding submission on this queue.
  fences,

  /// Reuse the CPU view of a shared upload buffer.
  mapped,

  /// Reuse encoder state and change just the offset within a bound buffer.
  bindings,
}

final _currentThread = _host
    .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
      'pthread_self',
    );
final _startOverride = _host
    .lookupFunction<
      Pointer<Void> Function(Pointer<Void>, Uint32, Int32),
      Pointer<Void> Function(Pointer<Void>, int, int)
    >('pthread_override_qos_class_start_np');
final _endOverride = _host
    .lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
      'pthread_override_qos_class_end_np',
    );

// Dart isolates can move between worker threads at an await. Never leave a
// priority change on a worker while the frame waits for the GPU.
T _interactive<T>(T Function() produce) {
  const userInteractive = 0x21; // QOS_CLASS_USER_INTERACTIVE in sys/qos.h
  final token = _startOverride(_currentThread(), userInteractive, 0);
  if (token == nullptr) throw StateError('Cannot start frame QoS override');
  try {
    return produce();
  } finally {
    _endOverride(token);
  }
}
