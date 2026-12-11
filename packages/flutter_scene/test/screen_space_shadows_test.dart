// Covers DirectionalLight.screenSpaceShadows: the sun shadow evaluated from
// the depth prepass lands where the forward shadow does, for every surface
// and setting that decides which of the two a draw uses.

@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';
import 'support/render_pixels.dart';

PhysicallyBasedMaterial _matte() => PhysicallyBasedMaterial()
  ..baseColorFactor = Vector4(0.7, 0.7, 0.7, 1)
  ..metallicFactor = 0
  ..roughnessFactor = 0.9;

Node _box(
  Vector3 size,
  Vector3 at, {
  Material? material,
  bool isStatic = false,
}) => Node(mesh: Mesh(CuboidGeometry(size), material ?? _matte()))
  ..shadowStatic = isStatic
  ..localTransform = Matrix4.translation(at);

Scene _scene({
  required bool castsShadow,
  required bool screenSpace,
  Vector3? direction,
}) => Scene()
  ..antiAliasingMode = AntiAliasingMode.none
  ..environmentIntensity = 0.1
  ..directionalLight = DirectionalLight(
    direction: direction ?? Vector3(-0.6, -1, -0.3),
    intensity: 4,
    castsShadow: castsShadow,
    shadowCascadeCount: 1,
    shadowMaxDistance: 20,
    shadowMapResolution: 1024,
    screenSpaceShadows: screenSpace,
  );

/// A box standing on a ground plane, its shadow falling across the ground.
Future<Uint8List> _boxOnGround({
  bool castsShadow = true,
  bool screenSpace = false,
  bool receives = true,
  bool translucentGround = false,
  bool isStatic = false,
  bool cacheStatic = true,
  int frames = 1,
  void Function(Scene scene)? configure,
}) async {
  await Scene.initializeStaticResources();
  final scene = _scene(castsShadow: castsShadow, screenSpace: screenSpace);
  scene.directionalLight!.cacheStaticShadows = cacheStatic;
  configure?.call(scene);
  final ground = _matte()..receivesShadows = receives;
  if (translucentGround) {
    ground
      ..alphaMode = AlphaMode.blend
      ..baseColorFactor = Vector4(0.7, 0.7, 0.7, 0.8);
  }
  scene
    ..add(_box(Vector3(1.5, 2, 1.5), Vector3(0.5, 1, 0), isStatic: isStatic))
    ..add(
      _box(
        Vector3(12, 0.2, 12),
        Vector3(0, -0.1, 0),
        material: ground,
        isStatic: isStatic,
      ),
    );
  return renderPixels(
    scene,
    PerspectiveCamera(
      position: Vector3(0, 4, 6),
      target: Vector3(0, 0.3, 0),
      fovNear: 0.1,
      fovFar: 40,
    ),
    width: 288,
    height: 192,
    frames: frames,
  );
}

/// A wall with a door recessed into it, seen square on through a 10 degree
/// lens from 80 units away, with the sun raking across the opening.
Future<Uint8List> _recessThroughLongLens({
  required bool screenSpace,
  required double pan,
  bool castsShadow = true,
}) async {
  await Scene.initializeStaticResources();
  final scene = _scene(
    castsShadow: castsShadow,
    screenSpace: screenSpace,
    direction: Vector3(0.55, -0.5, -1),
  );
  scene.directionalLight!
    ..shadowMaxDistance = 98
    ..shadowMapResolution = 2048
    ..shadowSoftness = 0.04;
  // The frame is made of four boxes around the opening, 0.25 proud of the door.
  scene
    ..add(_box(Vector3(4, 12, 1), Vector3(-4, 0, 0)))
    ..add(_box(Vector3(4, 12, 1), Vector3(4, 0, 0)))
    ..add(_box(Vector3(4, 4, 1), Vector3(0, 4, 0)))
    ..add(_box(Vector3(4, 4, 1), Vector3(0, -4, 0)))
    ..add(_box(Vector3(4, 4, 1), Vector3(0, 0, -0.25)));
  return renderPixels(
    scene,
    PerspectiveCamera(
      position: Vector3(pan, 0, 80),
      target: Vector3(pan, 0, 0),
      fovRadiansY: 10 * math.pi / 180,
      fovNear: 60,
      fovFar: 100,
    ),
    width: 320,
    height: 240,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = gpuAvailable() ? false : 'needs a GPU';

  test('a screen-space shadow lands where the forward one does', () async {
    final unshadowed = await _boxOnGround(castsShadow: false);
    final forward = await _boxOnGround();
    final screenSpace = await _boxOnGround(screenSpace: true);

    expect(changedFraction(forward, unshadowed), greaterThan(0.015));
    expect(changedFraction(screenSpace, unshadowed), greaterThan(0.015));
    // The shadow is about 2% of the view. Only its penumbra may differ.
    expect(changedFraction(screenSpace, forward), lessThan(0.006));
  }, skip: skip);

  test('it needs a light that casts shadows', () async {
    expect(
      changedFraction(
        await _boxOnGround(castsShadow: false, screenSpace: true),
        await _boxOnGround(castsShadow: false),
      ),
      0,
    );
  }, skip: skip);

  test('a material that opts out of shadows ignores it', () async {
    final optedOut = await _boxOnGround(screenSpace: true, receives: false);
    final forward = await _boxOnGround(receives: false);
    expect(changedFraction(optedOut, forward), lessThan(0.001));
  }, skip: skip);

  test('a translucent surface keeps sampling the shadow map', () async {
    final unshadowed = await _boxOnGround(
      castsShadow: false,
      translucentGround: true,
    );
    final forward = await _boxOnGround(translucentGround: true);
    final screenSpace = await _boxOnGround(
      screenSpace: true,
      translucentGround: true,
    );
    expect(changedFraction(forward, unshadowed), greaterThan(0.015));
    expect(changedFraction(screenSpace, forward), lessThan(0.006));
  }, skip: skip);

  for (final (name, configure) in <(String, void Function(Scene))>[
    (
      'full-resolution occlusion',
      (s) => s.ambientOcclusion.halfResolution = false,
    ),
    (
      'ground-truth occlusion configured but off',
      (s) => s.ambientOcclusion
        ..method = AmbientOcclusionMethod.groundTruth
        ..bentNormals = true,
    ),
    (
      'ground-truth occlusion on, which falls back to the forward shadow',
      (s) => s.ambientOcclusion
        ..enabled = true
        ..method = AmbientOcclusionMethod.groundTruth
        ..bentNormals = true,
    ),
    ('contact shadows', (s) => s.directionalLight!.contactShadows = true),
  ]) {
    test('it matches the forward shadow with $name', () async {
      final forward = await _boxOnGround(configure: configure);
      final screenSpace = await _boxOnGround(
        screenSpace: true,
        configure: configure,
      );
      expect(changedFraction(screenSpace, forward), lessThan(0.006));
    }, skip: skip);
  }

  test('a cached static shadow tile draws the same shadow', () async {
    // With only static casters the cached tile is used as the atlas directly.
    for (final screenSpace in [false, true]) {
      final uncached = await _boxOnGround(
        screenSpace: screenSpace,
        isStatic: true,
        cacheStatic: false,
      );
      final cached = await _boxOnGround(
        screenSpace: screenSpace,
        isStatic: true,
        frames: 3,
      );
      expect(changedFraction(cached, uncached), lessThan(0.006));
    }
  }, skip: skip);

  test('a shallow recess keeps clean edges through a long lens', () async {
    // A depth step far smaller than the distance must still read as an edge.
    // Reconstructing a normal across it tilts the frame away from the sun and
    // leaves dark blocks along the opening, which jump as the camera pans.
    for (final pan in [0.0, 0.013, 0.027]) {
      final unshadowed = await _recessThroughLongLens(
        screenSpace: false,
        castsShadow: false,
        pan: pan,
      );
      final forward = await _recessThroughLongLens(
        screenSpace: false,
        pan: pan,
      );
      final screenSpace = await _recessThroughLongLens(
        screenSpace: true,
        pan: pan,
      );
      expect(changedFraction(forward, unshadowed), greaterThan(0.002));
      expect(
        changedFraction(screenSpace, forward),
        lessThan(0.004),
        reason: 'pan $pan',
      );
    }
  }, skip: skip);
}
