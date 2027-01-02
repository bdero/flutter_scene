/// Finding scenec, the engine's own shader compiler (`tools/scenec/`).
///
/// A build uses it once [selectScenec] is called or `FLUTTER_SCENE_SCENEC` is
/// set, and uses `impellerc` otherwise. A path names a local build. Anything
/// else means the binary for this host from the pinned GitHub release (built
/// by `.github/workflows/scenec_binaries.yml`), downloaded once, checked
/// against its sha256, and cached.
library;

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Environment variable that turns scenec on, a path to a binary or `pinned`.
const String kScenecEnv = 'FLUTTER_SCENE_SCENEC';

/// The release the download comes from.
const String kScenecReleaseTag = 'scenec-0.2.0';

/// Per-host release asset and its sha256, from the release's
/// `scenec_binaries.json`.
const Map<String, ({String file, String sha256})> kScenecBinaries = {
  'darwin-arm64': (
    file: 'scenec-macos-universal',
    sha256: '195c53406e33c548b2a31e344dedbab4c566770e2b48ebfa22ac757c495078f5',
  ),
  'darwin-x64': (
    file: 'scenec-macos-universal',
    sha256: '195c53406e33c548b2a31e344dedbab4c566770e2b48ebfa22ac757c495078f5',
  ),
  'linux-arm64': (
    file: 'scenec-linux-arm64',
    sha256: '99f05ee2a38b4924eaf51512c87bfa4dcf8051edc6d7a844b2321140816ea1dd',
  ),
  'linux-x64': (
    file: 'scenec-linux-x64',
    sha256: '8b6f0165f24533dde0ab6cd2e5cfe3272b95758af04662de8c2c0de93bc082d2',
  ),
  'windows-x64': (
    file: 'scenec-windows-x64.exe',
    sha256: 'f8251bb14fca66ba4932eca4a152c77ae65ca6b9d5fdcbc640166f414d436af7',
  ),
};

/// Thrown when no usable binary can be found.
final class ScenecBinaryException implements Exception {
  ScenecBinaryException(this.message);
  final String message;

  @override
  String toString() => 'ScenecBinaryException: $message';
}

String? _selection;

/// Has this process compile shaders with scenec, from [binary] when given
/// and from the pinned release otherwise.
void selectScenec({String? binary}) => _selection = binary ?? 'pinned';

/// Goes back to what the environment says, for tests.
void debugClearScenecSelection() => _selection = null;

/// What was asked for, a path or `pinned`, or null when shaders compile with
/// `impellerc`.
String? get scenecSelection {
  final selected = _selection ?? Platform.environment[kScenecEnv];
  return selected == null || selected.isEmpty ? null : selected;
}

/// What identifies the compiler in a build stamp, or null when scenec is
/// not in use. A local build is named by its size and time, so rebuilding
/// it rebuilds the shaders.
String? scenecIdentity() {
  final selection = scenecSelection;
  if (selection == null) return null;
  if (selection == 'pinned') return 'scenec=$kScenecReleaseTag';
  final stat = File(selection).statSync();
  return 'scenec=${stat.size}@${stat.modified.microsecondsSinceEpoch}';
}

Set<String>? _shippedTargets;

/// Has this process publish scenec's own file, holding the targets an app
/// on [os] with no Flutter draws with, where a Flutter or web build
/// publishes a shader bundle. Null goes back to bundles.
void shipCompiledShadersFor(String? os) => _shippedTargets = switch (os) {
  null => null,
  'macos' => const {'metal'},
  'ios' => const {'metal-ios'},
  // Direct3D 11, which a bundle has no place for.
  'windows' => const {'hlsl'},
  _ => const {'vulkan'},
};

/// The targets a build publishes in scenec's own file, or null for a build
/// that publishes shader bundles.
Set<String>? get shippedCompiledTargets =>
    scenecSelection == null ? null : _shippedTargets;

String? _hostKey() => switch (Abi.current()) {
  Abi.macosArm64 => 'darwin-arm64',
  Abi.macosX64 => 'darwin-x64',
  Abi.linuxX64 => 'linux-x64',
  Abi.linuxArm64 => 'linux-arm64',
  Abi.windowsX64 => 'windows-x64',
  _ => null,
};

/// The path of the binary [scenecSelection] names, downloading the pinned
/// one into [cacheDirectory] on first use.
Future<String> resolveScenecBinary(Uri cacheDirectory) async {
  final selection = scenecSelection;
  if (selection == null) {
    throw ScenecBinaryException('scenec is not selected for this build');
  }
  if (selection != 'pinned') {
    if (!File(selection).existsSync()) {
      throw ScenecBinaryException('$selection does not exist');
    }
    return selection;
  }
  final host = _hostKey();
  final entry = host == null ? null : kScenecBinaries[host];
  if (entry == null) {
    throw ScenecBinaryException(
      'no prebuilt scenec for ${host ?? Abi.current()} in $kScenecReleaseTag. '
      'Build one with tools/scenec/build.sh and name it in $kScenecEnv.',
    );
  }
  final directory = Directory.fromUri(
    cacheDirectory.resolve('$kScenecReleaseTag/'),
  )..createSync(recursive: true);
  final file = File('${directory.path}${entry.file}');
  // One download a file, however many bundles ask for it at once.
  return _downloads[file.path] ??= _download(file, entry);
}

final Map<String, Future<String>> _downloads = {};
final Random _random = Random.secure();

Future<String> _download(
  File file,
  ({String file, String sha256}) entry,
) async {
  bool present() =>
      file.existsSync() && _sha256(file.readAsBytesSync()) == entry.sha256;
  if (present()) return file.path;
  final url = Uri.parse(
    'https://github.com/bdero/flutter_scene/releases/download/'
    '$kScenecReleaseTag/${entry.file}',
  );
  final bytes = await _get(url);
  final actual = _sha256(bytes);
  if (actual != entry.sha256) {
    throw ScenecBinaryException(
      'downloaded ${entry.file} has sha256 $actual, expected ${entry.sha256}',
    );
  }
  // Two builds, or two test files, may download at once, so each writes a
  // file of its own and the rename decides. Test files share a process and
  // can finish in the same tick of the clock, so neither names the file.
  final partial = File('${file.path}.$pid.${_random.nextInt(1 << 32)}.partial')
    ..writeAsBytesSync(bytes);
  if (!Platform.isWindows) {
    await Process.run('chmod', ['+x', partial.path]);
  }
  try {
    partial.renameSync(file.path);
  } on FileSystemException {
    // Another download got there first, and on Windows a binary that is
    // running cannot be replaced. Its copy is as good as this one.
    if (partial.existsSync()) partial.deleteSync();
    if (!present()) rethrow;
  }
  return file.path;
}

final Map<String, int> _formats = {};

/// The format version the scenec at [binary] writes, which says what it can
/// compile. Version 1 has vertex and fragment shaders for GLSL ES and
/// Vulkan. Version 2 adds compute shaders and the Metal and HLSL targets.
Future<int> scenecFormat(String binary) async {
  final known = _formats[binary];
  if (known != null) return known;
  final result = await Process.run(binary, ['--version']);
  final match = RegExp(r'^scenec format (\d+)').firstMatch('${result.stdout}');
  if (result.exitCode != 0 || match == null) {
    throw ScenecBinaryException(
      '$binary did not answer --version as scenec does.\n${result.stderr}',
    );
  }
  return _formats[binary] = int.parse(match.group(1)!);
}

String _sha256(List<int> bytes) => sha256.convert(bytes).toString();

// TODO(pinned-binaries): share this and the cache logic above with the Tint
// binary's resolver, which does the same for its release.
Future<List<int>> _get(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw ScenecBinaryException('GET $url returned ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
    }
    return bytes;
  } finally {
    client.close();
  }
}
