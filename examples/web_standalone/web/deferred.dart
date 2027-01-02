import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// A page test for shaders that load on first use. The scene starts with
/// the least it can draw with, then turns on effects whose shaders are not
/// on the page yet, and checks that every frame it shows in the meantime is
/// whole: nothing throws, and no shown frame is missing a draw.
Future<void> main() async {
  final root = web.document.documentElement!;
  try {
    await _run(root);
  } catch (error, stack) {
    web.document.querySelector('#status')?.textContent =
        'failed: $error\n$stack';
    root.setAttribute('data-scene', 'failed');
    rethrow;
  }
}

// A 20 by 14 KTX2 texture and a 4 by 2 Radiance image, small enough to carry
// in the page. Decoding each needs code the page fetches on first use.
const String _ktx2Texture =
    'q0tUWCAyMLsNChoKAAAAAAEAAAAUAAAADgAAAAAAAAAAAAAAAQAAAAEAAAABAAAAaAAAAC'
    'wAAACUAAAAMAAAAMgAAAAAAAAA2AAAAAAAAACgAQAAAAAAAA4AAAAAAAAAAAAAAAAAAAAs'
    'AAAAAAAAAAIAKACjAQEAAwMAAAgAAAAAAAAAAAA/AAAAAAAAAAAA/////ywAAABLVFh3cm'
    'l0ZXIAa3R4IGNyZWF0ZSB2NC40LjIgLyBsaWJrdHggdjQuNC4yAAAAAAAUAAsAUQAAAC0A'
    'AAAyAAAAAAAAAAAAAAAAAAAADgAAAAAAAAAAAAAAIEDcgAEAAEEYLG30CSiAOAAEAAwBse'
    '/QhM0BArwNEAAAEGQhZItdECIAEwAEAAAEAZBMndu7WRkRonX4ZkBgjHJld5YI/fnUm80e'
    'IME3fEQA/Lq6uvq6uqqEoizPB4Ikz4ciTdeHJE3XpyxN14ckz/eHJicnL01VUVFVU9MCAc'
    'FEAAAAAAAA8l+NADABAAAAAACAAAO8cRAAYBBYBIITC+3EF3hgADABAAAAAACAAAL8W3yR'
    'Y8+oY/fS0jttAQ==';
const String _hdrImage =
    'Iz9SQURJQU5DRQpGT1JNQVQ9MzItYml0X3JsZV9yZ2JlCgotWSAyICtYIDQKgCAQggAAAA'
    'CAgICBgICAgAAAAACgAACEAKAAhAAAoIQ=';

// The draws of the pass that draws the scene's meshes.
int _meshDraws(Scene scene) {
  var most = 0;
  for (final view in scene.renderStats.latest?.views ?? const []) {
    for (final pass in view.passes) {
      if (pass.name.contains('Scene') && pass.counters.draws > most) {
        most = pass.counters.draws;
      }
    }
  }
  return most;
}

Future<void> _run(web.Element root) async {
  installBrowserHost();
  final canvas = web.document.querySelector('#scene')! as web.HTMLCanvasElement;

  await Scene.preload(effects: false, shaderVariants: false);
  final scene = Scene()..environment = EnvironmentMap.studio();
  scene.add(
    Node()..addComponent(
      DirectionalLightComponent.aimed(
        DirectionalLight(castsShadow: true, shadowMaxDistance: 12.0),
        Vector3(-0.5, -1.0, -0.4),
      ),
    ),
  );
  scene.add(
    Node(
      mesh: Mesh(
        PlaneGeometry(width: 8.0, depth: 8.0),
        PhysicallyBasedMaterial()..roughnessFactor = 0.8,
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.4),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(0.9, 0.3 + 0.2 * i, 0.2, 1.0)
            ..metallicFactor = i.isEven ? 1.0 : 0.0
            ..roughnessFactor = 0.3,
        ),
      )..localTransform = Matrix4.translation(Vector3(-1.5 + i, 0.4, 0)),
    );
  }

  // Decoders that are parts of their own load when first asked for.
  final texture = await Texture2D.fromEncodedBytes(base64Decode(_ktx2Texture));
  final sky = await EnvironmentMap.fromEquirectImageBytes(
    bytes: base64Decode(_hdrImage),
  );
  final decodersLoaded =
      texture.gpuTexture.width == 20 && sky.usesCubeRadianceLayout;

  // Each step turns something on whose shaders have yet to be fetched.
  final steps = <void Function()>[
    () => scene.ambientOcclusion.enabled = true,
    () => scene.antiAliasingMode = AntiAliasingMode.smaa,
    () => scene.depthOfField.enabled = true,
    () => scene.postProcess.bloom.enabled = true,
    // The denoiser is a part of its own, shared with reflections.
    () => scene.ambientOcclusion.temporalDenoise = true,
    // An area light is shaded with tables the page has yet to fetch.
    () => scene.add(
      Node()
        ..localTransform = Matrix4.translation(Vector3(0, 2.5, 0))
        ..addComponent(
          RectAreaLightComponent(
            RectAreaLight(color: Vector3(1.0, 0.6, 0.3), intensity: 20.0),
          ),
        ),
    ),
  ];
  var step = -1;
  var baseline = 0;
  var shownAtStep = 0;
  var lastShown = 0;
  var held = 0;
  var short = 0;
  var done = false;

  late final BrowserSceneView view;
  view = BrowserSceneView(
    canvas: canvas,
    scene: scene,
    camera: PerspectiveCamera(
      position: Vector3(2.4, 2.0, 4.0),
      target: Vector3(0, 0.4, 0),
    ),
    onFrame: (_) {
      if (done) return;
      final shown = view.frameCount;
      if (shown == lastShown) {
        // The scene kept its last frame on screen.
        if (shown > 0) held++;
        return;
      }
      lastShown = shown;
      // The frame the last tick drew is the one now showing.
      final draws = _meshDraws(scene);
      if (step < 0) {
        baseline = draws;
      } else if (draws < baseline) {
        short++;
      }
      if (shown - shownAtStep < 3) return;
      shownAtStep = shown;
      step++;
      if (step < steps.length) {
        steps[step]();
        return;
      }
      done = true;
      final passed = baseline > 0 && short == 0 && held > 0 && decodersLoaded;
      web.window.setProperty(
        '__scene'.toJS,
        {
          'meshDraws': baseline,
          'heldFrames': held,
          'shownFramesMissingDraws': short,
        }.jsify(),
      );
      web.document.querySelector('#status')?.textContent =
          'mesh draws $baseline, held $held, short $short';
      root.setAttribute('data-scene', passed ? 'ready' : 'failed');
    },
  );
  view.start();
}
