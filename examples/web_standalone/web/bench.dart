import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:stress_scenes/stress_scenes.dart';
import 'package:web/web.dart' as web;

/// One stress scene filling the page, for comparing the engine on a plain
/// page with the same scene inside Flutter
/// (examples/stress_bench/lib/web_compare.dart). `?scenario=` picks the scene.
Future<void> main() async {
  installBrowserHost();
  final canvas = web.document.querySelector('#scene')! as web.HTMLCanvasElement;

  // Before the first scene, since WebGPU acquires its device here.
  await Scene.preload();
  final scene = Scene();
  final scenario = scenarioNamed(
    Uri.base.queryParameters['scenario'] ?? comparisonScenarios.first,
    BenchResources(),
  )..build();
  scene.add(scenario.mount);

  var frame = 0;
  var reported = false;
  late final BrowserSceneView view;
  view = BrowserSceneView(
    canvas: canvas,
    scene: scene,
    camera: scenario.camera,
    onFrame: (_) {
      scenario.perFrame(frame++);
      if (!reported && view.frameCount >= 1) {
        reported = true;
        // The first frame is on screen. The probe reads both of these.
        web.window.setProperty(
          '__scene'.toJS,
          {'firstFrameMs': web.window.performance.now()}.jsify(),
        );
        web.document.documentElement!.setAttribute('data-scene', 'ready');
      }
    },
  );
  view.start();
}
