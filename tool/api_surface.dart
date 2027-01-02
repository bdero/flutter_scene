// Lists the top-level names every public library of a package exports,
// following re-exports into other packages.
//
//   dart run tool/api_surface.dart --write   updates tool/api_surface/*.txt
//   dart run tool/api_surface.dart           fails when one is out of date
//
// The snapshots make a change to the public API show up in review, and a
// release diffs them against the previous tag.
//
//   git diff flutter_scene-<previous> -- tool/api_surface

// flutter_scene_codegen holds the workspace's analyzer constraint.
// ignore_for_file: depend_on_referenced_packages

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';

/// The packages whose surface is tracked, as directories under `packages/`.
const _packages = [
  'scene',
  'scene_text',
  'scene_core',
  'scene3d',
  'scene_formats',
  'flutter_scene',
  'scene_input',
  'flutter_scene_input',
  'flutter_scene_svg',
  'flutter_scene_net',
  'flutter_scene_rapier',
  'flutter_scene_box3d',
  'flutter_scene_soloud',
  'flutter_scene_fmod',
  'flutter_scene_xr',
];

Future<void> main(List<String> arguments) async {
  final write = arguments.contains('--write');
  final root = Directory.current.absolute.path;
  final present = [
    for (final name in _packages)
      if (Directory('$root/packages/$name/lib').existsSync()) name,
  ];
  final collection = AnalysisContextCollection(
    includedPaths: [for (final name in present) '$root/packages/$name/lib'],
  );
  final stale = <String>[];
  for (final name in present) {
    final surface = await _surfaceOf(collection, root, name);
    final file = File('$root/tool/api_surface/$name.txt');
    if (write) {
      file
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(surface);
      continue;
    }
    if (!file.existsSync() || file.readAsStringSync() != surface) {
      stale.add(name);
    }
  }
  if (stale.isEmpty) return;
  stderr.writeln(
    'The public API of ${stale.join(', ')} changed. '
    'Run `dart run tool/api_surface.dart --write` and commit the result.',
  );
  exitCode = 1;
}

Future<String> _surfaceOf(
  AnalysisContextCollection collection,
  String root,
  String name,
) async {
  final lib = Directory('$root/packages/$name/lib');
  final libraries = [
    for (final file in lib.listSync().whereType<File>())
      if (file.path.endsWith('.dart')) file.uri.pathSegments.last,
  ]..sort();
  final session = collection.contextFor(lib.path).currentSession;
  final buffer = StringBuffer();
  for (final library in libraries) {
    final uri = 'package:$name/$library';
    final result = await session.getLibraryByUri(uri);
    if (result is! LibraryElementResult) {
      throw StateError('Could not resolve $uri.');
    }
    buffer.writeln(uri);
    final names = result.element.exportNamespace.definedNames2;
    for (final exported in names.keys.toList()..sort()) {
      buffer.writeln('  $exported ${names[exported]!.kind.displayName}');
    }
  }
  return buffer.toString();
}
