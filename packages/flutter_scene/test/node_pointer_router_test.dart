// Covers which nodes hear a pointer: bubbling and stopping, capture from a
// press to its release, taps, and hover enter and exit. No GPU.

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/input/node_pointer_router.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

final Ray _ray = Ray.originDirection(Vector3(0, 0, 5), Vector3(0, 0, -1));

ScenePointerEvent _over(Node? node, {int buttons = 0}) => ScenePointerEvent(
  position: Vector2.zero(),
  ray: _ray,
  hit: node == null
      ? null
      : SceneRaycastHit(
          node: node,
          distance: 1,
          worldPoint: Vector3.zero(),
          worldNormal: Vector3(0, 0, 1),
          uv: null,
          barycentrics: Vector3(1, 0, 0),
          triangleIndex: 0,
          primitiveIndex: 0,
        ),
  buttons: buttons,
);

void main() {
  late RenderScene renderScene;
  late Node root;
  // root holds a parent with two leaves, and a stranger beside it.
  late Node parent;
  late Node left;
  late Node right;
  late Node stranger;
  late List<String> log;
  late NodePointerRouter router;

  ScenePointerCallbacks logged(
    String name, {
    bool stop = false,
    bool claim = false,
    Object? cursor,
  }) {
    ScenePointerCallback callback(String what) => (event) {
      log.add('$name $what');
      if (stop) event.stopPropagation();
      if (claim) event.claim();
    };
    return ScenePointerCallbacks(
      onTap: callback('tap'),
      onHover: (hovering) => log.add('$name ${hovering ? 'enter' : 'exit'}'),
      onPointerDown: callback('down'),
      onPointerMove: callback('move'),
      onPointerUp: callback('up'),
      onPointerCancel: () => log.add('$name cancel'),
      cursor: cursor,
    );
  }

  setUp(() {
    renderScene = RenderScene();
    parent = Node(name: 'parent');
    left = Node(name: 'left');
    right = Node(name: 'right');
    stranger = Node(name: 'stranger');
    parent
      ..add(left)
      ..add(right);
    root = Node(name: 'root')
      ..add(parent)
      ..add(stranger)
      ..debugMountInto(renderScene);
    log = [];
    router = NodePointerRouter();
  });

  tearDown(() => root.debugUnmount());

  group('bubbling', () {
    test('an event goes to the node hit and then up the tree', () {
      left.pointerCallbacks = logged('left');
      root.pointerCallbacks = logged('root');
      expect(router.press(_over(left, buttons: 1)), isTrue);
      expect(log, ['left down', 'root down']);
    });

    test('stopPropagation keeps it from the nodes above', () {
      left.pointerCallbacks = logged('left', stop: true);
      parent.pointerCallbacks = logged('parent');
      router.press(_over(left, buttons: 1));
      router.release(_over(left), hovers: false)!();
      expect(log, ['left down', 'left up', 'left tap']);
    });

    test('a surface with no callbacks above it takes nothing', () {
      left.pointerCallbacks = logged('left');
      expect(router.press(_over(stranger, buttons: 1)), isFalse);
      expect(router.press(_over(null, buttons: 1)), isFalse);
      expect(router.isPressed, isFalse);
      expect(log, isEmpty);
    });
  });

  group('capture', () {
    test('moves and the release reach the pressed node wherever they are', () {
      left.pointerCallbacks = logged('left');
      stranger.pointerCallbacks = logged('stranger');
      router.press(_over(left, buttons: 1));
      router.move(_over(stranger, buttons: 1));
      router.move(_over(null, buttons: 1));
      final tap = router.release(_over(null), hovers: false);
      expect(log, ['left down', 'left move', 'left move', 'left up']);
      expect(tap, isNull);
      expect(router.isPressed, isFalse);
    });

    test('cancel ends a press without a release', () {
      left.pointerCallbacks = logged('left');
      parent.pointerCallbacks = logged('parent');
      router.press(_over(left, buttons: 1));
      router.cancel();
      expect(log.skip(2), ['left cancel', 'parent cancel']);
      expect(router.release(_over(left), hovers: false), isNull);
    });

    test('a node that left the scene hears nothing more', () {
      left.pointerCallbacks = logged('left');
      parent.pointerCallbacks = logged('parent');
      router.press(_over(left, buttons: 1));
      parent.remove(left);
      log.clear();
      router.release(_over(null), hovers: false);
      expect(log, ['parent up']);
    });

    test('a press that hears no moves asks for none', () {
      left.pointerCallbacks = ScenePointerCallbacks(onTap: (_) {});
      router.press(_over(left, buttons: 1));
      expect(router.wantsMoves, isFalse);
      router.cancel();
      left.pointerCallbacks = ScenePointerCallbacks(onPointerMove: (_) {});
      router.press(_over(left, buttons: 1));
      expect(router.wantsMoves, isTrue);
    });
  });

  group('taps', () {
    test('a press and release over one node is a tap', () {
      left.pointerCallbacks = logged('left');
      router.press(_over(left, buttons: 1));
      router.release(_over(left), hovers: false)!();
      expect(log, ['left down', 'left up', 'left tap']);
    });

    test('a tap belongs to the nearest node holding both ends', () {
      left.pointerCallbacks = logged('left');
      parent.pointerCallbacks = ScenePointerCallbacks(
        onTap: (event) => log.add('parent tap on ${event.node!.name}'),
      );
      router.press(_over(left, buttons: 1));
      router.release(_over(right), hovers: false)!();
      expect(log, ['left down', 'left up', 'parent tap on right']);
    });

    test('a secondary press and a claimed press make no tap', () {
      left.pointerCallbacks = logged('left');
      router.press(_over(left, buttons: 2));
      expect(router.release(_over(left), hovers: false), isNull);

      left.pointerCallbacks = logged('left', claim: true);
      router.press(_over(left, buttons: 1));
      expect(router.isClaimed, isTrue);
      expect(router.canTap, isFalse);
      expect(router.release(_over(left), hovers: false), isNull);
    });

    test('the fallback serves a node with no tap of its own', () {
      router = NodePointerRouter(
        fallbackTapOf: (node) =>
            (_) => log.add('fallback ${node.name}'),
      );
      parent.pointerCallbacks = ScenePointerCallbacks(
        onTap: (event) {
          log.add('parent tap');
          event.stopPropagation();
        },
      );
      router.press(_over(left, buttons: 1));
      router.release(_over(left), hovers: false)!();
      expect(log, ['fallback left', 'parent tap']);
    });

    test('activate taps a node with no pointer', () {
      parent.pointerCallbacks = logged('parent');
      expect(router.isTappable(left), isTrue);
      expect(router.isTappable(stranger), isFalse);
      expect(router.activate(left, _over(null)), isTrue);
      expect(log, ['parent tap']);
    });
  });

  group('hover', () {
    ScenePointerCallbacks hovered(String name, {Object? cursor}) =>
        ScenePointerCallbacks(
          onHover: (hovering) =>
              log.add('$name ${hovering ? 'enter' : 'exit'}'),
          cursor: cursor,
        );

    test('a node stays hovered while the pointer is on anything below it', () {
      parent.pointerCallbacks = hovered('parent');
      left.pointerCallbacks = hovered('left');
      right.pointerCallbacks = hovered('right');
      router.hover(_over(left));
      expect(log, ['parent enter', 'left enter']);
      log.clear();
      router.hover(_over(right));
      expect(log, ['left exit', 'right enter']);
      log.clear();
      router.hover(_over(stranger));
      expect(log, ['right exit', 'parent exit']);
      log.clear();
      expect(router.hover(_over(stranger)), isFalse);
      expect(router.exit(), isFalse);
      expect(log, isEmpty);
    });

    test('leaving the view leaves every node', () {
      parent.pointerCallbacks = hovered('parent');
      router.hover(_over(left));
      router.exit();
      expect(log, ['parent enter', 'parent exit']);
    });

    test('a removed node is not told it was left', () {
      left.pointerCallbacks = hovered('left');
      router.hover(_over(left));
      parent.remove(left);
      router.hover(_over(null));
      expect(log, ['left enter']);
    });

    test('the innermost cursor wins and goes with the pointer', () {
      parent.pointerCallbacks = hovered('parent', cursor: 'grab');
      left.pointerCallbacks = hovered('left', cursor: 'pointer');
      router.hover(_over(left));
      expect(router.cursor, 'pointer');
      router.hover(_over(right));
      expect(router.cursor, 'grab');
      router.exit();
      expect(router.cursor, isNull);
    });

    test('holds through a press and settles on the release', () {
      left.pointerCallbacks = hovered('left');
      right.pointerCallbacks = ScenePointerCallbacks(
        onHover: (hovering) => log.add('right $hovering'),
      );
      parent.pointerCallbacks = ScenePointerCallbacks(onPointerDown: (_) {});
      router.hover(_over(left));
      router.press(_over(left, buttons: 1));
      router.move(_over(right, buttons: 1));
      expect(log, ['left enter']);
      router.release(_over(right), hovers: true);
      expect(log, ['left enter', 'left exit', 'right true']);
    });
  });

  group('counts', () {
    test('follow callbacks and the nodes that hold them', () {
      expect(renderScene.pointerNodeCount, 0);
      left.pointerCallbacks = ScenePointerCallbacks(onTap: (_) {});
      expect(renderScene.pointerNodeCount, 1);
      expect(renderScene.hoverNodeCount, 0);
      left.pointerCallbacks = ScenePointerCallbacks(onHover: (_) {});
      expect(renderScene.pointerNodeCount, 1);
      expect(renderScene.hoverNodeCount, 1);
      parent.remove(left);
      expect(renderScene.pointerNodeCount, 0);
      expect(renderScene.hoverNodeCount, 0);
      parent.add(left);
      expect(renderScene.hoverNodeCount, 1);
      left.pointerCallbacks = null;
      expect(renderScene.pointerNodeCount, 0);
      expect(renderScene.hoverNodeCount, 0);
    });

    test('a clone keeps its callbacks', () {
      left.pointerCallbacks = logged('left');
      expect(parent.clone().children.first.pointerCallbacks, isNotNull);
    });
  });
}
