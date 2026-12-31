// The describeChanges query: what the last undoable steps changed, as one
// net difference an agent can check an edit against.
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:scene/scene.dart' hide NodeChange;
import 'package:test/test.dart';

LocalId _node(EditorSession s, String name, {LocalId? parent}) => s
    .run('createNode', {
      'name': name,
      if (parent != null) 'parentId': parent.toToken(),
    })
    .records
    .first
    .targetId;

Map<String, Object?> _changes(EditorSession s, [int steps = 1]) =>
    s.ask('describeChanges', {'steps': steps}).body;

List<Map<Object?, Object?>> _list(
  Map<String, Object?> body,
  String pool,
  String what,
) => ((body[pool]! as Map)[what]! as List).cast<Map<Object?, Object?>>();

void main() {
  test('a new node is listed as added, with its path', () {
    final session = EditorSession.empty();
    final root = _node(session, 'Root');
    final child = _node(session, 'Child', parent: root);

    final body = _changes(session);
    expect(body['summary'], contains('1 node added'));
    final added = _list(body, 'nodes', 'added').single;
    expect(added['id'], child.toToken());
    expect(added['name'], 'Child');
    expect(added['path'], 'Root/Child');
    // The parent gained a child, which is a change to the parent.
    final changed = _list(body, 'nodes', 'changed').single;
    expect(changed['id'], root.toToken());
    expect(((changed['changed'] as Map)['children'] as Map)['added'], [
      child.toToken(),
    ]);
    expect((body['steps']! as List).single, containsPair('records', 2));
  });

  test('a moved node reports its transform before and after', () {
    final session = EditorSession.empty();
    final id = _node(session, 'Cube');
    session.run('setNodeTransform', {
      'nodeId': id.toToken(),
      'translation': {'x': 1.5, 'y': 0, 'z': -2},
    });

    final body = _changes(session);
    expect(body['summary'], '1 node changed');
    expect(_list(body, 'nodes', 'added'), isEmpty);
    final transform =
        (_list(body, 'nodes', 'changed').single['changed'] as Map)['transform']
            as Map;
    expect((transform['before'] as Map)['translation'], [0, 0, 0]);
    expect((transform['after'] as Map)['translation'], [1.5, 0, -2]);
  });

  test('several steps fold into one net change', () {
    final session = EditorSession.empty();
    final id = _node(session, 'Cube');
    for (final x in [1.0, 2.0, 3.0]) {
      session.run('setNodeTransform', {
        'nodeId': id.toToken(),
        'translation': {'x': x, 'y': 0, 'z': 0},
      });
    }

    final body = _changes(session, 3);
    expect(body['steps'], hasLength(3));
    final transform =
        (_list(body, 'nodes', 'changed').single['changed'] as Map)['transform']
            as Map;
    expect((transform['before'] as Map)['translation'], [0, 0, 0]);
    expect((transform['after'] as Map)['translation'], [3, 0, 0]);
  });

  test('a change put back inside the span is left out', () {
    final session = EditorSession.empty();
    final id = _node(session, 'Cube');
    session.run('setNodeTransform', {
      'nodeId': id.toToken(),
      'translation': {'x': 4, 'y': 0, 'z': 0},
    });
    session.run('setNodeTransform', {
      'nodeId': id.toToken(),
      'translation': {'x': 0, 'y': 0, 'z': 0},
    });

    final body = _changes(session, 2);
    expect(body['summary'], 'Nothing changed');
    expect(_list(body, 'nodes', 'changed'), isEmpty);
  });

  test('a node made in the span is listed once, not field by field', () {
    final session = EditorSession.empty();
    final id = _node(session, 'Cube');
    session.run('setNodeTransform', {
      'nodeId': id.toToken(),
      'translation': {'x': 4, 'y': 0, 'z': 0},
    });

    final body = _changes(session, 2);
    expect(_list(body, 'nodes', 'added').single['id'], id.toToken());
    expect(_list(body, 'nodes', 'changed'), isEmpty);
  });

  test('components are compared by type and by property', () {
    final session = EditorSession.empty();
    final id = _node(session, 'Lamp');
    session.run('addComponent', {
      'nodeId': id.toToken(),
      'componentType': 'pointLight',
      'properties': {'intensity': 2.0},
    });
    final added = _changes(session);
    final components =
        (_list(added, 'nodes', 'changed').single['changed']
                as Map)['components']
            as Map;
    expect(components['added'], ['pointLight']);
    expect(components['removed'], isEmpty);

    session.run('setComponentProperties', {
      'nodeId': id.toToken(),
      'componentType': 'pointLight',
      'properties': {'intensity': 5.0},
    });
    final edited = _changes(session);
    final changed =
        ((_list(edited, 'nodes', 'changed').single['changed']
                    as Map)['components']
                as Map)['changed']
            as Map;
    expect((changed['pointLight'] as Map)['intensity'], {
      'before': 2.0,
      'after': 5.0,
    });
  });

  test('resources are listed by kind and name', () {
    final session = EditorSession.empty();
    session.run('createAnimationClip', {'name': 'Walk'});
    final body = _changes(session);
    expect(body['summary'], '1 resource added');
    final added = _list(body, 'resources', 'added').single;
    expect(added['kind'], 'animationClip');
    expect(added['name'], 'Walk');

    session.run('setAnimationClipMetadata', {
      'clipId': added['id'],
      'name': 'Run',
    });
    final renamed = _changes(session);
    expect(_list(renamed, 'resources', 'changed').single['name'], 'Run');
  });

  test('a removed node keeps its name', () {
    final session = EditorSession.empty();
    final id = _node(session, 'Gone');
    session.run('deleteNodes', {
      'nodeIds': [id.toToken()],
    });
    final body = _changes(session);
    expect(_list(body, 'nodes', 'removed').single['name'], 'Gone');
    expect(body['rootsChanged'], isTrue);
  });

  test('asking for more steps than there are says how many there were', () {
    final session = EditorSession.empty();
    _node(session, 'Only');
    final body = _changes(session, 5);
    expect(body['steps'], hasLength(1));
    expect(body['stepsAvailable'], 1);
  });

  test('an undone step is not part of the span', () {
    final session = EditorSession.empty();
    _node(session, 'Kept');
    _node(session, 'Undone');
    session.history.undo();
    final body = _changes(session);
    expect(_list(body, 'nodes', 'added').single['name'], 'Kept');
  });

  test('steps below one is refused', () {
    final session = EditorSession.empty();
    expect(
      () => session.ask('describeChanges', {'steps': 0}),
      throwsA(isA<QueryException>()),
    );
  });
}
