import 'package:hooks/hooks.dart';
import 'package:scene_3d/src/shader_variants/link_settings.dart';

/// Hands the app's `flutter_scene:` switches to scene_3d's link hook, which
/// builds the app's shader variants. That hook is given the uses of scene_3d's
/// own declarations, and a hook reads only its own package's defines.
void main(List<String> args) async {
  await link(args, (input, output) async {
    forwardLinkSettings(input, output);
  });
}
