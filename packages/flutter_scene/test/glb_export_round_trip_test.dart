@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';

/// Everything a document holds but its id, which follows the bytes of the
/// file it was imported from.
Uint8List _fingerprint(SceneDocument document) {
  final lines = writeFscene(
    document,
  ).split('\n').where((line) => !line.contains('"documentId"'));
  final out = BytesBuilder()..add(lines.join('\n').codeUnits);
  for (final payload in document.payloads.values) {
    out.add(payload.bytes!);
  }
  return out.toBytes();
}

void main() {
  // Every model in the corpus, static and textured, with a node hierarchy,
  // and skinned with animations.
  const models = ['two_triangles', 'flutter_logo_baked', 'fcar', 'dash'];

  for (final name in models) {
    test('$name survives export and import unchanged', () {
      final source = File(
        '../../examples/assets_src/$name.glb',
      ).readAsBytesSync();
      final imported = importGlbToSceneDocument(source);
      final warnings = <String>[];
      final exported = exportGlb(imported, onWarning: warnings.add);
      expect(warnings, isEmpty);

      final reimported = importGlbToSceneDocument(exported);
      expect(reimported.nodes.length, imported.nodes.length);
      expect(reimported.resources.length, imported.resources.length);
      expect(reimported.skins.length, imported.skins.length);
      // Clips are resources, so the resource count covers them.
      expect(
        reimported.resources.values.whereType<AnimationClipResource>().length,
        imported.resources.values.whereType<AnimationClipResource>().length,
      );
      expect(reimported.payloads.length, imported.payloads.length);
      // The importer is deterministic, so the two documents match byte for
      // byte, ids included.
      expect(_fingerprint(reimported), _fingerprint(imported));

      // And the writer is too.
      expect(exportGlb(reimported, onWarning: (_) {}), exported);
    });
  }

  test('a cooked texture exports as the pixels it decodes to', () {
    final source = File(
      '../../examples/assets_src/flutter_logo_baked.glb',
    ).readAsBytesSync();
    final cooked = importGlbToSceneDocument(source, compressTextures: true);
    final exported = exportGlb(cooked, onWarning: fail);
    final reimported = importGlbToSceneDocument(exported);
    final texture = reimported.resources.values
        .whereType<TextureResource>()
        .single;
    final payload = reimported.payload(texture.payload!)!;
    expect(payload.format, 'rgba8');
    expect(payload.bytes, hasLength(payload.width! * payload.height! * 4));
  });
}
