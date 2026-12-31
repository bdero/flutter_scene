import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../geometry/mesh_data.dart';
import 'document_geometry.dart';
import 'document_texture.dart';
import 'glb_exporter.dart' show SceneExportWarningCallback;

/// A texture of a flattened scene, as straight RGBA8 pixels.
///
/// One instance is shared by every material slot that samples the same
/// texture resource, so identity tells an exporter what to write once.
/// {@category Assets and loading}
class FlatSceneTexture {
  /// Wraps [rgba], `width * height * 4` bytes, rows from the top.
  FlatSceneTexture({
    required this.rgba,
    required this.width,
    required this.height,
  });

  /// The pixels, four bytes each, straight alpha.
  final Uint8List rgba;

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  Uint8List? _png;

  /// The pixels encoded as a PNG file, encoded once and kept.
  Uint8List toPng() =>
      _png ??= encodeTexturePng((rgba: rgba, width: width, height: height));
}

/// The surface of one flattened primitive, reduced to the metallic-roughness
/// properties most interchange formats carry.
/// {@category Assets and loading}
class FlatSceneMaterial {
  /// Creates a material description. Every value has the neutral default.
  FlatSceneMaterial({
    this.name = '',
    Vector4? baseColor,
    this.metallic = 0.0,
    this.roughness = 0.5,
    Vector3? emissive,
    this.normalScale = 1.0,
    this.occlusionStrength = 1.0,
    this.alphaMode = 'opaque',
    this.alphaCutoff = 0.5,
    this.doubleSided = false,
    this.unlit = false,
    this.ior = 1.5,
    this.clearcoat = 0.0,
    this.clearcoatRoughness = 0.0,
    this.baseColorTexture,
    this.metallicRoughnessTexture,
    this.normalTexture,
    this.occlusionTexture,
    this.emissiveTexture,
  }) : baseColor = baseColor ?? Vector4.all(1),
       emissive = emissive ?? Vector3.zero();

  /// The material's name, empty when it has none.
  final String name;

  /// Linear base color and opacity, multiplied by [baseColorTexture].
  final Vector4 baseColor;

  /// Metalness, multiplied by the blue of [metallicRoughnessTexture].
  final double metallic;

  /// Roughness, multiplied by the green of [metallicRoughnessTexture].
  final double roughness;

  /// Linear emitted color with its strength folded in.
  final Vector3 emissive;

  /// The scale of [normalTexture]'s tangent-space offsets.
  final double normalScale;

  /// How strongly [occlusionTexture] darkens, 0 through 1.
  final double occlusionStrength;

  /// `opaque`, `mask` or `blend`.
  final String alphaMode;

  /// The opacity below which a `mask` material is cut away.
  final double alphaCutoff;

  /// Whether back faces draw.
  final bool doubleSided;

  /// Whether the surface ignores lighting and shows its base color.
  final bool unlit;

  /// Index of refraction.
  final double ior;

  /// Strength of the clear coat layer.
  final double clearcoat;

  /// Roughness of the clear coat layer.
  final double clearcoatRoughness;

  /// sRGB base color with opacity in alpha.
  final FlatSceneTexture? baseColorTexture;

  /// Roughness in green and metalness in blue.
  final FlatSceneTexture? metallicRoughnessTexture;

  /// Tangent-space normals.
  final FlatSceneTexture? normalTexture;

  /// Ambient occlusion in red.
  final FlatSceneTexture? occlusionTexture;

  /// sRGB emitted color.
  final FlatSceneTexture? emissiveTexture;
}

/// One drawn primitive of a scene with the transform that places it.
/// {@category Assets and loading}
class FlatScenePrimitive {
  /// Creates a flattened primitive.
  FlatScenePrimitive({
    required this.nodeName,
    required this.transform,
    required this.mesh,
    required this.material,
  });

  /// The name of the node that draws the primitive.
  final String nodeName;

  /// Model to world. Identity for a skinned primitive, whose vertices are
  /// already posed in world space.
  final Matrix4 transform;

  /// The primitive's vertices and indices, in model space.
  final MeshData mesh;

  /// The primitive's surface. Primitives that share a material resource
  /// share one instance.
  final FlatSceneMaterial material;
}

/// Lists every primitive [document] draws, each with its world transform,
/// mesh data and a plain material description.
///
/// This is the view of a scene that single-mesh and static formats need.
/// The node hierarchy collapses into one transform per primitive, an
/// instanced mesh becomes one primitive per instance, and a skinned mesh is
/// posed by its skeleton as the document stores it. Hidden nodes and their
/// subtrees are left out unless [includeHidden] is set.
///
/// Animations, morph target weights, lights and custom shader materials are
/// not represented. Anything left out is reported through [onWarning],
/// which prints when absent.
/// {@category Assets and loading}
List<FlatScenePrimitive> flattenSceneMeshes(
  SceneDocument document, {
  bool includeHidden = false,
  SceneExportWarningCallback? onWarning,
}) => _Flattener(document, includeHidden, onWarning ?? sceneLog).run();

class _Flattener {
  _Flattener(this.document, this.includeHidden, this.warn);

  final SceneDocument document;
  final bool includeHidden;
  final SceneExportWarningCallback warn;

  final List<FlatScenePrimitive> _out = [];
  final Map<LocalId, Matrix4> _world = {};
  final Map<LocalId, DocumentGeometry> _geometries = {};
  final Map<LocalId, FlatSceneMaterial> _materials = {};
  final Map<LocalId, FlatSceneTexture?> _textures = {};
  final Set<String> _warned = {};
  FlatSceneMaterial? _defaultMaterial;

  List<FlatScenePrimitive> run() {
    // World transforms first, since a skin reads joints anywhere in the tree.
    final visible = <LocalId>[];
    void place(LocalId id, Matrix4 parent, bool shown) {
      final node = document.nodes[id];
      if (node == null || _world.containsKey(id)) return;
      final world = parent * node.transform.toMatrix4();
      _world[id] = world;
      final drawn = shown && (node.visible || includeHidden);
      if (drawn) visible.add(id);
      for (final child in node.children) {
        place(child, world, drawn);
      }
    }

    for (final root in document.roots) {
      place(root, Matrix4.identity(), true);
    }
    for (final id in visible) {
      _emit(document.nodes[id]!, _world[id]!);
    }
    return _out;
  }

  void _emit(NodeSpec node, Matrix4 world) {
    for (final component in node.components) {
      if (component.type == 'mesh') {
        for (final (geometry, material) in _pairs(component.properties)) {
          _add(node, world, geometry, material);
        }
      } else if (component.type == 'instancedMesh') {
        final instances = _instances(component);
        for (final (geometry, material) in _pairs(component.properties)) {
          for (final instance in instances) {
            _add(node, world * instance, geometry, material, skin: false);
          }
        }
      }
    }
  }

  List<(LocalId, LocalId)> _pairs(Map<String, PropertyValue> properties) {
    final out = <(LocalId, LocalId)>[];
    void add(Map<String, PropertyValue> values) {
      final geometry = values['geometry'];
      final material = values['material'];
      if (geometry is ResourceRefValue && material is ResourceRefValue) {
        out.add((geometry.id, material.id));
      }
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

  List<Matrix4> _instances(ComponentSpec component) {
    final token = component.properties['instances'];
    if (token is! StringValue) return const [];
    final LocalId id;
    try {
      id = LocalId.parse(token.value);
    } on FormatException {
      return const [];
    }
    final bytes = document.payload(id)?.bytes;
    if (bytes == null) return const [];
    final data = ByteData.sublistView(bytes);
    return [
      for (var i = 0; i < bytes.length ~/ 64; i++)
        Matrix4.fromList([
          for (var c = 0; c < 16; c++)
            data.getFloat32((i * 16 + c) * 4, Endian.little),
        ]),
    ];
  }

  void _add(
    NodeSpec node,
    Matrix4 world,
    LocalId geometryId,
    LocalId materialId, {
    bool skin = true,
  }) {
    final resource = document.resources[geometryId];
    if (resource is! GeometryResource) return;
    final geometry = _geometries.putIfAbsent(
      geometryId,
      () => readDocumentGeometry(document, resource),
    );
    final primitiveType = switch (geometry.topology) {
      'point' => gpu.PrimitiveType.point,
      'line' => gpu.PrimitiveType.line,
      'lineStrip' => gpu.PrimitiveType.lineStrip,
      'triangleStrip' => gpu.PrimitiveType.triangleStrip,
      _ => gpu.PrimitiveType.triangle,
    };
    var positions = geometry.positions;
    var normals = geometry.normals;
    var transform = world;
    final skinSpec = skin ? document.skins[node.skin] : null;
    if (skinSpec != null && geometry.joints != null) {
      final posed = _pose(geometry, skinSpec);
      if (posed != null) {
        positions = posed.$1;
        normals = posed.$2;
        transform = Matrix4.identity();
      }
    }
    _out.add(
      FlatScenePrimitive(
        nodeName: node.name,
        transform: transform,
        mesh: MeshData(
          positions: positions,
          vertexCount: geometry.vertexCount,
          normals: normals,
          texCoords: geometry.texCoords,
          texCoords1: _anyNot(geometry.texCoords1, 0)
              ? geometry.texCoords1
              : null,
          colors: _anyNot(geometry.colors, 1) ? geometry.colors : null,
          // A skinned primitive's tangents would need the same posing.
          tangents:
              identical(positions, geometry.positions) &&
                  _anyNot(geometry.tangents, 0)
              ? geometry.tangents
              : null,
          indices: geometry.indices,
          primitiveType: primitiveType,
        ),
        material: _material(materialId),
      ),
    );
  }

  // Linear blend skinning at the pose the document's nodes hold, giving
  // world-space positions and normals.
  (Float32List, Float32List)? _pose(DocumentGeometry geometry, SkinSpec skin) {
    final inverseBind = document.payload(skin.inverseBindMatrices)?.bytes;
    if (inverseBind == null || inverseBind.length < skin.joints.length * 64) {
      return null;
    }
    final data = ByteData.sublistView(inverseBind);
    final palette = <Matrix4>[
      for (var j = 0; j < skin.joints.length; j++)
        (_world[skin.joints[j]] ?? Matrix4.identity()) *
            Matrix4.fromList([
              for (var c = 0; c < 16; c++)
                data.getFloat32((j * 16 + c) * 4, Endian.little),
            ]),
    ];
    final joints = geometry.joints!;
    final weights = geometry.weights!;
    final positions = Float32List(geometry.positions.length);
    final normals = Float32List(geometry.normals.length);
    for (var v = 0; v < geometry.vertexCount; v++) {
      final px = geometry.positions[v * 3];
      final py = geometry.positions[v * 3 + 1];
      final pz = geometry.positions[v * 3 + 2];
      final nx = geometry.normals[v * 3];
      final ny = geometry.normals[v * 3 + 1];
      final nz = geometry.normals[v * 3 + 2];
      var ox = 0.0, oy = 0.0, oz = 0.0;
      var mx = 0.0, my = 0.0, mz = 0.0;
      var total = 0.0;
      for (var i = 0; i < 4; i++) {
        final weight = weights[v * 4 + i];
        final joint = joints[v * 4 + i].round();
        if (weight == 0 || joint < 0 || joint >= palette.length) continue;
        final m = palette[joint].storage;
        ox += weight * (m[0] * px + m[4] * py + m[8] * pz + m[12]);
        oy += weight * (m[1] * px + m[5] * py + m[9] * pz + m[13]);
        oz += weight * (m[2] * px + m[6] * py + m[10] * pz + m[14]);
        mx += weight * (m[0] * nx + m[4] * ny + m[8] * nz);
        my += weight * (m[1] * nx + m[5] * ny + m[9] * nz);
        mz += weight * (m[2] * nx + m[6] * ny + m[10] * nz);
        total += weight;
      }
      // A vertex no joint moves stays where the file put it.
      if (total == 0) {
        ox = px;
        oy = py;
        oz = pz;
        mx = nx;
        my = ny;
        mz = nz;
      }
      positions[v * 3] = ox;
      positions[v * 3 + 1] = oy;
      positions[v * 3 + 2] = oz;
      final length = Vector3(mx, my, mz).length;
      final scale = length > 0 ? 1 / length : 1.0;
      normals[v * 3] = mx * scale;
      normals[v * 3 + 1] = my * scale;
      normals[v * 3 + 2] = mz * scale;
    }
    return (positions, normals);
  }

  static bool _anyNot(Float32List values, double expected) {
    for (final value in values) {
      if (value != expected) return true;
    }
    return false;
  }

  FlatSceneMaterial _material(LocalId id) {
    final resource = document.resources[id];
    if (resource is! MaterialResource) {
      return _defaultMaterial ??= FlatSceneMaterial();
    }
    return _materials.putIfAbsent(id, () => _describe(resource));
  }

  FlatSceneMaterial _describe(MaterialResource material) {
    final p = material.properties;
    if (material.type == 'fmat' && _warned.add(material.name)) {
      warn(
        'Material "${material.name}" uses a custom shader and is flattened '
        'to a default surface.',
      );
    }
    double number(String key, double fallback) => switch (p[key]) {
      DoubleValue(:final value) => value,
      IntValue(:final value) => value.toDouble(),
      _ => fallback,
    };
    FlatSceneTexture? texture(String key) {
      final ref = p[key];
      if (ref is! ResourceRefValue) return null;
      // TODO(flatten-texture-transform): a KHR_texture_transform style
      // offset, scale or second coordinate set on the slot is dropped.
      return _textures.putIfAbsent(ref.id, () {
        final resource = document.resources[ref.id];
        if (resource is! TextureResource) return null;
        if (resource.asset != null) {
          warn(
            'Texture ${resource.asset!.key} is an external asset and is not '
            'flattened.',
          );
          return null;
        }
        final pixels = decodeDocumentTexture(document, resource, warn);
        if (pixels == null) return null;
        return FlatSceneTexture(
          rgba: pixels.rgba,
          width: pixels.width,
          height: pixels.height,
        );
      });
    }

    final base = p['baseColor'];
    final emissive = p['emissive'];
    final strength = number('emissiveStrength', 1.0);
    return FlatSceneMaterial(
      name: material.name,
      baseColor: base is ColorValue
          ? Vector4(base.r, base.g, base.b, base.a)
          : null,
      metallic: number('metallic', 0.0),
      roughness: number('roughness', 0.5),
      emissive: emissive is ColorValue
          ? Vector3(emissive.r, emissive.g, emissive.b) * strength
          : null,
      normalScale: number('normalScale', 1.0),
      occlusionStrength: number('occlusionStrength', 1.0),
      alphaMode: switch (p['alphaMode']) {
        StringValue(:final value) => value.toLowerCase(),
        _ => 'opaque',
      },
      alphaCutoff: number('alphaCutoff', 0.5),
      doubleSided: switch (p['doubleSided']) {
        BoolValue(:final value) => value,
        _ => false,
      },
      unlit: material.type == 'unlit',
      ior: number('ior', 1.5),
      clearcoat: number('clearcoat', 0.0),
      clearcoatRoughness: number('clearcoatRoughness', 0.0),
      baseColorTexture: texture('baseColorTexture'),
      metallicRoughnessTexture: texture('metallicRoughnessTexture'),
      normalTexture: texture('normalTexture'),
      occlusionTexture: texture('occlusionTexture'),
      emissiveTexture: texture('emissiveTexture'),
    );
  }
}
