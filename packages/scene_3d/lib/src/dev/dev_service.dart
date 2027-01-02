import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:scene_core/src/base/foundation.dart';

import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/scene.dart';

import 'dev_build.dart';
import 'dev_command.dart';
import 'dev_error.dart';
import 'dev_host.dart';
import 'dev_identity.dart';
import 'dev_json.dart';
import 'dev_methods_host.dart';
import 'dev_methods_observe.dart';
import 'dev_methods_quality.dart';
import 'dev_methods_scene.dart';
import 'dev_methods_time.dart';

/// The version of the engine this service is part of.
// TODO(dev-service): generate this from pubspec.yaml at build time. Until
// then it is kept by hand and a test compares it with the pubspec.
const String sceneDevEngineVersion = '0.25.4';

/// Runs one dev service method on decoded JSON arguments.
@internal
typedef SceneDevHandler = Future<Map<String, Object?>> Function(SceneDevArgs);

/// A method of the dev service, with the description `hello` reports.
@internal
final class SceneDevMethod {
  /// Describes the method [name].
  const SceneDevMethod(
    this.name, {
    required this.summary,
    required this.handler,
    this.arguments = const [],
  });

  final String name;
  final String summary;
  final List<SceneDevArgument> arguments;
  final SceneDevHandler handler;

  /// The descriptor a client reads.
  Map<String, Object?> toJson() => {
    'name': name,
    'summary': summary,
    'args': [for (final argument in arguments) argument.toJson()],
  };
}

/// Lets command line tools and coding agents observe and drive the scenes of
/// a running debug build (or a profile build that opts in, see
/// [kSceneDevService]), over VM service extensions named
/// `ext.flutter_scene.dev.<method>`.
///
/// Each extension takes one parameter, `args`, a JSON object, and answers
/// with a JSON object. A failure is a service extension error whose detail
/// is `{"code", "message", "hint"}`. Nothing is registered in other builds.
@internal
final class SceneDevService {
  SceneDevService._() {
    for (final method in [
      SceneDevMethod(
        'hello',
        summary:
            'The protocol and engine versions and every method with its '
            'arguments. Read it once per connection.',
        handler: _hello,
      ),
      ...sceneMethods(this),
      ...observeMethods(this),
      ...qualityMethods(this),
      ...timeMethods(this),
      ...hostMethods(this),
      SceneDevMethod(
        'commands',
        summary: 'The commands the app registered.',
        handler: _commands,
      ),
      SceneDevMethod(
        'call',
        summary: 'Runs a command the app registered.',
        arguments: const [
          SceneDevArgument(
            'name',
            SceneDevArgumentType.string,
            required: true,
            summary: 'A name from commands.',
          ),
          SceneDevArgument(
            'args',
            SceneDevArgumentType.json,
            summary: 'An object of the arguments the command declares.',
          ),
        ],
        handler: _call,
      ),
    ]) {
      _methods[method.name] = method;
    }
  }

  /// The process-wide service.
  static final SceneDevService instance = SceneDevService._();

  /// Whether a build that carries the service registers it. Read when the first scene
  /// is created, so set it before then.
  static bool enabled = true;

  /// The wire protocol version, raised on an incompatible change.
  static const int protocol = 1;

  /// The prefix of every extension the service registers.
  static const String extensionPrefix = 'ext.flutter_scene.dev.';

  static bool _registered = false;

  /// Registers the extensions, once. Does nothing in a build without
  /// [kSceneDevService] or when [enabled] is false.
  static void ensureRegistered() {
    if (!kSceneDevService || _registered || !enabled) return;
    _registered = true;
    final service = instance;
    for (final name in service._methods.keys) {
      try {
        developer.registerExtension(
          '$extensionPrefix$name',
          (_, parameters) => service.handleExtension(name, parameters),
        );
      } catch (_) {
        // Unsupported embedder, or already registered.
      }
    }
  }

  final Map<String, SceneDevMethod> _methods = {};

  /// The platform layer that presents scenes, once a view has mounted.
  SceneDevHost? host;

  /// The ids the service hands out.
  final SceneDevIds ids = SceneDevIds();

  /// The built-in methods, in the order `hello` lists them.
  Iterable<SceneDevMethod> get methods => _methods.values;

  /// Whether [name] is a built-in method.
  bool hasMethod(String name) => _methods.containsKey(name);

  /// Runs the method [name] on [args] and returns its result. Throws a
  /// [SceneDevException] on failure.
  Future<Map<String, Object?>> call(
    String name, [
    Map<String, Object?> args = const {},
  ]) async {
    final method = _methods[name];
    if (method == null) {
      throw SceneDevException(
        SceneDevException.notFound,
        'No method "$name".',
        hint: 'The methods are ${_methods.keys.join(', ')}.',
      );
    }
    checkArguments(name, method.arguments, args);
    try {
      return await method.handler(SceneDevArgs(name, args));
    } on SceneDevException {
      rethrow;
    } on ArgumentError catch (error) {
      throw SceneDevException(
        SceneDevException.invalidArgument,
        '$name: ${error.message ?? error}',
      );
    } on FormatException catch (error) {
      throw SceneDevException(
        SceneDevException.invalidArgument,
        '$name: ${error.message}',
      );
    } catch (error, stack) {
      throw SceneDevException(
        SceneDevException.failed,
        '$name threw. $error',
        details: {'stack': stack.toString().split('\n').take(8).join('\n')},
      );
    }
  }

  /// Answers the extension for the method [name], as the VM service calls
  /// it. A failure is always an error response, never a result.
  Future<developer.ServiceExtensionResponse> handleExtension(
    String name,
    Map<String, String> parameters,
  ) async {
    try {
      final result = await call(name, decodeParameters(parameters));
      return developer.ServiceExtensionResponse.result(
        jsonEncode(jsonSafe({'type': 'Success', ...result})),
      );
    } on SceneDevException catch (error) {
      return _error(error);
    } catch (error) {
      return _error(
        SceneDevException(SceneDevException.failed, '$name failed. $error'),
      );
    }
  }

  static developer.ServiceExtensionResponse _error(SceneDevException error) =>
      developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        jsonEncode(jsonSafe(error.toJson())),
      );

  /// The arguments a call's string [parameters] carry. `args` holds a JSON
  /// object. Without it, each parameter is one argument, read as JSON where
  /// it parses and as a string where it does not.
  static Map<String, Object?> decodeParameters(Map<String, String> parameters) {
    final packed = parameters['args'];
    if (packed == null) {
      return {
        for (final entry in parameters.entries)
          if (entry.key != 'isolateId') entry.key: _jsonOrString(entry.value),
      };
    }
    final Object? decoded;
    try {
      decoded = packed.trim().isEmpty
          ? const <String, Object?>{}
          : jsonDecode(packed);
    } on FormatException catch (error) {
      throw SceneDevException(
        SceneDevException.invalidArgument,
        '"args" is not JSON. ${error.message}',
      );
    }
    if (decoded is! Map) {
      throw const SceneDevException(
        SceneDevException.invalidArgument,
        '"args" must be a JSON object.',
      );
    }
    return decoded.cast<String, Object?>();
  }

  static Object? _jsonOrString(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return text;
    }
  }

  /// Rejects [args] that miss a required argument of [declared], carry one
  /// it does not declare, or carry one of the wrong type.
  static void checkArguments(
    String name,
    List<SceneDevArgument> declared,
    Map<String, Object?> args,
  ) {
    for (final key in args.keys) {
      if (declared.any((argument) => argument.name == key)) continue;
      throw SceneDevException(
        SceneDevException.invalidArgument,
        '$name has no argument "$key".',
        hint: declared.isEmpty
            ? 'It takes none.'
            : 'It takes ${declared.map((a) => a.name).join(', ')}.',
      );
    }
    for (final argument in declared) {
      final value = args[argument.name];
      if (value == null) {
        if (!argument.required) continue;
        throw SceneDevException(
          SceneDevException.invalidArgument,
          '$name needs "${argument.name}".',
          hint: argument.summary.isEmpty ? null : argument.summary,
        );
      }
      argument.check(value);
    }
  }

  /// The live scenes, oldest first.
  List<Scene> get scenes => [
    for (final scene in Scene.liveScenes)
      if (!scene.isDisposed) scene,
  ];

  /// The scene a call addresses. `scene` is an index into [scenes] or an id
  /// such as `#2`. Without it, the newest live scene.
  Scene sceneOf(SceneDevArgs args) {
    final live = scenes;
    if (live.isEmpty) {
      throw const SceneDevException(
        SceneDevException.notFound,
        'No live scene.',
        hint: 'The app has not created a Scene, or has disposed every one.',
      );
    }
    final selector = args.raw('scene');
    if (selector == null) return live.last;
    if (selector is String && selector.startsWith('#')) {
      final id = int.tryParse(selector.substring(1));
      for (final scene in live) {
        if (ids.ofScene(scene) == id) return scene;
      }
      throw SceneDevException(
        SceneDevException.notFound,
        'No scene $selector.',
        hint: 'scenes lists the live ones.',
      );
    }
    final index = args.integer('scene')!;
    if (index < 0 || index >= live.length) {
      throw SceneDevException(
        SceneDevException.notFound,
        'No scene $index. There are ${live.length}.',
      );
    }
    return live[index];
  }

  /// The scene and node the selector under [key] names. An id finds its own
  /// scene when the call names none.
  ({Scene scene, Node node}) nodeOf(SceneDevArgs args, {String key = 'node'}) {
    final selector = args.string(key);
    if (selector == null) args.missing(key, hint: 'A selector such as #12.');
    if (!args.has('scene') && selector.trimLeft().startsWith('#')) {
      final id = int.tryParse(selector.trim().substring(1));
      final root = id == null ? null : ids.node(id)?.getRoot();
      for (final scene in scenes) {
        if (identical(scene.root, root)) {
          return (scene: scene, node: ids.node(id!)!);
        }
      }
    }
    final scene = sceneOf(args);
    return (scene: scene, node: resolveNodeSelector(selector, scene.root, ids));
  }

  /// A short reference to [node] for results that name nodes.
  Map<String, Object?> nodeRef(Scene scene, Node node) => {
    'id': ids.of(node),
    'name': node.name,
    'path': namePathOf(scene.root, node) ?? indexPathOf(scene.root, node),
  };

  /// The installed host, or a `no_host` failure for [method].
  SceneDevHost requireHost(String method) {
    final installed = host;
    if (installed != null) return installed;
    throw SceneDevException(
      SceneDevException.noHost,
      '$method needs a mounted view, and none has been.',
      hint: 'Mount a SceneView, then call again.',
    );
  }

  Future<Map<String, Object?>> _hello(SceneDevArgs args) async => {
    'protocol': protocol,
    'engine': sceneDevEngineVersion,
    'host': host != null,
    'methods': [for (final method in _methods.values) method.toJson()],
  };

  Future<Map<String, Object?>> _commands(SceneDevArgs args) async => {
    'commands': [for (final command in SceneDevCommands.all) command.toJson()],
  };

  Future<Map<String, Object?>> _call(SceneDevArgs args) async {
    final name = args.string('name')!;
    final command = SceneDevCommands.byName(name);
    if (command == null) {
      final names = [for (final command in SceneDevCommands.all) command.name];
      throw SceneDevException(
        SceneDevException.notFound,
        'No command "$name".',
        hint: names.isEmpty
            ? 'The app registered none. See SceneDevCommands.register.'
            : 'The commands are ${names.join(', ')}.',
      );
    }
    final passed = args.raw('args');
    if (passed != null && passed is! Map) {
      throw const SceneDevException(
        SceneDevException.invalidArgument,
        'call: "args" must be an object.',
      );
    }
    final commandArgs = passed == null
        ? <String, Object?>{}
        : (passed as Map).cast<String, Object?>();
    checkArguments(name, command.arguments, commandArgs);
    final Object? result;
    try {
      result = await command.handler(commandArgs);
    } on SceneDevException {
      rethrow;
    } catch (error) {
      throw SceneDevException(
        SceneDevException.failed,
        'Command "$name" threw. $error',
      );
    }
    return {'result': result};
  }
}
