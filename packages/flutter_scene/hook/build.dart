import 'package:hooks/hooks.dart';

/// The switches the engine's shader build read under `flutter_scene:` before
/// that build moved to `scene_world_3d`.
const _movedDefines = [
  'debug_views',
  'lighting_features',
  'material_features',
  'flutter_scene_webgpu',
  'flutter_scene_tint',
  'flutter_scene_strict_hashing',
  'flutter_scene_rebuild_assets',
];

/// Fails the build when the app still sets the engine's shader switches under
/// `flutter_scene:`. A hook reads only its own package's defines, so those
/// would otherwise be ignored without a word.
void main(List<String> args) async {
  await build(args, (input, output) async {
    final stale = [
      for (final define in _movedDefines)
        if (input.userDefines[define] != null) define,
    ];
    if (stale.isEmpty) return;
    throw BuildError(
      message:
          'The engine builds its shaders in scene_world_3d now, which does '
          'not read the defines under flutter_scene. Move '
          '${stale.join(', ')} in the app pubspec from\n'
          '  hooks:\n'
          '    user_defines:\n'
          '      flutter_scene:\n'
          'to\n'
          '  hooks:\n'
          '    user_defines:\n'
          '      scene_world_3d:',
    );
  });
}
