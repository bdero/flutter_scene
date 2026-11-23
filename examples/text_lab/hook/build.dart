import 'package:flutter_scene/build_hooks.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) {
  build(args, (input, output) async {
    // assets/extruded_text.fmat, the extruded text's face material.
    await buildMaterials(buildInput: input, buildOutput: output);
  });
}
