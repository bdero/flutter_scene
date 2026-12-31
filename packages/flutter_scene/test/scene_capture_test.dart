// Covers the scene clock and fixed-step capture: frame k shows the scene at
// k / framesPerSecond, the same pixels every run, whatever else draws the
// scene.
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _w = 96;
const int _h = 64;

// A node that slides one unit a second along x off the scene's clock.
class _Slider extends Component {
  double seconds = 0;

  @override
  void tick(double deltaSeconds) {
    seconds += deltaSeconds;
    node.localTransform = Matrix4.translation(Vector3(seconds - 1, 0.5, 0));
  }
}

({Scene scene, _Slider slider}) _scene(AntiAliasingMode aa) {
  final scene = Scene()..antiAliasingMode = aa;
  final slider = _Slider();
  scene.add(
    Node(
        mesh: Mesh(
          CuboidGeometry(Vector3(1, 1, 1)),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(0.8, 0.3, 0.2, 1)
            ..roughnessFactor = 0.6,
        ),
      )
      ..localTransform = Matrix4.translation(Vector3(-1, 0.5, 0))
      ..addComponent(slider),
  );
  scene.add(
    Node(
      mesh: Mesh(
        PlaneGeometry(width: 8, depth: 8),
        PhysicallyBasedMaterial()..baseColorFactor = Vector4(0.6, 0.6, 0.6, 1),
      ),
    ),
  );
  scene.directionalLight = DirectionalLight(direction: Vector3(-0.5, -1, -0.3));
  return (scene: scene, slider: slider);
}

PerspectiveCamera _camera() => PerspectiveCamera(
  position: Vector3(0, 1.5, 4),
  target: Vector3(0, 0.5, 0),
  fovNear: 0.1,
  fovFar: 50,
);

Future<List<Uint8List>> _capture(
  Scene scene, {
  int frames = 4,
  int skip = 0,
  int subframes = 1,
}) async {
  final capture = SceneCapture(
    scene,
    view: RenderView(camera: _camera()),
    width: _w,
    height: _h,
    framesPerSecond: 10,
    subframes: subframes,
  );
  try {
    await capture.prepare();
    capture.skip(skip);
    return [for (var i = 0; i < frames; i++) (await capture.next()).rgba];
  } finally {
    capture.dispose();
  }
}

// The x of the centre of the reddish cube, in pixels.
double _cubeCentre(Uint8List rgba) {
  var sum = 0.0;
  var count = 0;
  for (var y = 0; y < _h; y++) {
    for (var x = 0; x < _w; x++) {
      final o = (y * _w + x) * 4;
      if (rgba[o] > rgba[o + 1] + 40 && rgba[o] > rgba[o + 2] + 40) {
        sum += x;
        count++;
      }
    }
  }
  return count == 0 ? double.nan : sum / count;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  EnvironmentMap.synchronousRadiancePrefilter = true;
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu != null) return;
    await Scene.initializeStaticResources();
    await Scene.preload();
  });

  test('the scene clock is the sum of its ticks', () {
    final scene = Scene();
    expect(scene.elapsedSeconds, 0);
    scene.update(0.25);
    scene.update(0.5);
    expect(scene.elapsedSeconds, 0.75);
    scene.update(0);
    expect(scene.elapsedSeconds, 0.75);
  }, skip: noGpu);

  for (final aa in [AntiAliasingMode.none, AntiAliasingMode.taa]) {
    test('two captures of one scene match, with ${aa.name}', () async {
      final a = await _capture(_scene(aa).scene);
      final b = await _capture(_scene(aa).scene);
      for (var i = 0; i < a.length; i++) {
        expect(a[i], b[i], reason: 'frame $i');
      }
      expect(a.first, isNot(a.last), reason: 'the cube moved');
    }, skip: noGpu);
  }

  test('a frame shows the scene at its index over the rate', () async {
    final staged = _scene(AntiAliasingMode.none);
    final frames = await _capture(staged.scene, frames: 11);
    // Eleven frames at ten a second end one second in.
    expect(staged.slider.seconds, closeTo(1.0, 1e-9));
    expect(staged.scene.elapsedSeconds, closeTo(1.0, 1e-9));
    final first = _cubeCentre(frames.first);
    final last = _cubeCentre(frames.last);
    expect(last, greaterThan(first + 4));
    // Even steps, so the cube's centre moves evenly.
    final middle = _cubeCentre(frames[5]);
    expect(middle, closeTo((first + last) / 2, 1.5));
  }, skip: noGpu);

  test('skipped frames move the scene without drawing', () async {
    final whole = await _capture(_scene(AntiAliasingMode.none).scene);
    final tail = await _capture(
      _scene(AntiAliasingMode.none).scene,
      frames: 1,
      skip: 3,
    );
    expect(tail.single, whole[3]);
  }, skip: noGpu);

  test('a scene drawn on screen between frames changes nothing', () async {
    // Draws the scene as a view on screen would, without moving its clock
    // outside a capture.
    void drawOnScreen(Scene scene) {
      scene.update(0);
      final recorder = ui.PictureRecorder();
      scene.renderViews(
        [RenderView(camera: _camera())],
        ui.Canvas(recorder),
        region: ui.Rect.fromLTWH(0, 0, _w.toDouble(), _h.toDouble()),
        pixelRatio: 1.0,
      );
      recorder.endRecording().dispose();
    }

    Future<List<Uint8List>> run({required bool drawBetween}) async {
      final scene = _scene(AntiAliasingMode.taa).scene;
      // The screen view has history of its own before the capture starts.
      drawOnScreen(scene);
      drawOnScreen(scene);
      final capture = SceneCapture(
        scene,
        view: RenderView(camera: _camera()),
        width: _w,
        height: _h,
        framesPerSecond: 10,
      );
      final frames = <Uint8List>[];
      try {
        await capture.prepare();
        for (var i = 0; i < 4; i++) {
          frames.add((await capture.next()).rgba);
          if (!drawBetween) continue;
          // A screen draw ticks by the wall clock unless the capture holds
          // the scene, so this one calls no update.
          final recorder = ui.PictureRecorder();
          scene.renderViews(
            [RenderView(camera: _camera())],
            ui.Canvas(recorder),
            region: ui.Rect.fromLTWH(0, 0, _w.toDouble(), _h.toDouble()),
            pixelRatio: 1.0,
          );
          recorder.endRecording().dispose();
        }
      } finally {
        capture.dispose();
      }
      expect(scene.elapsedSeconds, closeTo(0.3, 1e-9));
      return frames;
    }

    final alone = await run(drawBetween: false);
    final beside = await run(drawBetween: true);
    for (var i = 0; i < alone.length; i++) {
      expect(beside[i], alone[i], reason: 'frame $i');
    }
    // And a capture with no screen view at all starts from the same state.
    final fresh = await _capture(_scene(AntiAliasingMode.taa).scene);
    for (var i = 0; i < alone.length; i++) {
      expect(fresh[i], alone[i], reason: 'frame $i against a fresh scene');
    }
  }, skip: noGpu);

  test('sub-frames blur what moves', () async {
    final sharp = await _capture(_scene(AntiAliasingMode.none).scene);
    final blurred = await _capture(
      _scene(AntiAliasingMode.none).scene,
      subframes: 8,
    );
    // Partly covered pixels at the cube's leading and trailing edges.
    int edge(Uint8List rgba) {
      var count = 0;
      for (var o = 0; o < rgba.length; o += 4) {
        final red = rgba[o] - (rgba[o + 1] + rgba[o + 2]) ~/ 2;
        if (red > 15 && red < 60) count++;
      }
      return count;
    }

    expect(edge(blurred[2]), greaterThan(edge(sharp[2])));
    final again = await _capture(
      _scene(AntiAliasingMode.none).scene,
      subframes: 8,
    );
    expect(again[2], blurred[2]);
  }, skip: noGpu);

  test('a disposed capture gives the scene back', () async {
    final staged = _scene(AntiAliasingMode.none);
    staged.scene.renderQuality.adaptive = true;
    await _capture(staged.scene, frames: 1);
    expect(staged.scene.renderQuality.adaptive, isTrue);
    expect(
      () => SceneCapture(
        staged.scene,
        view: RenderView(camera: _camera()),
        width: _w,
        height: _h,
      )..dispose(),
      returnsNormally,
    );
  }, skip: noGpu);
}
