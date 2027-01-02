@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/scene.dart';
import 'package:jaspr_test/jaspr_test.dart';

// Scene components need no view and no GPU when they hang under a bare
// node, so these run on the VM.

class _Root extends StatefulComponent {
  const _Root(this.root, this.build);

  final Node root;
  final List<Component> Function() build;

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  void rebuild() => setState(() {});

  @override
  Component build(BuildContext context) =>
      SceneSubtree(parent: component.root, children: component.build());
}

class _Wrap extends StatelessComponent {
  const _Wrap(this.child);

  final Component child;

  @override
  Component build(BuildContext context) => child;
}

class _Behavior extends SceneComponent {
  int attached = 0;
  int detached = 0;

  @override
  void onAttach() => attached++;

  @override
  void onDetach() => detached++;
}

class _FakeSource extends SceneModelSource {
  _FakeSource(this.cacheKey, this.make);

  @override
  final String cacheKey;
  final Future<Node> Function() make;
  int loads = 0;

  @override
  Future<Uint8List> load() => throw UnimplementedError();

  @override
  Future<Node> createNode() {
    loads++;
    return make();
  }
}

List<String> names(Node node) => [for (final c in node.children) c.name];

void main() {
  late Node root;
  late List<Component> content;

  setUp(() => root = Node(name: 'root'));

  Future<void> pump(ComponentTester tester, List<Component> children) async {
    content = children;
    final found = find.byType(_Root).evaluate();
    if (found.isEmpty) {
      tester.pumpComponent(_Root(root, () => content));
    } else {
      ((found.single as StatefulElement).state as _RootState).rebuild();
    }
    await pumpEventQueue();
  }

  group('SceneNode', () {
    testComponents('mounts a tree, through a component that is not one', (
      tester,
    ) async {
      await pump(tester, [
        const SceneNode(
          name: 'a',
          children: [_Wrap(SceneNode(name: 'a1'))],
        ),
        const SceneNode(name: 'b'),
      ]);
      expect(names(root), ['a', 'b']);
      expect(names(root.children.first), ['a1']);
    });

    testComponents('writes no markup', (tester) async {
      await pump(tester, [
        const SceneNode(
          name: 'a',
          children: [SceneNode(name: 'a1')],
        ),
      ]);
      expect(find.byType(DomComponent), findsNothing);
    });

    testComponents('a prop change moves the same node', (tester) async {
      final controller = SceneNodeController();
      await pump(tester, [
        SceneNode(position: Vector3(1, 0, 0), controller: controller),
      ]);
      final node = controller.node!;
      await pump(tester, [
        SceneNode(position: Vector3(5, 0, 0), controller: controller),
      ]);
      expect(controller.node, same(node));
      expect(node.localTransform.getTranslation(), Vector3(5, 0, 0));
    });

    testComponents('removal detaches the node and its components', (
      tester,
    ) async {
      final behavior = _Behavior();
      final components = <SceneComponent>[behavior];
      await pump(tester, [
        SceneNode(name: 'a', components: components),
        const SceneNode(name: 'b'),
      ]);
      await pump(tester, [const SceneNode(name: 'b')]);
      expect(names(root), ['b']);
      expect([behavior.attached, behavior.detached], [1, 1]);
    });

    testComponents('a kept component instance stays attached', (tester) async {
      final behavior = _Behavior();
      await pump(tester, [
        SceneNode(components: [behavior]),
      ]);
      await pump(tester, [
        SceneNode(components: [behavior]),
      ]);
      expect([behavior.attached, behavior.detached], [1, 0]);
    });

    testComponents('a GlobalKey move reparents the same node', (tester) async {
      final controller = SceneNodeController();
      final moving = SceneNode(
        key: const GlobalObjectKey('m'),
        name: 'm',
        controller: controller,
      );
      await pump(tester, [
        SceneNode(name: 'a', children: [moving]),
        const SceneNode(name: 'b'),
      ]);
      final node = controller.node!;
      await pump(tester, [
        const SceneNode(name: 'a'),
        SceneNode(name: 'b', children: [moving]),
      ]);
      expect(controller.node, same(node));
      expect(names(root.children.first), isEmpty);
      expect(names(root.children.last), ['m']);
    });
  });

  group('SceneNodeHost', () {
    testComponents('mounts an app-owned node and leaves it whole', (
      tester,
    ) async {
      final owned = Node(name: 'owned')..add(Node(name: 'inner'));
      await pump(tester, [
        SceneNode(
          name: 'a',
          children: [SceneNodeHost(node: owned)],
        ),
      ]);
      expect(names(root.children.single), ['owned']);
      await pump(tester, [const SceneNode(name: 'a')]);
      expect(names(root.children.single), isEmpty);
      expect(names(owned), ['inner']);
    });
  });

  group('SceneModel', () {
    testComponents('shows the placeholder, then the model', (tester) async {
      final ready = Completer<Node>();
      final source = _FakeSource('one', () => ready.future);
      Node? loaded;
      await pump(tester, [
        SceneModel.from(
          source,
          name: 'model',
          placeholder: (_) => [const SceneNode(name: 'placeholder')],
          onLoaded: (node) => loaded = node,
        ),
      ]);
      final wrapper = root.children.single;
      expect(names(wrapper), ['placeholder']);

      ready.complete(Node(name: 'content'));
      await pumpEventQueue();
      expect(names(wrapper), ['content']);
      expect(loaded, same(wrapper.children.single));
    });

    testComponents('shows the error subtree when a load fails', (tester) async {
      final source = _FakeSource('bad', () async => throw StateError('no'));
      await pump(tester, [
        SceneModel.from(
          source,
          error: (_, error) => [SceneNode(name: 'failed: $error')],
        ),
      ]);
      await pumpEventQueue();
      expect(names(root.children.single), ['failed: Bad state: no']);
    });

    testComponents('equal sources load once and mount a copy each', (
      tester,
    ) async {
      final source = _FakeSource('shared', () async => Node(name: 'content'));
      await pump(tester, [
        SceneModel.from(source, name: 'first'),
        SceneModel.from(source, name: 'second'),
      ]);
      await pumpEventQueue();
      expect(source.loads, 1);
      final [first, second] = root.children;
      expect(names(first), ['content']);
      expect(names(second), ['content']);
      expect(first.children.single, isNot(same(second.children.single)));
    });

    testComponents('a new source replaces the model', (tester) async {
      final one = _FakeSource('one', () async => Node(name: 'one'));
      final two = _FakeSource('two', () async => Node(name: 'two'));
      await pump(tester, [SceneModel.from(one)]);
      await pumpEventQueue();
      await pump(tester, [SceneModel.from(two)]);
      await pumpEventQueue();
      expect(names(root.children.single), ['two']);
    });
  });

  testComponents('pointer callbacks reach the node and leave with it', (
    tester,
  ) async {
    final log = <String>[];
    await pump(tester, [
      SceneNode(
        name: 'button',
        onTap: (_) => log.add('tap'),
        onHover: (hovering) => log.add('$hovering'),
        cursor: 'pointer',
      ),
    ]);
    final node = root.children.single;
    final callbacks = node.pointerCallbacks!;
    expect(callbacks.cursor, 'pointer');
    callbacks.onHover!(true);
    callbacks.onTap!(
      ScenePointerEvent(
        position: null,
        ray: Ray.originDirection(Vector3.zero(), Vector3(0, 0, -1)),
        hit: null,
      ),
    );
    expect(log, ['true', 'tap']);

    await pump(tester, const [SceneNode(name: 'button')]);
    expect(root.children.single, same(node));
    expect(node.pointerCallbacks, isNull);
  });
}
