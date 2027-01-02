/// Binds `material.<key>` animation tracks to the live materials of a node's
/// mesh.
///
/// Material properties are not component properties: materials are resources
/// realized into live [Material] objects hanging off mesh primitives, so they
/// need their own binder rather than the component registry's. The key
/// vocabulary matches the one the editor's material section and
/// `setMaterialProperties` already use.
///
/// Every primitive of the node's mesh is driven, and a material shared by
/// several nodes is shared here too. The editor makes a material unique
/// before keying it for exactly that reason.
library;

import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/animation.dart' as engine;
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/physically_based_material.dart';
import 'package:scene_3d/src/material/unlit_material.dart';
import 'package:scene_3d/src/node.dart';

/// The `material.` property prefix animation tracks address materials with.
const String materialPropertyPrefix = 'material.';

/// The animatable material keys, and whether each blends continuously.
/// Discrete keys (a bool or an enum name) ride a stepped lane.
const Set<String> continuousMaterialKeys = {
  'baseColor',
  'emissive',
  'metallic',
  'roughness',
  'emissiveStrength',
  'alphaCutoff',
};

/// The material keys carried as opaque stepped values.
const Set<String> discreteMaterialKeys = {'doubleSided', 'alphaMode'};

/// Whether [key] names an animatable material property.
bool isAnimatableMaterialKey(String key) =>
    continuousMaterialKeys.contains(key) || discreteMaterialKeys.contains(key);

Vector4? _readColor(Material material, String key) => switch (material) {
  PhysicallyBasedMaterial() =>
    key == 'baseColor' ? material.baseColorFactor : material.emissiveFactor,
  UnlitMaterial() => key == 'baseColor' ? material.baseColorFactor : null,
  _ => null,
};

double? _readScalar(Material material, String key) {
  if (material is! PhysicallyBasedMaterial) return null;
  return switch (key) {
    'metallic' => material.metallicFactor,
    'roughness' => material.roughnessFactor,
    'emissiveStrength' => material.emissiveStrength,
    'alphaCutoff' => material.alphaCutoff,
    _ => null,
  };
}

void _writeColor(Material material, String key, Vector4 value) {
  if (material is PhysicallyBasedMaterial) {
    if (key == 'baseColor') {
      material.baseColorFactor = value;
    } else {
      material.emissiveFactor = value;
    }
  } else if (material is UnlitMaterial && key == 'baseColor') {
    material.baseColorFactor = value;
  }
}

void _writeScalar(Material material, String key, double value) {
  if (material is! PhysicallyBasedMaterial) return;
  switch (key) {
    case 'metallic':
      material.metallicFactor = value;
    case 'roughness':
      material.roughnessFactor = value;
    case 'emissiveStrength':
      material.emissiveStrength = value;
    case 'alphaCutoff':
      material.alphaCutoff = value;
  }
}

void _writeDiscrete(Material material, String key, Object value) {
  switch (key) {
    case 'doubleSided':
      if (value is bool) material.doubleSided = value;
    case 'alphaMode':
      if (material is! PhysicallyBasedMaterial || value is! String) return;
      for (final mode in AlphaMode.values) {
        if (mode.name == value) {
          material.alphaMode = mode;
          return;
        }
      }
  }
}

/// The live materials driven by tracks on [node], in primitive order.
List<Material> nodeMaterials(Node node) => [
  for (final primitive in node.mesh?.primitives ?? const []) primitive.material,
];

/// A binder for `material.<key>` tracks. Compose it after the component
/// binder; it returns null for anything that is not a material path.
engine.AnimationPropertyBinder materialPropertyBinder() {
  return (Node node, String property, engine.TrackValueKind kind) {
    if (!property.startsWith(materialPropertyPrefix)) return null;
    final key = property.substring(materialPropertyPrefix.length);
    if (!isAnimatableMaterialKey(key)) return null;
    final materials = nodeMaterials(node);
    if (materials.isEmpty) return null;

    if (kind == engine.TrackValueKind.discrete) {
      if (!discreteMaterialKeys.contains(key)) return null;
      return engine.AnimationPropertyHandle.discrete(
        write: (value) {
          for (final material in materials) {
            _writeDiscrete(material, key, value);
          }
        },
      );
    }
    if (!continuousMaterialKeys.contains(key)) return null;

    final isColor =
        kind == engine.TrackValueKind.color ||
        kind == engine.TrackValueKind.vec4;
    if (isColor) {
      return engine.AnimationPropertyHandle.numeric(
        readRest: (out) {
          final rest = _readColor(materials.first, key) ?? Vector4.zero();
          out[0] = rest.x;
          out[1] = rest.y;
          out[2] = rest.z;
          out[3] = rest.w;
        },
        write: (value) {
          final color = Vector4(value[0], value[1], value[2], value[3]);
          for (final material in materials) {
            _writeColor(material, key, color);
          }
        },
      );
    }
    return engine.AnimationPropertyHandle.numeric(
      readRest: (out) => out[0] = _readScalar(materials.first, key) ?? 0,
      write: (value) {
        for (final material in materials) {
          _writeScalar(material, key, value[0]);
        }
      },
    );
  };
}

/// The rest value of material [key] on [node], in the shape
/// `animationReadValue` uses (a `double`, a [Vector4], a `bool`, or a
/// `String`), or null when the key does not apply.
Object? readMaterialValue(Node node, String key) {
  final materials = nodeMaterials(node);
  if (materials.isEmpty) return null;
  final material = materials.first;
  if (key == 'doubleSided') return material.doubleSided;
  if (key == 'alphaMode') {
    return material is PhysicallyBasedMaterial ? material.alphaMode.name : null;
  }
  if (key == 'baseColor' || key == 'emissive') {
    return _readColor(material, key)?.clone();
  }
  return _readScalar(material, key);
}
