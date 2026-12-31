// Covers what the screen-space reflection march accepts as a hit, for rays
// that travel away from the camera (a mirror floor) and toward it (a mirror
// facing the camera).
//
//   flutter test --enable-flutter-gpu test/ssr_march_gpu_test.dart
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 512;

PhysicallyBasedMaterial _mirror() => PhysicallyBasedMaterial()
  ..baseColorFactor = Vector4(0.6, 0.6, 0.62, 1)
  ..metallicFactor = 1.0
  ..roughnessFactor = 0.04
  ..vertexColorWeight = 0.0;

// Too rough to trace reflections of its own.
PhysicallyBasedMaterial _emissive(Vector4 color) => PhysicallyBasedMaterial()
  ..baseColorFactor = color
  ..emissiveFactor = color
  ..emissiveStrength = 1.5
  ..metallicFactor = 0.0
  ..roughnessFactor = 1.0
  ..vertexColorWeight = 0.0;

Node _box(Vector3 size, Vector3 at, Material material) =>
    Node(mesh: Mesh(CuboidGeometry(size), material))
      ..localTransform = Matrix4.translation(at);

Scene _scene(bool reflections) => Scene()
  ..antiAliasingMode = AntiAliasingMode.none
  ..environmentIntensity = 0.3
  ..screenSpaceReflections.enabled = reflections
  ..screenSpaceReflections.blur = 0.0;

/// A mirror floor under a red wall, with a thin green plank floating in
/// front of the wall.
Scene _plankScene(bool reflections) => _scene(reflections)
  ..add(Node(mesh: Mesh(PlaneGeometry(width: 30, depth: 30), _mirror())))
  ..add(
    _box(
      Vector3(4.0, 1.6, 0.4),
      Vector3(0, 0.8, -2.5),
      _emissive(Vector4(0.9, 0.15, 0.12, 1)),
    ),
  )
  ..add(
    _box(
      Vector3(3.0, 0.05, 0.05),
      Vector3(0.2, 0.45, 0.6),
      _emissive(Vector4(0.15, 0.85, 0.2, 1)),
    ),
  );

/// A green floor in front of a mirror wall that faces the camera, standing
/// on its bottom edge and leaning [lean] radians toward it. No floor shows
/// behind the wall.
Scene _mirrorWallScene(bool reflections, {double lean = 0.0}) =>
    _scene(reflections)
      ..add(
        Node(
          mesh: Mesh(
            PlaneGeometry(width: 30, depth: 30),
            _emissive(Vector4(0.15, 0.85, 0.2, 1)),
          ),
        )..localTransform = Matrix4.translation(Vector3(0, 0, 14.0)),
      )
      ..add(
        Node(mesh: Mesh(CuboidGeometry(Vector3(30, 1.2, 0.1)), _mirror()))
          ..localTransform =
              Matrix4.translation(Vector3(0, 0, -1.0)) *
              Matrix4.rotationX(lean) *
              Matrix4.translation(Vector3(0, 0.6, 0)),
      );

Future<Uint8List> _render(Scene scene, Camera camera) async {
  addTearDown(scene.dispose);
  final target = RenderTexture(
    width: _size,
    height: _size,
    update: RenderTextureUpdate.everyFrame,
  );
  scene.views.add(RenderView(camera: camera, target: target));
  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  final image = target.texture!.asImage();
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

bool _isGreen(Uint8List p, int x, int y) {
  final i = (y * _size + x) * 4;
  return p[i + 1] > p[i] + 40 && p[i + 1] > p[i + 2] + 40;
}

bool _isRed(Uint8List p, int x, int y) {
  final i = (y * _size + x) * 4;
  return p[i] > p[i + 1] + 25 && p[i] > p[i + 2] + 25;
}

int _count(bool Function(int x, int y) test) {
  var n = 0;
  for (var y = 0; y < _size; y++) {
    for (var x = 0; x < _size; x++) {
      if (test(x, y)) n++;
    }
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.preload();
  });

  test('a thin object reflects at about its own size', () async {
    PerspectiveCamera camera() => PerspectiveCamera(
      position: Vector3(1.0, 1.5, 5.0),
      target: Vector3(0, 0.4, -0.5),
    );
    final off = await _render(_plankScene(false), camera());
    final on = await _render(_plankScene(true), camera());

    final plank = _count((x, y) => _isGreen(off, x, y));
    final reflected = _count(
      (x, y) => _isGreen(on, x, y) && !_isGreen(off, x, y),
    );
    expect(plank, greaterThan(1000));
    // A ray passing behind the plank on its way to the wall must not count
    // as hitting the plank.
    expect(reflected, inInclusiveRange(plank ~/ 2, plank * 3 ~/ 2));
  }, skip: noGpu);

  test('a mirror floor at a grazing angle reflects without gaps', () async {
    PerspectiveCamera camera() => PerspectiveCamera(
      position: Vector3(0.6, 0.35, 5.5),
      target: Vector3(0, 0.4, -0.5),
    );
    final off = await _render(_plankScene(false), camera());
    final on = await _render(_plankScene(true), camera());

    final wall = _count((x, y) => _isRed(off, x, y));
    final reflected = _count((x, y) => _isRed(on, x, y) && !_isRed(off, x, y));
    expect(wall, greaterThan(10000));
    expect(reflected, greaterThan(wall * 0.45));
  }, skip: noGpu);

  // The rows of the mirror wall that show the floor, and how much of them
  // does. Every reflected ray there travels toward the camera.
  Future<({int rows, double coverage})> floorInMirror(
    PerspectiveCamera Function() camera, {
    double lean = 0.0,
  }) async {
    final off = await _render(_mirrorWallScene(false, lean: lean), camera());
    final on = await _render(_mirrorWallScene(true, lean: lean), camera());

    // The center columns, clear of the screen-edge fade.
    const left = 200, right = 312;
    int greenInRow(Uint8List p, int y) {
      var n = 0;
      for (var x = left; x < right; x++) {
        if (_isGreen(p, x, y)) n++;
      }
      return n;
    }

    int firstGreenRow(Uint8List p) {
      for (var y = 0; y < _size; y++) {
        if (greenInRow(p, y) > 0) return y;
      }
      return _size;
    }

    // Without reflections the first green row is the floor at the foot of
    // the wall. With them the wall shows the floor above that row.
    final foot = firstGreenRow(off);
    final top = firstGreenRow(on);
    var reflected = 0;
    for (var y = top; y < foot; y++) {
      reflected += greenInRow(on, y);
    }
    final rows = foot - top;
    return (
      rows: rows,
      coverage: rows > 0 ? reflected / (rows * (right - left)) : 0.0,
    );
  }

  test(
    'a mirror facing the camera reflects the floor in front of it',
    () async {
      final band = await floorInMirror(
        () => PerspectiveCamera(
          position: Vector3(0, 1.5, 5.0),
          target: Vector3(0, 0.6, -0.8),
        ),
      );
      expect(band.rows, greaterThan(40));
      expect(band.coverage, greaterThan(0.95));
    },
    skip: noGpu,
  );

  // From a low camera the floor's depth changes faster along a step than the
  // ray's does.
  test('a leaning mirror reflects the floor under a low camera', () async {
    final band = await floorInMirror(
      () => PerspectiveCamera(
        position: Vector3(0, 0.35, 4.5),
        target: Vector3(0, 0.5, -1.0),
      ),
      lean: 0.35,
    );
    expect(band.rows, greaterThan(100));
    expect(band.coverage, greaterThan(0.9));
  }, skip: noGpu);
}
