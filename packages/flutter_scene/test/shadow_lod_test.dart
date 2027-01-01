// LodComponent.shadowFollowsLod draws a shadow from the level of detail the
// camera sees, in every kind of shadow map.
//
// ignore_for_file: implementation_imports
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

/// The vertices the shadow pass draws for [caster], 40 units from the camera.
int _shadowVertices(Node light, Node caster, {bool staticNeighbor = false}) {
  // Never paced, so the render encodes its frame.
  final scene = Scene()..maxGpuFramesInFlight = 0;
  try {
    scene
      ..add(light)
      ..add(caster);
    if (staticNeighbor) {
      scene.add(
        Node(
          mesh: Mesh(CuboidGeometry(Vector3.all(1)), PhysicallyBasedMaterial()),
          localTransform: Matrix4.translationValues(2, 0, 0),
        )..shadowStatic = true,
      );
    }
    final recorder = ui.PictureRecorder();
    scene.render(
      PerspectiveCamera(position: Vector3(0, 0, 40)),
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, 64, 64),
      pixelRatio: 1.0,
    );
    recorder.endRecording().dispose();
    return scene.renderStats.latest!.views
        .expand((view) => view.passes)
        .where((pass) => pass.name == 'ShadowPass')
        .fold(0, (sum, pass) => sum + pass.counters.vertices);
  } finally {
    scene.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  late Geometry high;
  late Geometry low;
  late Material material;
  setUp(() async {
    if (noGpu != null) return;
    await Scene.initializeStaticResources();
    high = SphereGeometry(segments: 64, rings: 32);
    low = SphereGeometry(segments: 8, rings: 4);
    material = PhysicallyBasedMaterial();
  });

  Node plain(Geometry geometry) => Node(mesh: Mesh(geometry, material));
  Node leveled({
    required bool follow,
    double floor = 0,
    Material? lowMaterial,
  }) => Node()
    ..addComponent(
      LodComponent([
        LodLevel(geometry: high, material: material, screenSize: 0.5),
        LodLevel(
          geometry: low,
          material: lowMaterial ?? material,
          screenSize: floor,
        ),
      ], shadowFollowsLod: follow),
    );

  Node sun() => Node(localTransform: Matrix4.rotationX(-0.8))
    ..addComponent(
      DirectionalLightComponent(DirectionalLight(castsShadow: true)),
    );
  Node spot() => Node()
    ..position = Vector3(0, 0, 5)
    ..addComponent(
      SpotLightComponent(
        SpotLight(range: 20, direction: Vector3(0, 0, -1), castsShadow: true),
      ),
    );
  Node point() => Node()
    ..position = Vector3(0, 0, 3)
    ..addComponent(
      PointLightComponent(PointLight(range: 20, castsShadow: true)),
    );

  for (final (name, light) in [
    ('sun', sun),
    ('spot', spot),
    ('point', point),
  ]) {
    for (final cached in [false, true]) {
      test(
        'a $name shadow${cached ? ' over a static cache' : ''} follows the level',
        () {
          int count(Node caster) =>
              _shadowVertices(light(), caster, staticNeighbor: cached);
          final full = count(plain(high));
          final simple = count(plain(low));
          expect(simple, lessThan(full));
          expect(count(leveled(follow: false)), full);
          expect(count(leveled(follow: true)), simple);
        },
        skip: noGpu,
      );
    }
  }

  test('a caster below the cull floor casts from its last level', () {
    expect(
      _shadowVertices(sun(), leveled(follow: true, floor: 0.4)),
      _shadowVertices(sun(), plain(low)),
    );
  }, skip: noGpu);

  test('a static caster keeps the highest detail', () {
    expect(
      _shadowVertices(sun(), leveled(follow: true)..shadowStatic = true),
      _shadowVertices(sun(), plain(high)..shadowStatic = true),
    );
  }, skip: noGpu);

  test('a level whose material casts no shadow leaves the highest detail', () {
    final glass = PhysicallyBasedMaterial()..alphaMode = AlphaMode.blend;
    expect(
      _shadowVertices(sun(), leveled(follow: true, lowMaterial: glass)),
      _shadowVertices(sun(), plain(high)),
    );
  }, skip: noGpu);
}
