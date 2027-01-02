/// The loopback channel other commands use to reach a `dev run` wrapper. A
/// request is one JSON line `{token, request, ...}` and the reply is one
/// JSON line.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'errors.dart';

/// The wrapper did not answer as a control channel, so its instance is
/// stale.
class ControlUnreachable implements Exception {
  const ControlUnreachable(this.reason);
  final String reason;

  @override
  String toString() => 'ControlUnreachable($reason)';
}

/// Handles one control request. Returns the reply's fields, or throws a
/// [DevToolException] to report a failure.
typedef ControlHandler =
    Future<Map<String, Object?>> Function(
      String request,
      Map<String, Object?> message,
    );

/// A random token for one wrapper.
String newControlToken([Random? random]) {
  final source = random ?? Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      source.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// Listens on loopback for control requests that carry [token].
class ControlServer {
  ControlServer._(this._server, this.token, this._handler, this._immediate) {
    _server.listen(_serve);
  }

  /// Binds an ephemeral loopback port. Requests named in [immediate] are
  /// answered at once, and every other request waits for the one before it.
  static Future<ControlServer> bind({
    required String token,
    required ControlHandler handler,
    Set<String> immediate = const {'status'},
  }) async => ControlServer._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    token,
    handler,
    immediate,
  );

  static const int _maxRequestBytes = 64 * 1024;

  final ServerSocket _server;
  final String token;
  final ControlHandler _handler;
  final Set<String> _immediate;
  final Set<Future<void>> _serving = {};
  Future<void> _queue = Future.value();

  int get port => _server.port;

  void _serve(Socket socket) {
    late final Future<void> serving;
    serving = _answer(socket).whenComplete(() => _serving.remove(serving));
    _serving.add(serving);
  }

  Future<void> _answer(Socket socket) async {
    Map<String, Object?> reply;
    try {
      final line = await _readLine(socket).timeout(const Duration(seconds: 5));
      reply = await _dispatch(line);
    } on TimeoutException {
      reply = _failure(
        DevToolException(DevErrorCode.badData, 'No request line arrived.'),
      );
    } on DevToolException catch (e) {
      reply = _failure(e);
    } catch (e) {
      reply = _failure(DevToolException(DevErrorCode.internal, '$e'));
    }
    try {
      socket.write('${jsonEncode(reply)}\n');
      await socket.flush();
    } on Object {
      // The client went away before the reply.
    } finally {
      socket.destroy();
    }
  }

  static Future<String> _readLine(Socket socket) async {
    final bytes = <int>[];
    await for (final chunk in socket) {
      final end = chunk.indexOf(0x0a);
      if (end >= 0) {
        bytes.addAll(chunk.sublist(0, end));
        break;
      }
      bytes.addAll(chunk);
      if (bytes.length > _maxRequestBytes) {
        throw DevToolException(
          DevErrorCode.badData,
          'The request is too long.',
        );
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  Future<Map<String, Object?>> _dispatch(String line) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      throw DevToolException(DevErrorCode.badData, 'The request is not JSON.');
    }
    if (decoded is! Map) {
      throw DevToolException(
        DevErrorCode.badData,
        'The request is not a JSON object.',
      );
    }
    final message = decoded.cast<String, Object?>();
    final given = message['token'];
    if (given is! String || !_sameToken(given, token)) {
      throw DevToolException(
        DevErrorCode.forbidden,
        'The control token is missing or wrong.',
        hint: 'Read the token from the instance file of this app.',
      );
    }
    final request = message['request'];
    if (request is! String) {
      throw DevToolException(
        DevErrorCode.badArgument,
        'The request has no "request" name.',
      );
    }
    if (_immediate.contains(request)) {
      return {'ok': true, ...await _handler(request, message)};
    }
    final previous = _queue;
    final done = Completer<void>();
    _queue = done.future;
    await previous;
    try {
      return {'ok': true, ...await _handler(request, message)};
    } finally {
      done.complete();
    }
  }

  static bool _sameToken(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }

  static Map<String, Object?> _failure(DevToolException e) => {
    'ok': false,
    ...e.toJson(),
  };

  /// Stops listening, after requests in flight have been answered.
  Future<void> close() async {
    await _server.close();
    await Future.wait(
      _serving.toList(),
    ).timeout(const Duration(seconds: 2), onTimeout: () => const []);
  }
}

/// Sends one control request and returns the reply. Throws
/// [ControlUnreachable] when nothing answers as a control channel, and
/// [TimeoutException] when the wrapper accepted the request but did not
/// reply within [timeout].
Future<Map<String, Object?>> sendControlRequest({
  required int port,
  required String token,
  required String request,
  Map<String, Object?> extra = const {},
  Duration timeout = const Duration(seconds: 5),
}) async {
  final Socket socket;
  try {
    socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: timeout,
    );
  } on SocketException catch (e) {
    throw ControlUnreachable(e.message);
  }
  try {
    socket.write(
      '${jsonEncode({...extra, 'token': token, 'request': request})}\n',
    );
    await socket.flush();
    final line = await utf8.decoder
        .bind(socket)
        .transform(const LineSplitter())
        .first
        .timeout(timeout);
    final decoded = jsonDecode(line);
    if (decoded is! Map) throw const ControlUnreachable('not a JSON object');
    return decoded.cast<String, Object?>();
  } on StateError {
    throw const ControlUnreachable('closed without a reply');
  } on SocketException catch (e) {
    throw ControlUnreachable(e.message);
  } on FormatException {
    throw const ControlUnreachable('the reply is not JSON');
  } finally {
    socket.destroy();
  }
}

/// Throws the [DevToolException] a failed control [reply] describes.
void throwIfControlFailed(Map<String, Object?> reply) {
  if (reply['ok'] == true) return;
  final error = reply['error'];
  if (error is! Map) {
    throw DevToolException(
      DevErrorCode.internal,
      'The wrapper sent a reply with no result.',
    );
  }
  throw DevToolException(
    error['code'] as String? ?? DevErrorCode.internal,
    error['message'] as String? ?? 'The wrapper rejected the request.',
    hint: error['hint'] as String?,
  );
}
