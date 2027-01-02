@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_3d/export.dart';
import 'package:scene_formats/stl.dart';
import 'package:scene_formats/usdz.dart';
import 'package:test/test.dart';

Uint8List _model(String name) =>
    File('../../examples/assets_src/$name.glb').readAsBytesSync();

void main() {
  // Triangle counts of the engine's model corpus, as its glTF files state.
  const triangles = {
    'two_triangles': 2,
    'flutter_logo_baked': 306,
    'fcar': 119908,
    'dash': 10884,
  };

  for (final MapEntry(key: name, value: count) in triangles.entries) {
    test('$name writes as a whole-scene STL', () {
      final document = importGlbToSceneDocument(_model(name));
      final stl = writeSceneStl(document, onWarning: (_) {});
      expect(stl.length, 84 + count * 50);
      expect(readStl(stl).triangleCount, count);
    });

    test('$name writes as USDZ', () {
      final document = importGlbToSceneDocument(_model(name));
      final layer = writeUsda(document, onWarning: (_) {});
      final faces = RegExp(r'int\[\] faceVertexCounts = \[([^\]]*)\]')
          .allMatches(layer)
          .fold(0, (sum, m) => sum + m.group(1)!.split(',').length);
      expect(faces, count);
      final usdz = writeUsdz(document, onWarning: (_) {});
      expect(ascii.decode(usdz.sublist(0, 2)), 'PK');
      expect(ascii.decode(usdz.sublist(30, 40)), 'model.usda');
    });
  }

  test('a skinned model is written in the pose its nodes hold', () {
    final document = importGlbToSceneDocument(_model('dash'));
    final primitive = flattenSceneMeshes(document).single;
    // Posed vertices are in world space already.
    expect(primitive.transform.isIdentity(), isTrue);
    final positions = primitive.mesh.positions;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    for (var i = 1; i < positions.length; i += 3) {
      if (positions[i] < minY) minY = positions[i];
      if (positions[i] > maxY) maxY = positions[i];
    }
    // The character stands upright on the ground, a meter or two tall.
    expect(minY, closeTo(0, 0.2));
    expect(maxY, inInclusiveRange(0.5, 3));
  });
}
