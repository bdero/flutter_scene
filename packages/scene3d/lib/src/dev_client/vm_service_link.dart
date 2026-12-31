// TODO(dev-tools): share with the editor's copy in flutter_scene_editor
// (lib/src/project/vm_service_link.dart) once both can import one library.

/// A minimal JSON-RPC 2.0 client over the VM Service websocket, enough to
/// list isolates and invoke service extensions. Protocol per the Dart VM
/// Service spec (JSON-RPC 2.0 over a websocket).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Injectable websocket opener, so tests drive the protocol with a fake.
typedef VmSocketConnector = Future<VmServiceSocket> Function(String wsUri);

/// The duplex text channel a [VmServiceLink] speaks JSON-RPC over.
abstract interface class VmServiceSocket {
  Stream<dynamic> get messages;
  void send(String text);
  Future<void> close();
}

class _WebSocketVmSocket implements VmServiceSocket {
  _WebSocketVmSocket(this._socket);
  final WebSocket _socket;

  @override
  Stream<dynamic> get messages => _socket;
  @override
  void send(String text) => _socket.add(text);
  @override
  Future<void> close() => _socket.close();
}

Future<VmServiceSocket> _connectWebSocket(String wsUri) async =>
    _WebSocketVmSocket(await WebSocket.connect(wsUri));

/// One live VM Service connection.
class VmServiceLink {
  VmServiceLink._(this._socket) {
    _subscription = _socket.messages.listen(
      _onMessage,
      onError: (Object _) => _markDead('the VM service connection errored'),
      onDone: () => _markDead('the VM service connection closed'),
    );
  }

  static Future<VmServiceLink> connect(
    String wsUri, {
    VmSocketConnector? connector,
  }) async => VmServiceLink._(await (connector ?? _connectWebSocket)(wsUri));

  final VmServiceSocket _socket;
  late final StreamSubscription<dynamic> _subscription;
  int _requestId = 0;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  bool _disposed = false;
  bool _dead = false;

  /// Whether the socket can still carry requests.
  bool get isAlive => !_dead && !_disposed;

  void _onMessage(dynamic message) {
    if (message is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(message);
    } on FormatException {
      return;
    }
    if (decoded is! Map) return;
    final id = decoded['id'];
    final key = id is int ? id : (id is String ? int.tryParse(id) : null);
    if (key == null) return;
    _pending.remove(key)?.complete(decoded.cast<String, Object?>());
  }

  void _markDead(String reason) {
    _dead = true;
    _failAll(reason);
  }

  void _failAll(String reason) {
    for (final pending in _pending.values) {
      if (pending.isCompleted) continue;
      pending.complete({
        'error': {'message': reason, 'closed': true},
      });
    }
    _pending.clear();
  }

  /// Sends one JSON-RPC request. The response map carries `result` or
  /// `error`, and a dropped connection answers with an error whose `closed`
  /// is true. Throws [TimeoutException] when [timeout] passes first.
  Future<Map<String, Object?>> request(
    String method, {
    Map<String, Object?> params = const {},
    Duration? timeout,
  }) {
    if (_disposed || _dead) {
      return Future.value({
        'error': {
          'message': _disposed
              ? 'the VM service link is disposed'
              : 'the VM service connection is closed',
          'closed': true,
        },
      });
    }
    final id = ++_requestId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    _socket.send(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    if (timeout == null) return completer.future;
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('$method did not answer', timeout);
      },
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _failAll('the VM service link is disposed');
    await _subscription.cancel();
    await _socket.close();
  }
}
