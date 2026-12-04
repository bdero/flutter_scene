/// Finds Flutter SDKs already installed on this machine, so New Project can
/// offer them before the managed download.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'flutter_installation.dart';

/// Installed Flutter SDKs from `FLUTTER_ROOT`, `PATH`, and (on macOS and
/// Linux) the login shell's `PATH`, since an app opened from the desktop
/// starts with a minimal one. Results are unregistered installations with a
/// stable `detected-` id per SDK root, skipping roots already in [exclude].
///
/// [loginShellFlutter] replaces the login shell lookup (tests pass one that
/// returns null).
Future<List<FlutterInstallation>> detectFlutterInstallations({
  Iterable<FlutterInstallation> exclude = const [],
  Map<String, String>? environment,
  Future<String?> Function()? loginShellFlutter,
}) async {
  final env = environment ?? Platform.environment;
  final sep = Platform.pathSeparator;
  final exe = Platform.isWindows ? 'flutter.bat' : 'flutter';
  final candidates = <String>[];
  final flutterRoot = env['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    candidates.add('$flutterRoot${sep}bin$sep$exe');
  }
  final path = env['PATH'] ?? env['Path'] ?? '';
  for (var dir in path.split(Platform.isWindows ? ';' : ':')) {
    dir = dir.trim().replaceAll('"', '');
    if (dir.isNotEmpty) candidates.add('$dir$sep$exe');
  }
  if (!Platform.isWindows) {
    final fromShell = await (loginShellFlutter ?? _loginShellFlutter)();
    if (fromShell != null) candidates.add(fromShell);
  }

  final seen = {for (final i in exclude) _rootKey(_realRoot(i.flutterBin))};
  final found = <FlutterInstallation>[];
  for (final candidate in candidates) {
    final bin = _real(candidate);
    if (bin == null) continue;
    final root = File(bin).parent.parent.path;
    // Version-manager shims resolve outside any SDK; skip them.
    if (!Directory('$root${sep}packages${sep}flutter_tools').existsSync()) {
      continue;
    }
    final key = _rootKey(root);
    if (!seen.add(key)) continue;
    final digest = sha256.convert(utf8.encode(key)).toString();
    found.add(
      FlutterInstallation(
        id: 'detected-${digest.substring(0, 10)}',
        name: 'Flutter (${root.replaceAll('\\', '/').split('/').last})',
        flutterBin: bin,
      ),
    );
  }
  return found;
}

/// [path] with symlinks resolved (a package manager's `bin/flutter` link
/// points into the real SDK), or null when it does not exist.
String? _real(String path) {
  try {
    if (!File(path).existsSync()) return null;
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
}

String _realRoot(String flutterBin) =>
    File(_real(flutterBin) ?? flutterBin).parent.parent.path;

String _rootKey(String root) {
  var key = root.replaceAll('\\', '/');
  while (key.length > 1 && key.endsWith('/')) {
    key = key.substring(0, key.length - 1);
  }
  return Platform.isWindows ? key.toLowerCase() : key;
}

// One lookup per session; an interactive login shell can take a second.
Future<String?>? _loginShellLookup;

Future<String?> _loginShellFlutter() =>
    _loginShellLookup ??= _queryLoginShell();

Future<String?> _queryLoginShell() async {
  final shell = Platform.environment['SHELL'];
  try {
    final process = await Process.start(
      shell == null || shell.isEmpty ? '/bin/sh' : shell,
      ['-ilc', 'command -v flutter'],
    );
    unawaited(process.stdin.close());
    unawaited(process.stderr.drain<void>());
    final out = process.stdout.transform(utf8.decoder).join();
    final code = await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    if (code != 0) return null;
    // Shell startup can print banners first; the answer is the last path.
    for (final line in (await out).split('\n').reversed) {
      final trimmed = line.trim();
      if (trimmed.startsWith('/') && trimmed.endsWith('/flutter')) {
        return trimmed;
      }
    }
  } on Exception {
    // No usable shell; PATH and FLUTTER_ROOT still apply.
  }
  return null;
}
