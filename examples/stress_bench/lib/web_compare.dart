// One stress scene in a SceneView filling the window, for comparing the
// engine inside Flutter with the same scene on a plain web page
// (examples/web_standalone/web/bench.dart). `?scenario=` picks the scene and
// `?presentation=domCanvas` the zero-copy presentation. Web only.
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:stress_scenes/stress_scenes.dart';
import 'package:web/web.dart' as web;

void main() => runApp(const _Compare());

class _Compare extends StatefulWidget {
  const _Compare();

  @override
  State<_Compare> createState() => _CompareState();
}

class _CompareState extends State<_Compare> {
  Scene? _scene;
  late Scenario _scenario;
  int _frame = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Before the first scene, since WebGPU acquires its device here.
    await Scene.preload();
    final scene = Scene();
    _scenario = scenarioNamed(
      Uri.base.queryParameters['scenario'] ?? comparisonScenarios.first,
      BenchResources(),
    )..build();
    scene.add(_scenario.mount);
    if (mounted) setState(() => _scene = scene);
  }

  Camera _camera(Duration elapsed) {
    _scenario.perFrame(_frame++);
    if (_frame == 2) {
      // The first frame is on screen. The probe reads both of these.
      web.window.setProperty(
        '__scene'.toJS,
        {'firstFrameMs': web.window.performance.now()}.jsify(),
      );
      web.document.documentElement!.setAttribute('data-scene', 'ready');
    }
    return _scenario.camera;
  }

  @override
  Widget build(BuildContext context) {
    final scene = _scene;
    if (scene == null) return const SizedBox.expand();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SceneView(
        scene,
        cameraBuilder: _camera,
        webPresentation: Uri.base.queryParameters['presentation'] == 'domCanvas'
            ? ScenePresentation.domCanvas
            : ScenePresentation.flutterCanvas,
      ),
    );
  }
}
