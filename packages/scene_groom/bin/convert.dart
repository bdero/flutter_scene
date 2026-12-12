import 'dart:io';
import 'dart:isolate';

/// Runs the package's offline Blender-based groom importers.
Future<void> main(List<String> arguments) async {
  if (arguments.length < 2 || arguments.contains('--help')) {
    stdout.writeln(
      'Usage: dart run scene_groom:convert INPUT OUTPUT [importer options]\n'
      'Formats: .abc and .usd/.usda/.usdc. Pass --metadata PATH for the sidecar.\n'
      'Set BLENDER_EXECUTABLE to override the Blender executable.',
    );
    if (!arguments.contains('--help')) exitCode = 64;
    return;
  }
  final extension = arguments.first.toLowerCase().split('.').last;
  final script = switch (extension) {
    'abc' => 'convert_alembic.py',
    'usd' || 'usda' || 'usdc' => 'convert_usd_groom.py',
    _ => null,
  };
  if (script == null) {
    stderr.writeln('Unsupported groom source. Expected Alembic or USD.');
    exitCode = 64;
    return;
  }
  final library = await Isolate.resolvePackageUri(
    Uri.parse('package:scene_groom/scene_groom.dart'),
  );
  if (library == null) {
    stderr.writeln('Could not resolve scene_groom conversion tools.');
    exitCode = 1;
    return;
  }
  final executable = Platform.environment['BLENDER_EXECUTABLE'] ?? 'blender';
  try {
    final process = await Process.start(executable, [
      '-b',
      '--python-exit-code',
      '1',
      '--python',
      library.resolve('../tool/$script').toFilePath(),
      '--',
      ...arguments,
    ], mode: ProcessStartMode.inheritStdio);
    exitCode = await process.exitCode;
  } on ProcessException catch (error) {
    stderr.writeln('Could not launch Blender ($executable): ${error.message}');
    exitCode = 69;
  }
}
