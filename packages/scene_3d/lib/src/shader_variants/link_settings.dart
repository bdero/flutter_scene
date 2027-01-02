/// Carries an app's hook switches from the link hook of the package that
/// holds them to this package's.
///
/// The build tool gives each link hook the recorded uses of its own package's
/// declarations and its own package's user-defines. The variants are planned
/// from scene_3d's declarations, and an app sets its switches under the
/// package it installed, so that package's link hook sends them on.
library;

import 'package:hooks/hooks.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';

const String _settingsKey = 'link_settings';

// The hook protocol's name for a package's user-defines.
const String _userDefines = 'user_defines';

/// Sends [input]'s user-defines, and the root of the tree its package's build
/// hook wrote the engine's shaders into, to scene_3d's link hook.
void forwardLinkSettings(LinkInput input, LinkOutputBuilder output) {
  output.metadata.add(engineAssetPackage, _settingsKey, {
    _userDefines: ?input.json[_userDefines],
    'engine_tree': input.packageRoot.toString(),
  });
}

/// What [forwardLinkSettings] sent the hook [input] belongs to: [input] with
/// the sender's user-defines in place of its own, and the sender's root.
///
/// With nothing sent, as in an app with no such package, [input] itself and
/// a null root.
({LinkInput input, Uri? engineTree}) receiveLinkSettings(LinkInput input) {
  final sent = input.metadata[_settingsKey];
  if (sent is! Map) return (input: input, engineTree: null);
  return (
    input: LinkInput({
      for (final MapEntry(:key, :value) in input.json.entries)
        if (key != _userDefines) key: value,
      _userDefines: ?sent[_userDefines],
    }),
    engineTree: Uri.parse(sent['engine_tree'] as String),
  );
}
