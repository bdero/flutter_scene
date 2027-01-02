// Covers BrowserNodePointer, from pointer events on a canvas to the nodes they
// touch, and how it shares the canvas with the camera's input.
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene3d/browser.dart';
import 'package:vector_math/vector_math.dart' show Matrix4, Vector3;
import 'package:web/web.dart' as web;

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late web.HTMLCanvasElement canvas;
  late Scene scene;
  late BrowserSceneView view;
  late BrowserCameraInput camera;
  late BrowserNodePointer pointer;
  late OrbitCameraController orbit;
  late Node node;
  late List<String> log;

  setUp(() {
    canvas = web.HTMLCanvasElement()
      ..style.position = 'fixed'
      ..style.left = '0'
      ..style.top = '0'
      ..style.width = '200px'
      ..style.height = '200px';
    web.document.body!.append(canvas);
    log = [];
    scene = Scene();
    node = Node(mesh: Mesh(_quad(), UnlitMaterial()));
    orbit = OrbitCameraController(distance: 4, polar: 0);
    scene
      ..add(node)
      ..add(
        Node(localTransform: Matrix4.translation(Vector3(0, 0, 4)))
          ..addComponent(CameraComponent())
          ..addComponent(orbit),
      );
    view = BrowserSceneView(canvas: canvas, scene: scene);
    camera = BrowserCameraInput(view);
    pointer = BrowserNodePointer(view);
  });

  tearDown(() {
    pointer.dispose();
    camera.dispose();
    view.dispose();
    scene.dispose();
    canvas.remove();
  });

  void send(
    String type,
    num x,
    num y, {
    int buttons = 0,
    int id = 1,
    String kind = 'mouse',
  }) => canvas.dispatchEvent(
    web.PointerEvent(
      type,
      web.PointerEventInit(
        bubbles: true,
        pointerId: id,
        pointerType: kind,
        clientX: x.toInt(),
        clientY: y.toInt(),
        buttons: buttons,
      ),
    ),
  );

  test('a click taps the node, and a drag does not', () {
    node.pointerCallbacks = ScenePointerCallbacks(
      onPointerDown: (_) => log.add('down'),
      onPointerMove: (event) => log.add('move ${event.hit != null}'),
      onPointerUp: (_) => log.add('up'),
      onTap: (_) => log.add('tap'),
    );
    send('pointerdown', 100, 100, buttons: 1);
    send('pointerup', 101, 100);
    expect(log, ['down', 'up', 'tap']);
    log.clear();
    send('pointerdown', 100, 100, buttons: 1);
    send('pointermove', 195, 100, buttons: 1);
    send('pointerup', 195, 100);
    expect(log, ['down', 'move false', 'up']);
    log.clear();
    // Beside the node.
    send('pointerdown', 195, 100, buttons: 1);
    send('pointerup', 195, 100);
    expect(log, isEmpty);
  });

  test('a mouse hovers and shows the cursor, and a finger does not', () {
    node.pointerCallbacks = ScenePointerCallbacks(
      onHover: (hovering) => log.add('$hovering'),
      cursor: 'pointer',
    );
    send('pointermove', 100, 100, kind: 'touch');
    expect(log, isEmpty);
    send('pointermove', 100, 100);
    expect(log, ['true']);
    expect(canvas.style.cursor, 'pointer');
    send('pointerleave', 100, 300);
    expect(log, ['true', 'false']);
    expect(canvas.style.cursor, '');
  });

  test('disposing stops it and gives the cursor back', () {
    node.pointerCallbacks = ScenePointerCallbacks(
      onHover: (hovering) => log.add('$hovering'),
      onPointerCancel: () => log.add('cancel'),
      cursor: 'grab',
    );
    send('pointermove', 100, 100);
    send('pointerdown', 100, 100, buttons: 1);
    pointer.dispose();
    expect(log, ['true', 'cancel']);
    expect(canvas.style.cursor, '');
    send('pointerdown', 100, 100, buttons: 1);
    expect(log, ['true', 'cancel']);
  });

  test('only a claimed touch keeps the page from scrolling', () {
    bool scrolls(String type) =>
        canvas.dispatchEvent(web.Event(type, web.EventInit(cancelable: true)));

    node.pointerCallbacks = ScenePointerCallbacks(
      onPointerDown: (_) {},
      onTap: (_) {},
    );
    send('pointerdown', 100, 100, buttons: 1, kind: 'touch');
    expect(scrolls('touchstart'), isTrue);
    send('pointerup', 100, 100, kind: 'touch');

    node.pointerCallbacks = ScenePointerCallbacks(
      onPointerDown: (event) => event.claim(),
    );
    send('pointerdown', 100, 100, buttons: 1, kind: 'touch');
    expect(scrolls('touchstart'), isFalse);
    expect(scrolls('touchmove'), isFalse);
    send('pointerup', 100, 100, kind: 'touch');
    expect(scrolls('touchstart'), isTrue);
  });

  test('a claimed press never reaches listeners after it', () {
    canvas.addEventListener(
      'pointerdown',
      ((web.Event _) {
        log.add('camera');
      }).toJS,
    );
    node.pointerCallbacks = ScenePointerCallbacks(onPointerDown: (_) {});
    send('pointerdown', 100, 100, buttons: 1);
    send('pointerup', 100, 100);
    expect(log, ['camera']);
    node.pointerCallbacks = ScenePointerCallbacks(
      onPointerDown: (event) => event.claim(),
    );
    send('pointerdown', 100, 100, buttons: 1);
    send('pointerup', 100, 100);
    expect(log, ['camera']);
  });
}
