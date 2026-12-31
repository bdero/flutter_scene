/// Error type and exit codes shared by the dev tool's commands.
library;

/// Process exit codes the dev tool uses.
abstract final class DevExit {
  static const int ok = 0;

  /// A check ran and failed, as when two images differ.
  static const int checkFailed = 1;
  static const int usage = 64;

  /// Bad data, or an argument the app rejected.
  static const int badData = 65;

  /// No app, or no dev service in it.
  static const int unavailable = 69;

  /// The app failed while handling the request.
  static const int internal = 70;
  static const int timeout = 75;
}

/// Error codes raised by the client itself.
abstract final class DevErrorCode {
  static const String usage = 'usage';
  static const String badArgument = 'bad_argument';
  static const String badData = 'bad_data';
  static const String sizeMismatch = 'size_mismatch';
  static const String noApp = 'no_app';
  static const String noInstance = 'no_instance';
  static const String serviceUnavailable = 'service_unavailable';
  static const String connectionFailed = 'connection_failed';
  static const String connectionClosed = 'connection_closed';
  static const String unknownMethod = 'unknown_method';
  static const String forbidden = 'forbidden';
  static const String reloadFailed = 'reload_failed';
  static const String runFailed = 'run_failed';

  /// Also the code the app reports for a wait that expired.
  static const String timeout = 'timeout';
  static const String internal = 'internal';
}

/// The exit code of every known error code, from the client and the app.
///
/// A code missing here exits with [DevExit.internal].
const Map<String, int> devExitCodes = {
  // Client side.
  DevErrorCode.usage: DevExit.usage,
  DevErrorCode.badArgument: DevExit.badData,
  DevErrorCode.badData: DevExit.badData,
  DevErrorCode.sizeMismatch: DevExit.badData,
  DevErrorCode.noApp: DevExit.unavailable,
  DevErrorCode.noInstance: DevExit.unavailable,
  DevErrorCode.serviceUnavailable: DevExit.unavailable,
  DevErrorCode.connectionFailed: DevExit.unavailable,
  DevErrorCode.connectionClosed: DevExit.unavailable,
  DevErrorCode.unknownMethod: DevExit.unavailable,
  DevErrorCode.forbidden: DevExit.unavailable,
  DevErrorCode.timeout: DevExit.timeout,
  DevErrorCode.internal: DevExit.internal,
  DevErrorCode.reloadFailed: DevExit.badData,
  DevErrorCode.runFailed: DevExit.unavailable,
  // App side.
  'invalid_argument': DevExit.badData,
  'not_found': DevExit.badData,
  'ambiguous': DevExit.badData,
  'unsupported': DevExit.unavailable,
  'no_host': DevExit.unavailable,
  'not_ready': DevExit.unavailable,
  'failed': DevExit.internal,
};

/// The exit code for error [code].
int exitCodeForError(String code) => devExitCodes[code] ?? DevExit.internal;

/// A failure with a stable [code], what went wrong, and what to do next.
class DevToolException implements Exception {
  DevToolException(
    this.code,
    this.message, {
    this.hint,
    this.details = const {},
    int? exitCode,
  }) : exitCode = exitCode ?? exitCodeForError(code);

  final String code;
  final String message;
  final String? hint;

  /// Extra fields the app attached, such as the candidates of an ambiguous
  /// selector.
  final Map<String, Object?> details;
  final int exitCode;

  /// The `{"error": {...}}` document printed under `--json`.
  Map<String, Object?> toJson() => {
    'error': {...details, 'code': code, 'message': message, 'hint': hint},
  };

  /// The text printed without `--json`.
  String describe() => hint == null ? message : '$message\n$hint';

  @override
  String toString() => 'DevToolException($code, $message)';
}
