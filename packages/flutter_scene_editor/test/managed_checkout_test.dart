import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter_scene_editor/flutter_scene_editor.dart';
import 'package:flutter_test/flutter_test.dart';

/// Exercises the managed checkout pipeline offline, a fake local "upstream"
/// whose committed `bin/flutter` script fabricates the bootstrap/precache
/// artifacts the real tool would download, and a local server standing in for
/// the release manifest and archive host.
void main() {
  late Directory temp;
  late String upstream;
  late String revision;

  Future<ProcessResult> git(List<String> args, {String? cwd}) =>
      Process.run('git', args, workingDirectory: cwd);

  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('managed_checkout_');
    upstream = '${temp.path}/upstream';
    Directory('$upstream/bin').createSync(recursive: true);
    final script = File('$upstream/bin/flutter');
    script.writeAsStringSync('''
#!/bin/sh
ROOT="\$(cd "\$(dirname "\$0")/.." && pwd)"
mkdir -p "\$ROOT/bin/cache/artifacts/engine/darwin-x64"
mkdir -p "\$ROOT/bin/cache/artifacts/engine/linux-x64"
echo '{"frameworkVersion":"9.9.9-test"}' > "\$ROOT/bin/cache/flutter.version.json"
touch "\$ROOT/bin/cache/artifacts/engine/darwin-x64/impellerc"
touch "\$ROOT/bin/cache/artifacts/engine/linux-x64/impellerc"
echo "fake flutter \$@"
''');
    await Process.run('chmod', ['+x', script.path]);
    await git(['init', '-q', '-b', 'master'], cwd: upstream);
    await git(['add', '-A'], cwd: upstream);
    await git([
      '-c',
      'user.email=t@t',
      '-c',
      'user.name=t',
      'commit',
      '-q',
      '-m',
      'fake sdk',
    ], cwd: upstream);
    final head = await git(['rev-parse', 'HEAD'], cwd: upstream);
    revision = '${head.stdout}'.trim();
  });

  tearDownAll(() => temp.deleteSync(recursive: true));

  Future<ManagedCheckoutJob> awaitJob(ManagedCheckoutJob job) async {
    final completer = Completer<void>();
    void check() {
      if (job.done && !completer.isCompleted) completer.complete();
    }

    job.addListener(check);
    check();
    await completer.future.timeout(const Duration(minutes: 2));
    job.removeListener(check);
    return job;
  }

  test('creates, reuses, and deletes a managed checkout', () async {
    final manager = ManagedCheckouts(
      paths: ManagedCheckoutPaths('${temp.path}/sdks'),
      upstreamUrl: upstream,
      releasesUrl: null,
    );
    final info = EditorBuildInfo(
      frameworkVersion: '9.9.9-test',
      frameworkRevision: revision,
    );

    final job = await awaitJob(manager.create(info));
    expect(job.error, isNull);
    final installation = job.result;
    expect(installation, isNotNull);
    expect(installation!.managed, isTrue);
    expect(installation.name, contains('9.9.9-test'));
    expect(File(installation.flutterBin).existsSync(), isTrue);
    expect(installation.resolvedImpellerc, isNotNull);
    expect(manager.owns(installation), isTrue);

    // The second create reuses the checkout (no reclone; mirror untouched).
    final again = await awaitJob(manager.create(info));
    expect(again.error, isNull);
    expect(again.log.join('\n'), contains('Reusing the existing checkout'));

    // Sizes report both tiers, then deletion removes the checkout but keeps
    // the mirror.
    final (cacheBytes, checkoutBytes) = await manager.sizeOf(installation);
    expect(cacheBytes, greaterThan(0));
    expect(checkoutBytes, greaterThan(0));
    await manager.delete(installation);
    expect(Directory(installation.sdkRoot).existsSync(), isFalse);
    expect(Directory(manager.paths.mirror).existsSync(), isTrue);
  });

  test('fetches a fork-only commit into the mirror by pinned ref', () async {
    // A fork with one commit past upstream; the editor was "built" at the
    // fork commit, so the mirror must fetch it from the fork remote.
    final fork = '${temp.path}/fork';
    await Process.run('cp', ['-R', upstream, fork]);
    File('$fork/EXTRA').writeAsStringSync('fork change\n');
    await git(['add', '-A'], cwd: fork);
    await git([
      '-c',
      'user.email=t@t',
      '-c',
      'user.name=t',
      'commit',
      '-q',
      '-m',
      'fork commit',
    ], cwd: fork);
    final head = await git(['rev-parse', 'HEAD'], cwd: fork);
    final forkRevision = '${head.stdout}'.trim();

    final manager = ManagedCheckouts(
      paths: ManagedCheckoutPaths('${temp.path}/sdks_fork'),
      upstreamUrl: upstream,
      releasesUrl: null,
    );
    final job = await awaitJob(
      manager.create(
        EditorBuildInfo(
          frameworkVersion: '9.9.9-fork',
          frameworkRevision: forkRevision,
          repositoryUrl: fork,
        ),
      ),
    );
    expect(job.error, isNull);
    expect(job.log.join('\n'), contains('Commit not upstream'));
    expect(job.result, isNotNull);
    // The checkout really sits at the fork commit.
    final at = await git(['-C', job.result!.sdkRoot, 'rev-parse', 'HEAD']);
    expect('${at.stdout}'.trim(), forkRevision);
  });

  test('fails cleanly for an unknown revision', () async {
    final manager = ManagedCheckouts(
      paths: ManagedCheckoutPaths('${temp.path}/sdks2'),
      upstreamUrl: upstream,
      releasesUrl: null,
    );
    final job = await awaitJob(
      manager.create(
        EditorBuildInfo(frameworkVersion: 'x', frameworkRevision: 'f' * 40),
      ),
    );
    expect(job.result, isNull);
    expect(job.error, contains('not'));
  });

  test('refuses to delete an unmanaged installation', () async {
    final manager = ManagedCheckouts(
      paths: ManagedCheckoutPaths('${temp.path}/sdks3'),
      upstreamUrl: upstream,
      releasesUrl: null,
    );
    expect(
      () => manager.delete(
        const FlutterInstallation(
          id: 'x',
          name: 'X',
          flutterBin: '/somewhere/else/bin/flutter',
        ),
      ),
      throwsArgumentError,
    );
  });

  group('release archives', () {
    late String archivePath;
    late String archiveName;
    late String archiveSha;
    final arch = Platform.version.contains('arm64') ? 'arm64' : 'x64';
    final os = Platform.isMacOS ? 'macos' : 'linux';

    setUpAll(() async {
      // The fake SDK packed the way releases are, a top-level flutter/.
      final stage = '${temp.path}/archive_stage';
      Directory(stage).createSync(recursive: true);
      await Process.run('cp', ['-R', upstream, '$stage/flutter']);
      Directory('$stage/flutter/.git').deleteSync(recursive: true);
      archiveName = Platform.isMacOS
          ? 'flutter_test.zip'
          : 'flutter_test.tar.xz';
      archivePath = '${temp.path}/$archiveName';
      final packed = Platform.isMacOS
          ? await Process.run('ditto', [
              '-c',
              '-k',
              '--keepParent',
              '$stage/flutter',
              archivePath,
            ])
          : await Process.run('tar', [
              '-cJf',
              archivePath,
              '-C',
              stage,
              'flutter',
            ]);
      expect(packed.exitCode, 0, reason: '${packed.stderr}');
      archiveSha = '${sha256.convert(File(archivePath).readAsBytesSync())}';
    });

    /// Serves the manifest and the archive over raw HTTP/1.1. The first
    /// [dropFirst] archive responses promise the whole file, send part of
    /// it, and hang up. Records each archive request's Range offset.
    Future<(ServerSocket, List<int>)> serve({
      required String sha,
      required String hash,
      int dropFirst = 0,
    }) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final offsets = <int>[];
      final bytes = File(archivePath).readAsBytesSync();
      final manifest = utf8.encode(
        jsonEncode({
          'base_url': base,
          'releases': [
            {
              'hash': hash,
              'version': '9.9.9',
              'dart_sdk_arch': arch,
              'archive': 'stable/$os/$archiveName',
              'sha256': sha,
            },
          ],
        }),
      );
      var archiveRequests = 0;
      server.listen((socket) async {
        final buffer = <int>[];
        await for (final data in socket) {
          buffer.addAll(data);
          final text = latin1.decode(buffer);
          if (!text.contains('\r\n\r\n')) continue;
          final lines = text.split('\r\n');
          final path = lines.first.split(' ')[1];
          void head(int status, int length, [String extra = '']) => socket.add(
            latin1.encode(
              'HTTP/1.1 $status X\r\nContent-Length: $length\r\n'
              'Connection: close\r\n$extra\r\n',
            ),
          );
          if (path.endsWith('releases_$os.json')) {
            head(200, manifest.length);
            socket.add(manifest);
          } else if (path.endsWith(archiveName)) {
            final range = RegExp(
              r'^range: bytes=(\d+)-',
              caseSensitive: false,
              multiLine: true,
            ).firstMatch(text);
            final offset = range == null ? 0 : int.parse(range.group(1)!);
            offsets.add(offset);
            if (archiveRequests++ < dropFirst) {
              head(200, bytes.length);
              socket.add(bytes.sublist(0, bytes.length ~/ 2));
              await socket.flush();
              socket.destroy();
              return;
            }
            final body = bytes.sublist(offset);
            head(
              offset == 0 ? 200 : 206,
              body.length,
              offset == 0
                  ? ''
                  : 'Content-Range: bytes $offset-${bytes.length - 1}/'
                        '${bytes.length}\r\n',
            );
            socket.add(body);
          } else {
            head(404, 0);
          }
          await socket.flush();
          await socket.close();
          return;
        }
      });
      return (server, offsets);
    }

    test('installs from the archive, resuming a dropped download', () async {
      final (server, offsets) = await serve(
        sha: archiveSha,
        hash: revision,
        dropFirst: 1,
      );
      addTearDown(server.close);
      final manager = ManagedCheckouts(
        paths: ManagedCheckoutPaths('${temp.path}/sdks_archive'),
        upstreamUrl: upstream,
        releasesUrl: 'http://127.0.0.1:${server.port}',
        retryDelay: (_) => Duration.zero,
      );
      final job = await awaitJob(
        manager.create(
          EditorBuildInfo(
            frameworkVersion: '9.9.9',
            frameworkRevision: revision,
          ),
        ),
      );
      expect(job.error, isNull, reason: job.log.join('\n'));
      expect(job.phases, ManagedCheckoutPhase.archivePlan);
      expect(job.log.join('\n'), contains('Download interrupted'));
      // The retry asked for the rest of the file, not the whole thing.
      expect(offsets, hasLength(2));
      expect(offsets.first, 0);
      expect(offsets.last, greaterThan(0));
      expect(File(job.result!.flutterBin).existsSync(), isTrue);
      expect(job.result!.resolvedImpellerc, isNotNull);
      // No mirror was cloned, and the archive was cleaned up after unpacking.
      expect(Directory(manager.paths.mirror).existsSync(), isFalse);
      expect(Directory(manager.paths.downloads).listSync(), isEmpty);
    });

    test('rejects an archive whose checksum does not match', () async {
      final (server, _) = await serve(sha: '0' * 64, hash: revision);
      addTearDown(server.close);
      final manager = ManagedCheckouts(
        paths: ManagedCheckoutPaths('${temp.path}/sdks_corrupt'),
        upstreamUrl: upstream,
        releasesUrl: 'http://127.0.0.1:${server.port}',
        retryDelay: (_) => Duration.zero,
      );
      final job = await awaitJob(
        manager.create(
          EditorBuildInfo(
            frameworkVersion: '9.9.9',
            frameworkRevision: revision,
          ),
        ),
      );
      expect(job.result, isNull);
      expect(job.error, contains('checksum'));
      expect(Directory(manager.paths.downloads).listSync(), isEmpty);
    });

    test('gives up after repeated drops with an actionable error', () async {
      final (server, offsets) = await serve(
        sha: archiveSha,
        hash: revision,
        dropFirst: 99,
      );
      addTearDown(server.close);
      final manager = ManagedCheckouts(
        paths: ManagedCheckoutPaths('${temp.path}/sdks_flaky'),
        upstreamUrl: upstream,
        releasesUrl: 'http://127.0.0.1:${server.port}',
        maxAttempts: 3,
        retryDelay: (_) => Duration.zero,
      );
      final job = await awaitJob(
        manager.create(
          EditorBuildInfo(
            frameworkVersion: '9.9.9',
            frameworkRevision: revision,
          ),
        ),
      );
      expect(job.result, isNull);
      expect(offsets, hasLength(3));
      expect(job.error, contains('failed after 3 attempts'));
      expect(job.error, contains('already have'));
      expect(job.error, isNot(contains('Exception')));
    });

    test('falls back to git for a commit that is not a release', () async {
      final (server, offsets) = await serve(sha: archiveSha, hash: 'a' * 40);
      addTearDown(server.close);
      final manager = ManagedCheckouts(
        paths: ManagedCheckoutPaths('${temp.path}/sdks_unreleased'),
        upstreamUrl: upstream,
        releasesUrl: 'http://127.0.0.1:${server.port}',
      );
      final job = await awaitJob(
        manager.create(
          EditorBuildInfo(
            frameworkVersion: '9.9.9',
            frameworkRevision: revision,
          ),
        ),
      );
      expect(job.error, isNull, reason: job.log.join('\n'));
      expect(job.phases, ManagedCheckoutPhase.gitPlan);
      expect(offsets, isEmpty);
      expect(Directory(manager.paths.mirror).existsSync(), isTrue);
    });
  });
}
