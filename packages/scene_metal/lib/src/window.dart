part of '../scene_metal.dart';

// AppKit and the root isolate share the platform thread in Flutter Zero.
final _host = DynamicLibrary.process();

/// Whether the current process is Scene’s macOS window host.
final bool isMetalWindowHost = _host.providesSymbol('SceneMetalOpenWindow');

final _openWindow = _host
    .lookupFunction<
      Pointer<objc.ObjCObjectImpl> Function(
        Pointer<objc.ObjCObjectImpl>,
        Int,
        Int,
        Pointer<Utf8>,
      ),
      Pointer<objc.ObjCObjectImpl> Function(
        Pointer<objc.ObjCObjectImpl>,
        int,
        int,
        Pointer<Utf8>,
      )
    >('SceneMetalOpenWindow');
final _closed = _host.lookupFunction<Bool Function(), bool Function()>(
  'SceneMetalClosed',
);
final _closeWindow = _host.lookupFunction<Void Function(), void Function()>(
  'SceneMetalCloseWindow',
);

/// Stops the native event loop after [run] finishes, including on failure.
/// The embedded runtime keeps running after the Dart entry point returns.
Future<void> runMetalApplication(Future<void> Function() run) async {
  final finish = _host.lookupFunction<Void Function(Int), void Function(int)>(
    'SceneMetalFinish',
  );
  var status = 1;
  try {
    await run();
    status = 0;
  } catch (error, stack) {
    stderr.writeln('$error\n$stack');
  } finally {
    finish(status);
  }
}

/// Runs in the Scene AppKit launcher. [draw] must submit one command buffer
/// writing the supplied color attachment and wait for completion. Neither
/// the texture nor the drawable may escape the frame.
Future<void> runMetalWindow({
  required MetalBackend backend,
  String title = 'Scene on Metal',
  required int width,
  required int height,
  required Future<void> Function(Texture color, Duration elapsed) draw,
  int? frameLimit,
}) async {
  RangeError.checkValueInInterval(width, 1, 16384);
  RangeError.checkValueInInterval(height, 1, 16384);
  if (frameLimit != null && frameLimit <= 0) {
    throw ArgumentError.value(frameLimit, 'frameLimit');
  }
  if (!isMetalWindowHost) {
    throw StateError('Windowed rendering requires the Scene AppKit launcher.');
  }
  final gpu = backend._context;
  final pointer = using(
    (arena) => _openWindow(
      gpu.device.ref.pointer,
      width,
      height,
      title.toNativeUtf8(allocator: arena),
    ),
  );
  if (pointer == nullptr) throw StateError('Could not open the Metal window');
  final layer = CAMetalLayer.fromRaw(raw.CAMetalLayer.fromPointer(pointer));
  final clock = Stopwatch()..start();
  var count = 0;
  try {
    while (!_closed() && (frameLimit == null || count < frameLimit)) {
      // The ffigen wrapper retains the drawable. Drain the autoreleased
      // reference before yielding to the Dart event loop.
      final drawable = objc.autoReleasePool(() => layer.nextDrawable());
      if (drawable == null) {
        await Future<void>.delayed(const Duration(milliseconds: 16));
        continue;
      }
      try {
        final color = objc.autoReleasePool(
          () => _Texture.drawable(gpu, drawable),
        );
        try {
          late Future<void> done;
          objc.autoReleasePool(() {
            done = draw(color, clock.elapsed);
          });
          await done;
          if (!color.presented) {
            throw StateError('No command wrote the drawable');
          }
          count++;
        } finally {
          backend.host.releaseTexture(color);
        }
      } finally {
        drawable.ref.release();
      }
      // Completion runs in a microtask. Yield to AppKit between frames so
      // window close, resize and quit events can reach the same thread.
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    stdout.writeln(
      'Presented $count frames directly to CAMetalLayer (pid $pid).',
    );
  } finally {
    _closeWindow();
  }
}
