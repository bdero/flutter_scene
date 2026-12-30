// Blended draws keep the pass state and the material bindings an earlier draw
// already set, and still change them for a draw that needs others.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const _size = ui.Size(64, 64);

final _camera = PerspectiveCamera(
  position: Vector3.zero(),
  target: Vector3(0, 0, -1),
  up: Vector3(0, 1, 0),
);

class _CountingMaterial extends UnlitMaterial {
  int binds = 0;
  int environmentReads = 0;

  // Read only where a shader variant is chosen from the lighting.
  @override
  EnvironmentMap drawEnvironment(Lighting lighting) {
    environmentReads++;
    return super.drawEnvironment(lighting);
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    binds++;
    super.bind(pass, transientsBuffer, lighting);
  }
}

class _ThroughMaterial extends UnlitMaterial {
  @override
  gpu.CompareFunction get depthCompare => gpu.CompareFunction.always;
}

// Sets the depth test on the pass itself instead of through [depthCompare].
class _PassStateMaterial extends UnlitMaterial {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
  }
}

UnlitMaterial _blended(Vector4 color) => UnlitMaterial()
  ..baseColorFactor = color
  ..alphaMode = AlphaMode.blend
  ..doubleSided = false;

// A quad facing the camera, [distance] away and centred on [x].
Node _quad(
  Material material, {
  required double distance,
  double x = 0,
  double scale = 1,
  bool mirrored = false,
}) => Node(
  mesh: Mesh(
    MeshGeometry.fromArrays(
      positions: _positions,
      indices: const [0, 1, 2, 0, 2, 3],
    ),
    material,
  ),
  localTransform:
      Matrix4.translationValues(x, 0, -distance) *
              Matrix4.diagonal3Values(mirrored ? -scale : scale, scale, 1)
          as Matrix4,
);

final _positions = Float32List.fromList([
  -1, -1, 0, 1, -1, 0, 1, 1, 0, -1, 1, 0, //
]);

Future<List<int> Function(int x, int y)> _render(List<Node> nodes) async {
  await Scene.initializeStaticResources();
  final scene = Scene();
  nodes.forEach(scene.add);
  final recorder = ui.PictureRecorder();
  scene.render(
    _camera,
    ui.Canvas(recorder),
    viewport: ui.Offset.zero & _size,
    pixelRatio: 1.0,
  );
  final image = await recorder.endRecording().toImage(
    _size.width.toInt(),
    _size.height.toInt(),
  );
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  scene.dispose();
  return (x, y) {
    final offset = (y * _size.width.toInt() + x) * 4;
    return [for (var c = 0; c < 3; c++) bytes.getUint8(offset + c)];
  };
}

final _red = Vector4(1, 0, 0, 1);
final _green = Vector4(0, 1, 0, 1);
final _blue = Vector4(0, 0, 1, 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  test('draws at different scales bind a shared unlit material once', () async {
    final material = _CountingMaterial()
      ..alphaMode = AlphaMode.blend
      ..doubleSided = false;
    await _render([
      for (var i = 0; i < 4; i++)
        _quad(material, distance: 10.0 + i, scale: 1.0 + i),
    ]);

    expect(material.binds, 1);
  }, skip: noGpu);

  test(
    'an unlit draw picks its shader without looking at the lighting',
    () async {
      final material = _CountingMaterial()..alphaMode = AlphaMode.blend;
      await _render([_quad(material, distance: 10)]);

      expect(material.binds, 1);
      expect(material.environmentReads, 0);
    },
    skip: noGpu,
  );

  test('single-sided draws keep their front face when a mirrored one comes '
      'between them', () async {
    final shared = _blended(_red);
    final pixel = await _render([
      _quad(shared, distance: 12, x: -4),
      _quad(shared, distance: 11, mirrored: true),
      _quad(_blended(_green), distance: 10, x: 3.5),
    ]);

    expect(pixel(6, 32)[0], greaterThan(200), reason: 'left');
    expect(pixel(32, 32)[0], greaterThan(200), reason: 'mirrored, centre');
    expect(pixel(58, 32)[1], greaterThan(200), reason: 'right');
  }, skip: noGpu);

  for (final (how, through) in [
    ('a material asks for', _ThroughMaterial.new),
    ('a material sets on the pass', _PassStateMaterial.new),
  ]) {
    test('a depth test of `always` $how stays out of the next draw', () async {
      final wall = UnlitMaterial()..baseColorFactor = _blue;
      final material = through()
        ..baseColorFactor = _red
        ..alphaMode = AlphaMode.blend
        ..doubleSided = false;
      final pixel = await _render([
        _quad(wall, distance: 5, scale: 20),
        _quad(material, distance: 12, x: -4),
        _quad(_blended(_green), distance: 10, x: 3.5),
      ]);

      expect(pixel(6, 32)[0], greaterThan(200), reason: 'drawn through');
      expect(pixel(58, 32), pixel(32, 32), reason: 'behind the wall');
    }, skip: noGpu);
  }
}
