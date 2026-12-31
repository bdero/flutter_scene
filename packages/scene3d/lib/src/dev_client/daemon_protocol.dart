// TODO(dev-tools): share with the editor's copy in flutter_scene_editor
// (the line handling in lib/src/project/app_session.dart).

/// The `flutter run --machine` daemon protocol, one JSON array holding one
/// object per stdout line.
library;

import 'dart:async';
import 'dart:convert';

/// One line of daemon output.
sealed class DaemonMessage {
  const DaemonMessage();
}

/// A daemon event such as `app.debugPort`.
class DaemonEvent extends DaemonMessage {
  const DaemonEvent(this.name, this.params);
  final String name;
  final Map<String, Object?> params;

  @override
  String toString() => 'DaemonEvent($name, $params)';
}

/// The reply to a request the wrapper sent.
class DaemonResponse extends DaemonMessage {
  const DaemonResponse(this.id, this.result, this.error);
  final int id;
  final Object? result;
  final Object? error;

  @override
  String toString() => 'DaemonResponse($id, $result, $error)';
}

/// A line that is not a daemon message, treated as log output.
class DaemonText extends DaemonMessage {
  const DaemonText(this.line);
  final String line;

  @override
  String toString() => 'DaemonText($line)';
}

/// Decodes one stdout line.
DaemonMessage parseDaemonLine(String line) {
  final trimmed = line.trim();
  if (!trimmed.startsWith('[{') || !trimmed.endsWith('}]')) {
    return DaemonText(line);
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    return DaemonText(line);
  }
  if (decoded is! List || decoded.length != 1 || decoded.first is! Map) {
    return DaemonText(line);
  }
  final message = (decoded.first as Map).cast<String, Object?>();
  final id = message['id'];
  if (id is int && !message.containsKey('method')) {
    return DaemonResponse(id, message['result'], message['error']);
  }
  final event = message['event'];
  if (event is! String) return DaemonText(line);
  final params = message['params'];
  return DaemonEvent(
    event,
    params is Map ? params.cast<String, Object?>() : const {},
  );
}

/// Decodes daemon stdout bytes. Lines and multi-byte characters may be split
/// across chunks.
Stream<DaemonMessage> decodeDaemonOutput(Stream<List<int>> bytes) => bytes
    .transform(const Utf8Decoder(allowMalformed: true))
    .transform(const LineSplitter())
    .map(parseDaemonLine);

/// Encodes a request for the daemon's stdin, without the line ending.
String encodeDaemonRequest(
  int id,
  String method,
  Map<String, Object?> params,
) => '[${jsonEncode({'id': id, 'method': method, 'params': params})}]';
