import 'dart:io';
import 'dart:isolate';

/// What installing a starter template did.
enum StarterTemplateStatus {
  /// The template's files are in the project.
  installed,

  /// No template has the requested name.
  unknownTemplate,

  /// The project's entry point has been edited, and nothing was written.
  wouldOverwrite,

  /// The bundled templates could not be found.
  sourceMissing,
}

/// The outcome of [installStarterTemplate], with a line to print.
final class StarterTemplateResult {
  const StarterTemplateResult(this.status, this.message);

  final StarterTemplateStatus status;
  final String message;
}

/// The starter templates `flutter_scene:init --template` installs.
const List<String> starterTemplateNames = ['game'];

const String _agentsStart = '<!-- flutter_scene:start -->';
const String _agentsEnd = '<!-- flutter_scene:end -->';

// What `flutter create` leaves in lib/main.dart, which is safe to replace.
const String _stockAppMarker = "MyHomePage(title: 'Flutter Demo Home Page')";

/// Copies the starter template [name] into [projectRoot] and adds a
/// flutter_scene section to its `AGENTS.md`.
///
/// An entry point that is not the stock app `flutter create` writes is left
/// alone unless [force] is set.
Future<StarterTemplateResult> installStarterTemplate(
  String name, {
  Directory? projectRoot,
  Uri? templatesRoot,
  bool force = false,
}) async {
  if (!starterTemplateNames.contains(name)) {
    return StarterTemplateResult(
      StarterTemplateStatus.unknownTemplate,
      'No starter template is called "$name". The templates are '
      '${starterTemplateNames.join(', ')}.',
    );
  }
  final root = projectRoot ?? Directory.current;
  final templates = templatesRoot ?? await _resolveBundledTemplatesRoot();
  final source = templates == null
      ? null
      : File.fromUri(templates.resolve('$name/lib/main.dart'));
  if (source == null || !source.existsSync()) {
    return const StarterTemplateResult(
      StarterTemplateStatus.sourceMissing,
      'Could not locate the bundled flutter_scene starter templates.',
    );
  }

  final entry = File.fromUri(root.uri.resolve('lib/main.dart'));
  if (entry.existsSync() && !force) {
    final existing = entry.readAsStringSync();
    final replaceable =
        existing.trim().isEmpty ||
        existing.contains(_stockAppMarker) ||
        existing == source.readAsStringSync();
    if (!replaceable) {
      return const StarterTemplateResult(
        StarterTemplateStatus.wouldOverwrite,
        'lib/main.dart has been edited, so the starter was not written. Pass '
        '--force to replace it.',
      );
    }
  }
  entry.parent.createSync(recursive: true);
  entry.writeAsStringSync(source.readAsStringSync());

  final agents = File.fromUri(templates!.resolve('AGENTS.md'));
  final wroteAgents = agents.existsSync();
  if (wroteAgents) {
    _writeAgentsSection(
      File.fromUri(root.uri.resolve('AGENTS.md')),
      agents.readAsStringSync().trim(),
    );
  }

  return StarterTemplateResult(
    StarterTemplateStatus.installed,
    'Wrote the $name starter to lib/main.dart'
    '${wroteAgents ? ' and a flutter_scene section to AGENTS.md' : ''}. '
    'Run it with: dart run flutter_scene:dev run',
  );
}

// Adds [section] between the markers, replacing an earlier copy.
void _writeAgentsSection(File file, String section) {
  final block = '$_agentsStart\n$section\n$_agentsEnd\n';
  if (!file.existsSync()) {
    file.writeAsStringSync(block);
    return;
  }
  final existing = file.readAsStringSync();
  final start = existing.indexOf(_agentsStart);
  final end = existing.indexOf(_agentsEnd);
  if (start < 0 || end < start) {
    final gap = existing.isEmpty || existing.endsWith('\n\n')
        ? ''
        : (existing.endsWith('\n') ? '\n' : '\n\n');
    file.writeAsStringSync('$existing$gap$block');
    return;
  }
  var after = existing.substring(end + _agentsEnd.length);
  if (after.startsWith('\n')) after = after.substring(1);
  file.writeAsStringSync('${existing.substring(0, start)}$block$after');
}

Future<Uri?> _resolveBundledTemplatesRoot() async {
  final lib = await Isolate.resolvePackageUri(
    Uri.parse('package:flutter_scene/scene.dart'),
  );
  return lib?.resolve('../templates/');
}
