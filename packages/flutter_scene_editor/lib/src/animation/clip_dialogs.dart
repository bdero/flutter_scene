/// Modal pickers shared by the Animation panel and the inspector's clip-list
/// editor.
///
/// Every dialog here goes through `showEditorDialog`, never `showDialog`.
/// With windowing enabled the latter hosts the dialog in its own OS window
/// that opens 0x0 while still blocking modally, so it reads as a hang.
library;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scene/scene.dart';

import 'package:flutter_scene_editor/src/shell/editor_dialog.dart';

const _libraryTypeGroup = XTypeGroup(
  label: 'Animation library',
  extensions: <String>['glb', 'gltf', 'fsceneb'],
);

/// Prompts for a single line of text. Returns null when cancelled.
Future<String?> promptForName(
  BuildContext context,
  String title, {
  String confirmLabel = 'Create',
  String initialValue = '',
}) {
  final field = TextEditingController(text: initialValue);
  return showEditorDialog<String>(
    context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: field,
        autofocus: true,
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(field.text),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
}

/// Picks an animation library file from disk. Returns its path, or null.
Future<String?> pickAnimationLibraryFile() async {
  final file = await openFile(acceptedTypeGroups: const [_libraryTypeGroup]);
  return file?.path;
}

/// Multi-selects clip names from a library. Returns null when cancelled.
Future<List<String>?> pickClipNames(
  BuildContext context,
  String asset,
  List<String> clips,
) {
  final selected = {for (final clip in clips) clip: true};
  return showEditorDialog<List<String>>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text('Link clips from $asset'),
        content: SizedBox(
          width: 320,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final clip in clips)
                CheckboxListTile(
                  dense: true,
                  title: Text(clip),
                  value: selected[clip],
                  onChanged: (v) => setState(() => selected[clip] = v ?? false),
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
            onPressed: () => Navigator.of(context).pop([
              for (final clip in clips)
                if (selected[clip] ?? false) clip,
            ]),
            child: const Text('Link'),
          ),
        ],
      ),
    ),
  );
}

/// Multi-selects clip resources already in the document. Returns null when
/// cancelled, and shows an explanatory dialog when [clips] is empty.
Future<List<LocalId>?> pickExistingClips(
  BuildContext context,
  List<AnimationClipResource> clips,
) {
  if (clips.isEmpty) {
    return showEditorDialog<List<LocalId>>(
      context,
      builder: (context) => AlertDialog(
        title: const Text('No unused clips'),
        content: const Text(
          'Every animation clip in this document is already on this player. '
          'Use New clip, or link clips from an animation library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
  final selected = {for (final clip in clips) clip.id: false};
  return showEditorDialog<List<LocalId>>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Add existing clips'),
        content: SizedBox(
          width: 320,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final clip in clips)
                CheckboxListTile(
                  dense: true,
                  title: Text(clip.name.isEmpty ? '(unnamed)' : clip.name),
                  value: selected[clip.id],
                  onChanged: (v) =>
                      setState(() => selected[clip.id] = v ?? false),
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
            onPressed: () => Navigator.of(context).pop([
              for (final clip in clips)
                if (selected[clip.id] ?? false) clip.id,
            ]),
            child: const Text('Add'),
          ),
        ],
      ),
    ),
  );
}

/// Reports a failed animation operation. Import and rebind failures are
/// surfaced, never swallowed into a debug print the user cannot see.
Future<void> showAnimationError(
  BuildContext context,
  String title,
  Object error,
) => showEditorDialog<void>(
  context,
  builder: (context) => AlertDialog(
    title: Text('$title failed'),
    content: SizedBox(width: 360, child: SelectableText('$error')),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Close'),
      ),
    ],
  ),
);
