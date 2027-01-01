import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';
// The switches that turn batching and occlusion culling off for a
// before-and-after run, and the counts the page reports.
// ignore: implementation_imports
import 'package:scene3d/src/render/occlusion_buffer.dart' show OcclusionBuffer;
// ignore: implementation_imports
import 'package:scene3d/src/render/static_batch.dart' show StaticBatcher;
import 'package:stress_scenes/stress_scenes.dart';
import 'package:web/web.dart' as web;

/// One stress scene filling the page, for comparing the engine on a plain
/// page with the same scene inside Flutter
/// (examples/stress_bench/lib/web_compare.dart). `?scenario=` picks the scene,
/// `?batch=0` draws every still mesh on its own, and `?occlusion=0` draws
/// everything the frustum keeps.
Future<void> main() async {
  installBrowserHost();
  if (Uri.base.queryParameters['batch'] == '0') StaticBatcher.enabled = false;
  if (Uri.base.queryParameters['occlusion'] == '0') {
    OcclusionBuffer.enabled = false;
  }
  final status = web.document.querySelector('#status');
  final canvas = web.document.querySelector('#scene')! as web.HTMLCanvasElement;

  // Before the first scene, since WebGPU acquires its device here.
  await Scene.preload();
  final scene = Scene();
  final scenario = scenarioNamed(
    Uri.base.queryParameters['scenario'] ?? comparisonScenarios.first,
    BenchResources(),
  );
  // `?ideal=1` hides what an interior's walls hide, the most that occlusion
  // culling could save.
  if (scenario is InteriorField) {
    scenario.hideOccluded = Uri.base.queryParameters['ideal'] == '1';
  }
  scenario.build();
  scene.add(scenario.mount);

  // `?settle=` holds the ready signal back until that many frames have
  // drawn, for a capture of what the scene looks like once it is steady.
  final settle = int.tryParse(Uri.base.queryParameters['settle'] ?? '') ?? 1;
  var frame = 0;
  var reported = false;
  late final BrowserSceneView view;
  view = BrowserSceneView(
    canvas: canvas,
    scene: scene,
    camera: scenario.camera,
    onFrame: (_) {
      scenario.perFrame(frame++);
      // What the engine did on its own, for the probe's report.
      if (status != null && frame % 30 == 0) {
        status.textContent =
            'batches ${scene.renderScene.staticBatches.batches.length} '
            'occlusion culled ${OcclusionBuffer.lastCulled}';
      }
      if (!reported && view.frameCount >= settle) {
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
