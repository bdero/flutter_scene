import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/env_prefilter.dart'
    show radiancePrefilterPending;
import 'package:scene_3d/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:scene_3d/src/scene.dart';

import 'dev_command.dart';
import 'dev_error.dart';
import 'dev_host.dart';
import 'dev_identity.dart';
import 'dev_json.dart';
import 'dev_methods_scene.dart' show sceneArgument;
import 'dev_service.dart';

/// Frames a settling snapshot renders before giving up on convergence.
const int _settleFrames = 30;

/// The share of pixels two frames may differ in and still count as equal.
const double _settleFraction = 0.005;

/// How far a channel may move, of 255, before its pixel counts as changed.
const int _settleChannelSlack = 3;

/// The smallest annotation box worth labelling, in image pixels.
const double _minAnnotation = 6;

/// The most annotations one snapshot carries, largest first.
const int _maxAnnotations = 200;

const SceneDevArgument _viewArgument = SceneDevArgument(
  'view',
  SceneDevArgumentType.integer,
  summary:
      'Index of a mounted view, from scenes. Defaults to the first view '
      'of the scene.',
);

/// The methods that need a platform host, which a mounted view installs.
List<SceneDevMethod> hostMethods(SceneDevService service) => [
  SceneDevMethod(
    'snapshot',
    summary:
        'A PNG of what a view shows, or of the whole app. Waits for the '
        'engine to finish loading first, and says so when it gave up.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'target',
        SceneDevArgumentType.string,
        summary: 'view (the default) or app, which includes the UI.',
      ),
      _viewArgument,
      SceneDevArgument(
        'maxSize',
        SceneDevArgumentType.integer,
        summary: 'Cap on the long edge, in pixels.',
      ),
      SceneDevArgument(
        'annotate',
        SceneDevArgumentType.boolean,
        summary:
            'Also returns a box in image pixels for each visible mesh '
            'node, with its id. Nothing is drawn into the image.',
      ),
      SceneDevArgument(
        'settle',
        SceneDevArgumentType.boolean,
        summary:
            'Freezes the dev clock and renders until two frames in a row '
            'match, then restores the clock.',
      ),
      SceneDevArgument(
        'timeoutMs',
        SceneDevArgumentType.integer,
        summary: 'How long to wait for loading. Defaults to 5000.',
      ),
      SceneDevArgument(
        'path',
        SceneDevArgumentType.string,
        summary:
            'Writes the PNG to this file on the device the app runs on '
            'and returns the path in place of the base64 png.',
      ),
    ],
    handler: (args) => _snapshot(service, args),
  ),
  SceneDevMethod(
    'pointer',
    summary:
        'Taps, drags or scrolls as a real pointer does, at a position in a '
        'view or at a node. Returns once the frame that took the last '
        'event has ended.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'action',
        SceneDevArgumentType.string,
        summary: 'tap (the default), drag or scroll.',
      ),
      _viewArgument,
      SceneDevArgument(
        'x',
        SceneDevArgumentType.number,
        summary: 'Logical pixels from the left of the view.',
      ),
      SceneDevArgument(
        'y',
        SceneDevArgumentType.number,
        summary: 'Logical pixels from the top of the view.',
      ),
      SceneDevArgument(
        'node',
        SceneDevArgumentType.string,
        summary: 'Selector of a node to aim at, in place of x and y.',
      ),
      SceneDevArgument(
        'toX',
        SceneDevArgumentType.number,
        summary: 'Where a drag ends.',
      ),
      SceneDevArgument(
        'toY',
        SceneDevArgumentType.number,
        summary: 'Where a drag ends.',
      ),
      SceneDevArgument(
        'toNode',
        SceneDevArgumentType.string,
        summary: 'Selector of the node a drag ends at.',
      ),
      SceneDevArgument(
        'dx',
        SceneDevArgumentType.number,
        summary: 'Horizontal scroll distance.',
      ),
      SceneDevArgument(
        'dy',
        SceneDevArgumentType.number,
        summary: 'Vertical scroll distance.',
      ),
      SceneDevArgument(
        'durationMs',
        SceneDevArgumentType.integer,
        summary: 'How long a drag takes. Defaults to 300.',
      ),
      SceneDevArgument(
        'steps',
        SceneDevArgumentType.integer,
        summary: 'Moves in a drag. Defaults to 20.',
      ),
      SceneDevArgument(
        'holdMs',
        SceneDevArgumentType.integer,
        summary: 'How long a tap stays down. Defaults to 60.',
      ),
      SceneDevArgument(
        'count',
        SceneDevArgumentType.integer,
        summary: 'Taps in a row. Defaults to 1.',
      ),
      SceneDevArgument(
        'button',
        SceneDevArgumentType.string,
        summary: 'primary (the default), secondary or middle.',
      ),
      SceneDevArgument(
        'global',
        SceneDevArgumentType.boolean,
        summary:
            'Reads x and y from the top left of the app in place of a '
            'view, to reach the UI around a scene.',
      ),
    ],
    handler: (args) => _pointer(service, args),
  ),
  SceneDevMethod(
    'key',
    summary:
        'Presses keys as a hardware keyboard does. Returns once the frame '
        'that took the last event has ended.',
    arguments: const [
      SceneDevArgument(
        'chord',
        SceneDevArgumentType.string,
        required: true,
        summary:
            'Key names joined by +, modifiers first, such as space, '
            'ctrl+z or shift+arrowLeft.',
      ),
      SceneDevArgument(
        'action',
        SceneDevArgumentType.string,
        summary:
            'tap (press then release, the default), press (hold) or '
            'release.',
      ),
    ],
    handler: (args) => _key(service, args),
  ),
  SceneDevMethod(
    'pick',
    summary:
        'The node drawn under a position in a view, with where the ray '
        'meets it. Skinned meshes are tested in their rest pose.',
    arguments: const [
      sceneArgument,
      _viewArgument,
      SceneDevArgument(
        'x',
        SceneDevArgumentType.number,
        required: true,
        summary: 'Logical pixels from the left of the view.',
      ),
      SceneDevArgument(
        'y',
        SceneDevArgumentType.number,
        required: true,
        summary: 'Logical pixels from the top of the view.',
      ),
    ],
    handler: (args) async => _pick(service, args),
  ),
];

({SceneDevView view, int index}) _viewOf(
  SceneDevService service,
  SceneDevHost host,
  SceneDevArgs args,
) {
  final views = host.views;
  final index = args.integer('view');
  if (index != null) {
    if (index >= 0 && index < views.length) {
      return (view: views[index], index: index);
    }
    throw SceneDevException(
      SceneDevException.notFound,
      'No view $index. There are ${views.length}.',
      hint: 'scenes lists the mounted views.',
    );
  }
  final scene = args.has('scene') ? service.sceneOf(args) : null;
  for (var i = 0; i < views.length; i++) {
    if (scene == null || identical(views[i].scene, scene)) {
      return (view: views[i], index: i);
    }
  }
  throw SceneDevException(
    SceneDevException.notFound,
    scene == null ? 'No view is mounted.' : 'No mounted view shows the scene.',
    hint: 'Mount a SceneView, then call again.',
  );
}

Camera _cameraOf(SceneDevView view, String method) {
  final camera = view.camera;
  if (camera != null) return camera;
  // TODO(dev-service): a view built from several render views has no one
  // camera. Have the host report each render view with its viewport, and
  // take a render view index here.
  throw SceneDevException(
    SceneDevException.unsupported,
    '$method needs the view\'s camera, and the view has not drawn with one.',
    hint:
        'A view that draws several cameras is not supported, and a new '
        'view has none until its first frame.',
  );
}

// Waits, up to [timeout], for everything a finished frame depends on.
// Returns the gates still open.
Future<List<String>> _awaitGates(
  SceneDevHost host,
  Scene? scene,
  Duration timeout,
) async {
  final watch = Stopwatch()..start();
  var deferred = scene == null;
  unawaited(scene?.deferredResourcesSettled().then((_) => deferred = true));
  while (true) {
    final paced = scene?.pacedFrameCount;
    final arrived = await host.pumpFrame();
    while (rendererSubmissions.framesInFlight > 0 && watch.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    final pending = [
      if (!Scene.isReadyToRender) 'static_resources',
      if (!deferred) 'deferred_resources',
      if (!arrived) 'frame',
      if (rendererSubmissions.framesInFlight > 0) 'frames_in_flight',
      if (radiancePrefilterPending) 'radiance_prefilter',
      if (scene != null && scene.pacedFrameCount != paced) 'paced_frame',
    ];
    if (pending.isEmpty || watch.elapsed >= timeout) return pending;
  }
}

/// The share of pixels that differ between two RGBA images of one size.
double differingFraction(Uint8List a, Uint8List b) {
  if (a.length != b.length || a.isEmpty) return 1.0;
  var differing = 0;
  for (var i = 0; i + 3 < a.length; i += 4) {
    if ((a[i] - b[i]).abs() > _settleChannelSlack ||
        (a[i + 1] - b[i + 1]).abs() > _settleChannelSlack ||
        (a[i + 2] - b[i + 2]).abs() > _settleChannelSlack ||
        (a[i + 3] - b[i + 3]).abs() > _settleChannelSlack) {
      differing++;
    }
  }
  return differing / (a.length ~/ 4);
}

Future<Map<String, Object?>> _snapshot(
  SceneDevService service,
  SceneDevArgs args,
) async {
  final host = service.requireHost('snapshot');
  final target = args.string('target') ?? 'view';
  if (target != 'view' && target != 'app') {
    throw SceneDevException(
      SceneDevException.invalidArgument,
      'snapshot: no target "$target".',
      hint: 'The targets are view and app.',
    );
  }
  final wholeApp = target == 'app';
  final annotate = args.boolean('annotate') ?? false;
  final settle = args.boolean('settle') ?? false;
  final maxSize = args.integer('maxSize');
  if (maxSize != null && maxSize < 1) {
    throw const SceneDevException(
      SceneDevException.invalidArgument,
      'snapshot: "maxSize" must be 1 or more.',
    );
  }
  final timeout = Duration(milliseconds: args.integer('timeoutMs') ?? 5000);
  final path = args.string('path');

  final views = host.views;
  final picked = wholeApp && views.isEmpty && !args.has('view')
      ? null
      : _viewOf(service, host, args);
  final view = picked?.view;
  final blocker = view?.captureBlocker;
  if (!wholeApp && blocker != null) {
    throw SceneDevException(
      SceneDevException.unsupported,
      'The view cannot be captured.',
      hint: blocker,
    );
  }
  if (annotate && !wholeApp) _cameraOf(view!, 'annotate');
  final scene = view?.scene;
  final captured = wholeApp ? null : view;

  final pending = await _awaitGates(host, scene, timeout);
  final SceneDevCapture capture;
  if (settle && scene != null) {
    final clock = scene.devClock;
    final wasPaused = clock.paused;
    clock.paused = true;
    try {
      Uint8List? previous;
      var converged = false;
      for (var i = 0; i < _settleFrames && !converged; i++) {
        await host.pumpFrame();
        final frame = await host.capture(
          view: captured,
          maxSize: maxSize,
          png: false,
          rgba: true,
        );
        final pixels = frame.rgba!;
        converged =
            previous != null &&
            differingFraction(previous, pixels) < _settleFraction;
        previous = pixels;
      }
      if (!converged) pending.add('image_converged');
      capture = await host.capture(view: captured, maxSize: maxSize);
    } finally {
      clock.paused = wasPaused;
    }
  } else {
    capture = await host.capture(view: captured, maxSize: maxSize);
  }

  final png = capture.png!;
  if (path != null) await host.writeFile(path, png);
  return {
    if (path == null) 'png': base64Encode(png) else 'path': path,
    'bytes': png.length,
    'width': capture.width,
    'height': capture.height,
    'pixelRatio': capture.pixelRatio,
    'target': target,
    'view': ?picked?.index,
    'settled': pending.isEmpty,
    if (pending.isNotEmpty) 'pending': pending,
    if (annotate)
      'annotations': _annotations(
        service,
        wholeApp ? views : [view!],
        capture,
        offsetByOrigin: wholeApp,
      ),
  };
}

/// The box [bounds] covers on a view [width] by [height] logical pixels,
/// as `[left, top, right, bottom]` clamped to the view. Null when nothing of
/// it is in front of the camera and inside the view.
List<double>? projectBounds(
  Aabb3 bounds,
  Matrix4 viewProjection,
  double width,
  double height,
) {
  const epsilon = 1e-5;
  final clip = <Vector4>[
    for (var i = 0; i < 8; i++)
      viewProjection.transform(
        Vector4(
          i & 1 == 0 ? bounds.min.x : bounds.max.x,
          i & 2 == 0 ? bounds.min.y : bounds.max.y,
          i & 4 == 0 ? bounds.min.z : bounds.max.z,
          1,
        ),
      ),
  ];
  var left = double.infinity, top = double.infinity;
  var right = double.negativeInfinity, bottom = double.negativeInfinity;
  void add(Vector4 point) {
    final x = (point.x / point.w + 1) / 2 * width;
    final y = (1 - point.y / point.w) / 2 * height;
    if (x < left) left = x;
    if (x > right) right = x;
    if (y < top) top = y;
    if (y > bottom) bottom = y;
  }

  for (var i = 0; i < 8; i++) {
    final a = clip[i];
    if (a.w > epsilon) add(a);
    // Each corner's three edges toward a higher corner. One that crosses
    // the camera plane is cut there, so a box the camera sits inside still
    // gets the part in front of it.
    for (final bit in const [1, 2, 4]) {
      if (i & bit != 0) continue;
      final b = clip[i | bit];
      if ((a.w > epsilon) == (b.w > epsilon)) continue;
      final t = (epsilon - a.w) / (b.w - a.w);
      add(a + (b - a) * t);
    }
  }
  if (left > right || top > bottom) return null;
  if (right < 0 || bottom < 0 || left > width || top > height) return null;
  return [
    left.clamp(0.0, width),
    top.clamp(0.0, height),
    right.clamp(0.0, width),
    bottom.clamp(0.0, height),
  ];
}

List<Map<String, Object?>> _annotations(
  SceneDevService service,
  List<SceneDevView> views,
  SceneDevCapture capture, {
  required bool offsetByOrigin,
}) {
  final boxes = <({double area, Map<String, Object?> json})>[];
  final scale = capture.pixelRatio;
  for (final view in views) {
    final camera = view.camera;
    if (camera == null || view.width <= 0 || view.height <= 0) continue;
    final viewProjection = camera.getViewTransform(
      Size2D(view.width, view.height),
    );
    final dx = offsetByOrigin ? view.originX : 0.0;
    final dy = offsetByOrigin ? view.originY : 0.0;
    void visit(Node node) {
      if (!node.visible) return;
      final local = node.mesh?.localBounds;
      if (local != null) {
        final world = Aabb3.copy(local)..transform(node.globalTransform);
        final box = projectBounds(
          world,
          viewProjection,
          view.width,
          view.height,
        );
        if (box != null) {
          final scaled = [
            (box[0] + dx) * scale,
            (box[1] + dy) * scale,
            (box[2] + dx) * scale,
            (box[3] + dy) * scale,
          ];
          final w = scaled[2] - scaled[0];
          final h = scaled[3] - scaled[1];
          if (w >= _minAnnotation || h >= _minAnnotation) {
            boxes.add((
              area: w * h,
              json: {
                'id': service.ids.of(node),
                'name': node.name,
                'box': [for (final edge in scaled) edge.roundToDouble()],
              },
            ));
          }
        }
      }
      node.children.forEach(visit);
    }

    visit(view.scene.root);
  }
  boxes.sort((a, b) => b.area.compareTo(a.area));
  return [for (final box in boxes.take(_maxAnnotations)) box.json];
}

// Where [selector]'s node shows in [view], in logical pixels.
(double, double) _aim(
  SceneDevService service,
  SceneDevView view,
  String selector,
) {
  final node = resolveNodeSelector(selector, view.scene.root, service.ids);
  final camera = _cameraOf(view, 'A node target');
  final center =
      node.combinedWorldBounds?.center ?? node.globalTransform.getTranslation();
  final point = camera.worldToScreen(center, Size2D(view.width, view.height));
  if (point == null ||
      point.x < 0 ||
      point.y < 0 ||
      point.x > view.width ||
      point.y > view.height) {
    throw SceneDevException(
      SceneDevException.notFound,
      'Node $selector is not on screen in the view.',
      hint: point == null
          ? 'It is behind the camera.'
          : 'Its center projects to (${point.x.round()}, ${point.y.round()}) '
                'in a view ${view.width.round()} by ${view.height.round()}.',
    );
  }
  return (point.x, point.y);
}

Future<Map<String, Object?>> _pointer(
  SceneDevService service,
  SceneDevArgs args,
) async {
  final host = service.requireHost('pointer');
  final actionName = args.string('action') ?? 'tap';
  final action = SceneDevPointerAction.values
      .where((value) => value.name == actionName)
      .firstOrNull;
  if (action == null) {
    throw SceneDevException(
      SceneDevException.invalidArgument,
      'pointer: no action "$actionName".',
      hint: 'The actions are tap, drag and scroll.',
    );
  }
  final button = args.string('button') ?? 'primary';
  if (!const {'primary', 'secondary', 'middle'}.contains(button)) {
    throw SceneDevException(
      SceneDevException.invalidArgument,
      'pointer: no button "$button".',
      hint: 'The buttons are primary, secondary and middle.',
    );
  }
  final global = args.boolean('global') ?? false;
  if (global && (args.has('node') || args.has('toNode') || args.has('view'))) {
    throw const SceneDevException(
      SceneDevException.invalidArgument,
      'pointer: "global" takes x and y, not a view or a node.',
    );
  }
  final picked = global ? null : _viewOf(service, host, args);
  final view = picked?.view;

  (double, double) point(String x, String y, String node, {bool need = true}) {
    final selector = args.string(node);
    if (selector != null) return _aim(service, view!, selector);
    final px = args.number(x);
    final py = args.number(y);
    if (px != null && py != null) return (px, py);
    if (!need) return (double.nan, double.nan);
    args.missing(x, hint: 'Pass $x and $y, or $node.');
  }

  final (x, y) = point('x', 'y', 'node');
  final isDrag = action == SceneDevPointerAction.drag;
  final (toX, toY) = point('toX', 'toY', 'toNode', need: isDrag);
  final gesture = SceneDevPointer(
    action: action,
    view: view,
    x: x,
    y: y,
    toX: isDrag ? toX : null,
    toY: isDrag ? toY : null,
    deltaX: args.number('dx') ?? 0,
    deltaY: args.number('dy') ?? 0,
    duration: Duration(milliseconds: args.integer('durationMs') ?? 300),
    steps: args.integer('steps') ?? 20,
    hold: Duration(milliseconds: args.integer('holdMs') ?? 60),
    count: args.integer('count') ?? 1,
    button: button,
  );
  await host.pointer(gesture);
  // The frame that takes the last event, so the caller never sequences one.
  final rendered = await host.pumpFrame();
  return {
    'action': action.name,
    'view': ?picked?.index,
    'x': x,
    'y': y,
    if (isDrag) 'toX': toX,
    if (isDrag) 'toY': toY,
    'rendered': rendered,
  };
}

Future<Map<String, Object?>> _key(
  SceneDevService service,
  SceneDevArgs args,
) async {
  final host = service.requireHost('key');
  final actionName = args.string('action') ?? 'tap';
  final action = SceneDevKeyAction.values
      .where((value) => value.name == actionName)
      .firstOrNull;
  if (action == null) {
    throw SceneDevException(
      SceneDevException.invalidArgument,
      'key: no action "$actionName".',
      hint: 'The actions are tap, press and release.',
    );
  }
  final chord = args.string('chord')!;
  final handled = await host.key(SceneDevKey(chord, action: action));
  final rendered = await host.pumpFrame();
  return {
    'chord': chord,
    'action': action.name,
    'handled': handled,
    'rendered': rendered,
  };
}

Map<String, Object?> _pick(SceneDevService service, SceneDevArgs args) {
  final host = service.requireHost('pick');
  final picked = _viewOf(service, host, args);
  final view = picked.view;
  final camera = _cameraOf(view, 'pick');
  final x = args.number('x')!;
  final y = args.number('y')!;
  final ray = camera.screenPointToRay(
    Vector2(x, y),
    Size2D(view.width, view.height),
  );
  // TODO(dev-service): Scene.raycast skips instanced meshes and tests
  // skinned meshes in their rest pose. Pick through an id render once the
  // engine has one, so the answer is the pixel that was drawn.
  final hit = view.scene.raycast(ray);
  if (hit == null) return {'view': picked.index, 'hit': false};
  return {
    'view': picked.index,
    'hit': true,
    'node': service.nodeRef(view.scene, hit.node),
    'worldPosition': vec3Json(hit.worldPoint),
    'worldNormal': vec3Json(hit.worldNormal),
    'distance': hit.distance,
    'uv': hit.uv == null ? null : [hit.uv!.x, hit.uv!.y],
    'primitiveIndex': hit.primitiveIndex,
    'instanceIndex': ?hit.instanceIndex,
  };
}
