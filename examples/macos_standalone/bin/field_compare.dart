import 'dart:io';
import 'dart:typed_data';

import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/column_field.dart';

import 'field.dart';

Future<void> main(List<String> args) async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
  );
  await backend.initialize();
  if (args.contains('--cpu')) {
    final library = await backend.loadShaderLibraryFromBytesAsync(
      ByteData.sublistView(
        await File(
          '../stress_bench/assets/instanced.shaderbundle',
        ).readAsBytes(),
      ),
    );
    return benchmarkField(
      CpuField(
        backend,
        benchmarkWidth,
        benchmarkHeight,
        library,
        fieldSide,
        city: benchmarkCity,
      ),
    );
  }
  await benchmarkField(
    await GpuField.create(
      backend,
      benchmarkWidth,
      benchmarkHeight,
      side: fieldSide,
      city: benchmarkCity,
    ),
  );
}
