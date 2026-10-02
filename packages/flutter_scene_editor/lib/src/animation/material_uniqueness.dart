/// Make-unique semantics for animating materials.
///
/// A material is a shared resource, so a track on `material.<key>` would
/// drive every node referencing it. Before the first key lands, the node gets
/// its own copy, which is the explicit version of what other engines do
/// silently (per-renderer material instancing) or make you do by hand.
library;

import 'package:material_ui/material_ui.dart';
import 'package:scene/scene.dart';

import 'package:flutter_scene_editor/src/controller/editor_controller.dart';
import 'package:flutter_scene_editor/src/shell/editor_dialog.dart';

/// The material resource the node's mesh references, or null.
LocalId? nodeMaterialId(EditorController controller, LocalId nodeId) {
  final node = controller.document.nodes[nodeId];
  if (node == null) return null;
  for (final component in node.components) {
    if (component.type != 'mesh') continue;
    final ref = component.properties['material'];
    if (ref is ResourceRefValue) return ref.id;
  }
  return null;
}

/// The other nodes sharing [nodeId]'s material, by display name.
List<String> materialSharers(EditorController controller, LocalId nodeId) {
  final materialId = nodeMaterialId(controller, nodeId);
  if (materialId == null) return const [];
  final names = <String>[];
  for (final node in controller.document.nodes.values) {
    if (node.id == nodeId) continue;
    for (final component in node.components) {
      if (component.type != 'mesh') continue;
      final ref = component.properties['material'];
      if (ref is ResourceRefValue && ref.id == materialId) {
        names.add(node.name.isEmpty ? node.id.toToken() : node.name);
      }
    }
  }
  return names;
}

/// Ensures [nodeId] owns its material before a material key is written.
///
/// Returns true when keying may proceed. A material only this node uses needs
/// nothing. A shared one asks first, because making it unique is a real edit
/// to the scene that the user should see coming.
Future<bool> ensureUniqueMaterialForKeying(
  BuildContext context,
  EditorController controller,
  LocalId nodeId,
) async {
  final sharers = materialSharers(controller, nodeId);
  if (sharers.isEmpty) return true;
  final shown = sharers.take(5).join(', ');
  final more = sharers.length > 5 ? ', and ${sharers.length - 5} more' : '';
  final proceed = await showEditorDialog<bool>(
    context,
    builder: (context) => AlertDialog(
      title: const Text('Make this material unique?'),
      content: SizedBox(
        width: 400,
        child: Text(
          'This material is also used by $shown$more. Animating it would '
          'drive them too, so this node needs its own copy first.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Make unique and key'),
        ),
      ],
    ),
  );
  if (proceed != true) return false;
  await controller.run('makeMaterialUnique', {'nodeId': nodeId.toToken()});
  return true;
}
