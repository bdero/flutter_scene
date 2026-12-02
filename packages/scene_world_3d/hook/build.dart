import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:hooks/hooks.dart';

import 'package:scene_world_3d/src/generated_assets/build_engine_assets.dart';

/// Compiles the engine's own shaders for whatever Flutter app is being built,
/// so `flutter pub add flutter_scene` is the whole setup. A shader bundle is
/// only valid for the engine that consumes it, so it is compiled here rather
/// than published.
///
/// A plain Dart app gets nothing from this. It draws on the web, where a hook
/// never runs for the page, and builds its shaders with
/// `dart run scene_world_3d:build`.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!await _appUsesFlutter()) return;
    await buildOwnEngineAssets(buildInput: input, buildOutput: output);
  });
}

// Whether the app being built resolves the Flutter SDK. Anything unreadable
// counts as Flutter, so a Flutter build never skips its shaders.
Future<bool> _appUsesFlutter() async {
  try {
    final config = await Isolate.packageConfig;
    if (config == null) return true;
    final packages =
        (jsonDecode(File.fromUri(config).readAsStringSync()) as Map)['packages']
            as List;
    return packages.any((package) => (package as Map)['name'] == 'flutter');
  } catch (_) {
    return true;
  }
}
