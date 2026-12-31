import 'dart:io';

import 'package:args/args.dart';

import 'source_convert.dart';

/// Runs the `convert` command with [arguments] and returns its exit code.
///
/// Converts each FBX or USD source named to a `.glb` beside it, stamped with
/// the source's hash, for committing next to the source.
int runConvertCommand(
  List<String> arguments, {
  StringSink? out,
  StringSink? err,
}) {
  final output = out ?? stdout;
  final errors = err ?? stderr;
  final parser = ArgParser()
    ..addOption(
      'output',
      abbr: 'o',
      help: 'Where to write the .glb. Only with one source.',
    )
    ..addOption(
      'blender',
      help:
          'The Blender executable to use. Defaults to '
          '\$$blenderEnvironmentVariable, then the usual install places.',
    )
    ..addFlag(
      'check',
      negatable: false,
      help: 'Convert nothing, and fail when a .glb is missing or stale.',
    )
    ..addFlag(
      'force',
      negatable: false,
      help: 'Convert even when the .glb is current.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final ArgResults results;
  try {
    results = parser.parse(arguments);
  } on FormatException catch (e) {
    errors.writeln(e.message);
    return 64;
  }
  final sources = results.rest;
  if (results['help'] as bool || sources.isEmpty) {
    output
      ..writeln(
        'Converts FBX and USD files to .glb with Blender '
        '$minimumBlenderMajor.0 or newer.',
      )
      ..writeln()
      ..writeln('Usage: dart run flutter_scene:convert <source> [<source>...]')
      ..writeln()
      ..writeln(parser.usage);
    return sources.isEmpty && !(results['help'] as bool) ? 64 : 0;
  }
  final explicitOutput = results['output'] as String?;
  if (explicitOutput != null && sources.length != 1) {
    errors.writeln('--output takes one source, and ${sources.length} came.');
    return 64;
  }
  final check = results['check'] as bool;
  final force = results['force'] as bool;

  BlenderInstall? blender;
  var failures = 0;
  for (final path in sources) {
    final source = File(path);
    if (!isConvertibleSource(path)) {
      errors.writeln(
        '$path is not a source this converts '
        '(${convertibleSourceExtensions.join(', ')}).',
      );
      failures++;
      continue;
    }
    if (!source.existsSync()) {
      errors.writeln('$path does not exist.');
      failures++;
      continue;
    }
    final glb = File(explicitOutput ?? convertedGlbPath(path));
    final state = convertedGlbState(source, glb);
    if (check) {
      if (state == ConvertedGlbState.current) {
        output.writeln('${glb.path} is current.');
      } else {
        errors.writeln(
          '${glb.path} is ${state.name}. Run `dart run flutter_scene:convert '
          '$path` and commit the result.',
        );
        failures++;
      }
      continue;
    }
    if (state == ConvertedGlbState.current && !force) {
      output.writeln('${glb.path} is current.');
      continue;
    }
    try {
      if (blender == null) {
        final skipped = <String>[];
        blender = findBlender(
          explicit: results['blender'] as String?,
          onSkip: skipped.add,
        );
        if (blender == null) {
          errors.writeln(
            'No Blender $minimumBlenderMajor.0 or newer was found. '
            '${skipped.join(' ')}${skipped.isEmpty ? '' : ' '}'
            'Install it, or pass --blender or set '
            '$blenderEnvironmentVariable to its executable.',
          );
          return 69;
        }
      }
      final stamp = convertSourceToGlb(
        source,
        glb,
        blender: blender,
        log: output.writeln,
      );
      output.writeln(
        'Wrote ${glb.path} (${glb.lengthSync()} bytes, source sha256 '
        '${stamp.sha256.substring(0, 12)}). Commit it beside $path.',
      );
    } on SourceConversionException catch (e) {
      errors.writeln(e.message);
      failures++;
    }
  }
  return failures == 0 ? 0 : 1;
}
