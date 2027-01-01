import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Compiles the graphics shim for the target OS.
///
// TODO(native-prebuilt-shims): download a prebuilt shim first, as
// flutter_scene_rapier does, so an app builds without Xcode installed.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final os = input.config.code.targetOS;
    // TODO(native-vulkan): build the Vulkan shim for Linux and Windows.
    if (os != OS.macOS && os != OS.iOS) return;
    await CBuilder.library(
      name: 'scene_native_metal',
      assetName: 'src/ffi.dart',
      language: Language.objectiveC,
      sources: ['native/metal/sn_metal.m'],
      frameworks: ['Foundation', 'Metal'],
      flags: ['-fobjc-arc'],
    ).run(input: input, output: output);
    output.dependencies.add(input.packageRoot.resolve('native/sn_abi.h'));
  });
}
