// Renders god rays under a colored translucent pane to check that the fog
// takes the pane's shadow transmission tint, and only below the pane.
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

typedef _Rgb = ({int r, int g, int b});

// The fog seen through the column of light under the pane (centre) and beside
// it (side). The camera looks along -Z at a black wall, the sun shines down,
// and a pane over the origin spans the middle half of the view ray.
Future<({_Rgb centre, _Rgb side})> _shafts({Vector3? tint}) async {
  final pane = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(1, 1, 1, 0.5)
    ..alphaMode = AlphaMode.blend
    ..doubleSided = true
    ..shadowTransmissionColor = tint;
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..directionalLight = DirectionalLight(
      direction: Vector3(0.02, -1, 0),
      castsShadow: true,
      shadowMaxDistance: 20,
    )
    ..add(
      Node(
        localTransform: Matrix4.translationValues(0, 3, 0),
        mesh: Mesh(PlaneGeometry(width: 2, depth: 4), pane),
      ),
    )
    ..add(
      Node(
        localTransform: Matrix4.translationValues(0, 0, -3),
        mesh: Mesh(
          CuboidGeometry(Vector3(40, 40, 0.1)),
          UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
        ),
      )..shadowCastingMode = ShadowCastingMode.off,
    );
  scene.godRays
    ..enabled = true
    ..anisotropy = 0.0
    ..density = 3.14
    ..intensity = 2.0
    ..jitter = 0.0
    ..stepCount = 64
    ..maxDistance = 50;
  // A new pipeline's first frames can be empty.
  late ByteData bytes;
  for (var frame = 0; frame < 4; frame++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      PerspectiveCamera(position: Vector3(0, 1, 5), target: Vector3(0, 1, 0)),
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
      pixelRatio: 1.0,
    );
    final image = await recorder.endRecording().toImage(_size, _size);
    bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  }
  scene.dispose();
  _Rgb at(int column, int row) {
    final i = (row * _size + column) * 4;
    return (
      r: bytes.getUint8(i),
      g: bytes.getUint8(i + 1),
      b: bytes.getUint8(i + 2),
    );
  }

  // Below the pane's row, which blended draws leave unreadable here.
  const row = _size * 5 ~/ 8;
  return (centre: at(_size ~/ 2, row), side: at(1, row));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.preload();
  });

  test('fog under a colored pane takes its tint', () async {
    final shafts = await _shafts(tint: Vector3(1, 0, 0));
    // White fog beside the column.
    expect(shafts.side.r, greaterThan(60));
    expect(shafts.side.g, closeTo(shafts.side.r, 6));
    expect(shafts.side.b, closeTo(shafts.side.r, 6));
    // Half the centre ray runs under the pane, where only red comes through.
    expect(shafts.centre.r, closeTo(shafts.side.r, 10));
    expect(shafts.centre.g, lessThan(shafts.centre.r - 20));
    expect(shafts.centre.b, lessThan(shafts.centre.r - 20));
  }, skip: noGpu);

  test('fog under an untinted pane stays white', () async {
    final shafts = await _shafts();
    expect(shafts.centre.g, closeTo(shafts.centre.r, 6));
    expect(shafts.centre.b, closeTo(shafts.centre.r, 6));
    expect(shafts.centre.r, closeTo(shafts.side.r, 10));
  }, skip: noGpu);
}
