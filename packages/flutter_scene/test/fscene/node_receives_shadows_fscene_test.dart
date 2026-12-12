// Covers Node.receivesShadows through documents: the spec realizes onto the
// live node, a live node serializes back, the default is omitted from the
// text, and both the .fscene text and the .fsceneb container round-trip it.

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/realize.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';

SceneDocument _document({required bool receivesShadows}) {
  final document = SceneDocument();
  final node = NodeSpec(id: document.newId(), receivesShadows: receivesShadows);
  document.addNode(node);
  document.roots.add(node.id);
  return document;
}

bool _rootReceives(SceneDocument document) =>
    document.nodes[document.roots.single]!.receivesShadows;

void main() {
  test('the spec defaults to receiving', () {
    expect(NodeSpec(id: SceneDocument().newId()).receivesShadows, isTrue);
  });

  test('the spec realizes onto the node', () {
    for (final receives in [true, false]) {
      final root = realizeScene(_document(receivesShadows: receives));
      expect(root.children.single.receivesShadows, receives);
    }
  });

  test('a live node serializes it back', () {
    final root = Node()..add(Node()..receivesShadows = false);
    final document = serializeScene(root);
    expect([
      for (final node in document.nodes.values) node.receivesShadows,
    ], contains(false));
  });

  test('the text omits the default and round-trips an opt-out', () {
    expect(
      writeFscene(_document(receivesShadows: true)),
      isNot(contains('receivesShadows')),
    );
    final text = writeFscene(_document(receivesShadows: false));
    expect(text, contains('receivesShadows'));
    expect(_rootReceives(readFscene(text)), isFalse);
  });

  test('the binary container round-trips it', () {
    for (final receives in [true, false]) {
      final bytes = writeFsceneb(_document(receivesShadows: receives));
      expect(_rootReceives(readFsceneb(bytes)), receives);
    }
  });

  test('a prefab override sets it on the target', () {
    final document = _document(receivesShadows: true);
    applyPrefabOverride(
      document,
      PropertyOverride(
        target: document.roots.single,
        path: 'receivesShadows',
        value: const BoolValue(false),
      ),
    );
    expect(_rootReceives(document), isFalse);
  });
}
