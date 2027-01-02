// Covers pointer callbacks on the declarative scene widgets, from a Flutter
// pointer over a SceneView to the widget that hears it, and how they share
// the pointer with camera controls, gestures around the view and semantics.

import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show SystemMouseCursors;
import 'package:flutter/widgets.dart'
    show
        Center,
        Directionality,
        GestureDetector,
        MouseCursor,
        Offset,
        SizedBox,
        TextDirection,
        Widget;
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

/// A unit quad facing +Z.
MeshGeometry _quad() => MeshGeometry.fromArrays(
  positions: Float32List.fromList([
    -0.5, -0.5, 0, //
    0.5, -0.5, 0, //
    0.5, 0.5, 0, //
    -0.5, 0.5, 0, //
  ]),
  normals: Float32List.fromList([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]),
  texCoords: Float32List.fromList([0, 1, 1, 1, 1, 0, 0, 0]),
  indices: const [0, 1, 2, 0, 2, 3],
);

const double _side = 200;

/// Wraps [view] in a 200 pixel box in the middle of the test window.
Widget _host(Widget view) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(
    child: SizedBox(width: _side, height: _side, child: view),
  ),
);

final Camera _camera = PerspectiveCamera(position: Vector3(0, 0, 4));

void main() {
  if (!gpuAvailable() && !kIsWeb) {
    test('pointer callback suite requires a GPU context', () {
      markTestSkipped('No Impeller GPU context');
    });
    return;
  }

  late List<String> log;
  setUp(() => log = []);

  Future<void> ready(WidgetTester tester) async {
    if (!kIsWeb) await tester.runAsync(Scene.initializeStaticResources);
  }

  /// The window position over [world].
  Offset at(WidgetTester tester, Vector3 world) {
    final point = _camera.worldToScreen(world, const Size2D(_side, _side))!;
    return tester.getTopLeft(find.byType(SceneView)) + Offset(point.x, point.y);
  }

  final quad = _quad();
  final material = UnlitMaterial();
  final leftAt = Vector3(-0.8, 0, 0);
  final rightAt = Vector3(0.8, 0, 0);

  testWidgets('a tap reaches the mesh and bubbles to its parents', (
    tester,
  ) async {
    await ready(tester);
    await tester.pumpWidget(
      _host(
        SceneView.declarative(
          camera: _camera,
          children: [
            SceneNode(
              onTap: (event) => log.add('parent ${event.node!.name}'),
              children: [
                SceneMesh(
                  name: 'left',
                  geometry: quad,
                  material: material,
                  position: leftAt,
                  onTap: (_) => log.add('left'),
                ),
                SceneMesh(
                  name: 'right',
                  geometry: quad,
                  material: material,
                  position: rightAt,
                  onTap: (event) {
                    log.add('right');
                    event.stopPropagation();
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    await tester.tapAt(at(tester, leftAt));
    expect(log, ['left', 'parent left']);
    log.clear();
    await tester.tapAt(at(tester, rightAt));
    expect(log, ['right']);
    log.clear();
    await tester.tapAt(at(tester, Vector3(0, 0.9, 0)));
    expect(log, isEmpty);
  });

  testWidgets('a surface in front blocks the one behind it', (tester) async {
    await ready(tester);
    await tester.pumpWidget(
      _host(
        SceneView.declarative(
          camera: _camera,
          children: [
            SceneMesh(
              geometry: quad,
              material: material,
              onTap: (_) => log.add('behind'),
            ),
            SceneMesh(
              geometry: quad,
              material: material,
              position: Vector3(0, 0, 1),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.tapAt(at(tester, Vector3.zero()));
    expect(log, isEmpty);
  });

  testWidgets('a press holds the pointer until it is released', (tester) async {
    await ready(tester);
    await tester.pumpWidget(
      _host(
        SceneView.declarative(
          camera: _camera,
          children: [
            SceneMesh(
              geometry: quad,
              material: material,
              position: leftAt,
              onPointerDown: (_) => log.add('down'),
              onPointerMove: (event) => log.add('move ${event.node?.name}'),
              onPointerUp: (event) => log.add('up ${event.node?.name}'),
              onTap: (_) => log.add('tap'),
            ),
            SceneMesh(
              name: 'right',
              geometry: quad,
              material: material,
              position: rightAt,
              onPointerMove: (_) => log.add('wrong'),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    final gesture = await tester.startGesture(at(tester, leftAt));
    await gesture.moveTo(at(tester, rightAt));
    await gesture.moveTo(at(tester, Vector3(0, 0.9, 0)));
    await gesture.up();
    await tester.pump();
    expect(log, ['down', 'move right', 'move null', 'up null']);
  });

  testWidgets('a mouse enters and leaves, and shows the cursor', (
    tester,
  ) async {
    await ready(tester);
    await tester.pumpWidget(
      _host(
        SceneView.declarative(
          camera: _camera,
          children: [
            SceneMesh(
              geometry: quad,
              material: material,
              onHover: (hovering) => log.add('$hovering'),
              cursor: SystemMouseCursors.click,
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    MouseCursor? shown() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);

    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      pointer: 1,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: at(tester, Vector3(0, 0.95, 0)));
    await tester.pump();
    expect(log, isEmpty);
    await mouse.moveTo(at(tester, Vector3.zero()));
    await tester.pump();
    expect(log, ['true']);
    expect(shown(), SystemMouseCursors.click);
    // Off the view altogether.
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(log, ['true', 'false']);
    expect(shown(), isNot(SystemMouseCursors.click));
  });

  testWidgets('a finger does not hover', (tester) async {
    await ready(tester);
    await tester.pumpWidget(
      _host(
        SceneView.declarative(
          camera: _camera,
          children: [
            SceneMesh(
              geometry: quad,
              material: material,
              onHover: (hovering) => log.add('$hovering'),
              onTap: (_) => log.add('tap'),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.tapAt(at(tester, Vector3.zero()));
    expect(log, ['tap']);
  });

  group('with camera controls', () {
    late OrbitCameraController orbit;
    late double azimuth;
    setUp(() {
      orbit = OrbitCameraController();
      azimuth = orbit.azimuthGoal;
    });

    Widget view({ScenePointerCallback? onDown}) => _host(
      CameraControls(
        controller: orbit,
        child: SceneView.declarative(
          camera: _camera,
          children: [
            SceneMesh(
              geometry: quad,
              material: material,
              onPointerDown: onDown,
              onTap: (_) => log.add('tap'),
            ),
          ],
        ),
      ),
    );

    testWidgets('a drag from a tappable node turns the camera', (tester) async {
      await ready(tester);
      await tester.pumpWidget(view());
      await tester.pump();
      await tester.dragFrom(at(tester, Vector3.zero()), const Offset(60, 0));
      expect(log, isEmpty);
      expect(orbit.azimuthGoal, isNot(azimuth));
      await tester.tapAt(at(tester, Vector3.zero()));
      expect(log, ['tap']);
    });

    testWidgets('a claimed press leaves the camera still', (tester) async {
      await ready(tester);
      await tester.pumpWidget(view(onDown: (event) => event.claim()));
      await tester.pump();
      await tester.dragFrom(at(tester, Vector3.zero()), const Offset(60, 0));
      expect(orbit.azimuthGoal, azimuth);
      expect(log, isEmpty);
    });
  });

  testWidgets('a node takes a tap before a detector around the view', (
    tester,
  ) async {
    await ready(tester);
    await tester.pumpWidget(
      _host(
        GestureDetector(
          onTap: () => log.add('outside'),
          child: SceneView.declarative(
            camera: _camera,
            children: [
              SceneMesh(
                geometry: quad,
                material: material,
                position: leftAt,
                onTap: (_) => log.add('node'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tapAt(at(tester, leftAt));
    expect(log, ['node']);
    await tester.tapAt(at(tester, rightAt));
    expect(log, ['node', 'outside']);
  });

  group('semantics', () {
    testWidgets('a pointer taps a semantics component', (tester) async {
      await ready(tester);
      final scene = Scene();
      scene.add(
        Node(mesh: Mesh(quad, material))..addComponent(
          SemanticsComponent(label: 'Switch', onTap: () => log.add('switch')),
        ),
      );
      await tester.pumpWidget(_host(SceneView(scene, camera: _camera)));
      await tester.pump();
      await tester.tapAt(at(tester, Vector3.zero()));
      expect(log, ['switch']);

      // The node's own callback stands in for it.
      scene.root.children.single.pointerCallbacks = ScenePointerCallbacks(
        onTap: (_) => log.add('node'),
      );
      log.clear();
      await tester.tapAt(at(tester, Vector3.zero()));
      expect(log, ['node']);
    });

    testWidgets('assistive technology taps a labeled node', (tester) async {
      await ready(tester);
      final semantics = tester.ensureSemantics();
      final label = SemanticsComponent(label: 'Shoe');
      await tester.pumpWidget(
        _host(
          SceneView.declarative(
            camera: _camera,
            children: [
              SceneNode(
                onTap: (event) => log.add('tap ${event.hit}'),
                children: [
                  SceneMesh(
                    geometry: quad,
                    material: material,
                    components: [label],
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final shoe = find.semantics.byLabel('Shoe');
      expect(
        shoe.evaluate().single.getSemanticsData().hasAction(
          SemanticsAction.tap,
        ),
        isTrue,
      );
      tester.semantics.performAction(shoe, SemanticsAction.tap);
      expect(log, ['tap null']);
      semantics.dispose();
    });
  });

  testWidgets('a programmatic pointer drives the same callbacks', (
    tester,
  ) async {
    await ready(tester);
    final scene = Scene();
    scene.add(
      Node(mesh: Mesh(quad, material))
        ..pointerCallbacks = ScenePointerCallbacks(
          onHover: (hovering) => log.add('hover $hovering'),
          onPointerDown: (event) => log.add('down ${event.position}'),
          onTap: (_) => log.add('tap'),
        ),
    );
    final pointer = ScenePointer(scene)
      ..pointAlong(Ray.originDirection(Vector3(0, 0, 5), Vector3(0, 0, -1)));
    expect(pointer.isPressed, isFalse);
    pointer.press();
    expect(pointer.isPressed, isTrue);
    pointer.release();
    pointer.pointAlong(Ray.originDirection(Vector3(0, 0, 5), Vector3(0, 0, 1)));
    expect(log, ['hover true', 'down null', 'tap', 'hover false']);
  });
}
