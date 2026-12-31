/// A failed dev service call, with a stable code a client can branch on.
///
/// Throw one from a [SceneDevCommand] handler to report a typed failure. Any
/// other error a handler throws is reported with the code `failed`.
///
/// The codes are `not_found`, `ambiguous`, `invalid_argument`, `unsupported`,
/// `no_host`, `timeout`, `not_ready` and `failed`.
/// {@category Debugging and profiling}
class SceneDevException implements Exception {
  /// Creates a failure with a stable snake_case [code], a [message] saying
  /// what went wrong and an optional [hint] saying what to do next.
  const SceneDevException(this.code, this.message, {this.hint, this.details});

  /// No node, scene, view, method or command matches.
  static const String notFound = 'not_found';

  /// A selector matches more than one node.
  static const String ambiguous = 'ambiguous';

  /// An argument is missing, misspelled or of the wrong type.
  static const String invalidArgument = 'invalid_argument';

  /// The engine or platform cannot do this.
  static const String unsupported = 'unsupported';

  /// The call needs a mounted view and none has been.
  static const String noHost = 'no_host';

  /// A wait or a frame did not arrive in time.
  static const String timeout = 'timeout';

  /// The engine has not finished loading what the call needs.
  static const String notReady = 'not_ready';

  /// A handler threw.
  static const String failed = 'failed';

  /// The stable snake_case code.
  final String code;

  /// What went wrong.
  final String message;

  /// What to do next, when there is something to suggest.
  final String? hint;

  /// Extra JSON fields for the error, such as the candidates of an ambiguous
  /// selector.
  final Map<String, Object?>? details;

  /// The JSON object a client receives.
  Map<String, Object?> toJson() => {
    ...?details,
    'code': code,
    'message': message,
    'hint': ?hint,
  };

  @override
  String toString() =>
      'SceneDevException($code): $message${hint == null ? '' : ' $hint'}';
}
