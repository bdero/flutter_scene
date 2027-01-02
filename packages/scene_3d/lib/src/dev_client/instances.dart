/// Instance files, the record a `dev run` wrapper leaves so other commands
/// can find the app it owns.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'control_channel.dart';
import 'errors.dart';

/// Joins path [parts] with the platform separator.
String joinPath(String first, [String? b, String? c, String? d, String? e]) =>
    [first, ?b, ?c, ?d, ?e].join(Platform.pathSeparator);

/// The nearest ancestor of [from] holding a pubspec.yaml, or [from] itself
/// when none does.
Directory findProjectRoot(Directory from) {
  var directory = from.absolute;
  while (true) {
    if (File(joinPath(directory.path, 'pubspec.yaml')).existsSync()) {
      return _canonical(directory);
    }
    final parent = directory.parent;
    if (parent.path == directory.path) return _canonical(from.absolute);
    directory = parent;
  }
}

Directory _canonical(Directory directory) {
  try {
    return Directory(directory.resolveSymbolicLinksSync());
  } on FileSystemException {
    return directory;
  }
}

/// One app started by `dev run`.
class DevInstance {
  const DevInstance({
    required this.id,
    required this.name,
    required this.pid,
    required this.device,
    required this.wsUri,
    required this.controlPort,
    required this.token,
    required this.startedAt,
    required this.projectRoot,
  });

  final String id;

  /// What `--instance` matches, the device id unless set.
  final String name;

  /// The wrapper process.
  final int pid;
  final String? device;

  /// The VM service, null until the app reports its debug port.
  final String? wsUri;
  final int controlPort;
  final String token;
  final DateTime startedAt;
  final String projectRoot;

  DevInstance copyWith({String? name, String? device, String? wsUri}) =>
      DevInstance(
        id: id,
        name: name ?? this.name,
        pid: pid,
        device: device ?? this.device,
        wsUri: wsUri ?? this.wsUri,
        controlPort: controlPort,
        token: token,
        startedAt: startedAt,
        projectRoot: projectRoot,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'pid': pid,
    'device': device,
    'wsUri': wsUri,
    'controlPort': controlPort,
    'token': token,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'projectRoot': projectRoot,
  };

  /// The fields safe to print, everything but the token.
  Map<String, Object?> toPublicJson() => toJson()..remove('token');

  static DevInstance? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final pid = json['pid'];
    final controlPort = json['controlPort'];
    final token = json['token'];
    final startedAt = json['startedAt'];
    final projectRoot = json['projectRoot'];
    if (id is! String ||
        name is! String ||
        pid is! int ||
        controlPort is! int ||
        token is! String ||
        startedAt is! String ||
        projectRoot is! String) {
      return null;
    }
    final started = DateTime.tryParse(startedAt);
    if (started == null) return null;
    return DevInstance(
      id: id,
      name: name,
      pid: pid,
      device: json['device'] as String?,
      wsUri: json['wsUri'] as String?,
      controlPort: controlPort,
      token: token,
      startedAt: started,
      projectRoot: projectRoot,
    );
  }
}

/// The instance directories of one project.
class InstanceStore {
  InstanceStore(Directory projectRoot)
    : projectRoot = findProjectRoot(projectRoot);

  final Directory projectRoot;

  /// Everything the dev tool writes for this project.
  Directory get devDirectory => Directory(
    joinPath(projectRoot.path, '.dart_tool', 'flutter_scene', 'dev'),
  );

  Directory get instancesDirectory =>
      Directory(joinPath(devDirectory.path, 'instances'));

  Directory get snapshotsDirectory =>
      Directory(joinPath(devDirectory.path, 'snapshots'));

  Directory directoryOf(String id) =>
      Directory(joinPath(instancesDirectory.path, id));

  /// The app log of instance [id].
  File logFileOf(String id) => File(joinPath(directoryOf(id).path, 'log'));

  File _recordOf(String id) =>
      File(joinPath(directoryOf(id).path, 'instance.json'));

  /// Writes [instance] under a temporary name, then renames the directory
  /// into place so a reader never sees a partial record.
  void create(DevInstance instance) {
    instancesDirectory.createSync(recursive: true);
    final temp = Directory(
      joinPath(instancesDirectory.path, '.tmp-${instance.id}'),
    );
    if (temp.existsSync()) temp.deleteSync(recursive: true);
    temp.createSync();
    File(
      joinPath(temp.path, 'instance.json'),
    ).writeAsStringSync(_encode(instance));
    File(joinPath(temp.path, 'log')).writeAsStringSync('');
    temp.renameSync(directoryOf(instance.id).path);
  }

  /// Replaces the record of an existing instance.
  void update(DevInstance instance) {
    final record = _recordOf(instance.id);
    if (!record.parent.existsSync()) return;
    final temp = File('${record.path}.tmp');
    temp.writeAsStringSync(_encode(instance));
    temp.renameSync(record.path);
  }

  static String _encode(DevInstance instance) =>
      '${const JsonEncoder.withIndent('  ').convert(instance.toJson())}\n';

  DevInstance? read(String id) {
    final record = _recordOf(id);
    try {
      return DevInstance.fromJson(jsonDecode(record.readAsStringSync()));
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Every readable record, newest first. Directories still being written
  /// are skipped.
  List<DevInstance> list() {
    if (!instancesDirectory.existsSync()) return const [];
    final instances = <DevInstance>[];
    for (final entry in instancesDirectory.listSync()) {
      if (entry is! Directory) continue;
      final id = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      if (id.startsWith('.')) continue;
      final instance = read(id);
      if (instance != null) instances.add(instance);
    }
    instances.sort((a, b) {
      final byTime = b.startedAt.compareTo(a.startedAt);
      return byTime != 0 ? byTime : b.id.compareTo(a.id);
    });
    return instances;
  }

  void remove(String id) {
    final directory = directoryOf(id);
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on FileSystemException {
      // Another command removed it first.
    }
  }

  /// A fresh instance id, sortable by start time.
  static String newId(DateTime now, int pid) =>
      '${now.toUtc().millisecondsSinceEpoch.toRadixString(36)}-$pid';
}

/// Asks the wrapper that owns an instance to do something.
typedef ControlRequester =
    Future<Map<String, Object?>> Function(
      DevInstance instance,
      String request, {
      Duration timeout,
    });

/// The default [ControlRequester], over the instance's loopback socket.
Future<Map<String, Object?>> requestInstanceControl(
  DevInstance instance,
  String request, {
  Duration timeout = const Duration(seconds: 5),
}) => sendControlRequest(
  port: instance.controlPort,
  token: instance.token,
  request: request,
  timeout: timeout,
);

/// A live instance and what its wrapper last reported.
class LiveInstance {
  const LiveInstance(this.instance, this.status);
  final DevInstance instance;

  /// The wrapper's `status` reply, empty when it was too busy to answer.
  final Map<String, Object?> status;

  /// `starting`, `running`, `restarting` or `stopping`.
  String get state => status['state'] as String? ?? 'busy';
}

/// The instances whose wrapper answers, newest first. An instance whose
/// control socket does not answer as that instance is stale, and its
/// directory is removed.
Future<List<LiveInstance>> liveInstances(
  InstanceStore store, {
  ControlRequester control = requestInstanceControl,
}) async {
  final live = <LiveInstance>[];
  for (final instance in store.list()) {
    final Map<String, Object?> status;
    try {
      status = await control(
        instance,
        'status',
        timeout: const Duration(seconds: 2),
      );
    } on TimeoutException {
      // Connected but slow to answer, so the wrapper is alive.
      live.add(LiveInstance(instance, const {}));
      continue;
    } on ControlUnreachable {
      store.remove(instance.id);
      continue;
    }
    final matches =
        status['ok'] == true &&
        status['id'] == instance.id &&
        status['projectRoot'] == instance.projectRoot;
    if (!matches) {
      store.remove(instance.id);
      continue;
    }
    // The wrapper learns the service URI before it rewrites the record.
    final wsUri = status['wsUri'];
    live.add(
      LiveInstance(
        wsUri is String ? instance.copyWith(wsUri: wsUri) : instance,
        status,
      ),
    );
  }
  return live;
}

/// The instance called [name] (a name or an id), or the newest one when
/// [name] is null.
Future<LiveInstance> findInstance(
  InstanceStore store, {
  String? name,
  ControlRequester control = requestInstanceControl,
}) async {
  final live = await liveInstances(store, control: control);
  if (name == null) {
    if (live.isNotEmpty) return live.first;
    throw DevToolException(
      DevErrorCode.noApp,
      'No running app was found for ${store.projectRoot.path}.',
      hint:
          'Start one with dart run flutter_scene:dev run, or pass '
          '--uri <ws uri> for an app started another way.',
    );
  }
  for (final candidate in live) {
    if (candidate.instance.name == name || candidate.instance.id == name) {
      return candidate;
    }
  }
  final names = [for (final candidate in live) candidate.instance.name];
  throw DevToolException(
    DevErrorCode.noInstance,
    'No running instance is called "$name".',
    hint: names.isEmpty
        ? 'Start one with dart run flutter_scene:dev run --instance $name.'
        : 'Running instances are ${names.join(', ')}.',
  );
}
