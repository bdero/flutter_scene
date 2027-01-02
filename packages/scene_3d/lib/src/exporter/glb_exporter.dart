/// Writes a [SceneDocument] as a binary glTF 2.0 file.
///
/// The container layout follows the glTF 2.0 specification, section 4.4
/// "GLB File Format". The writer is the inverse of the offline glTF
/// importer, so importing what it writes yields the document it was given
/// wherever glTF can carry the content.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../importer/src/gltf/animation_pointer.dart'
    show gltfMaterialPointerSuffix;
import '../importer/src/gltf/glb.dart' show writeGlb;
import 'document_geometry.dart';
import 'document_texture.dart';

/// Receives a note about content an export could not carry.
/// {@category Assets and loading}
typedef SceneExportWarningCallback = void Function(String message);

/// Settings for [exportGlb].
/// {@category Assets and loading}
class GlbExportOptions {
  /// Creates export settings.
  const GlbExportOptions({
    this.generator = 'Flutter Scene',
    this.copyright,
    this.pngCompressionLevel = 6,
  });

  /// The `asset.generator` string written to the file.
  final String generator;

  /// The `asset.copyright` string, left out when null.
  final String? copyright;

  /// The deflate level textures are compressed with, 0 through 9. Lower is
  /// faster and larger.
  final int pngCompressionLevel;
}

/// Writes [document] as a `.glb` file and returns its bytes.
///
/// Nodes, meshes, skins, morph targets, animations, materials and textures
/// are written, along with the extensions the importer reads back, punctual
/// lights, node visibility, material variants, GPU instancing, texture
/// transforms, animation pointers, and the physical material extensions.
/// Textures are embedded as PNG. The document's payloads must be loaded.
///
/// Content glTF has no form for is left out and reported through
/// [onWarning], which prints when absent. That covers custom shader
/// materials, prefab instances that were not composed, cameras, physics and
/// every other engine component, and the stage's render settings.
///
/// Throws a [SceneExportException] when a geometry cannot be read.
/// {@category Assets and loading}
Uint8List exportGlb(
  SceneDocument document, {
  GlbExportOptions options = const GlbExportOptions(),
  SceneExportWarningCallback? onWarning,
}) => _GlbExport(document, options, onWarning ?? sceneLog).build();

const int _kArrayBuffer = 34962;
const int _kElementArrayBuffer = 34963;

const int _kUnsignedByte = 5121;
const int _kUnsignedShort = 5123;
const int _kUnsignedInt = 5125;
const int _kFloat = 5126;

// Component types the exporter leaves out without a note, since they carry
// nothing a glTF file would show. A player's clips are written as the
// file's animations, whichever node holds the player.
const _silentComponents = {'materialsVariants', 'animationPlayer'};

class _GlbExport {
  _GlbExport(this.document, this.options, this.warn);

  final SceneDocument document;
  final GlbExportOptions options;
  final SceneExportWarningCallback warn;

  final BytesBuilder _bin = BytesBuilder();
  final List<Map<String, Object?>> _bufferViews = [];
  final List<Map<String, Object?>> _accessors = [];
  final Set<String> _extensionsUsed = {};
  final Set<String> _warned = {};

  final Map<LocalId, int> _nodeIndex = {};
  final Map<LocalId, int> _textureIndex = {};
  final Map<LocalId, int> _materialIndex = {};
  final Map<LocalId, int> _skinIndex = {};
  final Map<LocalId, _Primitive> _primitives = {};
  final List<Map<String, Object?>> _lights = [];
  final Map<int, int> _nodeLight = {};

  void _warnOnce(String message) {
    if (_warned.add(message)) warn(message);
  }

  Uint8List build() {
    final nodeSpecs = document.nodes.values.toList();
    for (var i = 0; i < nodeSpecs.length; i++) {
      _nodeIndex[nodeSpecs[i].id] = i;
    }

    final images = <Map<String, Object?>>[];
    final textures = <Map<String, Object?>>[];
    for (final resource in document.resources.values) {
      if (resource is! TextureResource) continue;
      final image = _image(resource);
      if (image == null) continue;
      _textureIndex[resource.id] = textures.length;
      textures.add({'source': images.length});
      images.add(image);
    }

    final materials = <Map<String, Object?>>[];
    for (final resource in document.resources.values) {
      if (resource is! MaterialResource) continue;
      if (_isDefaultMaterial(resource)) continue;
      _materialIndex[resource.id] = materials.length;
      materials.add(_material(resource));
    }

    final variants = _collectVariants();

    // Meshes, one per distinct list of geometry and material pairs, ordered
    // by where their first geometry sits among the resources so that an
    // import allocates in the order the source document did.
    final resourceOrder = <LocalId, int>{};
    for (final id in document.resources.keys) {
      resourceOrder[id] = resourceOrder.length;
    }
    final meshKeys = <String, _MeshUse>{};
    final nodeMesh = <int, _MeshUse>{};
    final nodeWeights = <int, ListValue>{};
    final nodeInstances = <int, LocalId>{};
    for (var i = 0; i < nodeSpecs.length; i++) {
      final use = _meshUse(nodeSpecs[i], i, nodeInstances, nodeWeights);
      if (use == null) continue;
      final shared = nodeMesh[i] = meshKeys.putIfAbsent(use.key, () => use);
      // Variant mappings live on the mesh, so the first node that binds any
      // sets them for every node sharing it.
      final bound = variants.byNode[nodeSpecs[i].id];
      if (bound != null && shared.variantMappings.isEmpty) {
        for (final entry in bound.entries) {
          final byMaterial = <int, List<int>>{};
          for (final slot in entry.value.entries) {
            final material = _materialIndex[slot.value];
            if (material == null) continue;
            byMaterial.putIfAbsent(material, () => []).add(slot.key);
          }
          shared.variantMappings[entry.key] = [
            for (final mapping in byMaterial.entries)
              {'material': mapping.key, 'variants': mapping.value..sort()},
          ];
        }
      }
    }
    final meshUses = meshKeys.values.toList()
      ..sort(
        (a, b) => (resourceOrder[a.pairs.first.$1] ?? 0).compareTo(
          resourceOrder[b.pairs.first.$1] ?? 0,
        ),
      );
    final meshes = <Map<String, Object?>>[];
    for (final use in meshUses) {
      use.index = meshes.length;
      meshes.add(_mesh(use));
    }

    final skins = <Map<String, Object?>>[];
    final extraNodes = <Map<String, Object?>>[];
    for (final skin in document.skins.values) {
      _skinIndex[skin.id] = skins.length;
      skins.add(_skin(skin, nodeSpecs.length, extraNodes));
    }

    final nodes = <Map<String, Object?>>[];
    for (var i = 0; i < nodeSpecs.length; i++) {
      nodes.add(
        _node(nodeSpecs[i], i, nodeMesh[i], nodeWeights[i], nodeInstances[i]),
      );
    }
    nodes.addAll(extraNodes);

    final animations = [
      for (final resource in document.resources.values)
        if (resource is AnimationClipResource) ?_animation(resource, nodeSpecs),
    ];

    final roots = [
      for (final id in document.roots) ?_nodeIndex[id],
      for (var i = 0; i < extraNodes.length; i++) nodeSpecs.length + i,
    ];

    final extensions = <String, Object?>{
      if (_lights.isNotEmpty) 'KHR_lights_punctual': {'lights': _lights},
      if (variants.names.isNotEmpty)
        'KHR_materials_variants': {
          'variants': [
            for (final name in variants.names) {'name': name},
          ],
        },
    };
    if (variants.names.isNotEmpty) {
      _extensionsUsed.add('KHR_materials_variants');
    }

    final binary = _bin.toBytes();
    final json = <String, Object?>{
      'asset': {
        'version': '2.0',
        'generator': options.generator,
        if (options.copyright != null) 'copyright': options.copyright,
      },
      if (_extensionsUsed.isNotEmpty)
        'extensionsUsed': _extensionsUsed.toList()..sort(),
      if (extensions.isNotEmpty) 'extensions': extensions,
      'scene': 0,
      'scenes': [
        {'nodes': roots},
      ],
      if (nodes.isNotEmpty) 'nodes': nodes,
      if (meshes.isNotEmpty) 'meshes': meshes,
      if (materials.isNotEmpty) 'materials': materials,
      if (textures.isNotEmpty) 'textures': textures,
      if (images.isNotEmpty) 'images': images,
      if (skins.isNotEmpty) 'skins': skins,
      if (animations.isNotEmpty) 'animations': animations,
      if (_accessors.isNotEmpty) 'accessors': _accessors,
      if (_bufferViews.isNotEmpty) 'bufferViews': _bufferViews,
      if (binary.isNotEmpty)
        'buffers': [
          {'byteLength': binary.length},
        ],
    };
    return writeGlb(utf8.encode(jsonEncode(json)), binary);
  }

  // ---------------------------------------------------------------- binary

  int _view(Uint8List bytes, {int? target}) {
    while (_bin.length % 4 != 0) {
      _bin.addByte(0);
    }
    _bufferViews.add({
      'buffer': 0,
      'byteOffset': _bin.length,
      'byteLength': bytes.length,
      'target': ?target,
    });
    _bin.add(bytes);
    return _bufferViews.length - 1;
  }

  // Accessors written with a `share` group, by a hash of their content, so
  // channels that repeat a timeline or a curve point at one copy. Groups
  // keep an input and an output with the same bytes apart, since one
  // accessor may not serve as both.
  final Map<(String, int), List<(int, int, Uint8List)>> _sharedAccessors = {};

  int _floatAccessor(
    Float32List values,
    int components, {
    bool bounds = false,
    String? share,
    int? target,
  }) {
    final bytes = Uint8List(values.length * 4);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < values.length; i++) {
      data.setFloat32(i * 4, values[i], Endian.little);
    }
    List<(int, int, Uint8List)>? bucket;
    if (share != null) {
      // Small multiplier, so the product stays exact in the web's integers.
      var hash = bytes.length;
      for (final byte in bytes) {
        hash = ((hash * 31) ^ byte) & 0x3fffffff;
      }
      bucket = _sharedAccessors.putIfAbsent((share, hash), () => []);
      for (final (index, width, existing) in bucket) {
        if (width == components && _sameBytes(existing, bytes)) return index;
      }
    }
    final count = values.length ~/ components;
    final accessor = <String, Object?>{
      'bufferView': _view(bytes, target: target),
      'componentType': _kFloat,
      'count': count,
      'type': _typeName(components),
    };
    if (bounds && count > 0) {
      final min = List<double>.filled(components, double.infinity);
      final max = List<double>.filled(components, double.negativeInfinity);
      for (var i = 0; i < values.length; i++) {
        final c = i % components;
        final v = values[i];
        if (v < min[c]) min[c] = v;
        if (v > max[c]) max[c] = v;
      }
      accessor['min'] = [for (final v in min) _number(v)];
      accessor['max'] = [for (final v in max) _number(v)];
    }
    _accessors.add(accessor);
    bucket?.add((_accessors.length - 1, components, bytes));
    return _accessors.length - 1;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  int _integerAccessor(
    List<int> values,
    int components,
    int componentType, {
    int? target,
  }) {
    final width = switch (componentType) {
      _kUnsignedByte => 1,
      _kUnsignedShort => 2,
      _ => 4,
    };
    final bytes = Uint8List(values.length * width);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < values.length; i++) {
      switch (width) {
        case 1:
          data.setUint8(i, values[i]);
        case 2:
          data.setUint16(i * 2, values[i], Endian.little);
        default:
          data.setUint32(i * 4, values[i], Endian.little);
      }
    }
    _accessors.add({
      'bufferView': _view(bytes, target: target),
      'componentType': componentType,
      'count': values.length ~/ components,
      'type': _typeName(components),
    });
    return _accessors.length - 1;
  }

  static String _typeName(int components) => switch (components) {
    1 => 'SCALAR',
    2 => 'VEC2',
    3 => 'VEC3',
    4 => 'VEC4',
    16 => 'MAT4',
    _ => throw ArgumentError.value(components, 'components'),
  };

  // JSON has no form for a value that is not finite.
  num _number(double value) => value.isFinite ? value : 0;

  // -------------------------------------------------------------- textures

  Map<String, Object?>? _image(TextureResource texture) {
    final asset = texture.asset;
    if (asset != null) return {'uri': asset.key};
    final pixels = decodeDocumentTexture(document, texture, warn);
    if (pixels == null) return null;
    return {
      'bufferView': _view(
        encodeTexturePng(pixels, level: options.pngCompressionLevel),
      ),
      'mimeType': 'image/png',
    };
  }

  // ------------------------------------------------------------- materials

  // The material the importer makes for a primitive that names none. Left
  // out of the file, so the primitive names none again.
  static bool _isDefaultMaterial(MaterialResource material) =>
      material.type == 'physicallyBased' &&
      material.properties.isEmpty &&
      material.name.isEmpty &&
      material.asset == null;

  Map<String, Object?> _material(MaterialResource material) {
    final p = material.properties;
    double? number(String key) => switch (p[key]) {
      DoubleValue(:final value) => value,
      IntValue(:final value) => value.toDouble(),
      _ => null,
    };
    List<num>? rgb(String key) => switch (p[key]) {
      ColorValue(:final r, :final g, :final b) => [
        _number(r),
        _number(g),
        _number(b),
      ],
      _ => null,
    };
    bool isColor(String key, double value) => switch (p[key]) {
      ColorValue(:final r, :final g, :final b) =>
        r == value && g == value && b == value,
      _ => true,
    };

    Map<String, Object?>? texture(String key) {
      final ref = p[key];
      if (ref is! ResourceRefValue) return null;
      final index = _textureIndex[ref.id];
      if (index == null) return null;
      final info = <String, Object?>{'index': index};
      final transform = p['${key}Transform'];
      if (transform is! MapValue) return info;
      final values = transform.values;
      final offset = values['offset'];
      final scale = values['scale'];
      final rotation = values['rotation'];
      final texCoord = values['texCoord'];
      final ox = offset is Vec2Value ? offset.value.x : 0.0;
      final oy = offset is Vec2Value ? offset.value.y : 0.0;
      final sx = scale is Vec2Value ? scale.value.x : 1.0;
      final sy = scale is Vec2Value ? scale.value.y : 1.0;
      final r = rotation is DoubleValue ? rotation.value : 0.0;
      final set = texCoord is IntValue ? texCoord.value : 0;
      if (set != 0) info['texCoord'] = set;
      final identity = ox == 0 && oy == 0 && sx == 1 && sy == 1 && r == 0;
      // A map with coordinate set 0 can only have come from the extension.
      if (!identity || set == 0) {
        _extensionsUsed.add('KHR_texture_transform');
        info['extensions'] = {
          'KHR_texture_transform': {
            if (ox != 0 || oy != 0) 'offset': [_number(ox), _number(oy)],
            if (r != 0) 'rotation': _number(r),
            if (sx != 1 || sy != 1) 'scale': [_number(sx), _number(sy)],
          },
        };
      }
      return info;
    }

    final out = <String, Object?>{
      if (material.name.isNotEmpty) 'name': material.name,
    };
    final extensions = <String, Object?>{};
    void extension(String name, Map<String, Object?> body) {
      extensions[name] = body;
      _extensionsUsed.add(name);
    }

    if (material.type == 'fmat') {
      warn(
        'Material "${material.name}" uses a custom shader '
        '(${material.asset?.key}), which glTF cannot carry. It is written as '
        'a default material.',
      );
      return out;
    }
    if (material.type != 'physicallyBased' &&
        material.type != 'physical' &&
        material.type != 'unlit') {
      warn(
        'Material "${material.name}" has unknown type "${material.type}" and '
        'is written as a default material.',
      );
      return out;
    }

    final pbr = <String, Object?>{};
    final base = p['baseColor'];
    if (base is ColorValue &&
        (base.r != 1 || base.g != 1 || base.b != 1 || base.a != 1)) {
      pbr['baseColorFactor'] = [
        _number(base.r),
        _number(base.g),
        _number(base.b),
        _number(base.a),
      ];
    }
    final baseTexture = texture('baseColorTexture');
    if (baseTexture != null) pbr['baseColorTexture'] = baseTexture;

    final unlit = material.type == 'unlit';
    if (unlit) {
      extension('KHR_materials_unlit', {});
    } else {
      // The engine's own defaults apply where the document is silent, which
      // differ from glTF's, so both factors are always considered.
      final metallic = number('metallic') ?? 0.0;
      final roughness = number('roughness') ?? 0.5;
      if (metallic != 1) pbr['metallicFactor'] = _number(metallic);
      if (roughness != 1) pbr['roughnessFactor'] = _number(roughness);
      final mr = texture('metallicRoughnessTexture');
      if (mr != null) pbr['metallicRoughnessTexture'] = mr;
    }
    // Written even when empty, since a material with no such object imports
    // with the engine's factors and not glTF's.
    out['pbrMetallicRoughness'] = pbr;

    if (!unlit) {
      final normal = texture('normalTexture');
      if (normal != null) {
        final scale = number('normalScale');
        if (scale != null) normal['scale'] = _number(scale);
        out['normalTexture'] = normal;
      }
      final occlusion = texture('occlusionTexture');
      if (occlusion != null) {
        final strength = number('occlusionStrength') ?? 1.0;
        if (strength != 1) occlusion['strength'] = _number(strength);
        out['occlusionTexture'] = occlusion;
      }
      final emissiveTexture = texture('emissiveTexture');
      if (emissiveTexture != null) out['emissiveTexture'] = emissiveTexture;
      if (!isColor('emissive', 0)) out['emissiveFactor'] = rgb('emissive');
    }

    final alphaMode = switch (p['alphaMode']) {
      StringValue(:final value) => value.toUpperCase(),
      _ => 'OPAQUE',
    };
    if (alphaMode == 'MASK' || alphaMode == 'BLEND') {
      out['alphaMode'] = alphaMode;
    }
    final cutoff = number('alphaCutoff') ?? 0.5;
    if (cutoff != 0.5) out['alphaCutoff'] = _number(cutoff);
    if (p['doubleSided'] case BoolValue(value: true)) out['doubleSided'] = true;

    if (!unlit) {
      final emissiveStrength = number('emissiveStrength') ?? 1.0;
      if (emissiveStrength != 1) {
        extension('KHR_materials_emissive_strength', {
          'emissiveStrength': _number(emissiveStrength),
        });
      }
      final ior = number('ior') ?? 1.5;
      if (ior != 1.5) extension('KHR_materials_ior', {'ior': _number(ior)});
      final dispersion = number('dispersion') ?? 0.0;
      if (dispersion != 0) {
        extension('KHR_materials_dispersion', {
          'dispersion': _number(dispersion),
        });
      }

      final anisotropy = number('anisotropy') ?? 0.0;
      final anisotropyRotation = number('anisotropyRotation') ?? 0.0;
      final anisotropyTexture = texture('anisotropyTexture');
      if (anisotropy != 0 ||
          anisotropyRotation != 0 ||
          anisotropyTexture != null) {
        extension('KHR_materials_anisotropy', {
          if (anisotropy != 0) 'anisotropyStrength': _number(anisotropy),
          if (anisotropyRotation != 0)
            'anisotropyRotation': _number(anisotropyRotation),
          'anisotropyTexture': ?anisotropyTexture,
        });
      }

      final clearcoat = number('clearcoat') ?? 0.0;
      final clearcoatRoughness = number('clearcoatRoughness') ?? 0.0;
      final clearcoatTexture = texture('clearcoatTexture');
      final clearcoatRoughnessTexture = texture('clearcoatRoughnessTexture');
      final clearcoatNormal = texture('clearcoatNormalTexture');
      if (clearcoatNormal != null) {
        if (p['clearcoatNormalScale'] case Vec2Value(:final value)) {
          clearcoatNormal['scale'] = _number(value.x);
        }
      }
      if (clearcoat != 0 ||
          clearcoatRoughness != 0 ||
          clearcoatTexture != null ||
          clearcoatRoughnessTexture != null ||
          clearcoatNormal != null) {
        extension('KHR_materials_clearcoat', {
          if (clearcoat != 0) 'clearcoatFactor': _number(clearcoat),
          'clearcoatTexture': ?clearcoatTexture,
          if (clearcoatRoughness != 0)
            'clearcoatRoughnessFactor': _number(clearcoatRoughness),
          'clearcoatRoughnessTexture': ?clearcoatRoughnessTexture,
          'clearcoatNormalTexture': ?clearcoatNormal,
        });
      }

      final diffuseTransmission = number('diffuseTransmission') ?? 0.0;
      final diffuseTransmissionTexture = texture('diffuseTransmissionTexture');
      final diffuseTransmissionColorTexture = texture(
        'diffuseTransmissionColorTexture',
      );
      if (diffuseTransmission != 0 ||
          !isColor('diffuseTransmissionColor', 1) ||
          diffuseTransmissionTexture != null ||
          diffuseTransmissionColorTexture != null) {
        extension('KHR_materials_diffuse_transmission', {
          if (diffuseTransmission != 0)
            'diffuseTransmissionFactor': _number(diffuseTransmission),
          'diffuseTransmissionTexture': ?diffuseTransmissionTexture,
          if (!isColor('diffuseTransmissionColor', 1))
            'diffuseTransmissionColorFactor': rgb('diffuseTransmissionColor'),
          'diffuseTransmissionColorTexture': ?diffuseTransmissionColorTexture,
        });
      }

      final iridescence = number('iridescence') ?? 0.0;
      final iridescenceIor = number('iridescenceIor') ?? 1.3;
      final thicknessMinimum = number('iridescenceThicknessMinimum') ?? 100.0;
      final thicknessMaximum = number('iridescenceThicknessMaximum') ?? 400.0;
      final iridescenceTexture = texture('iridescenceTexture');
      final iridescenceThicknessTexture = texture(
        'iridescenceThicknessTexture',
      );
      if (iridescence != 0 ||
          iridescenceTexture != null ||
          iridescenceThicknessTexture != null) {
        extension('KHR_materials_iridescence', {
          if (iridescence != 0) 'iridescenceFactor': _number(iridescence),
          'iridescenceTexture': ?iridescenceTexture,
          if (iridescenceIor != 1.3) 'iridescenceIor': _number(iridescenceIor),
          if (thicknessMinimum != 100)
            'iridescenceThicknessMinimum': _number(thicknessMinimum),
          if (thicknessMaximum != 400)
            'iridescenceThicknessMaximum': _number(thicknessMaximum),
          'iridescenceThicknessTexture': ?iridescenceThicknessTexture,
        });
      }

      final sheenRoughness = number('sheenRoughness') ?? 0.0;
      final sheenColorTexture = texture('sheenColorTexture');
      final sheenRoughnessTexture = texture('sheenRoughnessTexture');
      if (!isColor('sheenColor', 0) ||
          sheenRoughness != 0 ||
          sheenColorTexture != null ||
          sheenRoughnessTexture != null) {
        extension('KHR_materials_sheen', {
          if (!isColor('sheenColor', 0)) 'sheenColorFactor': rgb('sheenColor'),
          'sheenColorTexture': ?sheenColorTexture,
          if (sheenRoughness != 0)
            'sheenRoughnessFactor': _number(sheenRoughness),
          'sheenRoughnessTexture': ?sheenRoughnessTexture,
        });
      }

      final specular = number('specular') ?? 1.0;
      final specularTexture = texture('specularTexture');
      final specularColorTexture = texture('specularColorTexture');
      if (specular != 1 ||
          !isColor('specularColor', 1) ||
          specularTexture != null ||
          specularColorTexture != null) {
        extension('KHR_materials_specular', {
          if (specular != 1) 'specularFactor': _number(specular),
          'specularTexture': ?specularTexture,
          if (!isColor('specularColor', 1))
            'specularColorFactor': rgb('specularColor'),
          'specularColorTexture': ?specularColorTexture,
        });
      }

      final transmission = number('transmission') ?? 0.0;
      final transmissionTexture = texture('transmissionTexture');
      if (transmission != 0 || transmissionTexture != null) {
        extension('KHR_materials_transmission', {
          if (transmission != 0) 'transmissionFactor': _number(transmission),
          'transmissionTexture': ?transmissionTexture,
        });
      }

      final thickness = number('thickness') ?? 0.0;
      final attenuationDistance = number('attenuationDistance');
      final thicknessTexture = texture('thicknessTexture');
      if (thickness != 0 ||
          attenuationDistance != null ||
          !isColor('attenuationColor', 1) ||
          thicknessTexture != null) {
        extension('KHR_materials_volume', {
          if (thickness != 0) 'thicknessFactor': _number(thickness),
          'thicknessTexture': ?thicknessTexture,
          if (attenuationDistance != null && attenuationDistance.isFinite)
            'attenuationDistance': attenuationDistance,
          if (!isColor('attenuationColor', 1))
            'attenuationColor': rgb('attenuationColor'),
        });
      }
    }

    if (extensions.isNotEmpty) out['extensions'] = extensions;
    return out;
  }

  // ---------------------------------------------------------------- meshes

  // The geometry and material pairs a node draws, as one glTF mesh. An
  // instanced node's components share a mesh when they share instance data.
  _MeshUse? _meshUse(
    NodeSpec node,
    int index,
    Map<int, LocalId> instances,
    Map<int, ListValue> nodeWeights,
  ) {
    List<(LocalId, LocalId)> pairsOf(Map<String, PropertyValue> properties) {
      final out = <(LocalId, LocalId)>[];
      void add(Map<String, PropertyValue> values) {
        final geometry = values['geometry'];
        final material = values['material'];
        if (geometry is! ResourceRefValue || material is! ResourceRefValue) {
          return;
        }
        if (document.resources[geometry.id] is! GeometryResource) return;
        out.add((geometry.id, material.id));
      }

      final primitives = properties['primitives'];
      if (primitives is ListValue) {
        for (final entry in primitives.values) {
          if (entry is MapValue) add(entry.values);
        }
      } else {
        add(properties);
      }
      return out;
    }

    final pairs = <(LocalId, LocalId)>[];
    LocalId? instancePayload;
    for (final component in node.components) {
      if (component.type == 'mesh') {
        if (pairs.isNotEmpty) {
          _warnOnce(
            'Node "${node.name}" holds more than one mesh, and only the '
            'first is exported.',
          );
          continue;
        }
        pairs.addAll(pairsOf(component.properties));
        final weights = component.properties['morphWeights'];
        if (weights is ListValue) nodeWeights[index] = weights;
      } else if (component.type == 'instancedMesh') {
        final token = component.properties['instances'];
        LocalId? payload;
        if (token is StringValue) {
          try {
            payload = LocalId.parse(token.value);
          } on FormatException {
            payload = null;
          }
        }
        if (payload == null) continue;
        if (instancePayload != null && instancePayload != payload) {
          _warnOnce(
            'Node "${node.name}" holds instanced meshes with different '
            'instance sets, and only the first set is exported.',
          );
          continue;
        }
        if (instancePayload == null && pairs.isNotEmpty) {
          _warnOnce(
            'Node "${node.name}" holds a mesh and an instanced mesh, and '
            'only the mesh is exported.',
          );
          continue;
        }
        instancePayload = payload;
        pairs.addAll(pairsOf(component.properties));
      }
    }
    if (pairs.isEmpty) return null;
    if (instancePayload != null) instances[index] = instancePayload;
    return _MeshUse(pairs);
  }

  Map<String, Object?> _mesh(_MeshUse use) {
    final primitives = <Map<String, Object?>>[];
    MorphTargetsSpec? morph;
    for (var i = 0; i < use.pairs.length; i++) {
      final (geometryId, materialId) = use.pairs[i];
      final primitive = _primitives.putIfAbsent(
        geometryId,
        () => _primitive(document.resources[geometryId]! as GeometryResource),
      );
      morph ??= primitive.morph;
      final json = <String, Object?>{
        'attributes': primitive.attributes,
        'indices': ?primitive.indices,
        'material': ?_materialIndex[materialId],
        if (primitive.mode != 4) 'mode': primitive.mode,
        if (primitive.targets.isNotEmpty) 'targets': primitive.targets,
      };
      final mappings = use.variantMappings[i];
      if (mappings != null && mappings.isNotEmpty) {
        json['extensions'] = {
          'KHR_materials_variants': {'mappings': mappings},
        };
      }
      primitives.add(json);
    }
    return {
      'primitives': primitives,
      if (morph != null && morph.defaultWeights.isNotEmpty)
        'weights': [for (final w in morph.defaultWeights) _number(w)],
      if (morph != null && morph.targetNames.isNotEmpty)
        'extras': {'targetNames': morph.targetNames},
    };
  }

  _Primitive _primitive(GeometryResource resource) {
    final geometry = readDocumentGeometry(document, resource);
    final count = geometry.vertexCount;
    final attributes = <String, Object?>{
      'POSITION': _floatAccessor(
        geometry.positions,
        3,
        bounds: true,
        target: _kArrayBuffer,
      ),
      'NORMAL': _floatAccessor(geometry.normals, 3, target: _kArrayBuffer),
    };
    // An attribute the importer would default to the same values is left
    // out, which keeps the file small and never writes a zero tangent.
    if (_anyNot(geometry.tangents, 0)) {
      attributes['TANGENT'] = _floatAccessor(
        geometry.tangents,
        4,
        target: _kArrayBuffer,
      );
    }
    if (_anyNot(geometry.texCoords, 0)) {
      attributes['TEXCOORD_0'] = _floatAccessor(
        geometry.texCoords,
        2,
        target: _kArrayBuffer,
      );
    }
    if (_anyNot(geometry.texCoords1, 0)) {
      // The second set needs the first to exist.
      attributes['TEXCOORD_0'] ??= _floatAccessor(
        geometry.texCoords,
        2,
        target: _kArrayBuffer,
      );
      attributes['TEXCOORD_1'] = _floatAccessor(
        geometry.texCoords1,
        2,
        target: _kArrayBuffer,
      );
    }
    if (_anyNot(geometry.colors, 1)) {
      attributes['COLOR_0'] = _floatAccessor(
        geometry.colors,
        4,
        target: _kArrayBuffer,
      );
    }
    final joints = geometry.joints;
    final weights = geometry.weights;
    if (joints != null && weights != null) {
      attributes['JOINTS_0'] = _integerAccessor(
        [for (final joint in joints) joint.round().clamp(0, 0xFFFF)],
        4,
        _kUnsignedShort,
        target: _kArrayBuffer,
      );
      attributes['WEIGHTS_0'] = _floatAccessor(
        weights,
        4,
        target: _kArrayBuffer,
      );
    }

    int? indices;
    final indexList = geometry.indices;
    if (indexList != null) {
      indices = _integerAccessor(
        indexList,
        1,
        geometry.indices32Bit ? _kUnsignedInt : _kUnsignedShort,
        target: _kElementArrayBuffer,
      );
    }

    final targets = <Map<String, Object?>>[];
    final morph = geometry.morphTargets;
    final deltas = geometry.morphDeltas;
    if (morph != null && deltas != null) {
      final slab = morph.targetCount * count * 3;
      final perTarget = count * 3;
      for (var t = 0; t < morph.targetCount; t++) {
        Float32List section(int index) => Float32List.sublistView(
          deltas,
          slab * index + perTarget * t,
          slab * index + perTarget * (t + 1),
        );
        var next = 1;
        targets.add({
          // Position deltas carry bounds, as the specification requires.
          'POSITION': _floatAccessor(
            section(0),
            3,
            bounds: true,
            target: _kArrayBuffer,
          ),
          if (morph.hasNormalDeltas)
            'NORMAL': _floatAccessor(section(next++), 3, target: _kArrayBuffer),
          if (morph.hasTangentDeltas)
            'TANGENT': _floatAccessor(
              section(next++),
              3,
              target: _kArrayBuffer,
            ),
        });
      }
    }

    final mode = switch (geometry.topology) {
      'point' => 0,
      'line' => 1,
      'lineStrip' => 3,
      'triangleStrip' => 5,
      _ => 4,
    };
    return _Primitive(attributes, indices, mode, targets, morph);
  }

  static bool _anyNot(Float32List values, double expected) {
    for (final value in values) {
      if (value != expected) return true;
    }
    return false;
  }

  // -------------------------------------------------------------- variants

  // Collects every materialsVariants component's bindings by the node and
  // primitive they swap.
  _Variants _collectVariants() {
    final names = <String>[];
    final byNode = <LocalId, Map<int, Map<int, LocalId>>>{};
    for (final node in document.nodes.values) {
      for (final component in node.components) {
        if (component.type != 'materialsVariants') continue;
        final declared = component.properties['variants'];
        if (declared is ListValue && names.isEmpty) {
          for (final name in declared.values) {
            names.add(name is StringValue ? name.value : '');
          }
        }
        final bindings = component.properties['bindings'];
        if (bindings is! ListValue) continue;
        for (final binding in bindings.values) {
          if (binding is! MapValue) continue;
          final target = binding.values['node'];
          final primitive = binding.values['primitive'];
          final materials = binding.values['materials'];
          if (target is! NodeRefValue ||
              primitive is! IntValue ||
              materials is! MapValue) {
            continue;
          }
          final slots = byNode
              .putIfAbsent(target.id, () => {})
              .putIfAbsent(primitive.value, () => {});
          for (final entry in materials.values.entries) {
            final variant = int.tryParse(entry.key);
            final material = entry.value;
            if (variant == null || material is! ResourceRefValue) continue;
            slots[variant] = material.id;
          }
        }
      }
    }
    return _Variants(names, byNode);
  }

  // ----------------------------------------------------------------- skins

  Map<String, Object?> _skin(
    SkinSpec skin,
    int nodeCount,
    List<Map<String, Object?>> extraNodes,
  ) {
    final joints = <int>[];
    for (final joint in skin.joints) {
      var index = _nodeIndex[joint];
      if (index == null) {
        // glTF needs every joint to be a node, so a joint outside the
        // document gets a placeholder at the origin.
        index = nodeCount + extraNodes.length;
        extraNodes.add({'name': 'joint_${joint.toToken()}'});
        _nodeIndex[joint] = index;
      }
      joints.add(index);
    }
    final matrices = document.payload(skin.inverseBindMatrices)?.bytes;
    int? inverseBind;
    if (matrices != null && matrices.length >= joints.length * 64) {
      final data = ByteData.sublistView(matrices);
      final floats = Float32List(joints.length * 16);
      for (var i = 0; i < floats.length; i++) {
        floats[i] = data.getFloat32(i * 4, Endian.little);
      }
      inverseBind = _floatAccessor(floats, 16);
    }
    return {
      'joints': joints,
      'inverseBindMatrices': ?inverseBind,
      'skeleton': ?_nodeIndex[skin.skeleton],
    };
  }

  // ----------------------------------------------------------------- nodes

  Map<String, Object?> _node(
    NodeSpec node,
    int index,
    _MeshUse? mesh,
    ListValue? weights,
    LocalId? instances,
  ) {
    final out = <String, Object?>{if (node.name.isNotEmpty) 'name': node.name};
    switch (node.transform) {
      case MatrixTransform(:final matrix):
        out['matrix'] = [for (final v in matrix.storage) _number(v)];
      case TrsTransform(:final translation, :final rotation, :final scale):
        if (translation.x != 0 || translation.y != 0 || translation.z != 0) {
          out['translation'] = [
            _number(translation.x),
            _number(translation.y),
            _number(translation.z),
          ];
        }
        if (rotation.x != 0 ||
            rotation.y != 0 ||
            rotation.z != 0 ||
            rotation.w != 1) {
          out['rotation'] = [
            _number(rotation.x),
            _number(rotation.y),
            _number(rotation.z),
            _number(rotation.w),
          ];
        }
        if (scale.x != 1 || scale.y != 1 || scale.z != 1) {
          out['scale'] = [_number(scale.x), _number(scale.y), _number(scale.z)];
        }
    }
    final children = [for (final child in node.children) ?_nodeIndex[child]];
    if (children.isNotEmpty) out['children'] = children;
    if (node.instance != null) {
      warn(
        'Node "${node.name}" is a prefab instance, whose content is not in '
        'this document. Compose the scene before exporting to include it.',
      );
    }

    final extensions = <String, Object?>{};
    if (mesh != null) {
      out['mesh'] = mesh.index;
      if (weights != null) {
        out['weights'] = [
          for (final w in weights.values)
            if (w is DoubleValue) _number(w.value),
        ];
      }
      if (instances != null) {
        final attributes = _instanceAttributes(instances);
        if (attributes != null) {
          extensions['EXT_mesh_gpu_instancing'] = {'attributes': attributes};
          _extensionsUsed.add('EXT_mesh_gpu_instancing');
        }
      }
    }
    final skin = _skinIndex[node.skin];
    if (skin != null && mesh != null) out['skin'] = skin;

    for (final component in node.components) {
      switch (component.type) {
        case 'mesh' || 'instancedMesh':
          break;
        case 'directionalLight' || 'pointLight' || 'spotLight':
          if (_nodeLight.containsKey(index)) {
            _warnOnce(
              'Node "${node.name}" holds more than one light, and only the '
              'first is exported.',
            );
            break;
          }
          _nodeLight[index] = _lights.length;
          _lights.add(_light(component));
          extensions['KHR_lights_punctual'] = {'light': _nodeLight[index]};
          _extensionsUsed.add('KHR_lights_punctual');
        default:
          if (_silentComponents.contains(component.type)) break;
          // TODO(glb-export-components): cameras have a core glTF form and
          // rigid bodies and colliders an extension the importer reads.
          // Write both once the importer reads cameras back.
          _warnOnce(
            'Components of type "${component.type}" have no glTF form and '
            'are left out.',
          );
      }
    }
    if (!node.visible) {
      extensions['KHR_node_visibility'] = {'visible': false};
      _extensionsUsed.add('KHR_node_visibility');
    }
    if (extensions.isNotEmpty) out['extensions'] = extensions;
    return out;
  }

  Map<String, Object?>? _instanceAttributes(LocalId payload) {
    final bytes = document.payload(payload)?.bytes;
    if (bytes == null) return null;
    final count = bytes.length ~/ 64;
    final data = ByteData.sublistView(bytes);
    final translations = Float32List(count * 3);
    final rotations = Float32List(count * 4);
    final scales = Float32List(count * 3);
    final matrix = Matrix4.zero();
    final translation = Vector3.zero();
    final rotation = Quaternion.identity();
    final scale = Vector3.zero();
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < 16; c++) {
        matrix.storage[c] = data.getFloat32((i * 16 + c) * 4, Endian.little);
      }
      // A sheared instance has no exact translation, rotation and scale, and
      // is written as its nearest one.
      matrix.decompose(translation, rotation, scale);
      translations.setAll(i * 3, translation.storage);
      rotations.setAll(i * 4, rotation.storage);
      scales.setAll(i * 3, scale.storage);
    }
    return {
      'TRANSLATION': _floatAccessor(translations, 3),
      'ROTATION': _floatAccessor(rotations, 4),
      'SCALE': _floatAccessor(scales, 3),
    };
  }

  // ---------------------------------------------------------------- lights

  static double _luminance(Vector3 color) =>
      color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722;

  // The photometric intensity the importer turns back into [intensity], the
  // inverse of its division by 683 lm/W and the color's luminance. Nearby
  // doubles are tried so that the division lands on [intensity] exactly.
  static double _photometricIntensity(double intensity, Vector3 color) {
    final scale = 683.0 * _luminance(color);
    if (scale <= 683.0 * 1e-8 || intensity <= 0) return 0;
    final guess = intensity * scale;
    if (guess / scale == intensity) return guess;
    for (var step = 1; step <= 4; step++) {
      for (final offset in [step, -step]) {
        final candidate = _stepDouble(guess, offset);
        if (candidate / scale == intensity) return candidate;
      }
    }
    return guess;
  }

  // [value] moved [steps] representable doubles up or down. Works on 32-bit
  // halves, since 64-bit integer access is unavailable on the web.
  static double _stepDouble(double value, int steps) {
    final bits = ByteData(8)..setFloat64(0, value);
    var low = bits.getUint32(4) + steps;
    var high = bits.getUint32(0);
    if (low < 0) {
      low += 0x100000000;
      high -= 1;
    } else if (low > 0xFFFFFFFF) {
      low -= 0x100000000;
      high += 1;
    }
    bits
      ..setUint32(0, high)
      ..setUint32(4, low);
    return bits.getFloat64(0);
  }

  Map<String, Object?> _light(ComponentSpec component) {
    final p = component.properties;
    final color = switch (p['color']) {
      Vec3Value(:final value) => value,
      _ => Vector3.all(1),
    };
    final intensity = switch (p['intensity']) {
      DoubleValue(:final value) => value,
      _ => 1.0,
    };
    double? number(String key) => switch (p[key]) {
      DoubleValue(:final value) => value,
      _ => null,
    };
    final range = number('range') ?? 0.0;
    final type = switch (component.type) {
      'directionalLight' => 'directional',
      'spotLight' => 'spot',
      _ => 'point',
    };
    return {
      'type': type,
      if (color.x != 1 || color.y != 1 || color.z != 1)
        'color': [_number(color.x), _number(color.y), _number(color.z)],
      'intensity': _number(_photometricIntensity(intensity, color)),
      if (type != 'directional' && range > 0) 'range': _number(range),
      if (type == 'spot')
        'spot': {
          'innerConeAngle': _number(number('innerConeAngle') ?? 0.0),
          'outerConeAngle': _number(
            number('outerConeAngle') ?? 0.7853981633974483,
          ),
        },
    };
  }

  // ------------------------------------------------------------ animations

  Float32List? _payloadFloats(LocalId? id) {
    if (id == null) return null;
    final bytes = document.payload(id)?.bytes;
    if (bytes == null) return null;
    final data = ByteData.sublistView(bytes);
    final out = Float32List(bytes.length ~/ 4);
    for (var i = 0; i < out.length; i++) {
      out[i] = data.getFloat32(i * 4, Endian.little);
    }
    return out;
  }

  // A sampler's output, with a cubic spline's tangents woven back around
  // each value.
  static Float32List _samplerOutput(
    Float32List values,
    Float32List? inTangents,
    Float32List? outTangents,
    int keyframes,
  ) {
    if (inTangents == null || outTangents == null || keyframes == 0) {
      return values;
    }
    final components = values.length ~/ keyframes;
    final out = Float32List(values.length * 3);
    for (var k = 0; k < keyframes; k++) {
      for (var c = 0; c < components; c++) {
        final source = k * components + c;
        final target = k * components * 3 + c;
        out[target] = inTangents[source];
        out[target + components] = values[source];
        out[target + components * 2] = outTangents[source];
      }
    }
    return out;
  }

  static String _interpolationName(AnimationInterpolation interpolation) =>
      switch (interpolation) {
        AnimationInterpolation.step => 'STEP',
        AnimationInterpolation.cubicSpline => 'CUBICSPLINE',
        _ => 'LINEAR',
      };

  Map<String, Object?>? _animation(
    AnimationClipResource animation,
    List<NodeSpec> nodeSpecs,
  ) {
    final channels = <Map<String, Object?>>[];
    final samplers = <Map<String, Object?>>[];

    int? sampler({
      required LocalId timeline,
      required LocalId keyframes,
      required LocalId? inTangents,
      required LocalId? outTangents,
      required AnimationInterpolation interpolation,
      required int? components,
      Float32List Function(Float32List values)? convert,
      bool unsignedBytes = false,
    }) {
      final times = _payloadFloats(timeline);
      var values = _payloadFloats(keyframes);
      if (times == null || values == null || times.isEmpty) return null;
      var tangentsIn = _payloadFloats(inTangents);
      var tangentsOut = _payloadFloats(outTangents);
      if (convert != null) {
        values = convert(values);
        tangentsIn = tangentsIn == null ? null : convert(tangentsIn);
        tangentsOut = tangentsOut == null ? null : convert(tangentsOut);
      }
      final count = components ?? values.length ~/ times.length;
      if (count <= 0) return null;
      final output = _samplerOutput(
        values,
        tangentsIn,
        tangentsOut,
        times.length,
      );
      samplers.add({
        'input': _floatAccessor(times, 1, bounds: true, share: 'input'),
        'output': unsignedBytes
            ? _integerAccessor(
                [for (final v in output) v >= 0.5 ? 1 : 0],
                1,
                _kUnsignedByte,
              )
            : _floatAccessor(output, count, share: 'output'),
        if (interpolation != AnimationInterpolation.linear)
          'interpolation': _interpolationName(interpolation),
      });
      return samplers.length - 1;
    }

    // Path tracks that share their keyframes came from one pointer, so each
    // pointer is written once.
    final written = <(String, LocalId, LocalId)>{};
    for (final track in animation.tracks) {
      if (track.muted) continue;
      final data = track.data;
      if (data is! SampledTrackData) {
        // TODO(glb-export-keyframed): sample authored curves on the clip's
        // frame rate and write them as a sampled channel.
        _warnOnce(
          'Animation "${animation.name}" has authored keys on '
          '"${track.property}", which glTF export does not write yet. '
          'That track is left out.',
        );
        continue;
      }
      final node = _nodeIndex[track.target];
      if (node == null) continue;
      final transformPath = switch (track.property) {
        AnimationTrackProperties.translation => 'translation',
        AnimationTrackProperties.rotation => 'rotation',
        AnimationTrackProperties.scale => 'scale',
        AnimationTrackProperties.weights => 'weights',
        _ => null,
      };
      if (transformPath != null) {
        final index = sampler(
          timeline: data.timeline,
          keyframes: data.keyframes,
          inTangents: data.inTangents,
          outTangents: data.outTangents,
          interpolation: data.interpolation,
          // A weights output is a flat run of scalars, whatever the target
          // count.
          components: switch (transformPath) {
            'rotation' => 4,
            'weights' => 1,
            _ => 3,
          },
        );
        if (index == null) continue;
        channels.add({
          'sampler': index,
          'target': {'node': node, 'path': transformPath},
        });
        continue;
      }

      if (node >= nodeSpecs.length) continue;
      final path = track.property == AnimationTrackProperties.visible
          ? 'visible'
          : track.property.startsWith(AnimationTrackProperties.pathPrefix)
          ? track.property.substring(AnimationTrackProperties.pathPrefix.length)
          : null;
      final pointer = path == null
          ? null
          : _pointer(path, node, nodeSpecs[node]);
      if (pointer == null) {
        _warnOnce(
          'Animation "${animation.name}" drives "${track.property}", which '
          'has no glTF pointer, and that channel is left out.',
        );
        continue;
      }
      if (!written.add((pointer.pointer, data.timeline, data.keyframes))) {
        continue;
      }
      final index = sampler(
        timeline: data.timeline,
        keyframes: data.keyframes,
        inTangents: data.inTangents,
        outTangents: data.outTangents,
        interpolation: data.interpolation,
        components: null,
        convert: pointer.convert,
        unsignedBytes: pointer.boolean,
      );
      if (index == null) continue;
      _extensionsUsed.add('KHR_animation_pointer');
      channels.add({
        'sampler': index,
        'target': {
          'path': 'pointer',
          'extensions': {
            'KHR_animation_pointer': {'pointer': pointer.pointer},
          },
        },
      });
    }

    if (channels.isEmpty) return null;
    return {
      if (animation.name.isNotEmpty) 'name': animation.name,
      'channels': channels,
      'samplers': samplers,
    };
  }

  // The glTF pointer for an engine property path on a node, with the
  // conversion its keyframes need to return to glTF units.
  _Pointer? _pointer(String path, int node, NodeSpec spec) {
    if (path == 'visible') {
      _extensionsUsed.add('KHR_node_visibility');
      return _Pointer(
        '/nodes/$node/extensions/KHR_node_visibility/visible',
        boolean: true,
      );
    }
    if (path.startsWith('light/')) {
      final light = _nodeLight[node];
      if (light == null) return null;
      final property = path.substring('light/'.length);
      final prefix = '/extensions/KHR_lights_punctual/lights/$light';
      switch (property) {
        case 'intensity':
          // The importer divided by 683 lm/W and the static color's
          // luminance.
          ComponentSpec? component;
          for (final c in spec.components) {
            if (c.type.endsWith('Light')) component ??= c;
          }
          final color = switch (component?.properties['color']) {
            Vec3Value(:final value) => value,
            _ => Vector3.all(1),
          };
          final scale = 683.0 * _luminance(color);
          return _Pointer(
            '$prefix/intensity',
            convert: (values) =>
                Float32List.fromList([for (final v in values) v * scale]),
          );
        case 'color' || 'range':
          return _Pointer('$prefix/$property');
        case 'innerConeAngle' || 'outerConeAngle':
          return _Pointer('$prefix/spot/$property');
      }
      return null;
    }
    final match = RegExp(r'^primitives/(\d+)/material/(.+)$').firstMatch(path);
    if (match == null) return null;
    final primitive = int.parse(match.group(1)!);
    final suffix = gltfMaterialPointerSuffix(match.group(2)!);
    if (suffix == null) return null;
    LocalId? materialId;
    for (final component in spec.components) {
      if (component.type != 'mesh') continue;
      final primitives = component.properties['primitives'];
      PropertyValue? material;
      if (primitives is ListValue) {
        if (primitive < primitives.values.length) {
          final entry = primitives.values[primitive];
          if (entry is MapValue) material = entry.values['material'];
        }
      } else if (primitive == 0) {
        material = component.properties['material'];
      }
      if (material is ResourceRefValue) materialId = material.id;
      break;
    }
    final index = _materialIndex[materialId];
    if (index == null) return null;
    return _Pointer('/materials/$index/$suffix');
  }
}

class _Pointer {
  _Pointer(this.pointer, {this.convert, this.boolean = false});

  final String pointer;
  final Float32List Function(Float32List values)? convert;

  // A boolean animates as unsigned bytes with step interpolation.
  final bool boolean;
}

class _Primitive {
  _Primitive(
    this.attributes,
    this.indices,
    this.mode,
    this.targets,
    this.morph,
  );

  final Map<String, Object?> attributes;
  final int? indices;
  final int mode;
  final List<Map<String, Object?>> targets;
  final MorphTargetsSpec? morph;
}

class _MeshUse {
  _MeshUse(this.pairs);

  final List<(LocalId, LocalId)> pairs;

  // KHR_materials_variants mappings by primitive index.
  final Map<int, List<Map<String, Object?>>> variantMappings = {};
  int index = -1;

  String get key => [
    for (final (geometry, material) in pairs)
      '${geometry.toToken()}/${material.toToken()}',
  ].join(',');
}

class _Variants {
  _Variants(this.names, this.byNode);

  final List<String> names;

  // Node id, then primitive index, then variant index, to material.
  final Map<LocalId, Map<int, Map<int, LocalId>>> byNode;
}
