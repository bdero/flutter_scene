import 'package:hooks/hooks.dart';

import 'package:scene_world_3d/src/shader_variants/link_variants.dart';

/// Builds the shader variants that fit the app being linked, when the app
/// asks for them with the `shader_variants: exact` user-define.
void main(List<String> args) async {
  await link(args, (input, output) async {
    await linkShaderVariants(input: input, output: output);
  });
}
