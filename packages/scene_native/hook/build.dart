import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:scene_native/src/spirv_cross_source.dart';

/// Compiles the graphics shim for the target OS.
///
// TODO(native-prebuilt-shims): download a prebuilt shim first, as
// flutter_scene_rapier does, so an app builds without Xcode installed.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final os = input.config.code.targetOS;
    if (os == OS.macOS || os == OS.iOS) {
      await CBuilder.library(
        name: 'scene_native_metal',
        assetName: 'src/ffi.dart',
        language: Language.objectiveC,
        sources: ['native/metal/sn_metal.m'],
        frameworks: ['Foundation', 'Metal'],
        flags: ['-fobjc-arc'],
      ).run(input: input, output: output);
    } else if (os == OS.linux) {
      // TODO(native-vulkan-loader): load the Vulkan loader at run time from
      // vendored headers, so a build needs no Vulkan development package.
      // TODO(native-vulkan-windows): build this for Windows, as a second
      // option there, and for Android.
      await CBuilder.library(
        name: 'scene_native_vulkan',
        assetName: 'src/ffi.dart',
        language: Language.cpp,
        std: 'c++17',
        sources: ['native/vulkan/sn_vulkan.cc'],
        libraries: ['vulkan'],
      ).run(input: input, output: output);
    } else if (os == OS.windows) {
      final spirvCross = await fetchSpirvCross(
        Directory.fromUri(input.outputDirectoryShared),
      );
      await CBuilder.library(
        name: 'scene_native_d3d11',
        assetName: 'src/ffi.dart',
        language: Language.cpp,
        std: 'c++17',
        sources: [
          'native/d3d11/sn_d3d11.cc',
          for (final source in spirvCrossSources) '${spirvCross.path}/$source',
        ],
        includes: [spirvCross.path],
        // The translator reports a shader it cannot handle by throwing.
        flags: ['/EHsc', '/MP', '/nologo'],
        libraries: ['d3d11', 'd3dcompiler', 'dxgi', 'user32'],
      ).run(input: input, output: output);
    } else {
      return;
    }
    output.dependencies.add(input.packageRoot.resolve('native/sn_abi.h'));
  });
}
