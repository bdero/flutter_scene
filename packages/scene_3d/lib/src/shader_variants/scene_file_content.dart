/// Reads from a scene file what decides the shaders its content draws with:
/// the features of its materials and the lights and probes it carries. Pure,
/// over bytes, so the link hook and its tests share it.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:scene_3d/src/importer/src/gltf/glb.dart';
import 'package:scene_3d/src/importer/src/gltf/parser.dart';
import 'package:scene_3d/src/importer/src/gltf/types.dart';
import 'package:scene_3d/src/shader_variants/material_feature_rules.dart';
import 'package:scene_3d/src/shader_variants/scene_entry_points.dart';

/// What one scene file holds.
final class SceneFileContent {
  SceneFileContent({
    required this.physicallyBasedFeatures,
    required this.entryPoints,
  });

  /// The feature names each physically based material in the file is
  /// defined with when it loads.
  final List<List<String>> physicallyBasedFeatures;

  /// The [SceneEntryPoint]s the file's own components stand for.
  final Set<String> entryPoints;
}

/// The content of the scene file at [path] holding [bytes], or null when it
/// is not a kind this reads or it refers to content in other files.
SceneFileContent? readSceneFileContent(String path, Uint8List bytes) {
  final lower = path.toLowerCase();
  try {
    if (lower.endsWith('.glb')) return _gltf(parseGlb(bytes).json);
    if (lower.endsWith('.gltf')) {
      return _gltf((jsonDecode(utf8.decode(bytes)) as Map).cast());
    }
    if (lower.endsWith('.fsceneb')) return _document(readFsceneb(bytes));
    if (lower.endsWith('.fscene')) {
      return _document(readFscene(utf8.decode(bytes)));
    }
  } catch (_) {
    // Unreadable here means unreadable to the plan, not a failed build. The
    // importer reports a broken file when it loads.
  }
  return null;
}

SceneFileContent _gltf(Map<String, Object?> json) {
  final document = parseGltfJson(json);
  return SceneFileContent(
    physicallyBasedFeatures: [
      for (final material in document.materials)
        if (!material.unlit) _gltfFeatures(material),
    ],
    entryPoints: {
      for (final light in document.lights)
        switch (light.type) {
          'directional' => SceneEntryPoint.directionalLight,
          'point' => SceneEntryPoint.pointLight,
          _ => SceneEntryPoint.spotLight,
        },
    },
  );
}

// TODO(animated-material-features): add the features a file's animation
// tracks target, as the runtime does when it binds one.
List<String> _gltfFeatures(GltfMaterial material) =>
    importedPhysicallyBasedFeatures(
      specularTextures:
          material.specular?.texture != null ||
          material.specular?.colorTexture != null,
      clearcoat: material.clearcoat?.factor ?? 0.0,
      sheen: material.sheen?.colorFactor.any((c) => c != 0.0) ?? false,
      transmission: material.transmission?.factor ?? 0.0,
      diffuseTransmission: material.diffuseTransmission?.factor ?? 0.0,
      iridescence: material.iridescence?.factor ?? 0.0,
      anisotropy: material.anisotropy?.strength ?? 0.0,
    );

// The entry point each scene component type stands for.
const Map<String, String> _componentEntryPoints = {
  'directionalLight': SceneEntryPoint.directionalLight,
  'pointLight': SceneEntryPoint.pointLight,
  'spotLight': SceneEntryPoint.spotLight,
  'rectAreaLight': SceneEntryPoint.areaLight,
  'reflectionProbe': SceneEntryPoint.reflectionProbe,
  'environmentVolume': SceneEntryPoint.environmentSettings,
  'irradianceVolume': SceneEntryPoint.globalIllumination,
};

SceneFileContent? _document(SceneDocument document) {
  final entryPoints = <String>{};
  for (final node in document.nodes.values) {
    // A prefab's content is in another file.
    // TODO(shader-variants-prefabs): follow prefab and streamed subtree
    // sources instead of giving up on the file.
    if (node.instance != null) return null;
    for (final component in node.components) {
      final entryPoint = _componentEntryPoints[component.type];
      if (entryPoint != null) entryPoints.add(entryPoint);
    }
  }
  final features = <List<String>>[];
  for (final resource in document.resources.values) {
    if (resource is! MaterialResource) continue;
    if (resource.type != 'physicallyBased' && resource.type != 'physical') {
      continue;
    }
    final p = resource.properties;
    double number(String key) => switch (p[key]) {
      DoubleValue(:final value) => value,
      IntValue(:final value) => value.toDouble(),
      _ => 0.0,
    };
    final sheen = p['sheenColor'];
    final listed = p['features'];
    features.add(
      {
        ...importedPhysicallyBasedFeatures(
          specularTextures:
              p['specularTexture'] is ResourceRefValue ||
              p['specularColorTexture'] is ResourceRefValue,
          clearcoat: number('clearcoat'),
          sheen:
              sheen is ColorValue &&
              (sheen.r != 0.0 || sheen.g != 0.0 || sheen.b != 0.0),
          transmission: number('transmission'),
          diffuseTransmission: number('diffuseTransmission'),
          iridescence: number('iridescence'),
          anisotropy: number('anisotropy'),
          parallaxScale: number('parallaxScale'),
          triplanarScale: number('triplanarScale'),
        ),
        if (listed is StringValue)
          for (final name in listed.value.split(','))
            if (name.trim().isNotEmpty) name.trim(),
      }.toList(),
    );
  }
  return SceneFileContent(
    physicallyBasedFeatures: features,
    entryPoints: entryPoints,
  );
}
