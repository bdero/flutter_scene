// Ray traced global illumination bounces a lamp by its light profile. Between
// a red ceiling and a green floor, a lamp that shines only up tints a white
// wall red, and the same lamp turned over tints it green.
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/gi_scene.dart' show giBuildOnIsolate;
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

Node _slab(Vector3 size, Vector3 at, Vector4 color) => Node(
  localTransform: Matrix4.translation(at),
  mesh: Mesh(
    CuboidGeometry(size),
    PhysicallyBasedMaterial()
      ..baseColorFactor = color
      ..vertexColorWeight = 0
      ..roughnessFactor = 1.0
      ..metallicFactor = 0.0,
  ),
);

// The red and green of the wall's middle, with [light] in the room's middle
// turned by [pitch].
Future<(int, int)> _wall(Component light, double pitch) async {
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..add(_slab(Vector3(6, 0.2, 6), Vector3(0, 2.1, 0), Vector4(1, 0, 0, 1)))
    ..add(_slab(Vector3(6, 0.2, 6), Vector3(0, -2.1, 0), Vector4(0, 1, 0, 1)))
    ..add(_slab(Vector3(0.2, 4, 6), Vector3(3, 0, 0), Vector4(1, 1, 1, 1)))
    ..add(Node(localTransform: Matrix4.rotationX(pitch))..addComponent(light));
  scene.globalIllumination
    ..enabled = true
    ..feed = IrradianceFeed.rayTraced
    ..volumeMode = IrradianceVolumeMode.fitScene
    ..resolution = Vector3(8, 8, 8)
    ..hysteresis = 0.5;
  late (int, int) color;
  for (var frame = 0; frame < 24; frame++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      PerspectiveCamera(
        position: Vector3(-2.5, 0, 0),
        target: Vector3(3, 0, 0),
      ),
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
      pixelRatio: 1.0,
    );
    final image = await recorder.endRecording().toImage(_size, _size);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
    const middle = ((_size ~/ 2) * _size + _size ~/ 2) * 4;
    color = (bytes.getUint8(middle), bytes.getUint8(middle + 1));
  }
  scene.dispose();
  return color;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
    giBuildOnIsolate = false;
  });
  tearDownAll(() => giBuildOnIsolate = true);

  // Lit to 40 degrees from the axis, so the wall gets no direct light.
  final beam = [
    for (var degrees = 0; degrees <= 180; degrees += 10)
      degrees <= 40 ? 1.0 : 0.0,
  ];
  // Both shine down, the spot through a cone wider than its beam.
  final lamps = <String, Component Function()>{
    'point': () => PointLightComponent(
      PointLight(intensity: 30, profile: LightProfile(beam)),
    ),
    'spot': () => SpotLightComponent(
      SpotLight(
        intensity: 30,
        outerConeAngle: 1.0,
        profile: LightProfile(beam),
      ),
    ),
  };
  for (final MapEntry(key: name, value: lamp) in lamps.entries) {
    test('a $name light bounces off what its profile lights', () async {
      if (!IrradianceFeed.rayTraced.isSupported) {
        markTestSkipped('Requires compute shaders.');
        return;
      }
      final (downRed, downGreen) = await _wall(lamp(), 0);
      final (upRed, upGreen) = await _wall(lamp(), math.pi);
      expect(downGreen, greaterThan(downRed + 40));
      expect(upRed, greaterThan(upGreen + 40));
    }, skip: noGpu);
  }

  test('a profiled spot bounces nothing from outside its cone', () async {
    if (!IrradianceFeed.rayTraced.isSupported) {
      markTestSkipped('Requires compute shaders.');
      return;
    }
    // A profile lit all around, which only the cone keeps off the ceiling and
    // the wall.
    final (red, green) = await _wall(
      SpotLightComponent(
        SpotLight(
          intensity: 30,
          outerConeAngle: 40 * math.pi / 180,
          profile: LightProfile([1, 1]),
        ),
      ),
      0,
    );
    expect(green, greaterThan(red + 40));
  }, skip: noGpu);
}
