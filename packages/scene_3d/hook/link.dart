import 'package:hooks/hooks.dart';

import 'package:scene_3d/src/shader_variants/link_settings.dart';
import 'package:scene_3d/src/shader_variants/link_variants.dart';

/// Builds the shader variants that fit the app being linked, with the
/// switches the app's Flutter package sends.
void main(List<String> args) async {
  await link(args, (input, output) async {
    final sent = receiveLinkSettings(input);
    await linkShaderVariants(
      input: sent.input,
      output: output,
      engineTree: sent.engineTree,
    );
  });
}
