import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/link_variants.dart'
    show shaderPlanReportPath;
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/plan_report.dart';

/// Reports what the last release or profile build planned for an app's
/// shader variants, from the plan its link hook
/// left behind.
Future<void> main(List<String> args) async {
  if (args.contains('-h') || args.contains('--help')) {
    stdout
      ..writeln('Usage: dart run flutter_scene:shaders [--check] [--json]')
      ..writeln()
      ..writeln(
        'Prints the shader plan of the last release or profile build: the '
        'material definitions and scene features the build found the app '
        'can reach, the content it read, the variants it built, and any it '
        'left out. Needs an app whose pubspec lists flutter_scene_generated/ '
        'under its assets (dart run flutter_scene:init adds it) and a '
        'release or profile build made since.',
      )
      ..writeln()
      ..writeln(
        '--check  exit non-zero when the build could not see part of what '
        'the app draws (a definition or a path that is not a constant), '
        'which makes it build more than the app needs, or left a variant '
        'out, so its draws use a generic shader.',
      )
      ..writeln('--json   print the plan as JSON.');
    return;
  }
  final file = _latestPlan();
  if (file == null) {
    stderr.writeln(
      'No shader plan found. Build the app in release or profile mode '
      'first, since debug builds run no link hooks. A build makes a plan '
      'for an app whose pubspec lists flutter_scene_generated/ under its '
      'assets, which dart run flutter_scene:init adds, and in a pub '
      'workspace the root pubspec names the app with shader_variants_app '
      'under the hooks user_defines for scene_world_3d.',
    );
    exitCode = 2;
    return;
  }
  final plan = (jsonDecode(file.readAsStringSync()) as Map)
      .cast<String, Object?>();
  if (args.contains('--json')) {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(plan));
  } else {
    stdout
      ..write(describeShaderPlan(plan))
      ..writeln()
      ..writeln('From ${file.path}');
  }
  if (args.contains('--check') &&
      (shaderPlanNotes(plan).isNotEmpty ||
          shaderPlanLeftOut(plan).isNotEmpty)) {
    exitCode = 1;
  }
}

// The most recent plan under the nearest .dart_tool that has one, looking
// up from the working directory, since a workspace keeps one at its root.
File? _latestPlan() {
  for (var dir = Directory.current.absolute; ; dir = dir.parent) {
    final builds = Directory.fromUri(
      dir.uri.resolve('.dart_tool/hooks_runner/shared/scene_world_3d/link/'),
    );
    if (builds.existsSync()) {
      File? latest;
      for (final build in builds.listSync().whereType<Directory>()) {
        final plan = File.fromUri(
          Uri.directory(build.path).resolve(shaderPlanReportPath),
        );
        if (!plan.existsSync()) continue;
        if (latest == null ||
            plan.lastModifiedSync().isAfter(latest.lastModifiedSync())) {
          latest = plan;
        }
      }
      if (latest != null) return latest;
    }
    if (dir.parent.path == dir.path) return null;
  }
}
