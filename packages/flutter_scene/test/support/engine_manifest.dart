// The entries of the engine's shader bundles as the build compiles them, for
// tests that read or compile them. VM only.

import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/standard_entries.dart';

/// The entries of the engine bundle [bundle]: its `.shaderbundle.json` and
/// the entries the build writes from the feature registry.
Map<String, dynamic> engineManifest(String bundle) {
  // A bundle with no manifest file holds only the registry's entries.
  final file = File('shaders/$bundle.shaderbundle.json');
  return withGeneratedEntries(
    file.existsSync()
        ? (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>()
        : const {},
    bundle,
  );
}

/// The GLSL the build compiles for [entry] of a manifest: its file's text,
/// or for an entry with defines of its own, those ahead of an include of
/// its file.
String engineEntrySource(Map<dynamic, dynamic> entry) {
  final file = entry['file'] as String;
  final defines = entry[manifestDefinesKey];
  if (defines is! List) return File(file).readAsStringSync();
  return '${[for (final define in defines) '#define $define\n'].join()}'
      '#include <${file.split('/').last}>\n';
}

/// The GLSL of the standard lit entry named [name], from whichever bundle
/// holds it.
String standardEntrySource(String name) {
  for (final bundle in const ['base', 'parallax', 'triplanar', 'canvas']) {
    final entry = standardManifestEntries(bundle)[name];
    if (entry != null) return engineEntrySource(entry as Map);
  }
  throw ArgumentError.value(name, 'name', 'Not a standard lit entry');
}

/// A path the compiler can read [entry] (named [name]) from: its own file,
/// or one written into [temp] for an entry with defines of its own.
String engineEntryFile(
  String name,
  Map<dynamic, dynamic> entry,
  Directory temp,
) {
  if (entry[manifestDefinesKey] == null) {
    return File(entry['file'] as String).absolute.path;
  }
  final file = File.fromUri(temp.uri.resolve('$name.frag'))
    ..writeAsStringSync(engineEntrySource(entry));
  return file.absolute.path;
}
