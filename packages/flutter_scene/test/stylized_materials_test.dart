@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat_emitter.dart' show lightingHooksIn;
// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/material_features.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/shader_variants/engine_sources.dart';

import 'support/engine_root_io.dart';

FmatCompilation _compile(String sourcePath) {
  final path = sourcePath.substring('packages/scene_3d/'.length);
  return compileFmat(File(path).readAsStringSync(), fileName: path);
}

void main() {
  enterEngineRoot();

  test('every stylized source parses to a surface material', () {
    final names = <String>{};
    for (final source in stylizedSourcePaths) {
      final material = _compile(source).material;
      expect(material.domain, FmatDomain.surface, reason: source);
      names.add(material.name);
    }
    expect(names, {
      'Toon',
      'ToonOutline',
      'Matcap',
      'NormalDebug',
      'DepthDebug',
    });
  });

  test('toon is lit through its own light hook', () {
    final toon = _compile(toonSourcePath).material;
    expect(toon.shadingModel, FmatShadingModel.lit);
    expect(lightingHooksIn(toon.fragmentSource), hasLength(3));
    final parameters = {for (final p in toon.parameters) p.name};
    expect(
      parameters,
      containsAll(<String>[
        'base_color',
        'base_color_texture',
        'ramp_texture',
        'ramp_mix',
        'band_count',
        'band_softness',
        'specular_color',
        'specular_size',
        'rim_color',
        'rim_strength',
        'rim_width',
        'ambient_strength',
        'reflection_strength',
      ]),
    );
  });

  test('the outline is an unlit hull of front-culled faces', () {
    final outline = _compile(toonOutlineSourcePath).material;
    expect(outline.shadingModel, FmatShadingModel.unlit);
    expect(outline.culling, FmatCulling.front);
    expect(outline.vertexSource, isNotNull);
  });

  test('matcap and the debug materials take no scene lighting', () {
    for (final source in [
      matcapSourcePath,
      normalDebugSourcePath,
      depthDebugSourcePath,
    ]) {
      final material = _compile(source).material;
      expect(material.shadingModel, FmatShadingModel.unlit, reason: source);
      expect(material.engineInputs, isEmpty, reason: source);
    }
  });

  test('every stylized source is a file of the engine package', () {
    for (final source in stylizedSourcePaths) {
      final path = source.substring('packages/scene_3d/'.length);
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });

  test('material_features can leave the stylized bundle out', () {
    expect(
      parseCompiledOutMaterialFeatures(
        jsonDecode('{"stylized": false}') as Map,
      ),
      {MaterialFeature.stylized},
    );
    expect(
      MaterialFeature.stylized.markerEntryName,
      'MaterialFeatureOffStylized',
    );
  });
}
