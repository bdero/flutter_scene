// Covers the lean clearcoat shader: which materials qualify for it, and that
// one drawn with it looks the same as with the full physical shader.

@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/physical_material.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/physical_material_variant.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

class _Texture extends Fake implements TextureSource {}

/// An index of refraction that needs the full shader but looks like the 1.5
/// the lean one is built for.
const double _full = 1.50001;

/// Two lacquered spheres under a sun and the default studio environment.
Future<Uint8List> _lacquer({
  required double ior,
  double clearcoat = 1,
  Vector4? emissive,
  String? areaLight,
}) async {
  await Scene.initializeStaticResources();
  await Scene.preload(physicalMaterials: true);
  final scene = Scene()
    ..antiAliasingMode = AntiAliasingMode.none
    ..directionalLight = DirectionalLight(direction: Vector3(-0.4, -0.6, -1));
  for (final (x, metallic) in [(-0.8, 0.0), (0.8, 0.7)]) {
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.75),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(0.1, 0.4, 0.2, 1)
            ..metallicFactor = metallic
            ..roughnessFactor = 0.6
            ..emissiveFactor = emissive ?? Vector4.zero()
            ..ior = ior
            ..clearcoat = clearcoat
            ..clearcoatRoughness = 0.15,
        ),
      )..localTransform = Matrix4.translation(Vector3(x, 0, 0)),
    );
  }
  if (areaLight != null) {
    scene.add(
      Node()
        ..localTransform = Matrix4.translation(Vector3(0, 0.5, 2.5))
        ..addComponent(switch (areaLight) {
          'rect' => RectAreaLightComponent(
            RectAreaLight(intensity: 4, width: 1.5, height: 0.5),
          ),
          'tube' => TubeAreaLightComponent(TubeAreaLight(intensity: 4)),
          'sphere' => SphereAreaLightComponent(SphereAreaLight(intensity: 4)),
          _ => throw ArgumentError.value(areaLight),
        }),
    );
  }
  final camera = PerspectiveCamera(
    position: Vector3(0, 0, 4),
    target: Vector3.zero(),
    fovNear: 0.1,
    fovFar: 20,
  );
  scene.maxGpuFramesInFlight = 0;
  try {
    await scene.warmUp([RenderView(camera: camera)]);
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, 96, 64),
      pixelRatio: 1.0,
    );
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(96, 64);
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return Uint8List.sublistView(bytes);
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  } finally {
    scene.dispose();
  }
}

double _meanDifference(Uint8List a, Uint8List b) {
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

/// Renders until the picture stops changing: the default environment is still
/// filling in over a process's first frames.
Future<void> _settle() async {
  var previous = await _lacquer(ior: _full);
  var unchanged = 0;
  for (var i = 0; i < 60 && unchanged < 4; i++) {
    final next = await _lacquer(ior: _full);
    unchanged = _meanDifference(next, previous) == 0 ? unchanged + 1 : 0;
    previous = next;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = gpuAvailable() ? false : 'needs a GPU';

  test('a clearcoat with no other extension qualifies', () {
    bool lean(PhysicalMaterialDescriptor d) =>
        PhysicalMaterialVariant.isClearcoatOnly(d);

    expect(
      lean(PhysicalMaterialDescriptor(clearcoat: 1, clearcoatRoughness: 0.2)),
      isTrue,
    );
    expect(
      lean(
        PhysicalMaterialDescriptor(clearcoat: 1, emissive: Vector4(1, 0, 0, 1)),
      ),
      isTrue,
    );

    final texture = PhysicalTexture(source: _Texture());
    expect(
      lean(
        PhysicalMaterialDescriptor(
          clearcoat: 1,
          baseColorTexture: texture,
          normalTexture: texture,
          metallicRoughnessTexture: texture,
        ),
      ),
      isTrue,
    );

    // Anything the lean shader has no input for needs the full one.
    for (final (name, descriptor) in [
      ('no clearcoat', PhysicalMaterialDescriptor()),
      (
        'coat map',
        PhysicalMaterialDescriptor(clearcoat: 1, clearcoatTexture: texture),
      ),
      (
        'coat normal',
        PhysicalMaterialDescriptor(
          clearcoat: 1,
          clearcoatNormalTexture: texture,
        ),
      ),
      (
        'coat roughness',
        PhysicalMaterialDescriptor(
          clearcoat: 1,
          clearcoatRoughnessTexture: texture,
        ),
      ),
      (
        'occlusion map',
        PhysicalMaterialDescriptor(clearcoat: 1, occlusionTexture: texture),
      ),
      (
        'emissive map',
        PhysicalMaterialDescriptor(clearcoat: 1, emissiveTexture: texture),
      ),
      (
        'specular map',
        PhysicalMaterialDescriptor(clearcoat: 1, specularTexture: texture),
      ),
      (
        'specular color map',
        PhysicalMaterialDescriptor(clearcoat: 1, specularColorTexture: texture),
      ),
      ('ior', PhysicalMaterialDescriptor(clearcoat: 1, ior: 1.4)),
      ('specular', PhysicalMaterialDescriptor(clearcoat: 1, specular: 0.5)),
      (
        'specular color',
        PhysicalMaterialDescriptor(
          clearcoat: 1,
          specularColor: Vector4(1, 0.5, 1, 1),
        ),
      ),
      (
        'sheen',
        PhysicalMaterialDescriptor(
          clearcoat: 1,
          sheenColor: Vector4(0, 0, 0.1, 1),
        ),
      ),
      (
        'transmission',
        PhysicalMaterialDescriptor(clearcoat: 1, transmission: 0.1),
      ),
      (
        'diffuse transmission',
        PhysicalMaterialDescriptor(clearcoat: 1, diffuseTransmission: 0.1),
      ),
      (
        'iridescence',
        PhysicalMaterialDescriptor(clearcoat: 1, iridescence: 0.1),
      ),
      ('anisotropy', PhysicalMaterialDescriptor(clearcoat: 1, anisotropy: -1)),
    ]) {
      expect(lean(descriptor), isFalse, reason: name);
    }
  });

  test('the lean shader draws what the full one does', () async {
    await _settle();
    // The repository opts in. A full-vs-full comparison would prove nothing.
    final descriptor = PhysicalMaterialDescriptor(clearcoat: 1);
    expect(
      PhysicalMaterialVariant.fromDescriptor(descriptor).clearcoatOnly,
      isTrue,
    );
    expect(
      PhysicalMaterialVariant.useClearcoatShader(descriptor, parallax: true),
      isFalse,
    );
    // The coat is visible, or the comparisons below say nothing.
    expect(
      _meanDifference(
        await _lacquer(ior: _full),
        await _lacquer(ior: _full, clearcoat: 0),
      ),
      greaterThan(1),
    );

    for (final (name, emissive, areaLight) in [
      ('sun and sky', null, null),
      ('emissive', Vector4(0.2, 0.1, 0, 1), null),
      for (final shape in ['rect', 'tube', 'sphere'])
        ('area light $shape', null, shape),
    ]) {
      final lean = await _lacquer(
        ior: 1.5,
        emissive: emissive,
        areaLight: areaLight,
      );
      final full = await _lacquer(
        ior: _full,
        emissive: emissive,
        areaLight: areaLight,
      );
      // The full shader reads a flat normal from an 8-bit placeholder, which
      // is a hair off the true one.
      var maxDifference = 0;
      for (var i = 0; i < lean.length; i++) {
        final delta = (lean[i] - full[i]).abs();
        if (delta > maxDifference) maxDifference = delta;
      }
      expect(maxDifference, lessThanOrEqualTo(4), reason: name);
    }
  }, skip: skip);
}
