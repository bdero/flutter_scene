// Covers make-unique semantics for material animation. A material is a shared
// resource, so animating one node's material would drive every node
// referencing it; keying makes the node own its copy first.

import 'package:scene/scene.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:test/test.dart';

void main() {
  ({LocalId material, LocalId a, LocalId b}) sharedScene(
    EditorSession session, {
    int users = 2,
  }) {
    final doc = session.document;
    final material = doc.newId();
    doc.addResource(
      MaterialResource(material, type: 'physicallyBased', name: 'Shared'),
    );
    final ids = <LocalId>[];
    for (var i = 0; i < users; i++) {
      final id = doc.newId();
      doc.addNode(
        NodeSpec(
          id: id,
          name: 'Mesh$i',
          components: [
            ComponentSpec(
              'mesh',
              properties: {'material': ResourceRefValue(material)},
            ),
          ],
        ),
        root: true,
      );
      ids.add(id);
    }
    return (material: material, a: ids.first, b: ids.last);
  }

  LocalId? materialOf(EditorSession session, LocalId nodeId) {
    final node = session.document.nodes[nodeId]!;
    for (final component in node.components) {
      if (component.type != 'mesh') continue;
      final ref = component.properties['material'];
      if (ref is ResourceRefValue) return ref.id;
    }
    return null;
  }

  test('a shared material is copied and repointed for one node only', () {
    final session = EditorSession.empty();
    final scene = sharedScene(session);
    session.run('makeMaterialUnique', {'nodeId': scene.a.toToken()});

    final copy = materialOf(session, scene.a);
    expect(copy, isNotNull);
    expect(copy, isNot(scene.material), reason: 'the node owns a copy now');
    expect(
      materialOf(session, scene.b),
      scene.material,
      reason: 'the other sharer keeps the original',
    );
    final resource = session.document.resources[copy!]! as MaterialResource;
    expect(resource.type, 'physicallyBased');
    expect(resource.name, 'Shared (unique)');
  });

  test('properties carry onto the copy', () {
    final session = EditorSession.empty();
    final scene = sharedScene(session);
    session.run('setMaterialProperties', {
      'materialId': scene.material.toToken(),
      'properties': {'roughness': 0.25},
    });
    session.run('makeMaterialUnique', {'nodeId': scene.a.toToken()});

    final copy = materialOf(session, scene.a)!;
    final resource = session.document.resources[copy]! as MaterialResource;
    expect((resource.properties['roughness']! as DoubleValue).value, 0.25);
  });

  test('editing the copy no longer touches the original', () {
    final session = EditorSession.empty();
    final scene = sharedScene(session);
    session.run('makeMaterialUnique', {'nodeId': scene.a.toToken()});
    final copy = materialOf(session, scene.a)!;
    session.run('setMaterialProperties', {
      'materialId': copy.toToken(),
      'properties': {'metallic': 1.0},
    });

    final original =
        session.document.resources[scene.material]! as MaterialResource;
    expect(original.properties['metallic'], isNull);
  });

  test('an unshared material is left alone', () {
    final session = EditorSession.empty();
    final scene = sharedScene(session, users: 1);
    session.run('makeMaterialUnique', {'nodeId': scene.a.toToken()});
    expect(
      materialOf(session, scene.a),
      scene.material,
      reason: 'nothing to disentangle, so no copy',
    );
  });

  test('making unique is undoable', () {
    final session = EditorSession.empty();
    final scene = sharedScene(session);
    session.run('makeMaterialUnique', {'nodeId': scene.a.toToken()});
    expect(materialOf(session, scene.a), isNot(scene.material));

    session.undo();
    expect(materialOf(session, scene.a), scene.material);
  });

  test('a node with no mesh is refused', () {
    final session = EditorSession.empty();
    final id = session.document.newId();
    session.document.addNode(NodeSpec(id: id, name: 'Empty'), root: true);
    expect(
      () => session.run('makeMaterialUnique', {'nodeId': id.toToken()}),
      throwsA(isA<CommandException>()),
    );
  });
}
