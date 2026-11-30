import 'dart:io';

import 'package:hooks/hooks.dart';

import 'asset_keys.dart';
import 'compile.dart';

/// Compiles an app's SVG files into drawings `SvgDrawing.loadAsset` loads
/// by source path, so the app carries no SVG parser.
///
/// Call it from the app's `hook/build.dart`:
///
/// ```dart
/// import 'package:flutter_scene_svg/build_hooks.dart';
/// import 'package:hooks/hooks.dart';
///
/// void main(List<String> args) {
///   build(args, (input, output) async {
///     buildSvgs(input, output);
///   });
/// }
/// ```
///
/// Every `.svg` under [discoveryRoot] (relative to the package root)
/// compiles into one flat `flutter_scene_svg_generated/` directory at the
/// package root, which the app lists under `flutter: assets:` and keeps out
/// of version control. Each source is a build dependency, so editing one
/// compiles it again, and an output whose source is gone is removed.
///
/// {@category SVG}
// TODO(svg-generated-tree): write into flutter_scene's generated asset tree
// once it is open to sibling packages, so drawings need no asset entry of
// their own.
void buildSvgs(
  BuildInput input,
  BuildOutputBuilder output, {
  String discoveryRoot = 'assets/',
}) {
  final root = input.packageRoot;
  final outputs = Directory.fromUri(root.resolve(kSvgOutputDirectory))
    ..createSync(recursive: true);
  final discovery = Directory.fromUri(root.resolve(discoveryRoot));
  // A directory dependency covers its direct children only, so each
  // directory under the root is one, catching sources added or removed.
  output.dependencies.add(discovery.uri);
  final written = <String>{};
  if (discovery.existsSync()) {
    final entities = discovery.listSync(recursive: true)
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entity in entities) {
      if (entity is Directory) {
        output.dependencies.add(entity.uri);
        continue;
      }
      if (entity is! File || !entity.path.endsWith('.svg')) continue;
      output.dependencies.add(entity.uri);
      final source = entity.uri.path.substring(root.path.length);
      final key = compiledSvgAssetKey(source);
      if (!written.add(key)) {
        throw StateError('Two SVG sources compile to $key; rename one.');
      }
      final target = File.fromUri(root.resolve(key));
      if (target.existsSync() &&
          !target.lastModifiedSync().isBefore(entity.lastModifiedSync())) {
        continue;
      }
      final bytes = compileSvg(entity.readAsStringSync(), debugName: source);
      // Renamed into place, so a reader never sees half a file.
      final staging = File('${target.path}.tmp')..writeAsBytesSync(bytes);
      staging.renameSync(target.path);
    }
  }
  for (final entity in outputs.listSync()) {
    if (entity is! File || !entity.path.endsWith('.vec')) continue;
    final key = entity.uri.path.substring(root.path.length);
    if (!written.contains(key)) entity.deleteSync();
  }
}
