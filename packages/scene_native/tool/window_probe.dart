import 'dart:io';
import 'dart:math' as math;

import 'package:scene3d/scene.dart';
import 'package:scene_native/scene_native.dart';
import 'package:vector_math/vector_math.dart';

/// Opens a window on a small scene and reports what the window does, one
/// line for each event and a summary of frame pacing when it closes.
///
/// `tool/window_probe.ps1` drives it on Windows. Build the engine's assets
/// first, from this package's directory:
///
///     dart run scene3d:build --target windows --output build/scene_assets
///     dart run tool/window_probe.dart
Future<void> main() async {
  installNativeHost(assets: 'build/scene_assets');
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
        PlaneGeometry(width: 12.0, depth: 12.0),
        ShadowCatcherMaterial(shadowIntensity: 0.6),
      ),
    ),
  );
  scene.add(
    Node(
      mesh: Mesh(
        SphereGeometry(radius: 0.7),
        PhysicallyBasedMaterial()
          ..baseColorFactor = Vector4(0.1, 0.5, 0.9, 1.0)
          ..roughnessFactor = 0.35,
      ),
    )..localTransform = Matrix4.translation(Vector3(0, 0.9, 0)),
  );

  final window = await SceneWindow.open(
    title: 'Scene',
    width: 1280,
    height: 720,
  );
  stdout.writeln(
    'opened ${window.width} x ${window.height} at ratio ${window.pixelRatio}',
  );
  final camera = PerspectiveCamera(
    position: Vector3(2.6, 2.2, 4.0),
    target: Vector3(0, 0.9, 0),
  );
  var frames = 0;
  window.onEvent = (event) {
    final text = switch (event) {
      WindowResized(:final width, :final height, :final pixelRatio) =>
        'resized $width x $height at ratio $pixelRatio',
      WindowCloseRequested() => 'close requested',
      WindowFocusChanged(:final focused) => 'focus $focused',
      WindowKey(:final down, :final keyCode, :final scanCode, :final repeat) =>
        'key ${down ? 'down' : 'up'} $keyCode scan $scanCode repeat $repeat',
      WindowText(:final text) => 'text "$text"',
      WindowPointerMoved(:final x, :final y) => 'pointer at $x, $y',
      WindowPointerButton(:final button, :final down, :final x, :final y) =>
        'button $button ${down ? 'down' : 'up'} at $x, $y',
      WindowScrolled(:final dx, :final dy, :final x, :final y) =>
        'scrolled $dx, $dy at $x, $y',
    };
    stdout.writeln('frame $frames $text');
  };

  // The loop a NativeSceneView runs, written out so the wait for the display
  // and the draw are timed apart. The first frames wait on shaders, so they
  // are left out.
  final waits = <double>[];
  final draws = <double>[];
  final clock = Stopwatch()..start();
  var angle = 0.0;
  var last = 0.0;
  for (;;) {
    final asked = clock.elapsedMicroseconds / 1000;
    if (!await window.nextFrame()) break;
    final woke = clock.elapsedMicroseconds / 1000;
    angle += (woke - last) / 1000 * 0.6;
    last = woke;
    camera.position = Vector3(
      4.8 * math.sin(angle),
      2.2,
      4.8 * math.cos(angle),
    );
    final presents = window.presentCount;
    if (Scene.isReadyToRender && window.width > 0 && window.height > 0) {
      scene.presentViews(
        [RenderView(camera: camera, clearColor: Vector4(1, 1, 1, 1))],
        window.presenter,
        pixelRatio: window.pixelRatio,
      );
    }
    if (window.presentCount == presents) {
      await Future<void>.delayed(const Duration(milliseconds: 4));
      continue;
    }
    frames = window.framesShown;
    if (frames > 30) {
      waits.add(woke - asked);
      draws.add(clock.elapsedMicroseconds / 1000 - woke);
    }
  }

  String summary(List<double> values) {
    if (values.isEmpty) return 'none';
    values.sort();
    final mean = values.reduce((a, b) => a + b) / values.length;
    return 'mean ${mean.toStringAsFixed(2)} median '
        '${values[values.length ~/ 2].toStringAsFixed(2)} longest '
        '${values.last.toStringAsFixed(2)}';
  }

  stdout.writeln(
    'showed ${window.framesShown} frames in ${window.presentCount} presents '
    'over ${(clock.elapsedMilliseconds / 1000).toStringAsFixed(2)} s',
  );
  stdout.writeln('wait for the display, ms, ${summary(waits)}');
  stdout.writeln('draw and present, ms, ${summary(draws)}');
  exit(0);
}
