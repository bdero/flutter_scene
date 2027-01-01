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

  /// The starters package is not in the project and could not be fetched.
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

/// The package the starter games ship in.
const String startersPackage = 'flutter_scene_starters';

/// The names of the starter templates `flutter_scene:init --template`
/// installs, sorted. Empty when [templatesRoot] is not given and the project
/// does not have the starters package.
Future<List<String>> starterTemplateNames({Uri? templatesRoot}) async {
  final root = templatesRoot ?? await locateStarterPackage();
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

/// Downloads the starters package into a directory and returns its
/// `templates/`, or a line saying why it could not.
typedef StarterFetcher =
    Future<({Uri? templates, String? error})> Function(Directory into);

/// Copies the starter template [name] into [projectRoot] and adds a
/// flutter_scene section to its `AGENTS.md`.
///
/// The templates come from [templatesRoot], else from where [locate] finds
/// the starters package in the project, else from a copy [fetch] downloads
/// and this deletes again.
///
/// A file the template would replace is left alone when it has been edited,
/// and then nothing is written, unless [force] is set. The stock entry point
/// `flutter create` writes counts as unedited.
Future<StarterTemplateResult> installStarterTemplate(
  String name, {
  Directory? projectRoot,
  Uri? templatesRoot,
  bool force = false,
  Future<Uri?> Function() locate = locateStarterPackage,
  StarterFetcher fetch = fetchStarterPackage,
}) async {
  final local = templatesRoot ?? await locate();
  if (local != null) {
    return _install(name, local, projectRoot: projectRoot, force: force);
  }
  final scratch = Directory.systemTemp.createTempSync(startersPackage);
  try {
    final fetched = await fetch(scratch);
    final templates = fetched.templates;
    if (templates == null) {
      return StarterTemplateResult(
        StarterTemplateStatus.sourceMissing,
        fetched.error ?? 'Could not fetch $startersPackage.',
      );
    }
    return await _install(
      name,
      templates,
      projectRoot: projectRoot,
      force: force,
    );
  } finally {
    scratch.deleteSync(recursive: true);
  }
}

/// The versions of the starters package that run on flutter_scene
/// [engineVersion], as a pub constraint. They share its major and minor, and
/// none is newer than it.
String starterVersionsFor(String engineVersion) {
  final core = engineVersion.split(RegExp('[-+]')).first.split('.');
  final first = '${core[0]}.${core[1]}.0';
  // Only a prerelease engine takes prerelease starters.
  final floor = engineVersion.contains('-') ? '$first-0' : first;
  return '>=$floor <=$engineVersion';
}

/// Downloads the release of the starters package that matches the project's
/// flutter_scene into [into], with `dart pub unpack`.
Future<({Uri? templates, String? error})> fetchStarterPackage(
  Directory into,
) async {
  final engine = await _engineVersion();
  if (engine == null) {
    return (
      templates: null,
      error:
          'Could not read the version of flutter_scene this project uses, '
          'to pick the $startersPackage release that matches it.',
    );
  }
  final wanted = '$startersPackage@${starterVersionsFor(engine)}';
  final ProcessResult pub;
  try {
    pub = await Process.run(Platform.resolvedExecutable, [
      'pub',
      'unpack',
      wanted,
      '--no-resolve',
      '--output',
      into.path,
    ]);
  } on ProcessException catch (error) {
    return (templates: null, error: _fetchFailed(wanted, error.message));
  }
  final unpacked = into.existsSync()
      ? into.listSync().whereType<Directory>().where(
          (directory) => directory.uri.pathSegments
              .lastWhere((segment) => segment.isNotEmpty)
              .startsWith('$startersPackage-'),
        )
      : const <Directory>[];
  if (pub.exitCode != 0 || unpacked.isEmpty) {
    final said = '${pub.stderr}'.trim().split('\n').last.trim();
    return (templates: null, error: _fetchFailed(wanted, said));
  }
  return (templates: unpacked.first.uri.resolve('templates/'), error: null);
}

// [why] is the line pub gave, which may or may not end its sentence.
String _fetchFailed(String wanted, String why) {
  final reason = why.isEmpty || why.endsWith('.') ? why : '$why.';
  return 'Could not fetch $wanted.${reason.isEmpty ? '' : ' $reason'} The '
      'starter games ship in that package, which init downloads from '
      'pub.dev. Check the connection, or add $startersPackage to '
      'dev_dependencies and run this again.';
}

Future<StarterTemplateResult> _install(
  String name,
  Uri templates, {
  Directory? projectRoot,
  required bool force,
}) async {
  final names = await starterTemplateNames(templatesRoot: templates);
  if (names.isEmpty) {
    return const StarterTemplateResult(
      StarterTemplateStatus.sourceMissing,
      'The $startersPackage package holds no starter games.',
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

  final manifest = _readManifest(
    File.fromUri(source.uri.resolve(_manifestName)),
  );
  final added = _applyManifest(
    File.fromUri(root.uri.resolve('pubspec.yaml')),
    manifest,
  );
  final scripts = _addWebScripts(
    File.fromUri(root.uri.resolve('web/index.html')),
    manifest,
  );

  final agents = File.fromUri(templates.resolve('AGENTS.md'));
  final wroteAgents = agents.existsSync();
  if (wroteAgents) {
    _writeAgentsSection(
      File.fromUri(root.uri.resolve('AGENTS.md')),
      agents.readAsStringSync().trim(),
    );
  }

  // A folder of assets is named once, however many files it holds.
  final wrote = {
    for (final file in files)
      file.path.startsWith('assets/')
          ? file.path.substring(0, file.path.lastIndexOf('/') + 1)
          : file.path,
  };
  return StarterTemplateResult(
    StarterTemplateStatus.installed,
    'Wrote the $name starter (${wrote.join(', ')})'
    '${wroteAgents ? ' and a flutter_scene section to AGENTS.md' : ''}.'
    '${added.isEmpty ? '' : ' Added ${added.join(', ')} to pubspec.yaml.'}'
    '${scripts.added.isEmpty ? '' : ' Added ${scripts.added.join(', ')} to '
              'web/index.html.'}'
    '${scripts.missing.isEmpty ? '' : ' To play it on the web, load '
              '${scripts.missing.join(', ')} in the head of web/index.html.'} '
    'Run it with: dart run flutter_scene:dev run',
  );
}

// A template's own settings, read here and never copied into the project.
const String _manifestName = 'template.yaml';

YamlMap _readManifest(File manifest) {
  if (!manifest.existsSync()) return YamlMap();
  final content = loadYaml(manifest.readAsStringSync());
  return content is YamlMap ? content : YamlMap();
}

// Loads the manifest's `web_scripts` in the head of [page], which some
// packages need on the web. Returns the ones added, and the ones a page that
// is absent or has no head still needs.
({List<String> added, List<String> missing}) _addWebScripts(
  File page,
  YamlMap wanted,
) {
  final scripts = [...?_listOf(wanted['web_scripts'])?.whereType<String>()];
  final html = page.existsSync() ? page.readAsStringSync() : '';
  final missing = [
    for (final script in scripts)
      if (!html.contains(script)) script,
  ];
  final head = RegExp(r'^([ \t]*)</head>', multiLine: true).firstMatch(html);
  if (missing.isEmpty || head == null) {
    return (added: const [], missing: missing);
  }
  final tags = [
    for (final script in missing)
      '${head[1]}  <script src="$script" defer></script>\n',
  ].join();
  page.writeAsStringSync(html.replaceRange(head.start, head.start, tags));
  return (added: missing, missing: const []);
}

// Applies [wanted], a manifest, to [pubspec] and returns what was added.
// `dependencies` names packages, `assets` names entries for `flutter.assets`,
// and `fonts` lists families for `flutter.fonts`. Anything the project already
// has is left as it is.
List<String> _applyManifest(File pubspec, YamlMap wanted) {
  if (!pubspec.existsSync()) return const [];
  final editor = YamlEditor(pubspec.readAsStringSync());
  final added = <String>[];

  final packages = wanted['dependencies'];
  final current = editor.parseAt(['dependencies'], orElse: () => YamlMap());
  if (packages is YamlMap && current is YamlMap) {
    for (final entry in packages.entries) {
      final name = entry.key as String;
      if (current.containsKey(name)) continue;
      editor.update(['dependencies', name], entry.value);
      added.add(name);
    }
  }

  String? assetName(Object entry) => entry is String ? entry : null;
  String? familyName(Object entry) =>
      entry is Map ? entry['family'] as String? : null;
  final assets = [...?_listOf(wanted['assets'])];
  final fonts = [...?_listOf(wanted['fonts'])];
  if (assets.isNotEmpty || fonts.isNotEmpty) {
    final missing = YamlScalar.wrap(null);
    final flutter = editor.parseAt(['flutter'], orElse: () => missing);
    if (flutter is YamlMap) {
      added.addAll(_appendMissing(editor, 'assets', assets, assetName));
      added.addAll(_appendMissing(editor, 'fonts', fonts, familyName));
    } else {
      // An empty map can only be written inline, and what is added to it
      // would stay inline, so the section is written whole.
      editor.update(
        ['flutter'],
        _block({
          if (assets.isNotEmpty) 'assets': assets,
          if (fonts.isNotEmpty) 'fonts': fonts,
        }),
      );
      added.addAll(assets.map(assetName).nonNulls);
      added.addAll(fonts.map(familyName).nonNulls);
    }
  }

  if (added.isNotEmpty) pubspec.writeAsStringSync(editor.toString());
  return added;
}

List<Object>? _listOf(Object? node) =>
    node is YamlList ? [for (final entry in node) entry as Object] : null;

// Written one entry a line, as a hand-edited pubspec is.
YamlNode _block(Object value) =>
    wrapAsYamlNode(value, collectionStyle: CollectionStyle.BLOCK);

// Appends each of [wanted] to the list at `flutter.<key>` unless an entry
// with the same [nameOf] is there. Returns the names appended.
List<String> _appendMissing(
  YamlEditor editor,
  String key,
  List<Object> wanted,
  String? Function(Object entry) nameOf,
) {
  final path = ['flutter', key];
  final list = editor.parseAt(path, orElse: () => YamlList());
  if (list is! YamlList) return const [];
  final present = {for (final entry in list) nameOf(entry as Object)};
  final missing = <Object>[];
  final added = <String>[];
  for (final entry in wanted) {
    final name = nameOf(entry);
    if (name == null || !present.add(name)) continue;
    missing.add(entry);
    added.add(name);
  }
  if (missing.isEmpty) return added;
  if (list.isEmpty) {
    editor.update(path, _block(missing));
    return added;
  }
  // Put first, in reverse at one index. Appending after an entry that is a
  // mapping makes yaml_edit write into the key that follows the list.
  for (final entry in missing.reversed) {
    editor.insertIntoList(path, 0, _block(entry));
  }
  return added;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// Whether [target] holds work the template [source] would destroy.
bool _isEdited(File target, File source, String path) {
  if (!target.existsSync()) return false;
  final bytes = target.readAsBytesSync();
  if (_sameBytes(bytes, source.readAsBytesSync())) return false;
  // A font or other binary file that differs is someone's own.
  if (!path.endsWith('.dart')) return bytes.isNotEmpty;
  final existing = target.readAsStringSync();
  if (existing.trim().isEmpty) return false;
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

/// The starters package's `templates/` when the project has the package, as
/// a dependency or beside it in a workspace, and null otherwise.
Future<Uri?> locateStarterPackage() async {
  final lib = await Isolate.resolvePackageUri(
    Uri.parse('package:$startersPackage/'),
  );
  final templates = lib?.resolve('../templates/');
  if (templates == null) return null;
  return Directory.fromUri(templates).existsSync() ? templates : null;
}

// The version of the flutter_scene package this program is running from.
Future<String?> _engineVersion() async {
  final lib = await Isolate.resolvePackageUri(
    Uri.parse('package:flutter_scene/scene.dart'),
  );
  if (lib == null) return null;
  final pubspec = File.fromUri(lib.resolve('../pubspec.yaml'));
  if (!pubspec.existsSync()) return null;
  final content = loadYaml(pubspec.readAsStringSync());
  final version = content is YamlMap ? content['version'] : null;
  return version is String ? version : null;
}
