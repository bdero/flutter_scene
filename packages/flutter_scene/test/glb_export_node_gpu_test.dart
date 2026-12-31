@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/export.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
import 'package:scene3d/src/importer/in_memory_import.dart';

import 'support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hasGpu = gpuAvailable();

  // A model loaded at runtime holds its geometry as retained vertex bytes and
  // its textures on the GPU alone, the hardest live graph to write back.
  for (final name in ['two_triangles', 'flutter_logo_baked', 'fcar', 'dash']) {
    testWidgets('$name exports from a live node graph', (tester) async {
      await tester.runAsync(() async {
        final source = File(
          '../../examples/assets_src/$name.glb',
        ).readAsBytesSync();
        final model = await Node.fromGlbBytes(source);
        final warnings = <String>[];
        final exported = await exportNodeToGlb(model, onWarning: warnings.add);
        expect(warnings, isEmpty);

        final expected = importGlbToSceneDocument(source);
        final actual = importGlbToSceneDocument(exported);
        int count<T>(SceneDocument document) =>
            document.resources.values.whereType<T>().length;
        expect(actual.nodes.length, expected.nodes.length);
        expect(actual.skins.length, expected.skins.length);
        expect(actual.animations.length, expected.animations.length);
        expect(
          count<GeometryResource>(actual),
          count<GeometryResource>(expected),
        );
        expect(
          count<TextureResource>(actual),
          count<TextureResource>(expected),
        );
        // Geometry survives exactly, since it is written from the bytes the
        // importer packed.
        List<int> vertexBytes(SceneDocument document) => [
          for (final geometry
              in document.resources.values.whereType<GeometryResource>())
            document.payload(geometry.vertices!)!.bytes!.length,
        ]..sort();
        expect(vertexBytes(actual), vertexBytes(expected));
      });
    }, skip: !hasGpu);
  }
}
