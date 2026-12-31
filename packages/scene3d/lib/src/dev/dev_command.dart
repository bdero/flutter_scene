import 'dart:async';

import 'package:scene_core/src/base/foundation.dart';

import 'dev_build.dart';
import 'dev_error.dart';
import 'dev_service.dart';

/// The JSON type a [SceneDevArgument] accepts.
/// {@category Debugging and profiling}
enum SceneDevArgumentType {
  /// A string.
  string,

  /// A whole number.
  integer,

  /// Any number.
  number,

  /// `true` or `false`.
  boolean,

  /// Any JSON value.
  json,
}

/// One named argument of a [SceneDevCommand].
/// {@category Debugging and profiling}
@immutable
class SceneDevArgument {
  /// Describes the argument [name] of the given [type].
  const SceneDevArgument(
    this.name,
    this.type, {
    this.required = false,
    this.summary = '',
  });

  /// The key the argument is passed under.
  final String name;

  /// The JSON type the value must have.
  final SceneDevArgumentType type;

  /// Whether a call without it is rejected.
  final bool required;

  /// One line a client shows next to the argument.
  final String summary;

  /// The descriptor a client reads.
  Map<String, Object?> toJson() => {
    'name': name,
    'type': type.name,
    'required': required,
    'summary': summary,
  };

  /// Throws `invalid_argument` unless [value] has this argument's type.
  void check(Object? value) {
    final ok = switch (type) {
      SceneDevArgumentType.string => value is String,
      SceneDevArgumentType.integer =>
        value is int || (value is double && value == value.roundToDouble()),
      SceneDevArgumentType.number => value is num,
      SceneDevArgumentType.boolean => value is bool,
      SceneDevArgumentType.json => true,
    };
    if (ok) return;
    throw SceneDevException(
      SceneDevException.invalidArgument,
      'Argument "$name" must be ${type.name}, got ${_describe(value)}.',
    );
  }
}

String _describe(Object? value) => switch (value) {
  null => 'null',
  String() => 'a string',
  bool() => 'a boolean',
  num() => 'a number',
  List() => 'a list',
  Map() => 'an object',
  _ => value.runtimeType.toString(),
};

/// Runs a [SceneDevCommand]. [args] holds the decoded JSON arguments, and the
/// result must be JSON encodable.
/// {@category Debugging and profiling}
typedef SceneDevCommandHandler =
    FutureOr<Object?> Function(Map<String, Object?> args);

/// A named action an app exposes to command line tools and coding agents
/// attached to it.
///
/// Use commands for what a tool cannot reach through the scene graph, such
/// as jumping to a named moment, granting an item, or reading game state.
///
/// ```dart
/// SceneDevCommands.register(
///   SceneDevCommand(
///     'game.goto',
///     summary: 'Jumps to a named moment.',
///     arguments: const [
///       SceneDevArgument(
///         'moment',
///         SceneDevArgumentType.string,
///         required: true,
///       ),
///     ],
///     handler: (args) => game.jumpTo(args['moment']! as String),
///   ),
/// );
/// ```
/// {@category Debugging and profiling}
@immutable
class SceneDevCommand {
  /// Creates a command called [name].
  ///
  /// A name is lowercase letters and digits in parts joined by `.` or `_`,
  /// such as `game.goto`.
  const SceneDevCommand(
    this.name, {
    required this.handler,
    this.summary = '',
    this.arguments = const [],
  });

  /// The name a client calls.
  final String name;

  /// One line a client shows in its command list.
  final String summary;

  /// The arguments [handler] reads. A call with any other key is rejected.
  final List<SceneDevArgument> arguments;

  /// Runs the command.
  final SceneDevCommandHandler handler;

  /// The descriptor a client reads.
  Map<String, Object?> toJson() => {
    'name': name,
    'summary': summary,
    'args': [for (final argument in arguments) argument.toJson()],
  };
}

/// Switches the tooling service.
/// {@category Debugging and profiling}
abstract final class SceneDevTools {
  /// Whether the app registers the service that command line tools and
  /// coding agents observe and drive the app through.
  ///
  /// Set false before the first scene is created to keep it off. A profile
  /// build carries the service only when built with
  /// `--dart-define=flutter_scene.dev_service=true`, and a release build
  /// never does.
  static bool get enabled => SceneDevService.enabled;
  static set enabled(bool value) => SceneDevService.enabled = value;
}

/// The commands an app has exposed to tools attached to it.
///
/// [register] stores nothing in a build without the service (see
/// [SceneDevTools.enabled]), so registration can stay in shipping code.
/// {@category Debugging and profiling}
abstract final class SceneDevCommands {
  static final Map<String, SceneDevCommand> _commands = {};

  static final RegExp _name = RegExp(r'^[a-z][a-z0-9]*([._][a-z0-9]+)*$');

  /// Exposes [command], replacing a command registered under the same name.
  ///
  /// Throws an [ArgumentError] when the name is malformed or belongs to a
  /// built-in method.
  static void register(SceneDevCommand command) {
    if (!kSceneDevService) return;
    final name = command.name;
    if (!_name.hasMatch(name)) {
      throw ArgumentError.value(
        name,
        'command.name',
        'Must be lowercase parts joined by "." or "_"',
      );
    }
    if (SceneDevService.instance.hasMethod(name)) {
      throw ArgumentError.value(
        name,
        'command.name',
        'Collides with a built-in method',
      );
    }
    _commands[name] = command;
  }

  /// Removes the command called [name]. Returns whether it was registered.
  static bool unregister(String name) => _commands.remove(name) != null;

  /// The registered commands, in registration order.
  @internal
  static Iterable<SceneDevCommand> get all => _commands.values;

  /// The command called [name], or null.
  @internal
  static SceneDevCommand? byName(String name) => _commands[name];
}
