/// The bone-map editor: create, inspect, and auto-fill the name-to-name map a
/// player applies to every clip it plays.
///
/// Retargeting a clip authored for one rig onto another is a naming problem,
/// so the editor is a two-column table plus an auto-map pass that matches the
/// clip's unresolved source names against the rig's actual node names.
library;

import 'package:material_ui/material_ui.dart';
import 'package:scene/scene.dart';

import 'package:flutter_scene_editor/src/controller/editor_controller.dart';
import 'package:flutter_scene_editor/src/shell/editor_dialog.dart';

/// The bone map a player references, or null.
BoneMapResource? playerBoneMap(EditorController controller, LocalId nodeId) {
  final node = controller.document.nodes[nodeId];
  if (node == null) return null;
  for (final component in node.components) {
    if (component.type != 'animationPlayer') continue;
    final ref = component.properties['boneMap'];
    if (ref is! ResourceRefValue) return null;
    final resource = controller.document.resources[ref.id];
    return resource is BoneMapResource ? resource : null;
  }
  return null;
}

/// The source names the player's clips could not bind, flattened across clips
/// and de-duplicated. These are exactly the names a bone map must translate.
List<String> unresolvedSourceNames(
  EditorController controller,
  LocalId nodeId,
) {
  final component = controller.livePlayerComponent(nodeId);
  if (component == null) return const [];
  final names = <String>{};
  for (final tracks in component.bindingDiagnostics.values) {
    for (final entry in tracks) {
      // Diagnostics read "path (property)"; the path is the source name.
      final path = entry.split(' (').first.trim();
      if (path.isEmpty) continue;
      names.add(path.split('/').last);
    }
  }
  final sorted = names.toList()..sort();
  return sorted;
}

/// Every node name in the player's subtree, the candidate targets.
List<String> rigNodeNames(EditorController controller, LocalId nodeId) {
  final doc = controller.displayDocument;
  final names = <String>{};
  void walk(LocalId id) {
    final node = doc.nodes[id];
    if (node == null) return;
    if (node.name.isNotEmpty) names.add(node.name);
    for (final child in node.children) {
      walk(child);
    }
  }

  walk(nodeId);
  final sorted = names.toList()..sort();
  return sorted;
}

/// Normalizes a bone name for fuzzy matching: drops a namespace prefix
/// (`mixamorig:Hips`), separators, and case. This is what makes a rig whose
/// names differ only by export convention map with no hand editing.
String _normalize(String name) {
  final tail = name.contains(':') ? name.split(':').last : name;
  return tail.replaceAll(RegExp(r'[\s_\-.]'), '').toLowerCase();
}

/// Proposes `source -> target` pairs for every unresolved name that matches a
/// rig node name once normalized. Names with no confident match are left out
/// rather than guessed.
Map<String, String> proposeBoneMap(List<String> sources, List<String> targets) {
  final byNormalized = <String, List<String>>{};
  for (final target in targets) {
    byNormalized.putIfAbsent(_normalize(target), () => []).add(target);
  }
  final proposed = <String, String>{};
  for (final source in sources) {
    final matches = byNormalized[_normalize(source)];
    // An ambiguous match (two rig nodes normalizing the same) is skipped;
    // guessing here silently binds the wrong bone.
    if (matches == null || matches.length != 1) continue;
    if (matches.single == source) continue; // Already binds by name.
    proposed[source] = matches.single;
  }
  return proposed;
}

/// Opens the bone-map editor for [boneMap], returning the edited entries, or
/// null when cancelled.
Future<Map<String, String>?> showBoneMapEditor(
  BuildContext context, {
  required String title,
  required Map<String, String> entries,
  required List<String> unresolved,
  required List<String> rigNames,
}) {
  final working = Map<String, String>.of(entries);
  return showEditorDialog<Map<String, String>>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final missing = [
          for (final name in unresolved)
            if (!working.containsKey(name)) name,
        ];
        final proposal = proposeBoneMap(missing, rigNames);
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        missing.isEmpty
                            ? '${working.length} mapped, nothing unresolved'
                            : '${working.length} mapped, '
                                  '${missing.length} unresolved',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.auto_fix_high, size: 16),
                      label: Text('Auto-map ${proposal.length}'),
                      onPressed: proposal.isEmpty
                          ? null
                          : () => setState(() => working.addAll(proposal)),
                    ),
                    IconButton(
                      tooltip: 'Add a row',
                      icon: const Icon(Icons.add, size: 18),
                      onPressed: () => setState(() => working[''] = ''),
                    ),
                  ],
                ),
                const Divider(height: 12),
                Expanded(
                  child: ListView(
                    children: [
                      for (final entry in working.entries.toList())
                        _BoneMapRow(
                          key: ValueKey(entry.key),
                          source: entry.key,
                          target: entry.value,
                          rigNames: rigNames,
                          onSource: (next) => setState(() {
                            final value = working.remove(entry.key) ?? '';
                            working[next] = value;
                          }),
                          onTarget: (next) =>
                              setState(() => working[entry.key] = next),
                          onRemove: () =>
                              setState(() => working.remove(entry.key)),
                        ),
                      if (missing.isNotEmpty) ...[
                        const Divider(height: 16),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            'Unresolved source names',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        for (final name in missing)
                          ListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            title: Text(
                              name,
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: IconButton(
                              tooltip: 'Map this name',
                              icon: const Icon(Icons.add, size: 16),
                              onPressed: () => setState(
                                () => working[name] = proposal[name] ?? '',
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop({
                for (final entry in working.entries)
                  if (entry.key.isNotEmpty && entry.value.isNotEmpty)
                    entry.key: entry.value,
              }),
              child: const Text('Apply'),
            ),
          ],
        );
      },
    ),
  );
}

class _BoneMapRow extends StatelessWidget {
  const _BoneMapRow({
    super.key,
    required this.source,
    required this.target,
    required this.rigNames,
    required this.onSource,
    required this.onTarget,
    required this.onRemove,
  });

  final String source;
  final String target;
  final List<String> rigNames;
  final void Function(String) onSource;
  final void Function(String) onTarget;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final unknown = target.isNotEmpty && !rigNames.contains(target);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: TextFormField(
              initialValue: source,
              style: const TextStyle(fontSize: 12),
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'Clip name',
              ),
              onFieldSubmitted: onSource,
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Icon(Icons.arrow_forward, size: 14),
          ),
          Expanded(
            child: TextFormField(
              initialValue: target,
              style: TextStyle(
                fontSize: 12,
                color: unknown ? Theme.of(context).colorScheme.error : null,
              ),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Rig name',
                helperText: unknown ? 'Not in this rig' : null,
                helperStyle: TextStyle(
                  fontSize: 10,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
              onFieldSubmitted: onTarget,
            ),
          ),
          IconButton(
            tooltip: 'Remove',
            icon: const Icon(Icons.close, size: 14),
            visualDensity: VisualDensity.compact,
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}
