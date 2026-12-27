@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/gpu.dart' show MinMagFilter;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const _size = 64;

Texture2D _stripedTexture({bool cutout = false}) => Texture2D.fromPixels(
  Uint8List.fromList([255, 0, 0, cutout ? 0 : 255, 0, 255, 0, 255]),
  2,
  1,
  sampling: const TextureSampling(
    mipmaps: false,
    minFilter: MinMagFilter.nearest,
    magFilter: MinMagFilter.nearest,
  ),
);

Future<ByteData> _renderQuad(
  PhysicallyBasedMaterial material, {
  required Vector3 right,
  required Vector3 up,
}) async {
  final normal = right.cross(up);
  final geometry = MeshGeometry.fromArrays(
    positions: Float32List.fromList([
      for (final corner in [-right - up, right - up, right + up, -right + up])
        ...corner.storage,
    ]),
    normals: Float32List.fromList([
      for (var i = 0; i < 4; i++) ...normal.storage,
    ]),
    indices: const [0, 1, 2, 0, 2, 3],
  );
  final scene = Scene()
    ..toneMapping = ToneMappingMode.linear
    ..environment = EnvironmentMap.empty()
    ..directionalLight = DirectionalLight(direction: -normal)
    ..add(Node(mesh: Mesh(geometry, material)));
  final camera = OrthographicCamera(
    position: normal * 4,
    up: up,
    projection: OrthographicProjection(size: OrthographicSize.height(2)),
  );
  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size * 1.0, _size * 1.0),
    pixelRatio: 1.0,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(_size, _size);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  picture.dispose();
  scene.dispose();
  return bytes;
}

List<int> _pixel(ByteData pixels, int x) => [
  for (var channel = 0; channel < 4; channel++)
    pixels.getUint8(((_size ~/ 2) * _size + x) * 4 + channel),
];

void _expectStripes(ByteData pixels) {
  // With one repeat per world unit, -0.25 wraps onto the green half and
  // +0.25 lies in the red half. Both points are well inside the quad.
  final left = _pixel(pixels, 24);
  final right = _pixel(pixels, 40);
  expect(left[1] - left[0], greaterThan(64), reason: 'green stripe $left');
  expect(right[0] - right[1], greaterThan(64), reason: 'red stripe $right');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.preload();
  });

  test('the default uses mesh UVs and the scale rejects invalid values', () {
    final material = PhysicallyBasedMaterial();
    expect(material.baseColorTriplanarScale, 0.0);
    for (final value in [-1.0, double.nan, double.infinity]) {
      expect(
        () => material.baseColorTriplanarScale = value,
        throwsArgumentError,
      );
    }
    expect(material.baseColorTriplanarScale, 0.0);
  });

  test('triplanar stripes render on all three axes without mesh UVs', () async {
    final texture = _stripedTexture();
    final material = PhysicallyBasedMaterial(baseColorTexture: texture)
      ..metallicFactor = 0.0;
    final uvOnly = await _renderQuad(
      material,
      right: Vector3(1, 0, 0),
      up: Vector3(0, 1, 0),
    );
    expect(_pixel(uvOnly, 24), equals(_pixel(uvOnly, 40)));

    material.baseColorTriplanarScale = 1.0;
    for (final (right, up) in [
      (Vector3(1, 0, 0), Vector3(0, 1, 0)),
      (Vector3(1, 0, 0), Vector3(0, 0, -1)),
      (Vector3(0, 0, -1), Vector3(0, 1, 0)),
    ]) {
      _expectStripes(await _renderQuad(material, right: right, up: up));
    }
  }, skip: noGpu);

  test('the physical extension shaders use the same projection', () async {
    final definition = FmatMaterial.define(
      PhysicallyBasedMaterial.source,
      features: const {PhysicallyBasedFeature.clearcoat},
    );
    final material =
        PhysicallyBasedMaterial(
            baseColorTexture: _stripedTexture(),
            definition: definition,
          )
          ..clearcoat = 0.15
          ..clearcoatRoughness = 0.8
          ..metallicFactor = 0.0
          ..baseColorTriplanarScale = 1.0;
    _expectStripes(
      await _renderQuad(
        material,
        right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0),
      ),
    );
  }, skip: noGpu);

  test('coverage uses the projected base-color alpha', () async {
    final material =
        PhysicallyBasedMaterial(baseColorTexture: _stripedTexture(cutout: true))
          ..metallicFactor = 0.0
          ..baseColorTriplanarScale = 1.0
          ..alphaMode = AlphaMode.mask;
    final pixels = await _renderQuad(
      material,
      right: Vector3(1, 0, 0),
      up: Vector3(0, 1, 0),
    );
    expect(_pixel(pixels, 24)[3], 255);
    expect(_pixel(pixels, 40)[3], 0);
  }, skip: noGpu);
}
