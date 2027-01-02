import 'dart:io';
import 'dart:isolate';

import 'package:args/args.dart';

/// Runs the `decode_worker` command with [arguments] and returns its exit
/// code. Compiles the engine's decode worker to a script a web page serves.
Future<int> runDecodeWorkerCommand(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'output',
      abbr: 'o',
      defaultsTo: 'web/decode_worker.dart.js',
      help: 'Where to write the script.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final ArgResults results;
  try {
    results = parser.parse(arguments);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    return 64;
  }
  if (results['help'] as bool) {
    stdout
      ..writeln(
        'Compiles the decode worker, which a web page runs so that loading '
        'a model does not stall its frames.',
      )
      ..writeln()
      ..writeln('Usage: dart run flutter_scene:decode_worker [--output <file>]')
      ..writeln()
      ..writeln(parser.usage)
      ..writeln()
      ..writeln(
        'Serve the script beside the page and call enableDecodeWorkers() at '
        'startup.',
      );
    return 0;
  }
  final entry = await Isolate.resolvePackageUri(
    Uri.parse('package:scene_3d/decode_worker.dart'),
  );
  if (entry == null) {
    stderr.writeln('Could not find package:scene_3d/decode_worker.dart.');
    return 70;
  }
  // The entry point lives in the engine's package, which has no package
  // configuration of its own once it is a dependency, so the compiler is
  // pointed at the one this command runs under.
  final packages = await Isolate.packageConfig;
  final output = File(results['output'] as String);
  output.parent.createSync(recursive: true);
  // The compiler ships with the SDK this command runs on, a Flutter SDK's
  // bundled one included.
  final result = await Process.run(Platform.resolvedExecutable, [
    'compile',
    'js',
    '-O2',
    '--no-source-maps',
    '-Ddart.vm.product=true',
    if (packages != null) '--packages=${packages.toFilePath()}',
    '-o',
    output.path,
    entry.toFilePath(),
  ]);
  if (result.exitCode != 0) {
    stderr
      ..writeln('The decode worker did not compile.')
      ..write(result.stdout)
      ..write(result.stderr);
    return 1;
  }
  // The compiler writes a dependency list beside the script, which a page
  // does not serve.
  final deps = File('${output.path}.deps');
  if (deps.existsSync()) deps.deleteSync();
  stdout.writeln('Wrote ${output.path} (${output.lengthSync()} bytes).');
  return 0;
}
