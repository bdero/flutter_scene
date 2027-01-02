// Covers SceneAnchor, a widget pinned to a point in the scene. Where it lands,
// what hides it, and how it shares taps with the scene under it.

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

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
final Camera _camera = PerspectiveCamera(position: Vector3(0, 0, 4));
const _label = Key('label');

void main() {
  if (!gpuAvailable() && !kIsWeb) {
    test('scene anchor suite requires a GPU context', () {
      markTestSkipped('No Impeller GPU context');
    });
    return;
  }

  final quad = _quad();
  final material = UnlitMaterial();

  Widget host(List<Widget> children, {double side = _side, Camera? camera}) =>
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: side,
            height: side,
            child: SceneView.declarative(
              camera: camera ?? _camera,
              children: children,
            ),
          ),
        ),
      );

  Future<void> show(WidgetTester tester, Widget widget) async {
    if (!kIsWeb) await tester.runAsync(Scene.initializeStaticResources);
    await tester.pumpWidget(widget);
    // The frame that places it, the one that hears, and the occlusion fade.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  Offset at(WidgetTester tester, Vector3 world, {double side = _side}) {
    final point = _camera.worldToScreen(world, Size2D(side, side))!;
    return tester.getTopLeft(find.byType(SceneView)) + Offset(point.x, point.y);
  }

  Widget box({VoidCallback? onTap}) => GestureDetector(
    onTap: onTap,
    child: const SizedBox(
      key: _label,
      width: 20,
      height: 10,
      child: ColoredBox(color: Color(0xFFFFFFFF)),
    ),
  );

  void expectNear(Offset actual, Offset expected) {
    expect(actual.dx, closeTo(expected.dx, 0.01));
    expect(actual.dy, closeTo(expected.dy, 0.01));
  }

  testWidgets('sits on its point and follows its node', (tester) async {
    Widget scene(double x) => host([
      SceneNode(
        position: Vector3(x, 0, 0),
        children: [SceneAnchor(offset: Vector3(0, 0.5, 0), child: box())],
      ),
    ]);
    await show(tester, scene(0));
    expectNear(
      tester.getCenter(find.byKey(_label)),
      at(tester, Vector3(0, 0.5, 0)),
    );
    await tester.pumpWidget(scene(0.5));
    expectNear(
      tester.getCenter(find.byKey(_label)),
      at(tester, Vector3(0.5, 0.5, 0)),
    );
  });

  testWidgets('the alignment picks which point of the child is pinned', (
    tester,
  ) async {
    await show(
      tester,
      host([SceneAnchor(alignment: Alignment.bottomLeft, child: box())]),
    );
    expectNear(
      tester.getBottomLeft(find.byKey(_label)),
      at(tester, Vector3.zero()),
    );
  });

  testWidgets('takes taps ahead of the node under it', (tester) async {
    final log = <String>[];
    await show(
      tester,
      host([
        SceneMesh(
          geometry: quad,
          material: material,
          onTap: (_) => log.add('node'),
          children: [SceneAnchor(child: box(onTap: () => log.add('label')))],
        ),
      ]),
    );
    await tester.tapAt(at(tester, Vector3.zero()));
    expect(log, ['label']);
    await tester.tapAt(at(tester, Vector3(0, 0.4, 0)));
    expect(log, ['label', 'node']);
  });

  testWidgets('the nearer of two anchors is on top', (tester) async {
    final log = <String>[];
    Widget anchor(String name, double z) => SceneAnchor(
      offset: Vector3(0, 0, z),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => log.add(name),
        child: const SizedBox(width: 20, height: 20),
      ),
    );
    await show(tester, host([anchor('near', 1), anchor('far', -1)]));
    await tester.tapAt(at(tester, Vector3.zero()));
    expect(log, ['near']);
  });

  testWidgets('hides behind the camera and when its surface turns away', (
    tester,
  ) async {
    final log = <String>[];
    Widget scene({Vector3? offset, Vector3? normal}) => host([
      SceneAnchor(
        offset: offset,
        normal: normal,
        child: box(onTap: () => log.add('tap')),
      ),
    ]);
    await show(tester, scene(offset: Vector3(0, 0, 8)));
    await tester.tapAt(at(tester, Vector3.zero()));
    await show(tester, scene(normal: Vector3(0, 0, -1)));
    await tester.tapAt(at(tester, Vector3.zero()));
    expect(log, isEmpty);
    await show(tester, scene(normal: Vector3(0, 0, 1)));
    await tester.tapAt(at(tester, Vector3.zero()));
    expect(log, ['tap']);
  });

  testWidgets('fades with distance', (tester) async {
    Widget scene(double end) =>
        host([SceneAnchor(fadeStart: 2, fadeEnd: end, child: box())]);
    final log = <double>[];
    await show(tester, scene(3));
    // Gone at four units away, so a tap falls through to nothing.
    expect(
      tester
          .hitTestOnBinding(at(tester, Vector3.zero()))
          .path
          .any(
            (entry) =>
                entry.target ==
                tester.renderObject(
                  find.descendant(
                    of: find.byKey(_label),
                    matching: find.byType(ColoredBox),
                  ),
                ),
          ),
      isFalse,
    );
    expect(log, isEmpty);
    await show(tester, scene(6));
    await tester.tap(find.byKey(_label));
  });

  testWidgets('occlude hides it behind other geometry', (tester) async {
    double opacity() => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(_label),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;
    Widget scene({required bool blocked}) => host([
      SceneMesh(
        geometry: quad,
        material: material,
        position: Vector3(blocked ? 0 : 3, 0, 1),
      ),
      // On the face of a mesh of its own, which does not hide it.
      SceneMesh(
        geometry: quad,
        material: material,
        children: [SceneAnchor(occlude: true, child: box())],
      ),
    ]);
    await show(tester, scene(blocked: true));
    expect(opacity(), 0);
    await show(tester, scene(blocked: false));
    expect(opacity(), 1);
  });

  testWidgets('its child is laid out within the view, and again on resize', (
    tester,
  ) async {
    final text = SceneAnchor(
      child: Text('word ' * 40, key: _label, softWrap: true),
    );
    await show(tester, host([text]));
    double width() =>
        tester.renderObject<RenderParagraph>(find.byType(RichText)).size.width;
    expect(width(), lessThanOrEqualTo(_side));
    await show(tester, host([text], side: 120));
    expect(width(), lessThanOrEqualTo(120));
  });

  testWidgets('leaves the tree with its widget', (tester) async {
    await show(tester, host([SceneAnchor(child: box())]));
    expect(find.byKey(_label), findsOneWidget);
    await show(tester, host([]));
    expect(find.byKey(_label), findsNothing);
  });
}
