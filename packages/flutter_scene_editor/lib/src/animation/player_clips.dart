/// Shared helpers for reading and editing an animation player component's
/// clip list, used by the Animation panel and the inspector so both edit the
/// list the same way.
///
/// Clip-list edits always read the SOURCE document's player spec. The
/// composed copy holds inlined external-library clips under shared ids, and
/// baking those back into the source would break reimport propagation.
library;

import 'package:scene/scene.dart';

import 'package:flutter_scene_editor/src/controller/editor_controller.dart';
import 'package:flutter_scene_editor/src/io/glb_import_options.dart';
import 'package:flutter_scene_editor/src/io/scene_io.dart';

/// One entry of a player's clip list, resolved for display.
class PlayerClipEntry {
  /// Creates an entry at [index] in the player's clip list.
  const PlayerClipEntry({
    required this.index,
    required this.name,
    this.id,
    this.asset,
    this.missing = false,
  });

  /// Position in the clip list, the address every edit uses.
  final int index;

  /// The clip's display name.
  final String name;

  /// The clip resource, when this entry resolves to one.
  final LocalId? id;

  /// The library asset key, for an external `{asset, clip}` entry.
  final String? asset;

  /// Whether the entry references something the document cannot resolve.
  final bool missing;

  /// Whether this entry points into an animation library rather than an
  /// embedded clip resource.
  bool get isExternal => asset != null;
}

/// The animation player component on [nodeId] in the source document, or null.
ComponentSpec? sourcePlayerSpec(EditorController controller, LocalId nodeId) {
  final node = controller.document.nodes[nodeId];
  if (node == null) return null;
  for (final component in node.components) {
    if (component.type == 'animationPlayer') return component;
  }
  return null;
}

/// The animation player component on [nodeId] in the composed document.
ComponentSpec? displayPlayerSpec(EditorController controller, LocalId nodeId) {
  final node = controller.displayDocument.nodes[nodeId];
  if (node == null) return null;
  for (final component in node.components) {
    if (component.type == 'animationPlayer') return component;
  }
  return null;
}

/// The source clip list re-encoded for `setComponentProperties`, ready to
/// append to or rewrite.
List<Object> sourceClipParams(EditorController controller, LocalId nodeId) {
  final clips = sourcePlayerSpec(controller, nodeId)?.properties['clips'];
  if (clips is! ListValue) return [];
  return [
    for (final value in clips.values)
      if (value is ResourceRefValue)
        {r'$resource': value.id.toToken()}
      else if (externalClipRef(value) case final ref?)
        {'asset': ref.asset.key, 'clip': ref.clip},
  ];
}

/// The player's clip list resolved for display, including entries whose
/// target is missing (shown rather than silently dropped).
List<PlayerClipEntry> playerClipEntries(
  EditorController controller,
  LocalId nodeId,
) {
  final clips = sourcePlayerSpec(controller, nodeId)?.properties['clips'];
  if (clips is! ListValue) return const [];
  final entries = <PlayerClipEntry>[];
  for (var i = 0; i < clips.values.length; i++) {
    final value = clips.values[i];
    if (value is ResourceRefValue) {
      final resource = controller.displayDocument.resources[value.id];
      entries.add(
        PlayerClipEntry(
          index: i,
          id: value.id,
          name: resource is AnimationClipResource && resource.name.isNotEmpty
              ? resource.name
              : '(unnamed)',
          missing: resource is! AnimationClipResource,
        ),
      );
      continue;
    }
    if (externalClipRef(value) case final ref?) {
      entries.add(
        PlayerClipEntry(index: i, name: ref.clip, asset: ref.asset.key),
      );
      continue;
    }
    entries.add(PlayerClipEntry(index: i, name: '(unknown)', missing: true));
  }
  return entries;
}

/// The clip names this player can play, the values `autoplay` accepts.
List<String> playerClipNames(EditorController controller, LocalId nodeId) => [
  for (final entry in playerClipEntries(controller, nodeId))
    if (!entry.missing) entry.name,
];

/// Every animation clip resource in the open document, for an "add existing"
/// picker.
List<AnimationClipResource> documentClips(EditorController controller) => [
  for (final resource in controller.document.resources.values)
    if (resource is AnimationClipResource) resource,
];

/// Rewrites the player's whole clip list.
Future<void> setPlayerClips(
  EditorController controller,
  LocalId nodeId,
  List<Object> params,
) => controller.run('setComponentProperties', {
  'nodeId': nodeId.toToken(),
  'componentType': 'animationPlayer',
  'properties': {'clips': params},
});

/// Creates a clip resource named [name] and appends it to the player.
/// Returns the new clip's id.
Future<LocalId?> createClipForPlayer(
  EditorController controller,
  LocalId nodeId,
  String name,
) async {
  if (sourcePlayerSpec(controller, nodeId) == null) return null;
  final created = await controller.run('createAnimationClip', {'name': name});
  final clipId = created.records.single.targetId;
  await setPlayerClips(controller, nodeId, [
    ...sourceClipParams(controller, nodeId),
    {r'$resource': clipId.toToken()},
  ]);
  return clipId;
}

/// Appends existing clip resources to the player, skipping ones it already
/// references.
Future<void> addExistingClips(
  EditorController controller,
  LocalId nodeId,
  List<LocalId> clipIds,
) async {
  if (sourcePlayerSpec(controller, nodeId) == null) return;
  final existing = sourceClipParams(controller, nodeId);
  final present = {
    for (final entry in playerClipEntries(controller, nodeId))
      if (entry.id != null) entry.id!,
  };
  final additions = [
    for (final id in clipIds)
      if (!present.contains(id)) {r'$resource': id.toToken()},
  ];
  if (additions.isEmpty) return;
  await setPlayerClips(controller, nodeId, [...existing, ...additions]);
}

/// Appends library clips to the player as external `{asset, clip}` refs.
Future<void> addLibraryClips(
  EditorController controller,
  LocalId nodeId,
  String asset,
  List<String> clipNames,
) async {
  if (sourcePlayerSpec(controller, nodeId) == null || clipNames.isEmpty) return;
  await setPlayerClips(controller, nodeId, [
    ...sourceClipParams(controller, nodeId),
    for (final clip in clipNames) {'asset': asset, 'clip': clip},
  ]);
}

/// Removes the entry at [index] from the player's clip list.
Future<void> removePlayerClip(
  EditorController controller,
  LocalId nodeId,
  int index,
) async {
  final params = sourceClipParams(controller, nodeId);
  if (index < 0 || index >= params.length) return;
  await setPlayerClips(controller, nodeId, params..removeAt(index));
}

/// Moves the entry at [from] to [to] in the player's clip list.
Future<void> movePlayerClip(
  EditorController controller,
  LocalId nodeId,
  int from,
  int to,
) async {
  final params = sourceClipParams(controller, nodeId);
  if (from < 0 || from >= params.length) return;
  final target = to.clamp(0, params.length - 1);
  if (from == target) return;
  final entry = params.removeAt(from);
  params.insert(target, entry);
  await setPlayerClips(controller, nodeId, params);
}

/// The result of resolving a library path to its clip names.
typedef LibraryClips = ({String asset, List<String> clips});

/// Resolves [path] to a library asset key and its clip names, importing a
/// `.glb`/`.gltf` as an animation library first when needed. Returns null
/// when the path yields nothing.
Future<LibraryClips?> resolveAnimationLibrary(
  EditorController controller,
  String path,
) async {
  final lower = path.toLowerCase();
  if (lower.endsWith('.glb') || lower.endsWith('.gltf')) {
    final imported = await importAnimationLibrary(
      controller,
      path,
      const GlbImportOptions(),
    );
    if (imported.clips.isEmpty) return null;
    return (asset: imported.asset, clips: imported.clips);
  }
  final clips = listLibraryClipNames(controller, path);
  if (clips.isEmpty) return null;
  return (asset: path, clips: clips);
}
