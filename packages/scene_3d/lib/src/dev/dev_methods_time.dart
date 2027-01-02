import 'dart:async';

import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/scene.dart';
import 'package:scene_3d/src/scene_tick_listener.dart';

import 'dev_command.dart';
import 'dev_error.dart';
import 'dev_identity.dart';
import 'dev_json.dart';
import 'dev_methods_scene.dart' show sceneArgument;
import 'dev_reflect.dart';
import 'dev_service.dart';

/// Frames to pump for one step before giving up on the scene rendering.
const int _pumpsPerStep = 8;

/// The methods that control and wait on scene time.
List<SceneDevMethod> timeMethods(SceneDevService service) {
  final waits = _Waits(service);
  return [
    SceneDevMethod(
      'time',
      summary:
          'Reads or sets the dev clock that scene ticks follow. Pauses, '
          'scales, or steps a number of frames at a fixed delta. An app '
          'that calls Scene.update itself, or keeps its own clock, is not '
          'affected.',
      arguments: const [
        sceneArgument,
        SceneDevArgument(
          'paused',
          SceneDevArgumentType.boolean,
          summary: 'Whether ticks advance by zero.',
        ),
        SceneDevArgument(
          'scale',
          SceneDevArgumentType.number,
          summary: 'Multiplier on wall time, above 0.',
        ),
        SceneDevArgument(
          'step',
          SceneDevArgumentType.integer,
          summary:
              'Frames to advance, 1 or more. Pauses first, and returns '
              'once they have rendered.',
        ),
        SceneDevArgument(
          'delta',
          SceneDevArgumentType.number,
          summary: 'Seconds each stepped frame advances. Defaults to 1/60.',
        ),
      ],
      handler: (args) => _time(service, args),
    ),
    SceneDevMethod(
      'wait',
      summary:
          'Completes on the frame a condition first holds, checked once '
          'per scene tick, or fails with timeout.',
      arguments: const [
        sceneArgument,
        SceneDevArgument(
          'kind',
          SceneDevArgumentType.string,
          required: true,
          summary:
              'node (a selector resolves), gone (it no longer does), '
              'property (a comparison holds) or frames (that many ticks '
              'pass).',
        ),
        SceneDevArgument(
          'node',
          SceneDevArgumentType.string,
          summary: 'Selector, for node, gone and property.',
        ),
        SceneDevArgument(
          'path',
          SceneDevArgumentType.string,
          summary:
              'For property. A node property such as visible, name, '
              'position.y, scale.x, rotation.w or worldPosition.y, or '
              '<Component>.<property> such as PointLightComponent.intensity.',
        ),
        SceneDevArgument(
          'op',
          SceneDevArgumentType.string,
          summary: 'For property. One of ==, !=, <, <=, > and >=.',
        ),
        SceneDevArgument(
          'value',
          SceneDevArgumentType.json,
          summary: 'For property. What to compare with.',
        ),
        SceneDevArgument(
          'frames',
          SceneDevArgumentType.integer,
          summary: 'For frames. How many ticks to wait for.',
        ),
        SceneDevArgument(
          'timeoutMs',
          SceneDevArgumentType.integer,
          summary: 'Defaults to 10000.',
        ),
      ],
      handler: waits.wait,
    ),
  ];
}

Future<Map<String, Object?>> _time(
  SceneDevService service,
  SceneDevArgs args,
) async {
  final scene = service.sceneOf(args);
  final clock = scene.devClock;
  final scale = args.number('scale');
  if (scale != null) {
    if (!(scale > 0) || !scale.isFinite) {
      throw const SceneDevException(
        SceneDevException.invalidArgument,
        'time: "scale" must be above 0.',
        hint: 'Use paused to stop time.',
      );
    }
    clock.scale = scale;
  }
  final paused = args.boolean('paused');
  if (paused != null) clock.paused = paused;

  final result = <String, Object?>{};
  final steps = args.integer('step');
  if (steps != null) {
    final delta = args.number('delta') ?? 1 / 60;
    if (steps < 1 || !(delta >= 0) || !delta.isFinite) {
      throw const SceneDevException(
        SceneDevException.invalidArgument,
        'time: "step" must be 1 or more and "delta" 0 or more.',
      );
    }
    clock.paused = true;
    result['stepped'] = steps;
    result['delta'] = delta;
    result['rendered'] = await _step(service, scene, steps, delta);
  } else if (args.has('delta')) {
    throw const SceneDevException(
      SceneDevException.invalidArgument,
      'time: "delta" needs "step".',
    );
  }
  // A paused or resumed scene shows the change on its next frame.
  scene.renderScene.notifySceneMutated();
  return {'paused': clock.paused, 'scale': clock.scale, ...result};
}

// Advances [scene] by [steps] frames of [delta]. Returns whether the frames
// were rendered, which takes a host to pump them.
Future<bool> _step(
  SceneDevService service,
  Scene scene,
  int steps,
  double delta,
) async {
  final host = service.host;
  final clock = scene.devClock;
  if (host == null) {
    for (var i = 0; i < steps; i++) {
      scene.update(delta);
    }
    return false;
  }
  for (var i = 0; i < steps; i++) {
    clock.queueSteps(1, delta);
    for (var pumps = 0; clock.pendingSteps > 0 && pumps < _pumpsPerStep;) {
      pumps++;
      if (!await host.pumpFrame()) break;
    }
    if (clock.pendingSteps == 0) continue;
    clock.cancelSteps();
    throw SceneDevException(
      Scene.isReadyToRender
          ? SceneDevException.timeout
          : SceneDevException.notReady,
      'Stepped $i of $steps frames, then the scene stopped rendering.',
      hint: Scene.isReadyToRender
          ? 'No mounted view is drawing this scene. Is its view visible?'
          : 'The engine has not finished loading. Call again once scenes '
                'reports ready.',
      details: {'stepped': i},
    );
  }
  return true;
}

/// A condition a wait checks each tick. Returns null when it holds, and
/// otherwise what it saw.
typedef _Check = String? Function();

final class _Wait {
  _Wait(this.scene, this.check);

  final Scene scene;
  final _Check check;
  final Completer<Map<String, Object?>> done = Completer();
  final Stopwatch elapsed = Stopwatch()..start();
  int frames = 0;
  String observed = '';
  Timer? timer;
}

final class _WaitListener extends SceneTickListener {
  _WaitListener(this.waits, this.scene);

  final _Waits waits;
  final Scene scene;

  @override
  void beforeTick(double deltaSeconds) => waits.tick(scene);
}

final class _Waits {
  _Waits(this.service);

  final SceneDevService service;
  final List<_Wait> _pending = [];
  final Expando<_WaitListener> _listeners = Expando();

  Future<Map<String, Object?>> wait(SceneDevArgs args) {
    final scene = service.sceneOf(args);
    final kind = args.string('kind')!;
    final timeoutMs = args.integer('timeoutMs') ?? 10000;
    if (timeoutMs < 0) {
      throw const SceneDevException(
        SceneDevException.invalidArgument,
        'wait: "timeoutMs" must be 0 or more.',
      );
    }
    final wait = _Wait(scene, _checkFor(kind, scene, args));
    // A frames wait counts ticks from now. The others may hold already.
    if (kind != 'frames' && _settle(wait)) return wait.done.future;
    _pending.add(wait);
    final listener = _listeners[scene] ??= _WaitListener(this, scene);
    scene.addTickListener(listener);
    wait.timer = Timer(Duration(milliseconds: timeoutMs), () {
      if (wait.done.isCompleted) return;
      _remove(wait);
      wait.done.completeError(
        SceneDevException(
          SceneDevException.timeout,
          'wait $kind did not hold within $timeoutMs ms.',
          hint: wait.frames == 0
              ? 'The scene did not tick. Is a view rendering it?'
              : 'Last saw ${wait.observed} after ${wait.frames} frames.',
          details: {
            'frames': wait.frames,
            'elapsedMs': wait.elapsed.elapsedMilliseconds,
            'observed': wait.observed,
          },
        ),
      );
    });
    return wait.done.future;
  }

  // Checks [wait] and completes it when its condition holds or fails.
  bool _settle(_Wait wait) {
    final String? observed;
    try {
      observed = wait.check();
    } catch (error, stack) {
      wait.timer?.cancel();
      wait.done.completeError(error, stack);
      return true;
    }
    if (observed != null) {
      wait.observed = observed;
      return false;
    }
    wait.timer?.cancel();
    wait.done.complete({
      'met': true,
      'frames': wait.frames,
      'elapsedMs': wait.elapsed.elapsedMilliseconds,
    });
    return true;
  }

  void _remove(_Wait wait) {
    _pending.remove(wait);
    if (_pending.any((other) => identical(other.scene, wait.scene))) return;
    final listener = _listeners[wait.scene];
    if (listener != null) wait.scene.removeTickListener(listener);
  }

  /// Runs once per tick of [scene], from its tick listener.
  void tick(Scene scene) {
    for (final wait in List.of(_pending)) {
      if (!identical(wait.scene, scene)) continue;
      wait.frames++;
      if (_settle(wait)) _remove(wait);
    }
  }

  _Check _checkFor(String kind, Scene scene, SceneDevArgs args) {
    String selector() =>
        args.string('node') ??
        args.missing('node', hint: 'wait $kind takes a node selector.');
    Node? find(String selector) {
      try {
        return resolveNodeSelector(selector, scene.root, service.ids);
      } on SceneDevException catch (error) {
        if (error.code == SceneDevException.notFound) return null;
        rethrow;
      }
    }

    switch (kind) {
      case 'frames':
        final frames = args.integer('frames') ?? args.missing('frames');
        if (frames < 1) {
          throw const SceneDevException(
            SceneDevException.invalidArgument,
            'wait: "frames" must be 1 or more.',
          );
        }
        var ticks = 0;
        return () => ++ticks >= frames ? null : '$ticks frames';
      case 'node':
        final node = selector();
        return () => find(node) != null ? null : 'no node $node';
      case 'gone':
        final node = selector();
        return () => find(node) == null ? null : 'node $node still there';
      case 'property':
        final node = selector();
        final path = args.string('path') ?? args.missing('path');
        final op = args.string('op') ?? '==';
        if (!args.values.containsKey('value')) args.missing('value');
        final wanted = args.raw('value');
        _compare(op, wanted, wanted);
        return () {
          final target = find(node);
          if (target == null) return 'no node $node';
          final actual = readProperty(target, path);
          return _compare(op, actual, wanted) ? null : '$path = $actual';
        };
      default:
        throw SceneDevException(
          SceneDevException.invalidArgument,
          'wait: no kind "$kind".',
          hint: 'The kinds are node, gone, property and frames.',
        );
    }
  }
}

bool _compare(String op, Object? actual, Object? wanted) {
  if (actual is num && wanted is num) {
    final a = actual.toDouble();
    final b = wanted.toDouble();
    final scale = a.abs() > b.abs() ? a.abs() : b.abs();
    final equal = (a - b).abs() <= 1e-6 * (scale > 1 ? scale : 1);
    return switch (op) {
      '==' => equal,
      '!=' => !equal,
      '<' => a < b && !equal,
      '<=' => a < b || equal,
      '>' => a > b && !equal,
      '>=' => a > b || equal,
      _ => throw _noOp(op),
    };
  }
  return switch (op) {
    '==' => _same(actual, wanted),
    '!=' => !_same(actual, wanted),
    '<' || '<=' || '>' || '>=' => throw SceneDevException(
      SceneDevException.invalidArgument,
      'wait: "$op" compares numbers, and got $actual and $wanted.',
      hint: 'Address one number, such as position.y.',
    ),
    _ => throw _noOp(op),
  };
}

SceneDevException _noOp(String op) => SceneDevException(
  SceneDevException.invalidArgument,
  'wait: no op "$op".',
  hint: 'The ops are ==, !=, <, <=, > and >=.',
);

bool _same(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is num && b is num) return _compare('==', a, b);
  return a == b;
}

const List<String> _axes = ['x', 'y', 'z', 'w'];

Object? _component(List<double> values, List<String> rest, String path) {
  if (rest.isEmpty) return values;
  final index = _axes.indexOf(rest.first);
  if (rest.length == 1 && index >= 0 && index < values.length) {
    return values[index];
  }
  throw SceneDevException(
    SceneDevException.notFound,
    'Nothing at "$path".',
    hint:
        'After a vector, name one of ${_axes.take(values.length).join(', ')}.',
  );
}

/// The value at [path] on [node], as JSON. See the `wait` method for the
/// paths there are.
Object? readProperty(Node node, String path) {
  final parts = path.split('.');
  final rest = parts.sublist(1);
  List<double> v3(Vector3 v) => [v.x, v.y, v.z];
  switch (parts.first) {
    case 'name' when rest.isEmpty:
      return node.name;
    case 'visible' when rest.isEmpty:
      return node.visible;
    case 'position':
      return _component(v3(node.position), rest, path);
    case 'scale':
      return _component(v3(node.scale), rest, path);
    case 'worldPosition':
      return _component(v3(node.globalTransform.getTranslation()), rest, path);
    case 'rotation':
      final q = node.rotation;
      return _component([q.x, q.y, q.z, q.w], rest, path);
  }
  if (rest.isEmpty) {
    throw SceneDevException(
      SceneDevException.notFound,
      'A node has no property "$path".',
      hint:
          'Use name, visible, position, rotation, scale, worldPosition, or '
          '<Component>.<property>.',
    );
  }
  final component = resolveComponent(node, parts.first);
  if (rest.first == 'enabled' && rest.length == 1) return component.enabled;
  final codec = codecOf(component);
  final properties = codec == null
      ? null
      : componentProperties(component, codec);
  final value = properties?[rest.first];
  if (value == null) {
    throw SceneDevException(
      SceneDevException.notFound,
      '${componentTypeName(component)} has no readable property '
      '"${rest.first}".',
      hint: properties == null
          ? 'It has no registered codec.'
          : 'It has enabled, ${properties.keys.join(', ')}.',
    );
  }
  final tail = rest.sublist(1);
  return switch (value) {
    BoolValue(:final value) when tail.isEmpty => value,
    IntValue(:final value) when tail.isEmpty => value,
    DoubleValue(:final value) when tail.isEmpty => value,
    StringValue(:final value) when tail.isEmpty => value,
    Vec2Value(:final value) => _component([value.x, value.y], tail, path),
    Vec3Value(:final value) => _component(v3(value), tail, path),
    Vec4Value(:final value) => _component(
      [value.x, value.y, value.z, value.w],
      tail,
      path,
    ),
    QuaternionValue(:final value) => _component(
      [value.x, value.y, value.z, value.w],
      tail,
      path,
    ),
    ColorValue(:final r, :final g, :final b, :final a) => _component(
      [r, g, b, a],
      tail,
      path,
    ),
    _ => throw SceneDevException(
      SceneDevException.unsupported,
      '"$path" holds a value wait cannot compare.',
    ),
  };
}
