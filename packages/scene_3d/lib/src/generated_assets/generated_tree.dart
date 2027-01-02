/// The build-hook half of `flutter_scene_generated/`: writes the generated
/// tree, its manifest, and checks that the app actually ships it.
///
/// Used only from `hook/build.dart`, so `dart:io` is fine here. The layout and
/// the manifest model live in `generated_assets.dart`, which the runtime
/// registries share.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import '../importer/build_cache.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'generated_file_names.dart';

/// The `flutter.assets` YAML the app needs, ready to paste: the tree, and each
/// target directory filtered to the platforms that load it.
final String generatedAssetsPubspecSnippet = [
  'flutter:',
  '  assets:',
  '    - $generatedAssetsEntry',
  for (final directory in generatedTargetDirectories) ...[
    '    - path: ${directory.assetEntry}',
    '      platforms: [${directory.platforms.join(', ')}]',
  ],
].join('\n');

/// Thrown when the hook generated assets the app does not list in
/// `flutter.assets`, so the build fails instead of producing an app that dies
/// at the first load.
final class MissingGeneratedAssetEntryException implements Exception {
  MissingGeneratedAssetEntryException(this.package);

  /// The package whose pubspec is missing the entry.
  final String package;

  @override
  String toString() {
    final buffer = StringBuffer(
      'flutter_scene: the build hook writes generated assets into '
      '$generatedAssetsEntry, but "$package"\'s pubspec.yaml does not list that '
      'directory under `flutter: assets:`. Run `dart run flutter_scene:init` in '
      'the app, or add these lines to pubspec.yaml by hand:\n\n'
      '$generatedAssetsPubspecSnippet\n',
    );
    // TODO(package-generated-assets): a third-party package that generates
    // assets for its consumers has no supported path yet. flutter_scene builds
    // its own engine shaders into its own tree (its pubspec lists the
    // directory, and only a keeper file is published), which another package
    // could copy, but nothing packages that as reusable API.
    buffer.write(
      '\nA package that generates assets for its consumers must list its own '
      'generated directory the same way, or use a DataAssets asset mode.\n',
    );
    return buffer.toString();
  }
}

/// Thrown when the generated tree cannot be written, which for flutter_scene's
/// own tree means a read-only package directory (a locked-down pub cache).
final class GeneratedAssetsNotWritableException implements Exception {
  GeneratedAssetsNotWritableException(this.path, this.cause);

  final String path;
  final Object cause;

  @override
  String toString() =>
      'flutter_scene: could not write generated assets into $path ($cause). '
      'Make that directory writable, or call buildEngineAssets from the app\'s '
      'own hook/build.dart (`dart run flutter_scene:init`) so the engine '
      'shaders are built into the app instead.';
}

/// Runs [write], reporting a read-only destination as an actionable failure
/// rather than a raw filesystem error.
T guardGeneratedWrite<T>(Uri target, T Function() write) {
  try {
    return write();
  } on FileSystemException catch (e) {
    throw GeneratedAssetsNotWritableException(
      target.toFilePath(),
      e.osError ?? e.message,
    );
  }
}

/// Writes [bytes] to [uri] through a temporary sibling.
///
/// Two builds can share one generated tree (the same pub cache backs every
/// project), so a file must never be visible half-written. The rename is
/// last-writer-wins, and the loser's next build finds a stamp that does not
/// match and rewrites it. The sibling's name is random as well as per process,
/// since isolates of one process write concurrently too.
void writeGeneratedBytes(Uri uri, List<int> bytes) =>
    guardGeneratedWrite(uri, () {
      final tag = '$pid.${_tempNames.nextInt(1 << 32).toRadixString(36)}';
      final temp = File.fromUri(Uri.file('${uri.toFilePath()}.$tag.tmp'))
        ..writeAsBytesSync(bytes);
      temp.renameSync(uri.toFilePath());
    });

final Random _tempNames = Random.secure();

/// [writeGeneratedBytes] for text.
void writeGeneratedString(Uri uri, String contents) =>
    writeGeneratedBytes(uri, utf8.encode(contents));

/// Creates the generated tree under [packageRoot], and each of
/// [targetDirectories] inside it, writing a `.gitignore` into every one, so the
/// listed asset directories are present in a fresh clone whose contents are
/// ignored. Flutter fails a build on a listed directory that does not exist.
/// Writes no manifest.
void createGeneratedAssetsDirectory(
  Uri packageRoot, {
  Iterable<GeneratedTargetDirectory> targetDirectories = const [],
}) {
  final root = packageRoot.resolve('$generatedAssetsDirectory/');
  for (final directory in [
    root,
    for (final target in targetDirectories) root.resolve('${target.name}/'),
  ]) {
    guardGeneratedWrite(directory, () {
      Directory.fromUri(directory).createSync(recursive: true);
    });
    final gitignore = File.fromUri(
      directory.resolve(generatedAssetsGitignoreFileName),
    );
    if (gitignore.existsSync() &&
        gitignore.readAsStringSync().replaceAll('\r\n', '\n') ==
            generatedAssetsGitignore.replaceAll('\r\n', '\n')) {
      continue;
    }
    writeGeneratedString(gitignore.uri, generatedAssetsGitignore);
  }
}

/// Whether the generated tree reaches the app by being listed in its pubspec,
/// as a Flutter app's is. A build that copies the tree to the app itself turns
/// this off, and the tree stops asking for the entry.
bool generatedTreeShipsThroughPubspec = true;

/// The app's generated tree, opened for a hook run.
///
/// Each builder opens it, records what it wrote, and saves; the manifest
/// accumulates across builders within a run and persists across runs, so it
/// doubles as the incremental-build stamp store.
/// How long an unreferenced variant of a live output is kept, covering a build
/// racing this one without keeping a variant from an engine long retired.
const Duration variantRetention = Duration(hours: 1);

final class GeneratedAssetTree {
  GeneratedAssetTree._(
    this.packageRoot,
    this.packageName,
    this._manifest,
    this.options,
  );

  /// Opens (or starts) the generated tree of the package rooted at
  /// [packageRoot], creating the directory and its `.gitignore`.
  factory GeneratedAssetTree.open(
    Uri packageRoot,
    String packageName, {
    HookOptions options = const HookOptions(),
  }) {
    final tree = GeneratedAssetTree._(
      packageRoot,
      packageName,
      _readManifest(packageRoot, packageName) ??
          GeneratedAssetManifest(package: packageName),
      options,
    );
    tree._createDirectory();
    return tree;
  }

  /// Opens the tree only when one already exists, so a build that registers data
  /// assets can prune a tree left by an earlier build without creating one.
  static GeneratedAssetTree? openExisting(Uri packageRoot, String packageName) {
    final manifest = _readManifest(packageRoot, packageName);
    if (manifest == null) return null;
    return GeneratedAssetTree._(
      packageRoot,
      packageName,
      manifest,
      const HookOptions(),
    );
  }

  static GeneratedAssetManifest? _readManifest(
    Uri packageRoot,
    String packageName,
  ) {
    final file = File.fromUri(
      packageRoot.resolve(
        '$generatedAssetsDirectory/$generatedManifestFileName',
      ),
    );
    if (!file.existsSync()) return null;
    GeneratedAssetManifest? manifest;
    try {
      manifest = GeneratedAssetManifest.decode(file.readAsStringSync());
    } catch (_) {
      // An unreadable manifest is rebuilt from scratch.
    }
    if (manifest == null || manifest.package != packageName) return null;
    return manifest;
  }

  final Uri packageRoot;
  final String packageName;
  final GeneratedAssetManifest _manifest;
  final HookOptions options;

  /// The entries this tree recorded or dropped since it was opened, the only
  /// ones [save] writes over what another build saved in the meantime.
  final Set<(GeneratedAssetFamily, String, String?)> _changed = {};

  void _touch(GeneratedAssetEntry entry) =>
      _changed.add((entry.family, entry.id, entry.target));

  Uri get _root => packageRoot.resolve('$generatedAssetsDirectory/');

  /// The target directories this package's pubspec lists, which are the only
  /// ones outputs may be written to (an unlisted one would never ship).
  late final List<GeneratedTargetDirectory> _listedTargetDirectories = () {
    final assets = readPubspecAssets(
      File.fromUri(packageRoot.resolve('pubspec.yaml')),
    );
    return [
      for (final directory in generatedTargetDirectories)
        if (assets.contains(normalizeAssetEntry(directory.assetEntry)))
          directory,
    ];
  }();

  // Where outputs recorded with [target] go: its listed directory, or the top
  // of the tree.
  Uri _directoryFor(String? target) {
    if (target == null) return _root;
    final directory = generatedTargetDirectory(target);
    if (directory == null || !_listedTargetDirectories.contains(directory)) {
      return _root;
    }
    return _root.resolve('${directory.name}/');
  }

  void _createDirectory() => createGeneratedAssetsDirectory(
    packageRoot,
    targetDirectories: _listedTargetDirectories,
  );

  /// Whether the tree already holds outputs of [family], so a run that now
  /// discovers no sources still has stale outputs to prune.
  bool hasFamily(GeneratedAssetFamily family) =>
      _manifest.ofFamily(family).isNotEmpty;

  /// Fails the build unless the app lists [generatedAssetsEntry] under
  /// `flutter: assets:`. Without it the outputs never reach the app bundle.
  void requireAssetEntry() {
    if (!generatedTreeShipsThroughPubspec) return;
    final assets = readPubspecAssets(
      File.fromUri(packageRoot.resolve('pubspec.yaml')),
    );
    if (assets.contains(normalizeAssetEntry(generatedAssetsEntry))) return;
    throw MissingGeneratedAssetEntryException(packageName);
  }

  /// The absolute location [family]/[nameId] is written to. [extension]
  /// includes the leading dot.
  ///
  /// [target] names the build target an output is only valid for, and separates
  /// the file names of two builds sharing this tree the same way [variant] does
  /// for two engines. The output goes into the target's directory when the
  /// pubspec lists it, so only apps for that target ship it.
  Uri fileUri(
    GeneratedAssetFamily family, {
    required String nameId,
    required String extension,
    String? variant,
    String? target,
  }) => _directoryFor(target).resolve(
    generatedFileName(
      family,
      nameId,
      extension,
      variant: _variantKey(variant, target),
    ),
  );

  /// Whether [family]/[id] on [target] is recorded for [owner] with [stamp]
  /// and every file in [outputs] still exists, meaning the conversion can be
  /// skipped. [owner] defaults to this package.
  bool isFresh(
    GeneratedAssetFamily family,
    String id,
    String stamp,
    List<Uri> outputs, {
    String? owner,
    String? target,
  }) {
    if (options.rebuildEverything) return false;
    final entry = _manifest.find(family, id, target: target);
    if (entry == null || entry.stamp != _digest(stamp)) return false;
    // The parts of a split output are looked up by owner, so all of it is
    // written again under a new one.
    if (entry.owner != (owner ?? packageName)) return false;
    return outputs.every((uri) => File.fromUri(uri).existsSync());
  }

  /// The ids recorded in [family] for [target] that start with [prefix].
  List<String> idsStartingWith(
    GeneratedAssetFamily family,
    String prefix, {
    String? target,
  }) => [
    for (final entry in _manifest.ofFamily(family))
      if (entry.target == target && entry.id.startsWith(prefix)) entry.id,
  ];

  /// The location of the output recorded as [family]/[id] for [target], or
  /// null when none is.
  Uri? recordedUri(GeneratedAssetFamily family, String id, {String? target}) {
    final entry = _manifest.find(family, id, target: target);
    return entry == null ? null : _root.resolve(entry.file);
  }

  /// Records [family]/[id] as built from [source] into [file] (relative to
  /// `flutter_scene_generated/`).
  void record({
    required GeneratedAssetFamily family,
    required String id,
    required String file,
    required String stamp,
    String? owner,
    String? source,
    String? target,
  }) {
    final entry = GeneratedAssetEntry(
      family: family,
      id: id,
      owner: owner ?? packageName,
      file: file,
      // Digested, not stored verbatim: a stamp naming every input runs to
      // kilobytes, and the manifest ships in the app bundle.
      stamp: _digest(stamp),
      source: source,
      target: target,
    );
    _touch(entry);
    _manifest.put(entry);
  }

  /// Drops the [family]/[id] entry for [target] and deletes its output, for an
  /// output a build stopped producing (a sidecar whose switch was turned off).
  void drop(GeneratedAssetFamily family, String id, {String? target}) {
    _changed.add((family, id, target));
    final entry = _manifest.remove(family, id, target: target);
    if (entry != null) _deleteIfPresent(_root.resolve(entry.file));
  }

  /// Records the output at [uri] (which must be inside the generated tree).
  void recordFile({
    required GeneratedAssetFamily family,
    required String id,
    required Uri uri,
    required String stamp,
    String? owner,
    String? source,
    String? target,
  }) {
    final rootPath = _root.toFilePath(windows: false);
    final path = uri.toFilePath(windows: false);
    record(
      family: family,
      id: id,
      file: path.startsWith(rootPath) ? path.substring(rootPath.length) : path,
      stamp: stamp,
      owner: owner,
      source: source,
      target: target,
    );
  }

  /// Drops entries whose source file is gone and deletes their outputs, so a
  /// deleted `.glb` cannot keep loading from a stale `.fsceneb`.
  ///
  /// Only entries this package owns are considered; a dependency's sources
  /// resolve against that package's root, not the app's.
  ///
  /// TODO(legacy-prune): an entry outlives the builder that wrote it, whether
  /// its family's builder left the hook or a `buildEngineAssets` call did.
  /// A foreign-owned leftover is the one that bites, since the app's tree
  /// resolves ahead of the owning package's, so a stale engine bundle keeps
  /// winning after a Flutter switch. Dropping foreign entries a run did not
  /// re-record needs a per-process run marker rather than per-instance
  /// tracking (each builder opens its own tree), and it must not fire while
  /// the run emits data assets, since one `flutter run` invokes the hook under
  /// several asset-type configs and the data-asset invocation records nothing
  /// into the tree.
  void pruneMissingSources() {
    for (final entry in [..._manifest.entries]) {
      final source = entry.source;
      if (source == null || entry.owner != packageName) continue;
      if (File.fromUri(packageRoot.resolve(source)).existsSync()) continue;
      _touch(entry);
      _manifest.entries.remove(entry);
      _deleteIfPresent(_root.resolve(entry.file));
      stdout.writeln(
        'flutter_scene: dropped the generated ${entry.family.prefix} for '
        'removed source $source',
      );
    }
  }

  /// Drops every [family] entry owned by [owner] and deletes its outputs, for
  /// a build that now registers those assets as DataAssets instead. Reports
  /// once when anything was dropped, so a mode switch is never silent.
  void dropOwned(GeneratedAssetFamily family, {required String owner}) {
    var dropped = 0;
    for (final entry in _manifest.ofFamily(family).toList()) {
      if (entry.owner != owner) continue;
      _touch(entry);
      _manifest.entries.remove(entry);
      _deleteIfPresent(_root.resolve(entry.file));
      dropped++;
    }
    if (dropped == 0) return;
    stdout.writeln(
      'flutter_scene: removed $dropped generated ${family.prefix} '
      '${dropped == 1 ? 'asset' : 'assets'} from $generatedAssetsEntry; this '
      'build registers them as data assets instead.',
    );
  }

  /// Writes the manifest and removes generated files no entry references (an
  /// output renamed by a source move, or left by an older flutter_scene).
  ///
  /// A recently written file that is another variant of a referenced name is
  /// kept, since a concurrent build on a different engine or target is named by
  /// it and would otherwise lose its asset between its hook and asset bundling.
  /// The window bounds that, because a build racing this one wrote its file
  /// moments ago while a variant left by a Flutter version retired weeks back
  /// is only weight in a directory that ships, survives `flutter clean`, and
  /// for a pub-cache consumer is shared with every project on the machine.
  void save() {
    _mergeSavedSinceOpen();
    // Entry files are relative to the tree, so a target directory's outputs
    // carry the directory name.
    final referenced = {for (final entry in _manifest.entries) entry.file};
    // Variants match on the generated name alone, ignoring which target
    // directory holds them, since a target is part of what names a file. A
    // build for another target writing into this shared tree is a variant of
    // the same output, not an orphan to sweep.
    final variantsOfReferenced = {
      for (final file in referenced)
        if (_basenameWithoutTag(file) case final name?) name,
    };
    final directory = Directory.fromUri(_root);
    if (directory.existsSync()) {
      final keepAfter = DateTime.now().subtract(variantRetention);
      for (final (prefix, uri) in [
        ('', _root),
        for (final target in generatedTargetDirectories)
          ('${target.name}/', _root.resolve('${target.name}/')),
      ]) {
        final listed = Directory.fromUri(uri);
        if (!listed.existsSync()) continue;
        for (final file in listed.listSync(followLinks: false)) {
          if (file is! File) continue;
          final name = file.uri.pathSegments.last;
          // Only ever delete files matching the generated naming scheme, so a
          // keeper file in the tree survives.
          if (!isGeneratedFileName(name)) continue;
          final relative = '$prefix$name';
          if (referenced.contains(relative)) continue;
          // A temporary file is another build's write in flight, unless it is
          // old enough to be left by a build that died.
          final inFlight = name.endsWith('.tmp');
          if ((inFlight ||
                  variantsOfReferenced.contains(
                    generatedNameWithoutTag(name),
                  )) &&
              file.statSync().modified.isAfter(keepAfter)) {
            continue;
          }
          try {
            file.deleteSync();
          } on PathNotFoundException {
            // Another build's sweep got there first.
          }
        }
      }
    }
    if (_manifest.entries.isEmpty && !directory.existsSync()) return;
    final manifestFile = File.fromUri(_root.resolve(generatedManifestFileName));
    guardGeneratedWrite(manifestFile.uri, () {
      manifestFile.parent.createSync(recursive: true);
    });
    final contents = _manifest.encode();
    // Rewriting an identical manifest changes its timestamp, which the tool
    // reads as a modified file and reruns the build for.
    if (manifestFile.existsSync() &&
        manifestFile.readAsStringSync() == contents) {
      return;
    }
    writeGeneratedString(manifestFile.uri, contents);
  }

  /// Takes every entry this tree did not change from the manifest on disk, so
  /// a build saving after another one that ran alongside it keeps that build's
  /// entries rather than writing back what it read when it opened.
  ///
  /// TODO(generated-tree-lock): two saves landing in the same instant can still
  /// lose one's entries until its next build. A lock beside the tree (never in
  /// it, which ships) would close that window.
  void _mergeSavedSinceOpen() {
    final saved = _readManifest(packageRoot, packageName);
    if (saved == null) return;
    bool changed(GeneratedAssetEntry e) =>
        _changed.contains((e.family, e.id, e.target));
    _manifest.entries
      ..removeWhere((entry) => !changed(entry))
      ..addAll(saved.entries.where((entry) => !changed(entry)));
  }

  static String _digest(String stamp) => fnv1aHex(utf8.encode(stamp));

  // [generatedNameWithoutTag] for a tree-relative path.
  static String? _basenameWithoutTag(String relative) =>
      generatedNameWithoutTag(
        relative.substring(relative.lastIndexOf('/') + 1),
      );

  static String? _variantKey(String? variant, String? target) {
    if (target == null) return variant;
    return variant == null ? 'target=$target' : '$variant target=$target';
  }

  void _deleteIfPresent(Uri uri) {
    final file = File.fromUri(uri);
    if (file.existsSync()) file.deleteSync();
  }
}

/// A directory entry compares equal with or without its trailing slash.
String normalizeAssetEntry(String entry) =>
    entry.endsWith('/') ? entry.substring(0, entry.length - 1) : entry;

/// The `flutter: assets:` entries of [pubspec], normalized by
/// [normalizeAssetEntry]. A missing or unparseable pubspec reads as none.
List<String> readPubspecAssets(File pubspec) {
  if (!pubspec.existsSync()) return const <String>[];
  return parsePubspecAssets(pubspec.readAsStringSync());
}

/// [readPubspecAssets] over already-read [contents].
List<String> parsePubspecAssets(String contents) {
  final Object? document;
  try {
    document = loadYaml(contents);
  } on YamlException {
    return const <String>[];
  }
  if (document is! YamlMap) return const <String>[];
  final flutter = document['flutter'];
  if (flutter is! YamlMap) return const <String>[];
  final assets = flutter['assets'];
  if (assets is! YamlList) return const <String>[];
  return <String>[
    for (final entry in assets)
      // An entry is either a path or a map whose `path` key holds one (the
      // form that also declares asset transformers).
      if (entry is String)
        normalizeAssetEntry(entry)
      else if (entry is YamlMap && entry['path'] is String)
        normalizeAssetEntry(entry['path'] as String),
  ];
}

/// What [ensureGeneratedAssetsEntry] did to a pubspec.
enum PubspecEditStatus { added, alreadyPresent, unsupported, missingPubspec }

/// The outcome of [ensureGeneratedAssetsEntry].
final class PubspecEditResult {
  const PubspecEditResult(this.status, this.message);

  final PubspecEditStatus status;
  final String message;
}

/// Adds [generatedAssetsEntry] and every [generatedTargetDirectories] entry
/// missing from [pubspec]'s `flutter: assets:` list, keeping every comment and
/// the surrounding order. Idempotent.
PubspecEditResult ensureGeneratedAssetsEntry(File pubspec) {
  if (!pubspec.existsSync()) {
    return const PubspecEditResult(
      PubspecEditStatus.missingPubspec,
      'No pubspec.yaml here. Run this from the app directory.',
    );
  }
  final contents = pubspec.readAsStringSync();
  final listed = parsePubspecAssets(contents);
  final missing = <Object>[
    if (!listed.contains(normalizeAssetEntry(generatedAssetsEntry)))
      generatedAssetsEntry,
    for (final directory in generatedTargetDirectories)
      if (!listed.contains(normalizeAssetEntry(directory.assetEntry)))
        _targetDirectoryEntry(directory),
  ];
  if (missing.isEmpty) {
    return const PubspecEditResult(
      PubspecEditStatus.alreadyPresent,
      'pubspec.yaml already lists $generatedAssetsEntry and its target '
      'directories under `flutter: assets:`.',
    );
  }

  final YamlEditor editor;
  try {
    editor = YamlEditor(contents);
    if (editor.parseAt(<Object>[]) is! YamlMap) {
      return PubspecEditResult(
        PubspecEditStatus.unsupported,
        'pubspec.yaml is not a YAML mapping, so it cannot be edited '
        'automatically. Add these lines by hand:\n\n'
        '$generatedAssetsPubspecSnippet',
      );
    }
    final flutter = editor.parseAt(<Object>[
      'flutter',
    ], orElse: () => wrapAsYamlNode(null));
    if (flutter.value == null) {
      // Appended as text: an inserted mapping key lands at the top of the
      // document, above `name:`.
      final separator = contents.endsWith('\n') ? '' : '\n';
      pubspec.writeAsStringSync(
        '$contents$separator\n$generatedAssetsPubspecSnippet\n',
      );
      return const PubspecEditResult(
        PubspecEditStatus.added,
        'Added a `flutter: assets:` section listing $generatedAssetsEntry and '
        'its target directories to pubspec.yaml.',
      );
    } else if (editor.parseAt(<Object>[
          'flutter',
          'assets',
        ], orElse: () => wrapAsYamlNode(null))
        is YamlList) {
      // Inserted in reverse at one index, so each lands after a plain entry.
      // Appending after a mapping entry that a sibling key follows makes
      // yaml_edit write into that sibling.
      final path = <Object>['flutter', 'assets'];
      final end = (editor.parseAt(path) as YamlList).length;
      for (final entry in missing.reversed) {
        editor.insertIntoList(path, end, entry);
      }
    } else {
      editor.update(<Object>['flutter', 'assets'], missing);
    }
  } on YamlException catch (error) {
    return PubspecEditResult(
      PubspecEditStatus.unsupported,
      'pubspec.yaml could not be parsed ($error), so it cannot be edited '
      'automatically. Add these lines by hand:\n\n'
      '$generatedAssetsPubspecSnippet',
    );
  } on AssertionError {
    // yaml_edit asserts rather than throws when an edit would corrupt the
    // document, which a pubspec shape it mishandles can still trigger.
    return PubspecEditResult(
      PubspecEditStatus.unsupported,
      'pubspec.yaml could not be edited automatically. Add these lines by '
      'hand:\n\n$generatedAssetsPubspecSnippet',
    );
  }

  pubspec.writeAsStringSync(editor.toString());
  return const PubspecEditResult(
    PubspecEditStatus.added,
    'Added $generatedAssetsEntry and its target directories to '
    '`flutter: assets:` in pubspec.yaml.',
  );
}

// A target directory's asset entry. The platform list stays in the editor's
// default block style; a flow list nested in an appended block mapping makes
// yaml_edit emit invalid YAML.
Map<String, Object> _targetDirectoryEntry(GeneratedTargetDirectory directory) =>
    {'path': directory.assetEntry, 'platforms': directory.platforms};
