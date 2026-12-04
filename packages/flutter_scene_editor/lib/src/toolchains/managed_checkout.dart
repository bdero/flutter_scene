/// Managed Flutter checkouts, created by the editor under its app data at the
/// exact commit the editor was built against. Creation is a cancellable job.
/// A commit with a published release installs from that release's archive (one
/// resumable, checksummed download); any other commit (a fork or master build)
/// clones into a shared bare mirror, so additional checkouts clone locally
/// (hardlinked, no network). Deletion removes only the checkout directory.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'editor_build_info.dart';
import 'flutter_installation.dart';

/// Where a managed checkout's pieces live under the app data directory.
class ManagedCheckoutPaths {
  const ManagedCheckoutPaths(this.sdksRoot);

  /// `<app data>/sdks`.
  final String sdksRoot;

  String get mirror => '$sdksRoot/shared.git';

  /// Partial and verified release archives (kept across attempts to resume).
  String get downloads => '$sdksRoot/downloads';

  String checkoutFor(String revision) =>
      '$sdksRoot/versions/${shortRevision(revision)}';

  static String shortRevision(String revision) =>
      revision.length > 10 ? revision.substring(0, 10) : revision;
}

enum ManagedCheckoutPhase {
  preflight('Checking engine artifact availability'),
  download('Downloading the Flutter release'),
  extract('Unpacking the Flutter release'),
  mirror('Updating the shared Flutter mirror'),
  clone('Creating the checkout'),
  bootstrap('Bootstrapping the Flutter tool'),
  precache('Downloading engine artifacts'),
  verify('Verifying the toolchain');

  const ManagedCheckoutPhase(this.label);

  final String label;

  static const archivePlan = [
    preflight,
    download,
    extract,
    bootstrap,
    precache,
    verify,
  ];

  static const gitPlan = [
    preflight,
    mirror,
    clone,
    bootstrap,
    precache,
    verify,
  ];
}

/// A running (or finished) managed checkout creation. Listen for progress;
/// [result] is set on success.
class ManagedCheckoutJob extends ChangeNotifier {
  ManagedCheckoutJob._(this._phases);

  static const int _maxLogLines = 500;
  // Trim in chunks; trimming one line per append is O(length) every line
  // once the buffer is at capacity.
  static const int _trimSlack = 128;

  List<ManagedCheckoutPhase> _phases;
  ManagedCheckoutPhase _phase = ManagedCheckoutPhase.preflight;
  final List<String> log = [];
  String? error;
  bool done = false;
  bool cancelled = false;
  FlutterInstallation? result;
  Process? _current;
  void Function()? _abortDownload;
  bool _disposed = false;
  bool _notifyScheduled = false;

  ManagedCheckoutPhase get phase => _phase;

  /// The phases this job runs, in order. Settles once pre-flight picks the
  /// release archive or the git route.
  List<ManagedCheckoutPhase> get phases => _phases;

  void _setPhase(ManagedCheckoutPhase phase) {
    _phase = phase;
    _line('== ${phase.label}');
  }

  void _line(String message) {
    log.add(message);
    if (log.length > _maxLogLines + _trimSlack) {
      log.removeRange(0, log.length - _maxLogLines);
    }
    // A clone/precache burst emits many lines per event; notify once per
    // burst, and never after dispose.
    if (_notifyScheduled || _disposed) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  void _finish({String? error, FlutterInstallation? result}) {
    this.error = error;
    this.result = result;
    done = true;
    if (!_disposed) notifyListeners();
  }

  /// Stops the job. A partial checkout is removed; a partial download is kept
  /// so the next attempt resumes it.
  void cancel() {
    cancelled = true;
    _current?.kill();
    _abortDownload?.call();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A user-facing install failure; its message is shown as is.
class _InstallFailure implements Exception {
  const _InstallFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A transient download failure worth retrying.
class _Interrupted implements Exception {
  const _Interrupted(this.reason);

  /// The plain message of a network error, without its type or URL.
  factory _Interrupted.from(IOException error) => _Interrupted(
    switch (error) {
      HttpException(:final message) => message,
      SocketException(:final message) => message,
      TlsException(:final message) => message,
      _ => '$error',
    }.toLowerCase(),
  );

  final String reason;

  @override
  String toString() => reason;
}

/// A published Flutter SDK archive for this host.
class _ReleaseArchive {
  const _ReleaseArchive(this.url, this.sha256, this.version);

  final Uri url;
  final String sha256;
  final String version;

  String get fileName => url.pathSegments.last;
}

const _useExistingHint =
    'You can also use a Flutter SDK you already have (add it in Settings if '
    'New Project does not list it).';

/// Creates, measures, and deletes managed checkouts.
class ManagedCheckouts {
  ManagedCheckouts({
    required this.paths,
    HttpClient? httpClient,
    this.upstreamUrl = defaultUpstreamUrl,
    this.releasesUrl = defaultReleasesUrl,
    this.maxAttempts = 5,
    this.stallTimeout = const Duration(seconds: 60),
    Duration Function(int attempt)? retryDelay,
  }) : _http = httpClient ?? HttpClient(),
       _retryDelay = retryDelay ?? _backoff;

  static const defaultUpstreamUrl = 'https://github.com/flutter/flutter.git';
  static const storageBase = 'https://storage.googleapis.com';
  static const defaultReleasesUrl =
      '$storageBase/flutter_infra_release/releases';

  final ManagedCheckoutPaths paths;
  final HttpClient _http;

  /// The flutter repository cloned into the mirror (a local path in tests).
  final String upstreamUrl;

  /// Where `releases_<os>.json` manifests live, or null to always use git.
  final String? releasesUrl;

  /// Attempts per network step before giving up.
  final int maxAttempts;

  /// How long a download may receive nothing before it is retried.
  final Duration stallTimeout;

  final Duration Function(int attempt) _retryDelay;

  static Duration _backoff(int attempt) =>
      Duration(seconds: attempt >= 5 ? 30 : 1 << attempt);

  static String get _hostOs => Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
      ? 'windows'
      : 'linux';

  static String get _hostArch =>
      Platform.version.contains('arm64') ? 'arm64' : 'x64';

  /// Whether [installation] lives under this manager's checkout root.
  bool owns(FlutterInstallation installation) =>
      installation.flutterBin.startsWith('${paths.sdksRoot}/');

  /// Starts creating a checkout matching [buildInfo]'s framework revision.
  /// Returns immediately; observe the job for progress and the result.
  ManagedCheckoutJob create(EditorBuildInfo buildInfo) {
    final job = ManagedCheckoutJob._(
      releasesUrl == null
          ? ManagedCheckoutPhase.gitPlan
          : ManagedCheckoutPhase.archivePlan,
    );
    unawaited(_create(job, buildInfo));
    return job;
  }

  Future<void> _create(ManagedCheckoutJob job, EditorBuildInfo info) async {
    final revision = info.frameworkRevision;
    if (revision == null) {
      job._finish(
        error:
            'The editor does not know its own Flutter revision (no build '
            'info was bundled), so a matching checkout cannot be created.',
      );
      return;
    }
    final dest = paths.checkoutFor(revision);
    try {
      // Pre-flight, fail fast when no prebuilt engine exists for the commit
      // (an engine-modifying fork build) before downloading anything.
      job._setPhase(ManagedCheckoutPhase.preflight);
      final contentHash = info.engineContentHash;
      if (contentHash != null) {
        await _checkArtifacts(job, contentHash);
      } else {
        job._line(
          'No engine content hash in the build info; skipping the '
          'availability pre-flight.',
        );
      }
      if (job.cancelled) return _abort(job, dest);

      // An existing healthy checkout is reused rather than recloned.
      if (File('$dest/bin/flutter').existsSync()) {
        job._line('Reusing the existing checkout at $dest');
      } else {
        final archive = await _findReleaseArchive(job, revision);
        if (job.cancelled) return _abort(job, dest);
        if (archive != null) {
          await _installArchive(job, archive, dest);
        } else {
          job._phases = ManagedCheckoutPhase.gitPlan;
          await _installFromGit(job, info, dest);
        }
      }
      if (job.cancelled) return _abort(job, dest);

      // Bootstrap and precache with the engine pinned to the pre-flighted
      // hash, short-circuiting the tool's git archaeology.
      final env = <String, String>{
        if (contentHash != null) 'FLUTTER_PREBUILT_ENGINE_VERSION': contentHash,
      };
      job._setPhase(ManagedCheckoutPhase.bootstrap);
      final flutterBin = '$dest/bin/flutter${Platform.isWindows ? '.bat' : ''}';
      final bootstrap = await _run(job, flutterBin, [
        '--version',
      ], environment: env);
      if (job.cancelled) return _abort(job, dest);
      if (bootstrap != 0) {
        return job._finish(
          error:
              'The Flutter tool failed to bootstrap (exit $bootstrap). See '
              'the log above; the checkout is kept for retry.',
        );
      }

      job._setPhase(ManagedCheckoutPhase.precache);
      final precache = await _run(job, flutterBin, [
        'precache',
        '--universal',
        if (Platform.isMacOS) '--macos',
        if (Platform.isLinux) '--linux',
        if (Platform.isWindows) '--windows',
      ], environment: env);
      if (job.cancelled) return _abort(job, dest);
      if (precache != 0) {
        return job._finish(
          error:
              'flutter precache failed (exit $precache). See the log; the '
              'checkout is kept, so trying again resumes from here.',
        );
      }

      job._setPhase(ManagedCheckoutPhase.verify);
      final impellerc = impellercForSdkRoot(dest);
      if (impellerc == null) {
        return job._finish(
          error:
              'impellerc did not appear in the checkout\'s artifact cache '
              'after precache. The commit\'s artifacts may be incomplete.',
        );
      }
      job._line('impellerc at $impellerc');
      final short = ManagedCheckoutPaths.shortRevision(revision);
      job._finish(
        result: FlutterInstallation(
          id: 'managed-$short',
          name: 'Managed ${info.frameworkVersion ?? 'Flutter'} ($short)',
          flutterBin: flutterBin,
          managed: true,
        ),
      );
    } on Exception catch (e) {
      if (job.cancelled) return _abort(job, dest);
      job._finish(error: '$e');
    }
  }

  void _abort(ManagedCheckoutJob job, String dest) {
    // A cancelled clone or unpack leaves a partial checkout; remove it. A
    // partial download stays for resume, and bootstrap and later phases keep
    // the checkout (retry is cheap from there).
    if (job.phase == ManagedCheckoutPhase.clone) _deleteQuietly(dest);
    if (job.phase == ManagedCheckoutPhase.extract) {
      _deleteQuietly('$dest.unpacking');
    }
    job._finish(error: 'Cancelled.');
  }

  static void _deleteQuietly(String path) {
    try {
      final dir = Directory(path);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Leave it; recreation clears it.
    }
  }

  /// HEAD-checks the Dart SDK and host engine artifacts for [contentHash].
  Future<void> _checkArtifacts(
    ManagedCheckoutJob job,
    String contentHash,
  ) async {
    final os = Platform.isMacOS
        ? 'darwin'
        : Platform.isWindows
        ? 'windows'
        : 'linux';
    final arch = _hostArch;
    // The macOS host dir stays darwin-x64 on every Mac (historical naming).
    final hostDir = Platform.isMacOS ? 'darwin-x64' : '$os-$arch';
    final urls = [
      '$storageBase/flutter_infra_release/flutter/$contentHash/'
          'dart-sdk-$os-$arch.zip',
      '$storageBase/flutter_infra_release/flutter/$contentHash/'
          '$hostDir/artifacts.zip',
    ];
    for (final url in urls) {
      final ok = await _headOk(url);
      job._line('${ok ? 'found' : 'MISSING'}  $url');
      if (!ok) {
        throw _InstallFailure(
          'No prebuilt engine exists for this commit (content hash '
          '${ManagedCheckoutPaths.shortRevision(contentHash)}). Commits with '
          'engine changes need a locally built engine; register that SDK as '
          'a custom installation instead.',
        );
      }
    }
  }

  Future<bool> _headOk(String url) async {
    try {
      final request = await _http.headUrl(Uri.parse(url));
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode >= 200 && response.statusCode < 400;
    } on Exception {
      return false;
    }
  }

  /// The published archive for [revision] on this host, or null when the
  /// commit is not a release (or the manifest is unreachable).
  Future<_ReleaseArchive?> _findReleaseArchive(
    ManagedCheckoutJob job,
    String revision,
  ) async {
    final base = releasesUrl;
    if (base == null) return null;
    final manifestUrl = Uri.parse('$base/releases_$_hostOs.json');
    try {
      final request = await _http.getUrl(manifestUrl);
      final response = await request.close().timeout(stallTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        job._line('No release manifest (HTTP ${response.statusCode}).');
        return null;
      }
      final decoded = jsonDecode(
        await response.transform(utf8.decoder).join().timeout(stallTimeout),
      );
      if (decoded is! Map) return null;
      final archiveBase = decoded['base_url'] is String
          ? decoded['base_url'] as String
          : base;
      final releases = decoded['releases'];
      if (releases is! List) return null;
      for (final release in releases) {
        if (release is! Map || release['hash'] != revision) continue;
        final arch = release['dart_sdk_arch'];
        if (arch != _hostArch && !(arch == null && _hostArch == 'x64')) {
          continue;
        }
        final archive = release['archive'];
        final sha = release['sha256'];
        if (archive is! String || sha is! String) continue;
        job._line('Release ${release['version']} matches; using its archive.');
        return _ReleaseArchive(
          Uri.parse('$archiveBase/$archive'),
          sha,
          '${release['version'] ?? ''}',
        );
      }
      job._line('Commit is not a published release; cloning with git.');
      return null;
    } on Exception catch (e) {
      job._line('Release manifest unavailable ($e); cloning with git.');
      return null;
    }
  }

  Future<void> _installArchive(
    ManagedCheckoutJob job,
    _ReleaseArchive archive,
    String dest,
  ) async {
    job._setPhase(ManagedCheckoutPhase.download);
    final file = await _download(job, archive);
    if (job.cancelled) return;

    job._setPhase(ManagedCheckoutPhase.extract);
    final staging = Directory('$dest.unpacking');
    if (staging.existsSync()) staging.deleteSync(recursive: true);
    staging.createSync(recursive: true);
    final (exe, args) = _extractCommand(file.path, staging.path);
    final code = await _run(job, exe, args);
    if (job.cancelled) return;
    final root = Directory('${staging.path}/flutter');
    if (code != 0 || !root.existsSync()) {
      _deleteQuietly(staging.path);
      throw _InstallFailure(
        'Unpacking ${archive.fileName} failed'
        '${code != 0 ? ' (exit $code)' : ' (no flutter directory inside)'}. '
        'See the log.',
      );
    }
    root.renameSync(dest);
    _deleteQuietly(staging.path);
    // The archive is only needed until it is unpacked.
    try {
      file.deleteSync();
    } on FileSystemException {
      // Leftover space only.
    }
  }

  /// The system tool that unpacks [archive] into [into]. Windows names its
  /// own bsdtar explicitly, since a Git for Windows tar earlier on PATH
  /// cannot read zip files.
  static (String, List<String>) _extractCommand(String archive, String into) {
    if (archive.endsWith('.tar.xz')) {
      return ('tar', ['-xJf', archive, '-C', into]);
    }
    if (Platform.isMacOS) return ('ditto', ['-x', '-k', archive, into]);
    if (Platform.isWindows) {
      final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      return ('$systemRoot\\System32\\tar.exe', ['-xf', archive, '-C', into]);
    }
    return ('unzip', ['-q', archive, '-d', into]);
  }

  /// Downloads [archive], resuming a partial file and retrying interruptions,
  /// then checks its sha256. Returns the verified file.
  Future<File> _download(
    ManagedCheckoutJob job,
    _ReleaseArchive archive,
  ) async {
    Directory(paths.downloads).createSync(recursive: true);
    final file = File('${paths.downloads}/${archive.fileName}');
    final part = File('${file.path}.part');
    if (!file.existsSync()) {
      for (var attempt = 1; ; attempt++) {
        try {
          await _downloadOnce(job, archive, part);
          break;
        } on _Interrupted catch (e) {
          if (job.cancelled) return part;
          if (attempt >= maxAttempts) {
            throw _InstallFailure(
              'Downloading Flutter ${archive.version} failed after $attempt '
              'attempts ($e). Check the connection and try again; the '
              'download resumes where it stopped. $_useExistingHint',
            );
          }
          final delay = _retryDelay(attempt);
          job._line(
            'Download interrupted ($e); retrying in ${delay.inSeconds}s '
            '(attempt ${attempt + 1} of $maxAttempts).',
          );
          await Future<void>.delayed(delay);
          if (job.cancelled) return part;
        }
      }
      if (job.cancelled) return part;
      part.renameSync(file.path);
    }
    job._line('Verifying the archive checksum');
    final digest = await sha256.bind(file.openRead()).first;
    if ('$digest' != archive.sha256.toLowerCase()) {
      file.deleteSync();
      throw _InstallFailure(
        'The downloaded ${archive.fileName} is corrupt (checksum mismatch) '
        'and was deleted. Try again.',
      );
    }
    return file;
  }

  /// One download attempt, appending to [part] from its current length.
  Future<void> _downloadOnce(
    ManagedCheckoutJob job,
    _ReleaseArchive archive,
    File part,
  ) async {
    final offset = part.existsSync() ? part.lengthSync() : 0;
    final HttpClientResponse response;
    try {
      final request = await _http.getUrl(archive.url);
      if (offset > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      }
      job._abortDownload = request.abort;
      response = await request.close().timeout(stallTimeout);
    } on IOException catch (e) {
      throw _Interrupted.from(e);
    } on TimeoutException {
      throw const _Interrupted('no response');
    }
    final status = response.statusCode;
    if (status == HttpStatus.requestedRangeNotSatisfiable && offset > 0) {
      // Already complete; the checksum decides.
      await response.drain<void>();
      return;
    }
    final resumed = status == HttpStatus.partialContent;
    if (status != HttpStatus.ok && !resumed) {
      await response.drain<void>();
      if (status >= 500) throw _Interrupted('HTTP $status');
      throw _InstallFailure(
        'Downloading ${archive.url} failed (HTTP $status). $_useExistingHint',
      );
    }
    final start = resumed ? offset : 0;
    final total = response.contentLength < 0
        ? -1
        : start + response.contentLength;
    if (resumed) job._line('Resuming at ${_megabytes(offset)}');
    final sink = part.openWrite(
      mode: resumed ? FileMode.append : FileMode.write,
    );
    var received = start;
    var reported = -1;
    try {
      await for (final chunk in response.timeout(stallTimeout)) {
        if (job.cancelled) break;
        sink.add(chunk);
        received += chunk.length;
        // Every 5%, or every 100 MB when the size is unknown.
        final step = total > 0
            ? received * 20 ~/ total
            : received ~/ (100 << 20);
        if (step != reported) {
          reported = step;
          job._line(
            total > 0
                ? 'Downloaded ${_megabytes(received)} of ${_megabytes(total)}'
                : 'Downloaded ${_megabytes(received)}',
          );
        }
      }
    } on TimeoutException {
      throw const _Interrupted('the connection stalled');
    } on IOException catch (e) {
      throw _Interrupted.from(e);
    } finally {
      job._abortDownload = null;
      await sink.close();
    }
    if (!job.cancelled && total > 0 && received < total) {
      throw const _Interrupted('the connection closed early');
    }
  }

  static String _megabytes(int bytes) =>
      '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';

  Future<void> _installFromGit(
    ManagedCheckoutJob job,
    EditorBuildInfo info,
    String dest,
  ) async {
    final revision = info.frameworkRevision!;
    job._setPhase(ManagedCheckoutPhase.mirror);
    await _updateMirror(job, info);
    if (job.cancelled) return;

    job._setPhase(ManagedCheckoutPhase.clone);
    Directory('${paths.sdksRoot}/versions').createSync(recursive: true);
    // A local clone hardlinks the mirror's objects, no network.
    await _git(job, [
      'clone',
      '--no-checkout',
      paths.mirror,
      dest,
    ], check: true);
    await _git(job, [
      '-C',
      dest,
      'remote',
      'set-url',
      'origin',
      upstreamUrl,
    ], check: true);
    await _git(job, [
      '-C',
      dest,
      'checkout',
      '--detach',
      revision,
    ], check: true);
  }

  Future<void> _updateMirror(
    ManagedCheckoutJob job,
    EditorBuildInfo info,
  ) async {
    Directory(paths.sdksRoot).createSync(recursive: true);
    if (!Directory(paths.mirror).existsSync()) {
      await _gitWithRetry(
        job,
        ['clone', '--bare', upstreamUrl, paths.mirror],
        // A failed clone leaves a partial mirror that a retry cannot reuse.
        beforeRetry: () => _deleteQuietly(paths.mirror),
      );
    } else {
      await _gitWithRetry(job, [
        '-C',
        paths.mirror,
        'fetch',
        '--prune',
        '--tags',
        'origin',
        '+refs/heads/*:refs/heads/*',
      ]);
    }
    if (job.cancelled) return;
    // A fork-built editor's commit may not exist upstream; fetch it from the
    // fork into the mirror by SHA (GitHub serves arbitrary reachable SHAs).
    final revision = info.frameworkRevision!;
    final present = await _git(job, [
      '-C',
      paths.mirror,
      'cat-file',
      '-e',
      '$revision^{commit}',
    ]);
    if (present != 0) {
      final fork = _httpsUrl(info.repositoryUrl);
      if (fork == null || fork == upstreamUrl) {
        throw _InstallFailure(
          'Commit ${ManagedCheckoutPaths.shortRevision(revision)} was not '
          'found in flutter/flutter.',
        );
      }
      job._line('Commit not upstream; fetching from $fork');
      // Fetch into a pinned ref so the commit stays reachable in the mirror
      // (an unreferenced object would not survive gc and would not be
      // guaranteed present in clones).
      final fetched = await _git(job, [
        '-C',
        paths.mirror,
        'fetch',
        fork,
        '+$revision:refs/managed/$revision',
      ]);
      if (fetched != 0) {
        throw _InstallFailure(
          'Commit ${ManagedCheckoutPaths.shortRevision(revision)} was not '
          'found upstream or in $fork.',
        );
      }
    }
  }

  /// Runs a networked git command, retrying failures (usually a dropped
  /// connection on a large transfer).
  Future<void> _gitWithRetry(
    ManagedCheckoutJob job,
    List<String> args, {
    void Function()? beforeRetry,
  }) async {
    for (var attempt = 1; ; attempt++) {
      final code = await _git(job, args);
      if (code == 0 || job.cancelled) return;
      if (attempt >= maxAttempts) {
        throw _InstallFailure(
          'Getting Flutter from GitHub failed after $attempt attempts (git '
          'exited with $code). This is usually a dropped connection; try '
          'again. $_useExistingHint',
        );
      }
      beforeRetry?.call();
      final delay = _retryDelay(attempt);
      job._line(
        'git exited with $code; retrying in ${delay.inSeconds}s '
        '(attempt ${attempt + 1} of $maxAttempts).',
      );
      await Future<void>.delayed(delay);
      if (job.cancelled) return;
    }
  }

  /// Normalizes a git remote (ssh or https) to a fetchable URL, passing
  /// local paths through (tests use a local fork repo), or null.
  static String? _httpsUrl(String? remote) {
    if (remote == null || remote.isEmpty) return null;
    if (remote.startsWith('https://') || remote.startsWith('/')) return remote;
    final ssh = RegExp(r'^git@([^:]+):(.+)$').firstMatch(remote);
    if (ssh != null) return 'https://${ssh.group(1)}/${ssh.group(2)}';
    return null;
  }

  Future<int> _git(
    ManagedCheckoutJob job,
    List<String> args, {
    bool check = false,
  }) => _run(job, 'git', args, check: check);

  Future<int> _run(
    ManagedCheckoutJob job,
    String executable,
    List<String> args, {
    Map<String, String>? environment,
    bool check = false,
  }) async {
    job._line('+ $executable ${args.join(' ')}');
    final process = await Process.start(
      executable,
      args,
      environment: environment,
      workingDirectory: paths.sdksRoot,
    );
    job._current = process;
    Future<void> tail(Stream<List<int>> stream) => stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) {
          if (line.trim().isNotEmpty) job._line(line);
        });
    final drained = Future.wait([tail(process.stdout), tail(process.stderr)]);
    final exitCode = await process.exitCode;
    await drained;
    job._current = null;
    if (check && exitCode != 0 && !job.cancelled) {
      throw _InstallFailure('$executable exited with $exitCode. See the log.');
    }
    return exitCode;
  }

  /// On-disk sizes of a managed checkout, the tool/artifact cache vs the git
  /// checkout, three different rebuild costs.
  Future<(int cacheBytes, int checkoutBytes)> sizeOf(
    FlutterInstallation installation,
  ) async {
    final root = installation.sdkRoot;
    final cache = await _directorySize('$root/bin/cache');
    final total = await _directorySize(root);
    return (cache, total - cache);
  }

  Future<int> _directorySize(String path) async {
    var total = 0;
    final dir = Directory(path);
    if (!dir.existsSync()) return 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += entity.lengthSync();
        } on FileSystemException {
          // Unreadable entries only shrink the estimate.
        }
      }
    }
    return total;
  }

  /// Deletes the managed checkout from disk. The shared mirror stays (it
  /// makes recreation cheap and is small next to a checkout).
  Future<void> delete(FlutterInstallation installation) async {
    if (!owns(installation)) {
      throw ArgumentError(
        'Installation "${installation.name}" is not managed by the editor.',
      );
    }
    final root = installation.sdkRoot;
    if (Directory(root).existsSync()) {
      await Directory(root).delete(recursive: true);
    }
  }
}
