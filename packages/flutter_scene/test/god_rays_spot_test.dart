// Renders a downward spot's beam in god rays to check that the air inside its
// cone lights up, and that its shadow and its cookie shape the beam.
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/god_rays.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/punctual_lights.dart' show VolumetricLight;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

// The red channel of the fog seen through the beam (centre) and beside it
// (side). The camera looks along -Z at a black wall, and the spot hangs over
// the origin pointing down.
Future<({int centre, int side})> _beam(
  SpotLight spot, {
  bool occluder = false,
}) async {
  final row = await _beamRow(spot, occluder: occluder);
  return (centre: row[_size ~/ 2], side: row[1]);
}

// The red channel along a row below the middle of the same view.
// [foregroundEdge] puts a black box near the camera, covering everything to
// the left of that world x.
Future<List<int>> _beamRow(
  SpotLight spot, {
  bool occluder = false,
  double? foregroundEdge,
  double resolutionScale = 0.5,
}) async {
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..add(
      Node(localTransform: Matrix4.translationValues(0, 4, 0))
        ..addComponent(SpotLightComponent(spot)),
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
  if (occluder) {
    // Wider than the cone here, so nothing passes.
    scene.add(
      Node(
        localTransform: Matrix4.translationValues(0, 3, 0),
        mesh: Mesh(
          CuboidGeometry(Vector3(2, 0.1, 2)),
          UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
        ),
      ),
    );
  }
  if (foregroundEdge != null) {
    scene.add(
      Node(
        localTransform: Matrix4.translationValues(foregroundEdge - 2, 1, 3),
        mesh: Mesh(
          CuboidGeometry(Vector3(4, 4, 0.1)),
          UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
        ),
      )..shadowCastingMode = ShadowCastingMode.off,
    );
  }
  scene.godRays
    ..enabled = true
    ..resolutionScale = resolutionScale
    ..anisotropy = 0.0
    ..density = 1.0
    ..intensity = 1.0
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
  // Below the occluder's rows.
  const row = _size * 5 ~/ 8;
  return [
    for (var column = 0; column < _size; column++)
      bytes.getUint8((row * _size + column) * 4),
  ];
}

SpotLight _spot({
  double volumetricScattering = 1.0,
  bool castsShadow = false,
  SpotCookiePattern cookiePattern = SpotCookiePattern.none,
  LightProfile? profile,
}) => SpotLight(
  intensity: 20.0,
  innerConeAngle: 0.2,
  outerConeAngle: 0.3,
  castsShadow: castsShadow,
  cookiePattern: cookiePattern,
  profile: profile,
  volumetricScattering: volumetricScattering,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.preload();
  });

  test('packLights lays out rows, scattering, counts and steps', () {
    VolumetricLight light(int row, double scattering, double x) => (
      row: row,
      scattering: scattering,
      position: Vector3(x, 0, 0),
      range: 0,
    );
    final f = GodRaysPass.packLights(
      [light(3, 0.5, 0), light(7, 2.0, 1)],
      [light(9, 4.0, 0)],
      24,
      Vector3.zero(),
    ).buffer.asFloat32List();
    expect(f.sublist(0, 4), [3, 7, 0, 0]);
    expect(f.sublist(4, 8), [0.5, 2, 0, 0]);
    expect(f.sublist(8, 12), [9, 0, 0, 0]);
    expect(f.sublist(12, 16), [4, 0, 0, 0]);
    expect(f[16], 2);
    expect(f[17], 12);
    expect(f[18], 1);
    // The spot march holds at most 32 steps.
    expect(
      GodRaysPass.packLights(
        const [],
        const [],
        64,
        Vector3.zero(),
      ).buffer.asFloat32List()[17],
      32,
    );
  });

  test('packLights keeps the lights nearest the eye', () {
    final spots = [
      for (var i = 0; i < 6; i++)
        (
          row: i,
          scattering: 1.0,
          position: Vector3(10.0 * i, 0, 0),
          range: 0.0,
        ),
    ];
    // Nearest the far end.
    final f = GodRaysPass.packLights(
      spots,
      const [],
      24,
      Vector3(50, 0, 0),
    ).buffer.asFloat32List();
    expect(f.sublist(0, 4), [5, 4, 3, 2]);
    expect(f[16], 4);
  });

  test('a point light with volumetric scattering glows in the air', () async {
    Future<({int near, int far})> glow(double scattering) async {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..add(
          Node(localTransform: Matrix4.translationValues(0, 1, 0))
            ..addComponent(
              PointLightComponent(
                PointLight(
                  intensity: 4.0,
                  range: 2.0,
                  volumetricScattering: scattering,
                ),
              ),
            ),
        )
        ..add(
          Node(
            localTransform: Matrix4.translationValues(0, 0, -3),
            mesh: Mesh(
              CuboidGeometry(Vector3(40, 40, 0.1)),
              UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
            ),
          ),
        );
      scene.godRays
        ..enabled = true
        ..anisotropy = 0.0
        ..density = 1.0
        ..intensity = 1.0;
      late ByteData bytes;
      for (var frame = 0; frame < 6; frame++) {
        final recorder = ui.PictureRecorder();
        scene.render(
          PerspectiveCamera(
            position: Vector3(0, 1, 5),
            target: Vector3(0, 1, 0),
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
      int at(int column, int row) => bytes.getUint8((row * _size + column) * 4);
      // Two columns off the light, and a corner well outside its range.
      return (near: at(_size ~/ 2 + 2, _size ~/ 2), far: at(1, 1));
    }

    final glowing = await glow(1.0);
    expect(glowing.near, greaterThan(40));
    expect(glowing.far, lessThan(8));
    expect((await glow(0.0)).near, lessThan(8));
  }, skip: noGpu);

  test(
    'a spot with volumetric scattering lights the air in its cone',
    () async {
      final beam = await _beam(_spot());
      expect(beam.centre, greaterThan(40));
      expect(beam.side, lessThan(8));
    },
    skip: noGpu,
  );

  test('a spot without it leaves the air dark', () async {
    final beam = await _beam(_spot(volumetricScattering: 0.0));
    expect(beam.centre, lessThan(8));
  }, skip: noGpu);

  test("the beam stops at the spot's shadow", () async {
    final open = await _beam(_spot(castsShadow: true));
    final blocked = await _beam(_spot(castsShadow: true), occluder: true);
    expect(open.centre, greaterThan(40));
    expect(blocked.centre, lessThan(open.centre ~/ 4));
  }, skip: noGpu);

  test('a half-size march does not spill onto nearer geometry', () async {
    // The box's edge crosses the beam, at three offsets about a pixel apart
    // so it cannot always fall between two marched texels.
    for (final edge in [-0.1, -0.04, 0.02]) {
      final full = await _beamRow(
        _spot(),
        foregroundEdge: edge,
        resolutionScale: 1.0,
      );
      final half = await _beamRow(_spot(), foregroundEdge: edge);
      expect(full.reduce((a, b) => a > b ? a : b), greaterThan(40));
      for (var column = 0; column < _size; column++) {
        if (full[column] < 8) {
          expect(
            half[column],
            lessThan(16),
            reason: 'edge $edge, column $column',
          );
        }
      }
    }
  }, skip: noGpu);

  test("the beam follows the spot's light profile", () async {
    final plain = await _beam(_spot());
    // Dark along the axis, which is most of a narrow cone.
    final profiled = await _beam(_spot(profile: LightProfile([0, 1])));
    expect(plain.centre, greaterThan(40));
    expect(profiled.centre, lessThan(plain.centre ~/ 3));
  }, skip: noGpu);

  test("the beam carries the spot's cookie", () async {
    final plain = await _beam(_spot());
    // Rings alternate along any line through the cone's axis.
    final rings = await _beam(
      _spot(cookiePattern: SpotCookiePattern.radialRings),
    );
    expect(rings.centre, greaterThan(plain.centre ~/ 5));
    expect(rings.centre, lessThan(plain.centre * 4 ~/ 5));
  }, skip: noGpu);
}
