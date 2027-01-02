import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// Loads a `.glb` at run time while the page keeps drawing, and records
/// every main-thread task over 50 ms and the longest gap between frames.
///
/// A page test reads the result from `window.__scene`. The model is
/// `?model=<file>`, `dash.glb` when absent, and `?workers=1` starts the
/// decode worker pool first.
Future<void> main() async {
  final status = web.document.querySelector('#status')! as web.HTMLElement;
  try {
    await _run(status);
  } catch (error, stack) {
    status.textContent = 'failed: $error\n$stack';
    web.document.documentElement!.setAttribute('data-scene', 'failed');
    rethrow;
  }
}

Future<void> _run(web.HTMLElement status) async {
  installBrowserHost();
  final canvas = web.document.querySelector('#scene')! as web.HTMLCanvasElement;
  await Scene.preload();
  final scene = Scene();
  scene.add(
    Node()..addComponent(
      DirectionalLightComponent.aimed(
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
        Vector3(-0.4, -1.0, -0.35),
      ),
    ),
  );
  // Something on screen from the first frame, so a stall shows as a hitch.
  final spinner = Node(
    mesh: Mesh(CuboidGeometry(Vector3.all(0.4)), PhysicallyBasedMaterial()),
  )..localTransform = Matrix4.translation(Vector3(-1.2, 0.6, 0));
  scene.add(spinner);

  final camera = PerspectiveCamera(
    position: Vector3(0, 1.4, 4.2),
    target: Vector3(0, 0.7, 0),
  );

  var elapsed = 0.0;
  var frames = 0;
  var longestFrameGap = 0.0;
  var lastFrameAt = web.window.performance.now();
  var measuring = false;
  final frameWaiters = <(int, Completer<void>)>[];
  final view = BrowserSceneView(
    canvas: canvas,
    scene: scene,
    camera: camera,
    onFrame: (delta) {
      elapsed += delta;
      frames++;
      final now = web.window.performance.now();
      if (measuring && now - lastFrameAt > longestFrameGap) {
        longestFrameGap = now - lastFrameAt;
      }
      lastFrameAt = now;
      spinner.localTransform =
          Matrix4.translation(Vector3(-1.2, 0.6, 0)) *
          Matrix4.rotationY(elapsed * 1.5);
      frameWaiters.removeWhere((waiter) {
        if (frames < waiter.$1) return false;
        waiter.$2.complete();
        return true;
      });
    },
  );
  view.start();
  Future<void> waitFrames(int count) {
    final completer = Completer<void>();
    frameWaiters.add((frames + count, completer));
    return completer.future;
  }

  // `?workers=1` moves the import's decode work to web workers.
  final query = web.URLSearchParams(web.window.location.search.toJS);
  final workers = query.get('workers') == '1' && await enableDecodeWorkers();
  if (query.get('workers') == '1' && !workers) {
    // A page test asking for workers must not pass on the fallback.
    throw StateError('The decode worker pool did not start.');
  }

  // Past startup, so shader compiles for the empty scene are not counted.
  await waitFrames(30);

  final longTasks = <double>[];
  final observer = web.PerformanceObserver(
    ((web.PerformanceObserverEntryList list, web.PerformanceObserver _) {
      for (final entry in list.getEntries().toDart) {
        longTasks.add(entry.duration);
      }
    }).toJS,
  );
  observer.observe(
    web.PerformanceObserverInit(entryTypes: ['longtask'.toJS].toJS),
  );
  measuring = true;
  lastFrameAt = web.window.performance.now();

  final model = query.get('model') ?? 'dash.glb';
  final started = web.window.performance.now();
  final response = await web.window.fetch(model.toJS).toDart;
  final bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
  final fetched = web.window.performance.now();
  final stages = <String, double>{};
  final node = await Node.fromGlbBytes(
    Uint8List.fromList(bytes),
    onProgress: (progress) => stages.putIfAbsent(
      progress.stage.name,
      () => web.window.performance.now() - fetched,
    ),
  );
  final imported = web.window.performance.now();
  scene.add(node);
  // Long enough for the model's own shaders to compile and draw.
  await waitFrames(60);
  // Long task entries are delivered a little after the task ends.
  await Future<void>.delayed(const Duration(milliseconds: 300));
  measuring = false;
  observer.disconnect();

  longTasks.sort();
  final result = <String, Object?>{
    'model': model,
    'workers': workers,
    'bytes': bytes.length,
    'fetchMs': fetched - started,
    'importMs': imported - fetched,
    'stagesMs': stages,
    'longTasks': longTasks.length,
    'longestTaskMs': longTasks.isEmpty ? 0 : longTasks.last,
    'longTaskMs': longTasks,
    'longestFrameGapMs': longestFrameGap,
  };
  globalContext['__scene'] = result.jsify();
  status.textContent =
      '$model import ${(imported - fetched).round()} ms, '
      '${longTasks.length} long tasks, longest '
      '${longTasks.isEmpty ? 0 : longTasks.last.round()} ms';
  web.document.documentElement!.setAttribute('data-scene', 'ready');
}
