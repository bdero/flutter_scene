import 'dart:io';
import 'dart:isolate';

import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

/// What installing a starter template did.
enum StarterTemplateStatus {
  /// The template's files are in the project.
  installed,

  /// No template has the requested name.
  unknownTemplate,

  /// Files the template would replace have been edited, and nothing was
  /// written.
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

const String _agentsStart = '<!-- flutter_scene:start -->';
const String _agentsEnd = '<!-- flutter_scene:end -->';

// What `flutter create` leaves in lib/main.dart, which is safe to replace.
const String _stockAppMarker = "MyHomePage(title: 'Flutter Demo Home Page')";

/// The names of the starter templates `flutter_scene:init --template`
/// installs, sorted. Empty when the bundled templates cannot be found.
Future<List<String>> starterTemplateNames({Uri? templatesRoot}) async {
  final root = templatesRoot ?? await _resolveBundledTemplatesRoot();
  if (root == null) return const [];
  final directory = Directory.fromUri(root);
  if (!directory.existsSync()) return const [];
  final names = <String>[
    for (final entry in directory.listSync())
      if (entry is Directory &&
          File.fromUri(entry.uri.resolve('lib/main.dart')).existsSync())
        entry.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty),
  ];
  return names..sort();
}

/// Copies the starter template [name] into [projectRoot] and adds a
/// flutter_scene section to its `AGENTS.md`.
///
/// A file the template would replace is left alone when it has been edited,
/// and then nothing is written, unless [force] is set. The stock entry point
/// `flutter create` writes counts as unedited.
Future<StarterTemplateResult> installStarterTemplate(
  String name, {
  Directory? projectRoot,
  Uri? templatesRoot,
  bool force = false,
}) async {
  final templates = templatesRoot ?? await _resolveBundledTemplatesRoot();
  final names = await starterTemplateNames(templatesRoot: templates);
  if (templates == null || names.isEmpty) {
    return const StarterTemplateResult(
      StarterTemplateStatus.sourceMissing,
      'Could not locate the bundled flutter_scene starter templates.',
    );
  }
  if (!names.contains(name)) {
    return StarterTemplateResult(
      StarterTemplateStatus.unknownTemplate,
      'No starter template is called "$name". The templates are '
      '${names.join(', ')}.',
    );
  }

  final root = projectRoot ?? Directory.current;
  final source = Directory.fromUri(templates.resolve('$name/'));
  final base = source.uri.toFilePath();
  final files = <({File from, File to, String path})>[
    for (final entity in source.listSync(recursive: true))
      if (entity is File && !entity.path.endsWith(_manifestName))
        (
          from: entity,
          to: File.fromUri(
            root.uri.resolve(entity.uri.toFilePath().substring(base.length)),
          ),
          path: Uri.file(
            entity.uri.toFilePath().substring(base.length),
          ).pathSegments.join('/'),
        ),
  ]..sort((a, b) => a.path.compareTo(b.path));

  if (!force) {
    final edited = [
      for (final file in files)
        if (_isEdited(file.to, file.from, file.path)) file.path,
    ];
    if (edited.isNotEmpty) {
      return StarterTemplateResult(
        StarterTemplateStatus.wouldOverwrite,
        '${edited.join(', ')} ${edited.length == 1 ? 'has' : 'have'} been '
        'edited, so the starter was not written. Pass --force to replace '
        '${edited.length == 1 ? 'it' : 'them'}.',
      );
    }
  }
  for (final file in files) {
    file.to.parent.createSync(recursive: true);
    file.to.writeAsBytesSync(file.from.readAsBytesSync());
  }

  final added = _addDependencies(
    File.fromUri(root.uri.resolve('pubspec.yaml')),
    File.fromUri(source.uri.resolve(_manifestName)),
  );

  final agents = File.fromUri(templates.resolve('AGENTS.md'));
  final wroteAgents = agents.existsSync();
  if (wroteAgents) {
    _writeAgentsSection(
      File.fromUri(root.uri.resolve('AGENTS.md')),
      agents.readAsStringSync().trim(),
    );
  }

  return StarterTemplateResult(
    StarterTemplateStatus.installed,
    'Wrote the $name starter (${files.map((file) => file.path).join(', ')})'
    '${wroteAgents ? ' and a flutter_scene section to AGENTS.md' : ''}.'
    '${added.isEmpty ? '' : ' Added ${added.join(', ')} to pubspec.yaml.'} '
    'Run it with: dart run flutter_scene:dev run',
  );
}

// A template's own settings, read here and never copied into the project.
const String _manifestName = 'template.yaml';

// Adds the packages [manifest] lists under `dependencies` to [pubspec],
// leaving any the project already depends on. Returns the names added.
List<String> _addDependencies(File pubspec, File manifest) {
  if (!manifest.existsSync() || !pubspec.existsSync()) return const [];
  final wanted = loadYaml(manifest.readAsStringSync());
  if (wanted is! YamlMap || wanted['dependencies'] is! YamlMap) return const [];
  final editor = YamlEditor(pubspec.readAsStringSync());
  final current = editor.parseAt(['dependencies'], orElse: () => YamlMap());
  if (current is! YamlMap) return const [];
  final added = <String>[];
  for (final entry in (wanted['dependencies'] as YamlMap).entries) {
    final name = entry.key as String;
    if (current.containsKey(name)) continue;
    editor.update(['dependencies', name], entry.value);
    added.add(name);
  }
  if (added.isNotEmpty) pubspec.writeAsStringSync(editor.toString());
  return added;
}

// Whether [target] holds work the template [source] would destroy.
bool _isEdited(File target, File source, String path) {
  if (!target.existsSync()) return false;
  final existing = target.readAsStringSync();
  if (existing.trim().isEmpty) return false;
  if (existing == source.readAsStringSync()) return false;
  return path != 'lib/main.dart' || !existing.contains(_stockAppMarker);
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
