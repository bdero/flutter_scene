@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_shaders.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/material_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/parallax_shaders.dart'
    show isParallaxEntryName;
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _manifest(String bundle) =>
    jsonDecode(File('shaders/$bundle.shaderbundle.json').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  test('text and 2D entries live in the canvas bundle only', () {
    final canvas = _manifest('canvas');
    for (final bundle in ['base', 'parallax', 'compute']) {
      expect(
        _manifest(bundle).keys.where(isCanvasEntryName),
        isEmpty,
        reason: 'the $bundle bundle would be routed to the canvas one',
      );
    }
    expect(canvas.keys.where((name) => !isCanvasEntryName(name)), isEmpty);
    expect(canvas.keys.where(isParallaxEntryName), isEmpty);
    expect(
      canvas.keys,
      containsAll([
        'CanvasQuadVertex',
        'TextVertex',
        'UnlitTextFragment',
        'StandardTextFragment',
      ]),
    );
  });

  test('a build can leave the canvas out', () {
    expect(parseCompiledOutMaterialFeatures({'canvas': false}), {
      MaterialFeature.canvas,
    });
    expect(parseCompiledOutMaterialFeatures({'canvas': true}), isEmpty);
    expect(MaterialFeature.canvas.markerEntryName, 'MaterialFeatureOffCanvas');
  });

  test('a build without the canvas leaves out the physical text twins', () {
    final compiled = compileFmat(
      File('assets/materials/physical_opaque.fmat').readAsStringSync(),
      fileName: 'physical_opaque.fmat',
    );
    expect(compiled.material.text, isTrue);
    bool hasText(Map<String, String> variants) =>
        variants.keys.any((name) => name.startsWith('PhysicalOpaqueText'));
    expect(
      hasText(
        emitFragmentShaderVariants(compiled, generateShadowVariant: true),
      ),
      isTrue,
    );
    expect(
      hasText(
        emitFragmentShaderVariants(
          compiled,
          generateShadowVariant: true,
          generateTextVariant: false,
        ),
      ),
      isFalse,
    );
  });
}
