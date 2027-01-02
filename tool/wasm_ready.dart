// Checks that packages keep pub.dev's WASM-ready tag.
//
//   dart run tool/wasm_ready.dart packages/scene_text packages/scene_3d
//
// Walks the import graph from every public library the way pub.dev's
// analysis does for the wasm runtime, and fails on a `dart:` library that
// runtime lacks. A conditional import that tests a legacy web library counts
// as importing it, even when another branch is the one taken.

import 'dart:convert';
import 'dart:io';

/// Libraries the wasm runtime has.
const _enabled = {
  'async',
  'collection',
  'convert',
  'core',
  'developer',
  'math',
  'typed_data',
  '_internal',
  'ui',
  'ui_web',
  'js_interop',
  'js_interop_unsafe',
};

/// Web libraries a conditional import may not test for.
const _legacyWeb = {
  'html',
  'html_common',
  'indexed_db',
  'js',
  'js_util',
  'svg',
  'web_audio',
  'web_gl',
  'web_sql',
  '_js_annotations',
};

/// Tests that clear an earlier legacy branch when they are the one taken.
const _wasmWebTests = {
  'dart.library.js_interop',
  'dart.library.js_interop_unsafe',
  'dart.library.ui_web',
};

final _directive = RegExp(r'''^(?:import|export)\s+(?:'([^']*)'|"([^"]*)")''');
final _configuration = RegExp(
  r'''\bif\s*\(\s*([\w.]+)\s*(?:==\s*(?:'([^']*)'|"([^"]*)"))?\s*\)\s*(?:'([^']*)'|"([^"]*)")''',
);
final _comment = RegExp(r'//[^\n]*|/\*.*?\*/', dotAll: true);

late final Map<String, Uri> _packageRoots;
final _successors = <Uri, Set<Uri>>{};

void main(List<String> packageDirectories) {
  if (packageDirectories.isEmpty) {
    stderr.writeln('usage: dart run tool/wasm_ready.dart <package dir>...');
    exit(64);
  }
  _packageRoots = _readPackageConfig();
  var failed = false;
  for (final directory in packageDirectories) {
    final name = _packageName(directory);
    final lib = Directory('$directory/lib');
    final libraries = [
      for (final file in lib.listSync().whereType<File>())
        if (file.path.endsWith('.dart'))
          Uri.parse('package:$name/${file.uri.pathSegments.last}'),
    ]..sort((a, b) => '$a'.compareTo('$b'));
    for (final library in libraries) {
      final path = _pathTo(library, (uri) {
        return uri.isScheme('dart') && !_enabled.contains(uri.path);
      });
      if (path == null) continue;
      failed = true;
      stdout.writeln('$library is not WASM-ready');
      for (final step in path.skip(1)) {
        stdout.writeln('  imports $step');
      }
    }
  }
  if (failed) exit(1);
  stdout.writeln('WASM-ready: ${packageDirectories.join(', ')}');
}

/// The shortest import chain from [start] to a library [isViolation] accepts.
List<Uri>? _pathTo(Uri start, bool Function(Uri) isViolation) {
  final previous = <Uri, Uri?>{start: null};
  final queue = [start];
  for (var i = 0; i < queue.length; i++) {
    final uri = queue[i];
    if (isViolation(uri)) {
      final path = <Uri>[];
      for (Uri? step = uri; step != null; step = previous[step]) {
        path.add(step);
      }
      return path.reversed.toList();
    }
    for (final next in _successorsOf(uri)) {
      if (previous.containsKey(next)) continue;
      previous[next] = uri;
      queue.add(next);
    }
  }
  return null;
}

Set<Uri> _successorsOf(Uri uri) => _successors.putIfAbsent(uri, () {
  if (uri.isScheme('dart')) return const {};
  // Flutter's own libraries are allowed on the web whatever they import.
  if ('$uri'.startsWith('package:flutter/')) return {Uri.parse('dart:ui')};
  final file = _fileFor(uri);
  if (file == null || !file.existsSync()) return const {};
  final result = <Uri>{};
  for (final statement in _directives(file.readAsStringSync())) {
    final match = _directive.firstMatch(statement);
    if (match == null) continue;
    var target = match[1] ?? match[2]!;
    String? legacy;
    for (final test in _configuration.allMatches(statement)) {
      final name = test[1]!;
      final wanted = test[2] ?? test[3] ?? 'true';
      final actual = _isDeclared(name) ? 'true' : '';
      if (actual == wanted) {
        target = test[4] ?? test[5]!;
        if (_wasmWebTests.contains(name)) legacy = null;
        break;
      }
      if (legacy != null || wanted != 'true') continue;
      if (!name.startsWith('dart.library.')) continue;
      final library = name.substring('dart.library.'.length);
      if (_legacyWeb.contains(library)) legacy = library;
    }
    result.add(
      legacy == null ? uri.resolve(target) : Uri.parse('dart:$legacy'),
    );
  }
  return result;
});

bool _isDeclared(String name) =>
    name.startsWith('dart.library.') &&
    _enabled.contains(name.substring('dart.library.'.length));

/// The import and export statements that open [source].
Iterable<String> _directives(String source) sync* {
  for (final raw in source.replaceAll(_comment, '').split(';')) {
    var statement = raw.trim();
    // Annotations may sit in front of a library directive.
    while (statement.startsWith('@')) {
      final end = statement.indexOf(RegExp(r'\s(?:library|import|export)\b'));
      if (end < 0) return;
      statement = statement.substring(end).trim();
    }
    if (statement.isEmpty) continue;
    final keyword = RegExp(r'^\w+').stringMatch(statement);
    if (keyword == 'import' || keyword == 'export') {
      yield statement;
    } else if (keyword != 'library' && keyword != 'part') {
      return;
    }
  }
}

File? _fileFor(Uri uri) {
  if (!uri.isScheme('package')) return null;
  final root = _packageRoots[uri.pathSegments.first];
  if (root == null) return null;
  return File.fromUri(root.resolve(uri.pathSegments.skip(1).join('/')));
}

String _packageName(String directory) {
  final pubspec = File('$directory/pubspec.yaml').readAsStringSync();
  return RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pubspec)![1]!;
}

Map<String, Uri> _readPackageConfig() {
  final file = File('.dart_tool/package_config.json');
  if (!file.existsSync()) {
    stderr.writeln('Run `flutter pub get` at the workspace root first.');
    exit(66);
  }
  final config = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  return {
    for (final package in (config['packages']! as List).cast<Map>())
      package['name'] as String: file.absolute.uri
          .resolve(_asDirectory(package['rootUri'] as String))
          .resolve(_asDirectory(package['packageUri'] as String? ?? '')),
  };
}

String _asDirectory(String uri) =>
    uri.isEmpty || uri.endsWith('/') ? uri : '$uri/';
