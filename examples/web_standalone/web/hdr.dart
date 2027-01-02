import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// Extended range output on a plain page, as five glowing bars, each a stop
/// brighter than the last, over a white page. On a display with the range
/// and the WebGPU build, the right-hand bars come out brighter than the page
/// around the canvas. The status line says which range the canvas took.
///
/// `?force=1` draws in extended range whatever the display reports, which a
/// standard display clips, to check the path on a machine without one.
Future<void> main() async {
  final root = web.document.documentElement!;
  final status = web.document.querySelector('#status');
  try {
    installBrowserHost();
    final canvas =
        web.document.querySelector('#scene')! as web.HTMLCanvasElement;
    await Scene.preload(effects: false, shaderVariants: false);
    final force = Uri.base.queryParameters['force'] == '1';
    final scene = Scene()..environment = EnvironmentMap.studio();
    scene.hdrOutput
      ..enabled = true
      ..headroom = 4.0
      ..requireExtendedRangeDisplay = !force;
    for (var i = 0; i < 5; i++) {
      final level = (1 << i).toDouble();
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(Vector3(0.6, 2.2, 0.2)),
            PhysicallyBasedMaterial()
              ..baseColorFactor = Vector4(0, 0, 0, 1)
              ..emissiveFactor = Vector4(level, level * 0.9, level * 0.75, 1),
          ),
        )..localTransform = Matrix4.translation(Vector3((i - 2) * 0.9, 1.2, 0)),
      );
    }
    late final BrowserSceneView view;
    view = BrowserSceneView(
      canvas: canvas,
      scene: scene,
      camera: PerspectiveCamera(
        position: Vector3(0, 1.4, 6),
        target: Vector3(0, 1.2, 0),
      ),
      onFrame: (_) {
        // The first frame is on screen once the second begins.
        if (view.frameCount != 1) return;
        status?.textContent = _describe(canvas, scene);
        root.setAttribute('data-scene', 'ready');
      },
    );
    view.start();
  } catch (error, stack) {
    status?.textContent = 'failed: $error\n$stack';
    root.setAttribute('data-scene', 'failed');
    rethrow;
  }
}

// The range the canvas ended up in, read back from the canvas itself.
String _describe(web.HTMLCanvasElement canvas, Scene scene) {
  final headroom = scene.hdrOutput.activeHeadroom;
  if (headroom <= 1) {
    if (!HdrOutputSettings.isSupported) {
      return 'standard range: this build draws with WebGL2';
    }
    return 'standard range: the display reports no extended range';
  }
  // A canvas showing frames directly has a WebGPU context, whose
  // configuration names the format and tone mapping it took.
  final context = canvas.getContext('webgpu');
  final configuration = context?.callMethod<JSObject?>('getConfiguration'.toJS);
  final format = configuration?.getProperty<JSString?>('format'.toJS)?.toDart;
  final mode = configuration
      ?.getProperty<JSObject?>('toneMapping'.toJS)
      ?.getProperty<JSString?>('mode'.toJS)
      ?.toDart;
  return 'extended range x${headroom.toStringAsFixed(0)}: '
      'canvas $format, tone mapping $mode';
}
