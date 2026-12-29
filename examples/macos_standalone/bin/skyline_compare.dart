import 'dart:io';
import 'dart:typed_data';

import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/skyline.dart';

Future<void> main(List<String> args) async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
  );
  await backend.initialize();
  final path = SkylinePath.values.byName(args.single);
  final library = await backend.loadShaderLibraryFromBytesAsync(
    ByteData.sublistView(
      await File('../stress_bench/assets/instanced.shaderbundle').readAsBytes(),
    ),
  );
  await benchmarkSkyline(
    backend,
    library,
    path: path,
    compute: path == .direct
        ? null
        : await backend.loadShaderLibraryAsync('assets/field.shaderbundle'),
  );
}
