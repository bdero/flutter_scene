// Covers Stage, which frames, lights and grounds its children, and gives the
// scene back what it replaced.

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'support/gpu_available.dart';

const double _width = 300;
const double _height = 200;

void main() {
  // Framing runs in the scene's tick, which needs the shaders a browser test
  // is not served.
  if (!gpuAvailable()) {
    test('stage suite requires a GPU context', () {
      markTestSkipped('No Impeller GPU context');
    });
    return;
  }

  final material = PhysicallyBasedMaterial();
  final small = CuboidGeometry(Vector3(1, 1, 1));
  final large = CuboidGeometry(Vector3(6, 2, 2));

  Widget host(Scene scene, List<Widget> children, {double width = _width}) =>
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: width,
            height: _height,
            child: SceneView(scene, children: children),
          ),
        ),
      );

  // Runs the frame, and the next one, in real time so frames are drawn.
  Future<void> show(WidgetTester tester, Widget widget) async {
    await tester.runAsync(Scene.preload);
    await tester.pumpWidget(widget);
    await tester.pump();
    await tester.pump();
  }

  // Whether all eight corners of [size] about [center] are inside the view.
  bool frames(Scene scene, Vector3 center, Vector3 size, double width) {
    for (var i = 0; i < 8; i++) {
      final corner =
          center +
          Vector3(
            size.x * ((i & 1) - 0.5),
            size.y * (((i >> 1) & 1) - 0.5),
            size.z * (((i >> 2) & 1) - 0.5),
          );
      final at = scene.camera!.worldToScreen(corner, Size2D(width, _height));
      if (at == null ||
          at.x < 0 ||
          at.y < 0 ||
          at.x > width ||
          at.y > _height) {
        return false;
      }
    }
    return true;
  }

  Node? shadowPlane(Scene scene) => [
    for (final node in scene.root.children)
      if (node.mesh?.primitives.first.material is ShadowCatcherMaterial) node,
  ].firstOrNull;

  testWidgets('frames its content, and again when the content changes', (
    tester,
  ) async {
    final scene = Scene();
    Widget stage(Geometry geometry, {double width = _width}) => host(scene, [
      Stage(
        children: [
          SceneMesh(
            geometry: geometry,
            material: material,
            position: Vector3(5, 0, 0),
          ),
        ],
      ),
    ], width: width);
    await show(tester, stage(small));
    expect(frames(scene, Vector3(5, 0, 0), Vector3.all(1), _width), isTrue);
    final close = scene.camera!.position.distanceTo(Vector3(5, 0, 0));

    await show(tester, stage(large));
    // It eases to the new distance.
    await tester.pump(const Duration(seconds: 2));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(frames(scene, Vector3(5, 0, 0), Vector3(6, 2, 2), _width), isTrue);
    expect(
      scene.camera!.position.distanceTo(Vector3(5, 0, 0)),
      greaterThan(close * 2),
    );

    // A narrow view steps back.
    await show(tester, stage(large, width: 80));
    expect(frames(scene, Vector3(5, 0, 0), Vector3(6, 2, 2), 80), isTrue);
  });

  testWidgets('the first frame is framed already', (tester) async {
    final scene = Scene();
    await tester.runAsync(Scene.preload);
    await tester.pumpWidget(
      host(scene, [
        Stage(
          children: [SceneMesh(geometry: small, material: material)],
        ),
      ]),
    );
    expect(frames(scene, Vector3.zero(), Vector3.all(1), _width), isTrue);
    expect(shadowPlane(scene), isNotNull);
  });

  testWidgets('puts a shadow under the subject that no pointer hits', (
    tester,
  ) async {
    final scene = Scene();
    final log = <String>[];
    Widget stage({required bool shadow}) => host(scene, [
      Stage(
        shadow: shadow,
        children: [
          SceneMesh(
            geometry: small,
            material: material,
            onTap: (_) => log.add('tap'),
          ),
        ],
      ),
    ]);
    await show(tester, stage(shadow: true));
    final plane = shadowPlane(scene)!;
    expect(plane.globalTransform.getTranslation().y, closeTo(-0.5, 0.01));
    expect(plane.raycastable, isFalse);
    expect(scene.directionalLight, isNotNull);
    await tester.tap(find.byType(SceneView));
    expect(log, ['tap']);

    await show(tester, stage(shadow: false));
    expect(shadowPlane(scene), isNull);
    expect(scene.directionalLight, isNull);
  });

  testWidgets('leaves a light the app set in place', (tester) async {
    final sun = DirectionalLight();
    final scene = Scene()..directionalLight = sun;
    await show(
      tester,
      host(scene, [
        Stage(
          children: [SceneMesh(geometry: small, material: material)],
        ),
      ]),
    );
    expect(shadowPlane(scene), isNotNull);
    expect(scene.directionalLight, same(sun));
    await show(tester, host(scene, const []));
    expect(scene.directionalLight, same(sun));
    expect(shadowPlane(scene), isNull);
  });

  testWidgets('lights with formers and gives the surroundings back', (
    tester,
  ) async {
    final scene = Scene();
    await tester.runAsync(Scene.preload);
    final before = scene.environment = EnvironmentMap.studio();
    Widget stage(double intensity) => host(scene, [
      Stage(
        backdrop: StageBackdrop.ground,
        lightFormers: [
          LightFormer(position: Vector3(-3, 2, 2), intensity: intensity),
        ],
        children: [SceneMesh(geometry: small, material: material)],
      ),
    ]);
    await show(tester, stage(4));
    final sky = scene.skyEnvironment;
    expect(sky!.lightFormers.single.intensity, 4);
    final ground = scene.skybox!.source as GroundedSkySource;
    expect(ground.center.y, closeTo(-0.5, 0.01));
    expect(ground.environment, same(before));

    // The same formers in new objects do not bake again.
    await show(tester, stage(4));
    expect(scene.skyEnvironment, same(sky));
    await show(tester, stage(8));
    expect(scene.skyEnvironment, isNot(same(sky)));

    await show(tester, host(scene, const []));
    expect(scene.skyEnvironment, isNull);
    expect(scene.skybox, isNull);
    expect(scene.environment, same(before));
  });

  testWidgets('the app drives the camera through the controller', (
    tester,
  ) async {
    final scene = Scene();
    final orbit = OrbitCameraController(azimuth: 0, polar: 0);
    await show(
      tester,
      host(scene, [
        Stage(
          controller: orbit,
          children: [SceneMesh(geometry: small, material: material)],
        ),
      ]),
    );
    expect(scene.camera!.position.x, closeTo(0, 1e-3));
    expect(orbit.maxDistance.isFinite, isTrue);
    orbit.jumpTo(azimuth: 1.5707963);
    await tester.pump();
    expect(scene.camera!.position.x, greaterThan(1));
  });
}
