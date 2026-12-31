/// The connection to a running app's dev service.
library;

import 'dart:async';
import 'dart:convert';

import 'errors.dart';
import 'vm_service_link.dart';

/// The prefix every dev service extension is registered under.
const String devExtensionPrefix = 'ext.flutter_scene.dev.';

/// The extension whose presence marks the isolate that runs the service.
const String devHelloExtension = '${devExtensionPrefix}hello';

/// How long a call waits for the app unless told otherwise.
const Duration defaultCallTimeout = Duration(seconds: 30);

/// Opens a [DevLink] to the VM service at a websocket URI.
typedef DevLinkConnector =
    Future<DevLink> Function(String wsUri, {required Duration timeout});

/// Calls dev service methods in one running app.
abstract interface class DevLink {
  /// Whether the connection can still carry calls.
  bool get isAlive;

  /// Calls [method] (a bare name such as `tree`) with [args] and returns the
  /// result's fields. Throws [DevToolException] when the app rejects the
  /// call, has no service, or does not answer within [timeout].
  Future<Map<String, Object?>> call(
    String method, {
    Map<String, Object?> args = const {},
    Duration? timeout,
  });

  Future<void> close();
}

/// A [DevLink] over the VM service websocket.
class VmDevLink implements DevLink {
  VmDevLink._(this._vm, this.defaultTimeout);

  /// Connects to [wsUri]. The isolate is found on the first call.
  static Future<VmDevLink> connect(
    String wsUri, {
    Duration timeout = defaultCallTimeout,
    VmSocketConnector? connector,
  }) async {
    final VmServiceLink vm;
    try {
      vm = await VmServiceLink.connect(
        wsUri,
        connector: connector,
      ).timeout(timeout);
    } on TimeoutException {
      throw DevToolException(
        DevErrorCode.timeout,
        'Connecting to $wsUri took longer than ${_seconds(timeout)}.',
        hint: 'Check that the app is still running.',
      );
    } on DevToolException {
      rethrow;
    } catch (e) {
      throw DevToolException(
        DevErrorCode.connectionFailed,
        'Could not connect to the VM service at $wsUri ($e).',
        hint: 'Check that the app is running and the URI is current.',
      );
    }
    return VmDevLink._(vm, timeout);
  }

  final VmServiceLink _vm;
  final Duration defaultTimeout;
  String? _isolateId;

  @override
  bool get isAlive => _vm.isAlive;

  @override
  Future<Map<String, Object?>> call(
    String method, {
    Map<String, Object?> args = const {},
    Duration? timeout,
  }) async {
    final budget = _Budget(method, timeout ?? defaultTimeout);
    final cached = _isolateId;
    final isolateId = cached ?? await _resolve(budget);
    _isolateId = isolateId;
    var response = await _send(isolateId, method, args, budget);
    // A hot restart replaces the isolate, so a cached id can be stale. The
    // call is sent again only when it cannot have reached the old isolate.
    if (cached != null && _neverRan(response)) {
      _isolateId = null;
      final fresh = await _resolve(budget);
      _isolateId = fresh;
      if (fresh != cached) {
        response = await _send(fresh, method, args, budget);
      }
    }
    return _decode(method, response);
  }

  Future<Map<String, Object?>> _send(
    String isolateId,
    String method,
    Map<String, Object?> args,
    _Budget budget,
  ) => budget.run(
    _vm.request(
      '$devExtensionPrefix$method',
      params: {'isolateId': isolateId, 'args': jsonEncode(args)},
      timeout: budget.remaining,
    ),
  );

  /// The id of the isolate that registered the dev service.
  Future<String> _resolve(_Budget budget) async {
    final vm = await budget.run(
      _vm.request('getVM', timeout: budget.remaining),
    );
    _throwIfClosed(vm, 'getVM');
    final isolates = ((vm['result'] as Map?)?['isolates'] as List?) ?? const [];
    for (final ref in isolates) {
      if (ref is! Map) continue;
      final isolateId = ref['id'];
      if (isolateId is! String) continue;
      final isolate = await budget.run(
        _vm.request(
          'getIsolate',
          params: {'isolateId': isolateId},
          timeout: budget.remaining,
        ),
      );
      _throwIfClosed(isolate, 'getIsolate');
      final rpcs =
          ((isolate['result'] as Map?)?['extensionRPCs'] as List?) ?? const [];
      if (rpcs.contains(devHelloExtension)) return isolateId;
    }
    throw DevToolException(
      DevErrorCode.serviceUnavailable,
      'The app has no flutter_scene dev service.',
      hint:
          'Only debug builds register it, once the app has constructed a '
          'Scene. After a restart it can take a moment to come back.',
    );
  }

  // Whether [response] says the extension was never invoked, so sending the
  // call again is safe.
  static bool _neverRan(Map<String, Object?> response) {
    final result = response['result'];
    if (result is Map && result['type'] == 'Sentinel') return true;
    final error = response['error'];
    if (error is! Map) return false;
    if (error['closed'] == true) return false;
    return _appError(error) == null;
  }

  static void _throwIfClosed(Map<String, Object?> response, String method) {
    final error = response['error'];
    if (error is! Map || error['closed'] != true) return;
    throw DevToolException(
      DevErrorCode.connectionClosed,
      'The VM service connection closed during $method.',
      hint: 'The app may have stopped. Run the status command to check.',
    );
  }

  // The `{code, message, hint}` an extension put in its error detail.
  static Map<String, Object?>? _appError(Map<dynamic, dynamic> error) {
    final data = error['data'];
    final details = data is Map ? data['details'] : null;
    if (details is! String) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(details);
    } on FormatException {
      return null;
    }
    if (decoded is! Map || decoded['code'] is! String) return null;
    return decoded.cast<String, Object?>();
  }

  static Map<String, Object?> _decode(
    String method,
    Map<String, Object?> response,
  ) {
    _throwIfClosed(response, method);
    final error = response['error'];
    if (error is Map) {
      final app = _appError(error);
      if (app != null) {
        throw DevToolException(
          app['code'] as String,
          '${app['message'] ?? 'The app rejected $method.'}',
          hint: app['hint'] as String?,
          details: {
            for (final entry in app.entries)
              if (!const {'code', 'message', 'hint'}.contains(entry.key))
                entry.key: entry.value,
          },
        );
      }
      if (error['code'] == -32601) {
        throw DevToolException(
          DevErrorCode.unknownMethod,
          'The app\'s dev service has no method "$method".',
          hint: 'Run the info command to list the methods this app supports.',
        );
      }
      final data = error['data'];
      final details = data is Map ? data['details'] : null;
      throw DevToolException(
        DevErrorCode.internal,
        'The app failed while handling $method, '
        '${details ?? error['message'] ?? error}',
      );
    }
    final result = response['result'];
    if (result is! Map || result['type'] == 'Sentinel') {
      throw DevToolException(
        DevErrorCode.serviceUnavailable,
        'The isolate that ran the dev service is gone.',
        hint: 'The app may be restarting. Try again in a moment.',
      );
    }
    return result.cast<String, Object?>()..remove('type');
  }

  @override
  Future<void> close() => _vm.dispose();
}

String _seconds(Duration d) {
  final s = d.inMilliseconds / 1000;
  return '${s == s.roundToDouble() ? s.round() : s} s';
}

// The time one call may spend across its requests.
class _Budget {
  _Budget(this.method, this.limit) : _watch = Stopwatch()..start();

  final String method;
  final Duration limit;
  final Stopwatch _watch;

  Duration get remaining {
    final left = limit - _watch.elapsed;
    return left > Duration.zero ? left : Duration.zero;
  }

  Future<T> run<T>(Future<T> request) async {
    try {
      return await request;
    } on TimeoutException {
      throw DevToolException(
        DevErrorCode.timeout,
        'The app did not answer $method within ${_seconds(limit)}.',
        hint:
            'It may be paused at a breakpoint, suspended in the background, '
            'or not drawing frames. Pass --timeout to wait longer.',
      );
    }
  }
}
