import 'dart:io';

/// Runs the `scene_3d` command [name] with [arguments].
Future<void> forward(String name, List<String> arguments) async {
  stderr.writeln(
    'scene3d is now scene_3d. Use `dart run scene_3d:$name` instead.',
  );
  final process = await Process.start(Platform.resolvedExecutable, [
    'run',
    'scene_3d:$name',
    ...arguments,
  ], mode: ProcessStartMode.inheritStdio);
  exitCode = await process.exitCode;
}
