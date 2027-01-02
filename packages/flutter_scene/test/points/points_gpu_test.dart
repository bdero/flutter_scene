@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

const int _size = 96;

// A picture rasterized in the same turn as the render that fed it can show
// the target as it was before the frame, so wait for the GPU first.
Future<void> _submittedWorkLanded() async {
  final submitted = rendererSubmissions.latestSubmission;
  final watch = Stopwatch()..start();
  while (rendererSubmissions.completedThrough < submitted) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      fail('GPU work submitted 10 seconds ago has not completed.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

Future<Uint8List> _render(
  Scene scene,
  Camera camera, {
  double pixelRatio = 1.0,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xFF000000), ui.BlendMode.src);
  scene.render(
    camera,
    canvas,
    viewport: ui.Offset.zero & ui.Size(_size + 0.0, _size + 0.0),
    pixelRatio: pixelRatio,
  );
  final picture = recorder.endRecording();
  await _submittedWorkLanded();
  final image = await picture.toImage(_size, _size);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

List<int> _pixel(Uint8List rgba, int x, int y) {
  final o = (y * _size + x) * 4;
  return [rgba[o], rgba[o + 1], rgba[o + 2]];
}

// A five by five grid of points half a unit apart, facing +z, the middle one
// at the origin. Point i is at column i % 5 and row i ~/ 5. From [_camera]
// half a unit is about 19 pixels of the view.
PointCloud _grid({Uint8List? colors}) {
  final positions = Float32List(25 * 3);
  for (var i = 0; i < 25; i++) {
    positions[i * 3] = (i % 5 - 2) * 0.5;
    positions[i * 3 + 1] = (i ~/ 5 - 2) * 0.5;
  }
  return PointCloud.fromArrays(positions: positions, colors: colors);
}

PerspectiveCamera _camera() =>
    PerspectiveCamera(position: Vector3(0, 0, 3), target: Vector3.zero());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  Future<({Scene scene, PointsComponent points})> scene(
    PointCloud cloud, {
    PointShape shape = PointShape.square,
  }) async {
    await Scene.preload(points: true);
    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    final points =
        PointsComponent(cloud, material: PointsMaterial(shape: shape))
          ..size = 8
          ..uploadAll();
    scene.add(Node()..addComponent(points));
    return (scene: scene, points: points);
  }

  test('points draw as sized sprites in their own colors', () async {
    // Red everywhere but the middle point, which is green.
    final colors = Uint8List(25 * 3);
    for (var i = 0; i < 25; i++) {
      colors[i * 3 + (i == 12 ? 1 : 0)] = 255;
    }
    final built = await scene(_grid(colors: colors));
    final rgba = await _render(built.scene, _camera());
    final center = _pixel(rgba, _size ~/ 2, _size ~/ 2);
    expect(center[1], greaterThan(200), reason: 'center $center');
    expect(center[0], lessThan(60), reason: 'center $center');
    // An 8 pixel sprite covers 3 pixels to either side of its center.
    final edge = _pixel(rgba, _size ~/ 2 + 3, _size ~/ 2);
    expect(edge[1], greaterThan(200), reason: 'sprite edge $edge');
    // Between two points nothing drew.
    final gap = _pixel(rgba, _size ~/ 2 + 10, _size ~/ 2 + 10);
    expect(gap, [0, 0, 0], reason: 'gap $gap');
    expect(built.points.stats.drawnPoints, 25);
  }, skip: noGpu);

  test('a disc leaves the corners of its quad clear', () async {
    final built = await scene(_grid(), shape: PointShape.circle);
    built.points.size = 16;
    final rgba = await _render(built.scene, _camera());
    final center = _pixel(rgba, _size ~/ 2, _size ~/ 2);
    expect(center[0], greaterThan(200), reason: 'center $center');
    final corner = _pixel(rgba, _size ~/ 2 + 7, _size ~/ 2 + 7);
    expect(corner[0], lessThan(60), reason: 'quad corner $corner');
  }, skip: noGpu);

  test('a pixel size covers the same view at every pixel ratio', () async {
    final built = await scene(_grid());
    built.points.size = 12;
    int covered(Uint8List rgba) {
      var count = 0;
      for (var i = 0; i < rgba.length; i += 4) {
        if (rgba[i] > 128) count++;
      }
      return count;
    }

    final one = covered(await _render(built.scene, _camera()));
    final three = covered(
      await _render(built.scene, _camera(), pixelRatio: 3.0),
    );
    // 25 sprites of 12 logical pixels.
    expect(one, closeTo(25 * 144, 25 * 30));
    expect(three / one, closeTo(1.0, 0.15));
  }, skip: noGpu);

  test('a world size shrinks with distance', () async {
    final built = await scene(_grid());
    built.points
      ..sizeUnit = PointSizeUnit.world
      ..size = 0.2
      ..minPixelSize = 0
      ..pointBudget = 0
      ..adaptiveDensity = false;
    int covered(Uint8List rgba) {
      var count = 0;
      for (var i = 0; i < rgba.length; i += 4) {
        if (rgba[i] > 128) count++;
      }
      return count;
    }

    final near = covered(await _render(built.scene, _camera()));
    final far = covered(
      await _render(
        built.scene,
        PerspectiveCamera(position: Vector3(0, 0, 6), target: Vector3.zero()),
      ),
    );
    expect(near, greaterThan(0));
    // Twice as far, a quarter of the area.
    expect(far / near, closeTo(0.25, 0.08));
  }, skip: noGpu);

  test('pick names the point under a position', () async {
    final built = await scene(_grid());
    final camera = _camera();
    // The view must have drawn, since a pick repeats what it drew.
    await _render(built.scene, camera);
    final size = Size2D(_size + 0.0, _size + 0.0);

    final middle = await built.scene.pick(
      camera,
      Vector2(_size / 2, _size / 2),
      size,
      pixelRatio: 1,
    );
    expect(middle, isNotNull);
    expect(middle!.elementIndex, 12);
    expect(middle.node, isNotNull);
    expect(middle.worldPosition!.length, closeTo(0, 1e-6));

    // Each point, found at the pixel its center projects to.
    for (final index in const [0, 4, 7, 20, 24]) {
      final at = camera.worldToScreen(
        built.points.cloud.positionAt(index),
        size,
      )!;
      final hit = await built.scene.pick(camera, at, size, pixelRatio: 1);
      expect(hit?.elementIndex, index, reason: 'point $index at $at');
    }

    // Between points, a small radius finds nothing and a large one the
    // nearest.
    final between = camera.worldToScreen(Vector3(0.25, 0.25, 0), size)!;
    expect(
      await built.scene.pick(camera, between, size, radius: 1, pixelRatio: 1),
      isNull,
    );
    final reached = await built.scene.pick(
      camera,
      between,
      size,
      radius: 12,
      pixelRatio: 1,
    );
    expect(reached, isNotNull);
    expect(const [12, 13, 17, 18], contains(reached!.elementIndex));
  }, skip: noGpu);

  test('a mesh in front hides the points from a pick', () async {
    final built = await scene(_grid());
    final cover = Node(
      mesh: Mesh(CuboidGeometry(Vector3(0.3, 0.3, 0.1)), UnlitMaterial()),
    )..localTransform = Matrix4.translation(Vector3(0, 0, 0.5));
    built.scene.add(cover);
    final camera = _camera();
    await _render(built.scene, camera);
    final hit = await built.scene.pick(
      camera,
      Vector2(_size / 2, _size / 2),
      Size2D(_size + 0.0, _size + 0.0),
      pixelRatio: 1,
    );
    expect(hit, isNotNull);
    expect(hit!.node, same(cover));
    expect(hit.elementIndex, isNull);
  }, skip: noGpu);

  test('pick names the splat under a position', () async {
    await Scene.preload(points: true);
    final data = SplatData.zeroed(3);
    for (var i = 0; i < 3; i++) {
      data.positions[i * 3] = (i - 1) * 0.6;
      for (var k = 0; k < 3; k++) {
        data.scales[i * 3 + k] = 0.08;
        data.colors[i * 3 + k] = 1;
      }
      data.rotations[i * 4 + 3] = 1;
      data.opacities[i] = 1;
    }
    final scene = Scene()..environment = EnvironmentMap.empty();
    scene.add(
      Node()..addComponent(SplatComponent(GaussianSplats.fromData(data))),
    );
    final camera = _camera();
    await _render(scene, camera);
    // The splat textures land a submission after they are made.
    await _render(scene, camera);
    final size = Size2D(_size + 0.0, _size + 0.0);
    for (var i = 0; i < 3; i++) {
      final at = camera.worldToScreen(Vector3((i - 1) * 0.6, 0, 0), size)!;
      final hit = await scene.pick(camera, at, size, pixelRatio: 1);
      expect(hit?.elementIndex, i, reason: 'splat $i at $at');
    }
    expect(
      await scene.pick(camera, Vector2(4, 4), size, pixelRatio: 1),
      isNull,
    );
  }, skip: noGpu);

  test('eye-dome lighting darkens a depth step', () async {
    final built = await scene(_grid());
    built.points.size = 16;
    // A wall behind the points, lit evenly.
    built.scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(Vector3(4, 4, 0.1)),
          UnlitMaterial()..baseColorFactor = Vector4(0.5, 0.5, 0.5, 1),
        ),
      )..localTransform = Matrix4.translation(Vector3(0, 0, -1)),
    );
    final camera = _camera();
    final plain = await _render(built.scene, camera);
    built.scene.postProcess.customEffects.add(
      EyeDomeLighting(strength: 2, radius: 2.5),
    );
    final shaded = await _render(built.scene, camera);
    // The wall just outside a sprite, which reaches 8 pixels from its
    // center, sits behind it and darkens.
    final x = _size ~/ 2 + 9, y = _size ~/ 2;
    expect(_pixel(plain, x, y)[0], greaterThan(100));
    expect(_pixel(shaded, x, y)[0], lessThan(_pixel(plain, x, y)[0] - 20));
    // The middle of the sprite has no nearer neighbor, and keeps its color.
    expect(
      _pixel(shaded, _size ~/ 2, _size ~/ 2)[0],
      closeTo(_pixel(plain, _size ~/ 2, _size ~/ 2)[0], 6),
    );
    // The radius is logical, so a denser target shades the same pixel.
    final dense = await _render(built.scene, camera, pixelRatio: 3.0);
    expect(_pixel(dense, x, y)[0], lessThan(_pixel(plain, x, y)[0] - 20));
  }, skip: noGpu);
}
