// Renders a white floor under a point light and a spot light to check that a
// light profile actually shapes the light. A profile that is dark along its
// axis darkens the floor straight under the light, a spot's profile is its
// falloff inside the outer cone and lights nothing outside it, and a lopsided
// profile lights one side.
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

// The red channel at the centre of a top-down view of a white floor, lit only
// by [light] on a node 1 m above the floor's centre.
Future<int> _floorUnder(Component light, {double pitch = 0}) async =>
    (await _floor(light, Matrix4.rotationX(pitch))).center;

// The same floor's centre, and a point towards each side of it.
Future<({int center, int plusX, int minusX, int plusZ, int minusZ})> _floor(
  Component light,
  Matrix4 turn,
) async {
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 6, depth: 6),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(1, 1, 1, 1)
            ..roughnessFactor = 1.0
            ..metallicFactor = 0.0,
        ),
      ),
    )
    ..add(
      Node(localTransform: Matrix4.translationValues(0, 1, 0) * turn)
        ..addComponent(light),
    );
  // A new pipeline's first frames can be empty.
  late ByteData bytes;
  for (var frame = 0; frame < 4; frame++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      PerspectiveCamera(
        position: Vector3(0, 3, 0),
        target: Vector3.zero(),
        up: Vector3(0, 0, -1),
      ),
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
      pixelRatio: 1.0,
    );
    final image = await recorder.endRecording().toImage(_size, _size);
    bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  }
  scene.dispose();
  // Seen from above with -Z up, +X is to the right.
  int at(int column, int row) => bytes.getUint8((row * _size + column) * 4);
  const middle = _size ~/ 2;
  const side = _size ~/ 4;
  return (
    center: at(middle, middle),
    plusX: at(middle + side, middle),
    minusX: at(middle - side, middle),
    plusZ: at(middle, middle + side),
    minusZ: at(middle, middle - side),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test(
    'a profile dark along its axis darkens the floor under a point light',
    () async {
      final uniform = await _floorUnder(
        PointLightComponent(PointLight(intensity: 2.0)),
      );
      // Black straight down (the default axis), full strength sideways and up.
      final shaped = await _floorUnder(
        PointLightComponent(
          PointLight(intensity: 2.0, profile: LightProfile([0, 1, 1])),
        ),
      );
      expect(uniform, greaterThan(120));
      expect(shaped, lessThan(uniform ~/ 3));
    },
    skip: noGpu,
  );

  test('turning the node turns the dark direction', () async {
    // The same profile pointed up leaves the floor below at full strength.
    final pointedUp = await _floorUnder(
      PointLightComponent(
        PointLight(intensity: 2.0, profile: LightProfile([0, 1, 1])),
      ),
      pitch: math.pi,
    );
    final uniform = await _floorUnder(
      PointLightComponent(PointLight(intensity: 2.0)),
    );
    expect(pointedUp, closeTo(uniform, 8));
  }, skip: noGpu);

  test('a profiled spot is shaped by its profile inside its cone', () async {
    // A narrow cone that would light the floor's centre fully...
    SpotLight spot({LightProfile? profile}) => SpotLight(
      intensity: 2.0,
      innerConeAngle: 0.2,
      outerConeAngle: 0.4,
      profile: profile,
    );
    final cone = await _floorUnder(SpotLightComponent(spot()));
    // ...and a profile that is dark on the axis.
    final profiled = await _floorUnder(
      SpotLightComponent(spot(profile: LightProfile([0, 1]))),
    );
    expect(cone, greaterThan(120));
    expect(profiled, lessThan(cone ~/ 3));
  }, skip: noGpu);

  test('a profiled spot lights nothing outside its outer cone', () async {
    // Lit the same all around, so only the cone can darken the floor. The
    // side points are about 33 degrees off the axis.
    Future<({int center, int plusX, int minusX, int plusZ, int minusZ})> floor(
      double outerConeAngle,
    ) => _floor(
      SpotLightComponent(
        SpotLight(
          intensity: 2.0,
          outerConeAngle: outerConeAngle,
          profile: LightProfile([1, 1]),
        ),
      ),
      Matrix4.identity(),
    );
    final wide = await floor(1.2);
    expect(wide.center, greaterThan(120));
    expect(wide.plusX, greaterThan(60));
    // A cone that ends short of the side points leaves them black.
    final narrow = await floor(0.3);
    expect(narrow.center, closeTo(wide.center, 8));
    for (final side in [
      narrow.plusX,
      narrow.minusX,
      narrow.plusZ,
      narrow.minusZ,
    ]) {
      expect(side, lessThan(4));
    }
    // Inside the cone the profile is the whole falloff. The cone's own ramp,
    // a quarter here, is not applied on top.
    final inside = await floor(0.8);
    expect(inside.plusX, closeTo(wide.plusX, 8));
  }, skip: noGpu);

  test('a lopsided profile lights the side it is turned to', () async {
    final profile = LightProfile.grid(
      polarAngles: [0, math.pi],
      azimuthAngles: [0, math.pi / 2, math.pi, 3 * math.pi / 2],
      intensities: [1, 1, 0, 0, 0, 0, 0, 0],
    );
    Component point() =>
        PointLightComponent(PointLight(intensity: 2.0, profile: profile));
    // Azimuth 0 is the node's +Z.
    final ahead = await _floor(point(), Matrix4.identity());
    expect(ahead.plusZ, greaterThan(100));
    expect(ahead.minusZ, lessThan(20));
    expect(ahead.plusX, lessThan(40));
    // Azimuths grow towards +X, which a quarter turn also reaches.
    final turned = await _floor(point(), Matrix4.rotationY(math.pi / 2));
    expect(turned.plusX, greaterThan(100));
    expect(turned.minusX, lessThan(20));
    // A spot aimed straight down reads the same.
    final spot = await _floor(
      SpotLightComponent(SpotLight(intensity: 2.0, profile: profile)),
      Matrix4.identity(),
    );
    expect(spot.plusZ, closeTo(ahead.plusZ, 8));
    expect(spot.minusZ, lessThan(20));
  }, skip: noGpu);

  test("an IES file's 90 degree plane is the +X side", () async {
    // No plane of symmetry. Bright towards 90 degrees, dim towards 0, dark
    // towards 180 and 270.
    final profile = LightProfile.fromIes(
      'IESNA:LM-63-2002\nTILT=NONE\n'
      '1 -1 1 3 4 1 2 0 0 0\n1 1 10\n'
      '0 45 90\n0 90 180 270\n'
      '2 2 2\n10 10 10\n0 0 0\n0 0 0\n',
    );
    final floor = await _floor(
      PointLightComponent(PointLight(intensity: 2.0, profile: profile)),
      Matrix4.identity(),
    );
    expect(floor.plusX, greaterThan(100));
    expect(floor.plusZ, inExclusiveRange(20, floor.plusX - 30));
    expect(floor.minusX, lessThan(20));
    expect(floor.minusZ, lessThan(20));
  }, skip: noGpu);

  test('azimuth pi / 2 is the +X side', () async {
    final profile = LightProfile.grid(
      polarAngles: [0, math.pi],
      azimuthAngles: [0, math.pi / 2, math.pi, 3 * math.pi / 2],
      intensities: [0, 0, 1, 1, 0, 0, 0, 0],
    );
    final floor = await _floor(
      PointLightComponent(PointLight(intensity: 2.0, profile: profile)),
      Matrix4.identity(),
    );
    expect(floor.plusX, greaterThan(100));
    expect(floor.minusX, lessThan(20));
  }, skip: noGpu);
}
