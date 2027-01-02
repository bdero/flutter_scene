import 'package:scene_core/src/base/foundation.dart';

import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/scene.dart';

import 'dev_error.dart';

/// Small integer ids for nodes and scenes, assigned on first sight and never
/// reused. An id lasts as long as its object, so it survives hot reload and
/// not hot restart.
@internal
final class SceneDevIds {
  final Expando<int> _nodeIds = Expando<int>('sceneDevNode');
  final Expando<int> _sceneIds = Expando<int>('sceneDevScene');
  final Map<int, WeakReference<Node>> _nodes = {};
  int _nextNode = 1;
  int _nextScene = 1;
  int _sweepAt = 1024;

  /// The id of [node].
  int of(Node node) {
    final existing = _nodeIds[node];
    if (existing != null) return existing;
    final id = _nextNode++;
    _nodeIds[node] = id;
    _nodes[id] = WeakReference(node);
    if (_nodes.length >= _sweepAt) {
      _nodes.removeWhere((_, reference) => reference.target == null);
      _sweepAt = _nodes.length * 2 < 1024 ? 1024 : _nodes.length * 2;
    }
    return id;
  }

  /// The node with [id], or null when none was given it or it is gone.
  Node? node(int id) => _nodes[id]?.target;

  /// The id of [scene].
  int ofScene(Scene scene) => _sceneIds[scene] ??= _nextScene++;
}

/// The node [selector] names under [root].
///
/// A selector is `#12` (an id), `/A/B/C` (a name path from [root], where
/// `B[1]` picks the second child named `B`), or `@0/3/1` (an index path).
/// An id resolves only inside [root]'s tree.
@internal
Node resolveNodeSelector(String selector, Node root, SceneDevIds ids) {
  final text = selector.trim();
  if (text.startsWith('#')) {
    final id = int.tryParse(text.substring(1));
    if (id == null) {
      throw SceneDevException(
        SceneDevException.invalidArgument,
        'Selector "$selector" is not an id.',
        hint: 'Write an id as # and a number, such as #12.',
      );
    }
    final node = ids.node(id);
    if (node == null || !identical(node.getRoot(), root)) {
      throw SceneDevException(
        SceneDevException.notFound,
        'No node #$id in the scene.',
        hint: 'Ids come from tree and do not survive a hot restart.',
      );
    }
    return node;
  }
  if (text.startsWith('@')) return _resolveIndexPath(text, root);
  if (text.startsWith('/')) return _resolveNamePath(text, root, ids);
  throw SceneDevException(
    SceneDevException.invalidArgument,
    'Selector "$selector" has no known form.',
    hint: 'Use #12, /Name/Child or @0/3/1.',
  );
}

Node _resolveIndexPath(String text, Node root) {
  var node = root;
  final body = text.substring(1);
  if (body.isEmpty) return root;
  var walked = '@';
  for (final part in body.split('/')) {
    final index = int.tryParse(part);
    if (index == null) {
      throw SceneDevException(
        SceneDevException.invalidArgument,
        'Index path "$text" has a part that is not a number.',
      );
    }
    if (index < 0 || index >= node.children.length) {
      throw SceneDevException(
        SceneDevException.notFound,
        'No child $index under $walked, which has ${node.children.length}.',
      );
    }
    node = node.children[index];
    walked = walked.length == 1 ? '@$index' : '$walked/$index';
  }
  return node;
}

final RegExp _indexedSegment = RegExp(r'^(.*)\[(\d+)\]$');

Node _resolveNamePath(String text, Node root, SceneDevIds ids) {
  var node = root;
  final body = text.substring(1);
  if (body.isEmpty) return root;
  var walked = '';
  for (final segment in body.split('/')) {
    final matches = [
      for (final child in node.children)
        if (child.name == segment) child,
    ];
    if (matches.length == 1) {
      node = matches.single;
      walked = '$walked/$segment';
      continue;
    }
    if (matches.length > 1) {
      final candidates = [
        for (var i = 0; i < matches.length; i++)
          {'id': ids.of(matches[i]), 'path': '$walked/$segment[$i]'},
      ];
      throw SceneDevException(
        SceneDevException.ambiguous,
        '${matches.length} nodes are named "$segment" under '
        '${walked.isEmpty ? '/' : walked}.',
        hint:
            'Pick one of '
            '${candidates.map((c) => '#${c['id']} (${c['path']})').join(', ')}.',
        details: {'candidates': candidates},
      );
    }
    final indexed = _indexedSegment.firstMatch(segment);
    if (indexed != null) {
      final name = indexed.group(1)!;
      final index = int.parse(indexed.group(2)!);
      final named = [
        for (final child in node.children)
          if (child.name == name) child,
      ];
      if (index < named.length) {
        node = named[index];
        walked = '$walked/$segment';
        continue;
      }
    }
    final names = <String>{
      for (final child in node.children)
        if (child.name.isNotEmpty) child.name,
    };
    throw SceneDevException(
      SceneDevException.notFound,
      'No node "$segment" under ${walked.isEmpty ? '/' : walked}.',
      hint: names.isEmpty
          ? 'It has ${node.children.length} unnamed children. Use an index '
                'path such as @0.'
          : 'Its children are ${names.take(12).join(', ')}'
                '${names.length > 12 ? ', and more' : ''}.',
    );
  }
  return node;
}

/// The name path of [node] from [root], or null when a name on the way is
/// empty or holds a `/`, so no name path can address it.
@internal
String? namePathOf(Node root, Node node) {
  if (identical(root, node)) return '/';
  final segments = <String>[];
  Node? current = node;
  while (current != null && !identical(current, root)) {
    final parent = current.parent;
    if (parent == null) return null;
    final name = current.name;
    if (name.isEmpty || name.contains('/')) return null;
    var same = 0;
    var index = 0;
    for (final sibling in parent.children) {
      if (sibling.name != name) continue;
      if (identical(sibling, current)) index = same;
      same++;
    }
    segments.add(same > 1 ? '$name[$index]' : name);
    current = parent;
  }
  if (current == null) return null;
  return '/${segments.reversed.join('/')}';
}

/// The index path of [node] from [root], or null when [node] is not under
/// it.
@internal
String? indexPathOf(Node root, Node node) {
  final indices = <int>[];
  Node? current = node;
  while (current != null && !identical(current, root)) {
    final parent = current.parent;
    if (parent == null) return null;
    indices.add(parent.children.indexOf(current));
    current = parent;
  }
  if (current == null) return null;
  return '@${indices.reversed.join('/')}';
}
