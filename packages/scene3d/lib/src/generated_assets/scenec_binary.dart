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

import 'package:crypto/crypto.dart';

/// Environment variable that turns scenec on, a path to a binary or `pinned`.
const String kScenecEnv = 'FLUTTER_SCENE_SCENEC';

/// The release the download comes from.
const String kScenecReleaseTag = 'scenec-0.1.0';

/// Per-host release asset and its sha256, from the release's
/// `scenec_binaries.json`.
const Map<String, ({String file, String sha256})> kScenecBinaries = {
  'darwin-arm64': (
    file: 'scenec-macos-universal',
    sha256: '0150a01a08e73c3d3cb94ae5389af1bcad3f2363cd77c18c7562a9957de98e92',
  ),
  'darwin-x64': (
    file: 'scenec-macos-universal',
    sha256: '0150a01a08e73c3d3cb94ae5389af1bcad3f2363cd77c18c7562a9957de98e92',
  ),
  'linux-arm64': (
    file: 'scenec-linux-arm64',
    sha256: 'c21ff40a422313cc60f20765fa8e019dd1537e1179752f4ffa1f0cb98e147cf9',
  ),
  'linux-x64': (
    file: 'scenec-linux-x64',
    sha256: '408306318c7bc8d12ecceb343f21037b632b2fe4195e8248193d9f270923ea6d',
  ),
  'windows-x64': (
    file: 'scenec-windows-x64.exe',
    sha256: '6cc4348408afb8b8c8054668a90d255eabc60f60f41b049f3e9c9250d0aed69a',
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
  if (file.existsSync() && _sha256(file.readAsBytesSync()) == entry.sha256) {
    return file.path;
  }
  final url = Uri.parse(
    'https://github.com/bdero/flutter_scene/releases/download/'
    '$kScenecReleaseTag/${entry.file}',
  );
  final bytes = await _download(url);
  final actual = _sha256(bytes);
  if (actual != entry.sha256) {
    throw ScenecBinaryException(
      'downloaded ${entry.file} has sha256 $actual, expected ${entry.sha256}',
    );
  }
  final partial = File('${file.path}.partial')..writeAsBytesSync(bytes);
  if (!Platform.isWindows) {
    await Process.run('chmod', ['+x', partial.path]);
  }
  partial.renameSync(file.path);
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
Future<List<int>> _download(Uri url) async {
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
