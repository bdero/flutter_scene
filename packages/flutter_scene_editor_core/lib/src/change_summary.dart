/// The `describeChanges` query: what the last undoable steps changed, by
/// node and resource, read from the undo history.
///
/// A batch of commands reports that it ran. This reports what the document
/// looks like for it, so whoever made the edit can check it did what was
/// meant and nothing else.
library;

import 'dart:convert';

import 'package:scene/scene.dart' hide NodeChange;

import 'builtin_queries.dart';
import 'change.dart';
import 'command.dart';
import 'queries.dart';

/// What the last undoable steps changed.
final describeChanges = QueryEntry(
  name: 'describeChanges',
  doc:
      'What the last undoable steps changed, as one net difference. Nodes '
      'added, removed and changed (which fields, with before and after for '
      'the small ones and the component and child differences by name), '
      'resources added, removed and changed, and whether the roots or the '
      'stage moved. A change undone inside the span is left out. Run it '
      'after a batch to check the edit did what was meant and nothing else.',
  category: 'Document',
  paramSchema: const [
    ParamSpec(
      name: 'steps',
      type: ParamType.integer,
      label: 'Steps',
      description: 'How many undo steps back to read',
      required: false,
      defaultValue: 1,
    ),
  ],
  read: (ctx, params) {
    final steps = params['steps'] ?? 1;
    if (steps is! int || steps < 1) {
      throw const QueryException('steps must be a whole number, 1 or more');
    }
    final history = ctx.history;
    final available = history.cursor;
    final count = steps > available ? available : steps;
    final span = history.transactions.sublist(available - count, available);

    // The value each slot held before the span and holds after it.
    final first = <(LocalId, ChangeSlot), ChangeValue>{};
    final last = <(LocalId, ChangeSlot), ChangeValue>{};
    for (final transaction in span) {
      for (final record in transaction.records) {
        final key = (record.targetId, record.slot);
        first.putIfAbsent(key, () => record.oldValue);
        last[key] = record.newValue;
      }
    }

    final nodesAdded = <Map<String, Object?>>[];
    final nodesRemoved = <Map<String, Object?>>[];
    final nodeFields = <LocalId, Map<String, Object?>>{};
    final resourcesAdded = <Map<String, Object?>>[];
    final resourcesRemoved = <Map<String, Object?>>[];
    final resourcesChanged = <Map<String, Object?>>[];
    var rootsChanged = false;
    var stageChanged = false;
    var otherChanged = 0;
    final pooled = <LocalId>{};

    for (final key in first.keys) {
      final (id, slot) = key;
      final before = first[key]!;
      final after = last[key]!;
      switch (slot) {
        case ChangeSlot.poolNode:
          final was = (before as NodeChange).value;
          final now = (after as NodeChange).value;
          pooled.add(id);
          if (was == null && now != null) {
            nodesAdded.add(_nodeLabel(ctx, id, now));
          } else if (was != null && now == null) {
            nodesRemoved.add({'id': id.toToken(), 'name': was.name});
          }
        case ChangeSlot.poolResource:
          final was = (before as ResourceChange).value;
          final now = (after as ResourceChange).value;
          if (was == null && now != null) {
            resourcesAdded.add(_resourceLabel(now));
          } else if (was != null && now == null) {
            resourcesRemoved.add(_resourceLabel(was));
          } else if (was != null && now != null && !_sameResource(was, now)) {
            resourcesChanged.add(_resourceLabel(now));
          }
        case ChangeSlot.poolSkin || ChangeSlot.poolPayload:
          if (!identical(before, after)) otherChanged++;
        case ChangeSlot.roots:
          rootsChanged |= _differs(before, after);
        case ChangeSlot.stage:
          stageChanged = true;
        default:
          final change = _fieldChange(ctx, slot, before, after);
          if (change != null) (nodeFields[id] ??= {})[slot.path] = change;
      }
    }

    // A node made or deleted in the span is listed once, not field by field.
    final nodesChanged = <Map<String, Object?>>[
      for (final entry in nodeFields.entries)
        if (!pooled.contains(entry.key))
          if (ctx.document.node(entry.key) case final node?)
            {..._nodeLabel(ctx, entry.key, node), 'changed': entry.value},
    ];

    final parts = <String>[
      if (nodesAdded.isNotEmpty) '${_count(nodesAdded.length, 'node')} added',
      if (nodesRemoved.isNotEmpty)
        '${_count(nodesRemoved.length, 'node')} removed',
      if (nodesChanged.isNotEmpty)
        '${_count(nodesChanged.length, 'node')} changed',
      if (resourcesAdded.isNotEmpty)
        '${_count(resourcesAdded.length, 'resource')} added',
      if (resourcesRemoved.isNotEmpty)
        '${_count(resourcesRemoved.length, 'resource')} removed',
      if (resourcesChanged.isNotEmpty)
        '${_count(resourcesChanged.length, 'resource')} changed',
      if (rootsChanged) 'the roots changed',
      if (stageChanged) 'the stage changed',
    ];
    return QueryResult({
      'steps': [
        for (final transaction in span)
          {'name': transaction.name, 'records': transaction.records.length},
      ],
      if (count < steps) 'stepsAvailable': available,
      'summary': parts.isEmpty ? 'Nothing changed' : parts.join(', '),
      'nodes': {
        'added': nodesAdded,
        'removed': nodesRemoved,
        'changed': nodesChanged,
      },
      'resources': {
        'added': resourcesAdded,
        'removed': resourcesRemoved,
        'changed': resourcesChanged,
      },
      if (rootsChanged) 'rootsChanged': true,
      if (stageChanged) 'stageChanged': true,
      if (otherChanged > 0) 'skinsOrPayloadsChanged': otherChanged,
    });
  },
);

String _count(int n, String noun) => n == 1 ? '1 $noun' : '$n ${noun}s';

Map<String, Object?> _nodeLabel(QueryContext ctx, LocalId id, NodeSpec node) =>
    {
      'id': id.toToken(),
      'name': node.name,
      if (ctx.document.node(id) != null) 'path': ctx.query.namePathOf(id),
    };

Map<String, Object?> _resourceLabel(ResourceSpec resource) {
  final name = switch (resource) {
    AnimationClipResource(:final name) => name,
    AnimationStateMachineResource(:final name) => name,
    SequenceResource(:final name) => name,
    BoneMapResource(:final name) => name,
    _ => '',
  };
  return {
    'id': resource.id.toToken(),
    'kind': resourceKindOf(resource),
    if (name.isNotEmpty) 'name': name,
  };
}

bool _sameResource(ResourceSpec a, ResourceSpec b) {
  if (identical(a, b)) return true;
  String token(LocalId id) => id.toToken();
  return jsonEncode(encodeResource(a, token)) ==
      jsonEncode(encodeResource(b, token));
}

bool _differs(ChangeValue before, ChangeValue after) =>
    jsonEncode(_plain(before)) != jsonEncode(_plain(after));

// A change value as plain JSON, for comparing and for reporting.
Object? _plain(ChangeValue value) => switch (value) {
  StringChange(:final value) => value,
  BoolChange(:final value) => value,
  IntChange(:final value) => value,
  DoubleChange(:final value) => value,
  LocalIdChange(:final value) => value?.toToken(),
  IdListChange(:final value) => [for (final id in value) id.toToken()],
  TransformChange(:final value) => switch (value) {
    TrsTransform(:final translation, :final rotation, :final scale) => {
      'translation': [translation.x, translation.y, translation.z],
      'rotation': [rotation.x, rotation.y, rotation.z, rotation.w],
      'scale': [scale.x, scale.y, scale.z],
    },
    MatrixTransform(:final matrix) => {'matrix': matrix.storage.toList()},
  },
  ComponentListChange(:final value) => [
    for (final component in value)
      {
        'type': component.type,
        'properties': {
          for (final entry in component.properties.entries)
            entry.key: propertyValueToJson(entry.value),
        },
      },
  ],
  PrefabInstanceChange(:final value) => value == null ? null : '$value',
  _ => '$value',
};

// What one field of a node changed by, or null when it ended where it began.
Object? _fieldChange(
  QueryContext ctx,
  ChangeSlot slot,
  ChangeValue before,
  ChangeValue after,
) {
  if (!_differs(before, after)) return null;
  if (before is ComponentListChange && after is ComponentListChange) {
    Map<String, String> byType(List<ComponentSpec> components) => {
      for (final component in components)
        component.type: jsonEncode({
          for (final entry in component.properties.entries)
            entry.key: propertyValueToJson(entry.value),
        }),
    };
    final was = byType(before.value);
    final now = byType(after.value);
    Map<String, Object?> properties(String type) {
      final a = (jsonDecode(was[type]!) as Map).cast<String, Object?>();
      final b = (jsonDecode(now[type]!) as Map).cast<String, Object?>();
      return {
        for (final name in {...a.keys, ...b.keys})
          if (jsonEncode(a[name]) != jsonEncode(b[name]))
            name: {
              if (a.containsKey(name)) 'before': a[name],
              if (b.containsKey(name)) 'after': b[name],
            },
      };
    }

    return {
      'added': [
        for (final type in now.keys)
          if (!was.containsKey(type)) type,
      ],
      'removed': [
        for (final type in was.keys)
          if (!now.containsKey(type)) type,
      ],
      'changed': {
        for (final type in now.keys)
          if (was.containsKey(type) && was[type] != now[type])
            type: properties(type),
      },
    };
  }
  if (before is IdListChange && after is IdListChange) {
    final was = before.value.toSet();
    final now = after.value.toSet();
    return {
      'added': [
        for (final id in after.value)
          if (!was.contains(id)) id.toToken(),
      ],
      'removed': [
        for (final id in before.value)
          if (!now.contains(id)) id.toToken(),
      ],
      if (was.length == now.length && was.containsAll(now)) 'reordered': true,
    };
  }
  if (before is PrefabInstanceChange) return true;
  return {'before': _plain(before), 'after': _plain(after)};
}
