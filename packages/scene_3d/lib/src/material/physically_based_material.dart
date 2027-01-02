import 'dart:math' as math;

import 'dart:typed_data';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/clipping.dart' show clipInUse;
import 'package:scene_3d/src/render/clip_state.dart' show FrameClip;
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/physical_material_variant.dart';
import 'package:scene_3d/src/material/engine_lighting.dart';
import 'package:scene_3d/src/material/environment.dart';
import 'package:scene_3d/src/material/fmat_material.dart';
import 'package:scene_3d/src/material/fragment_variants.dart';
import 'package:scene_3d/src/material/shader_features.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/material/physical_material.dart';
import 'package:scene_3d/src/material/texture_transform_cache.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:scene_3d/src/generated_assets/material_features.dart';
import 'package:scene_3d/src/generated_assets/standard_entries.dart'
    show SurfacePass;
import 'package:scene_3d/src/material/surface_layout.dart';
import 'package:scene_3d/src/material/triplanar_shaders.dart';
import 'package:scene_3d/src/material/triplanar_space.dart';
import 'package:scene_3d/src/material/vertex_attributes.dart';
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/material/parallax_shaders.dart';
import 'package:scene_3d/src/material/parallax_silhouette.dart';
import 'package:scene_3d/src/shader_variants/engine_sources.dart';
import 'package:scene_3d/src/shader_variants/material_feature_rules.dart';
import 'package:scene_3d/src/texture/texture2d.dart';

import 'package:vector_math/vector_math.dart';
import 'package:scene_3d/src/render/custom_render_pass.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';

/// How a [PhysicallyBasedMaterial]'s alpha channel is interpreted,
/// matching glTF's `alphaMode`.
/// {@category Materials}
enum AlphaMode {
  /// Alpha is ignored; the material renders fully opaque.
  opaque,

  /// Alpha-tested: a fragment whose alpha is below
  /// [PhysicallyBasedMaterial.alphaCutoff] is discarded and the rest
  /// render fully opaque. Used for cut-out foliage and similar.
  mask,

  /// Alpha-blended: drawn in the depth-sorted translucent pass with
  /// source-over blending.
  blend,

  /// Hashed alpha: order-independent, depth-writing stochastic coverage using
  /// a 3D scale-adaptive hash threshold. Draws in the opaque pass with no
  /// sorting required and casts hashed shadows.
  hash,
}

/// A texture-coordinate transform applied before sampling a material slot.
///
/// The transform follows glTF's `KHR_texture_transform` order. [scale] is
/// applied first, followed by [rotation] around the origin and [offset].
/// {@category Materials}
class TextureTransform {
  /// Creates a texture transform, identity when all arguments are omitted.
  TextureTransform({Vector2? offset, Vector2? scale, this.rotation = 0.0})
    : offset = offset ?? Vector2.zero(),
      scale = scale ?? Vector2.all(1.0);

  /// Translation in UV coordinates.
  Vector2 offset;

  /// Per-axis UV scale.
  Vector2 scale;

  /// Rotation in radians, turning UVs counter-clockwise as glTF's
  /// `KHR_texture_transform` does, so the texture turns clockwise.
  double rotation;

  /// Whether this transform leaves UV coordinates unchanged.
  bool get isIdentity =>
      offset.x == 0.0 &&
      offset.y == 0.0 &&
      scale.x == 1.0 &&
      scale.y == 1.0 &&
      rotation == 0.0;
}

/// A feature a [PhysicallyBasedMaterial] definition can be built with.
///
/// Each one names the property that needs it. Setting that property on a
/// material whose definition lacks the feature throws.
/// {@category Materials}
extension type const PhysicallyBasedFeature._(String name)
    implements FmatFeature {
  /// [PhysicallyBasedMaterial.normalTexture].
  static const normalMap = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.normalMap,
  );

  /// [PhysicallyBasedMaterial.specularTexture] and
  /// [PhysicallyBasedMaterial.specularColorTexture]. The scalar specular
  /// inputs need no feature.
  static const specularMap = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.specularMap,
  );

  /// [PhysicallyBasedMaterial.clearcoat].
  static const clearcoat = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.clearcoat,
  );

  /// [PhysicallyBasedMaterial.sheenColor].
  static const sheen = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.sheen,
  );

  /// [PhysicallyBasedMaterial.transmission].
  static const transmission = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.transmission,
  );

  /// [PhysicallyBasedMaterial.diffuseTransmission].
  static const diffuseTransmission = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.diffuseTransmission,
  );

  /// [PhysicallyBasedMaterial.iridescence].
  static const iridescence = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.iridescence,
  );

  /// [PhysicallyBasedMaterial.anisotropy].
  static const anisotropy = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.anisotropy,
  );

  /// [PhysicallyBasedMaterial.lightmapTexture].
  static const lightmap = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.lightmap,
  );

  /// [PhysicallyBasedMaterial.parallaxScale].
  static const parallaxOcclusion = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.parallaxOcclusion,
  );

  /// [PhysicallyBasedMaterial.triplanarScale].
  static const triplanar = PhysicallyBasedFeature._(
    PhysicallyBasedFeatureName.triplanar,
  );

  /// Every feature.
  static const List<PhysicallyBasedFeature> values = [
    normalMap,
    specularMap,
    clearcoat,
    sheen,
    transmission,
    diffuseTransmission,
    iridescence,
    anisotropy,
    lightmap,
    parallaxOcclusion,
    triplanar,
  ];

  /// The features [names] lists, separated by commas. Unknown names are
  /// skipped.
  @internal
  static Set<PhysicallyBasedFeature> parseList(String names) => {
    for (final name in names.split(','))
      for (final feature in values)
        if (feature.name == name.trim()) feature,
  };
}

/// A metallic-roughness physically based material with optional layered and
/// transmissive features.
///
/// A material draws with the shaders of its [definition], a selection of
/// [PhysicallyBasedFeature]s, and its properties only hold values. The
/// default, [standard], covers the core metallic-roughness inputs. A
/// material that uses more is given a definition that lists it.
///
/// ```dart
/// final carBody = FmatMaterial.define(
///   PhysicallyBasedMaterial.source,
///   features: const {
///     PhysicallyBasedFeature.normalMap,
///     PhysicallyBasedFeature.clearcoat,
///   },
/// );
/// final body = PhysicallyBasedMaterial(definition: carBody)..clearcoat = 0.3;
/// ```
///
/// Setting a property whose feature the definition lacks throws. A scalar
/// [ior], [specular], and [specularColor] need no feature. Importers give
/// each material a definition from what its file uses.
///
///  * Albedo: [baseColorFactor], [baseColorTexture] (multiplied with the
///    optional per-vertex color, weighted by [vertexColorWeight]).
///  * Metallic-roughness: [metallicFactor], [roughnessFactor],
///    [metallicRoughnessTexture] (B = metallic, G = roughness).
///  * Normal: [normalTexture] with [normalScale], whose alpha channel is a
///    height field (1 at the surface, 0 at the deepest point) that
///    [parallaxScale] turns into parallax occlusion mapping.
///  * Emissive: [emissiveFactor], [emissiveTexture].
///  * Occlusion: [occlusionTexture] with [occlusionStrength].
///  * Lighting: [environment] (overrides the [Scene]-wide environment
///    when set).
///
/// Translucency is determined by [transmission], [alphaMode], and
/// [baseColorFactor]'s alpha component.
/// {@category Materials}
class PhysicallyBasedMaterial extends Material {
  @override
  bool get participatesInDebugViews => true;

  /// The source every [PhysicallyBasedMaterial] definition is made from.
  static const source = FmatSource<PhysicallyBasedFeature>(
    physicallyBasedSourcePath,
  );

  /// The definition a material draws with when given none, the core
  /// metallic-roughness inputs with a normal map.
  static final FmatDefinition<PhysicallyBasedFeature> standard =
      FmatMaterial.define(
        source,
        features: const {PhysicallyBasedFeature.normalMap},
      );

  /// Creates a PBR material with the given textures.
  ///
  /// [definition] fixes the features the material can use and defaults to
  /// [standard].
  ///
  /// All textures are optional; missing textures are replaced with
  /// neutral placeholders at draw time. Per-channel scaling factors
  /// (e.g. [metallicFactor], [roughnessFactor]) default to neutral and
  /// can be tweaked after construction.
  PhysicallyBasedMaterial({
    FmatDefinition<PhysicallyBasedFeature>? definition,
    TextureSource? baseColorTexture,
    TextureSource? metallicRoughnessTexture,
    TextureSource? normalTexture,
    TextureSource? emissiveTexture,
    TextureSource? occlusionTexture,
    this.environment,
  }) : _definition = definition ?? standard,
       _baseColorTexture = baseColorTexture,
       _metallicRoughnessTexture = metallicRoughnessTexture,
       _normalTexture = normalTexture,
       _emissiveTexture = emissiveTexture,
       _occlusionTexture = occlusionTexture {
    _definedFeatures = _featureBitsOf(_definition);
    if (normalTexture != null) _requireFeature(_normalMapFeature);
    _variantKey = _computeVariantKey();
    _setStandardShaderNames(SurfaceLayout.plain);
    _requestPhysicalAssetsIfNeeded();
  }

  /// The definition this material draws with.
  ///
  /// Assigning another one changes the shaders the material draws with,
  /// which costs a pipeline the first time each is drawn. Throws a
  /// [StateError] when a property that is set needs a feature the new
  /// definition lacks.
  FmatDefinition<PhysicallyBasedFeature> get definition => _definition;
  FmatDefinition<PhysicallyBasedFeature> _definition;
  set definition(FmatDefinition<PhysicallyBasedFeature> value) {
    if (identical(value, _definition)) return;
    final defined = _featureBitsOf(value);
    final missing = _usedFeatures() & ~defined;
    if (missing != 0) {
      throw StateError(
        'PhysicallyBasedMaterial "$name" uses '
        '${_describeFeatures(missing)}, which the definition being assigned '
        'lacks.',
      );
    }
    _definition = value;
    _definedFeatures = defined;
    _markMaterialDataDirty(variant: true);
  }

  /// Adds [features] to this material's definition, for content whose
  /// features are only known at run time (a file, an animation track).
  @internal
  void ensureFeatures(Iterable<PhysicallyBasedFeature> features) {
    if (features.every(_definition.has)) return;
    definition = FmatDefinition.unrecorded(source, [
      ..._definition.features,
      ...features,
    ]);
  }

  /// The definition holding [standard]'s features and every feature
  /// [descriptor] uses or lists.
  @internal
  static FmatDefinition<PhysicallyBasedFeature> definitionFor(
    PhysicalMaterialDescriptor descriptor,
  ) => FmatDefinition.unrecorded(source, [
    ...descriptor.features,
    ...PhysicallyBasedFeature.parseList(
      importedPhysicallyBasedFeatures(
        specularTextures:
            descriptor.specularTexture.source != null ||
            descriptor.specularColorTexture.source != null,
        clearcoat: descriptor.clearcoat,
        sheen: _hasSheen(descriptor.sheenColor),
        transmission: descriptor.transmission,
        diffuseTransmission: descriptor.diffuseTransmission,
        iridescence: descriptor.iridescence,
        anisotropy: descriptor.anisotropy,
        parallaxScale: descriptor.parallaxScale,
        triplanarScale: descriptor.triplanarScale,
      ).join(','),
    ),
  ]);

  /// The definition's features that neither [standard] nor a property value
  /// accounts for, as [PhysicallyBasedFeature.parseList] reads them. Empty
  /// when there are none. Serialization keeps these, since nothing else in
  /// the material implies them.
  @internal
  String get unusedFeatureNames {
    final implied = _usedFeatures() | _featureBitsOf(standard);
    return [
      for (final feature in _definition.features)
        if ((_featureBitByName[feature.name]! & implied) == 0) feature.name,
    ].join(',');
  }

  static bool _hasSheen(Vector4 color) =>
      color.x != 0.0 || color.y != 0.0 || color.z != 0.0;

  // Each feature's bit, by name. The first nine are also [_variantKey]'s.
  static const Map<String, int> _featureBitByName = {
    'specular_map': _specularFeature,
    'clearcoat': _clearcoatFeature,
    'sheen': _sheenFeature,
    'transmission': _transmissionFeature,
    'diffuse_transmission': _diffuseTransmissionFeature,
    'iridescence': _iridescenceFeature,
    'anisotropy': _anisotropyFeature,
    'lightmap': _lightmapFeature,
    'parallax_occlusion': _parallaxFeature,
    'triplanar': _triplanarFeature,
    'normal_map': _normalMapFeature,
  };

  // Each feature's constant and the property that needs it, for messages.
  static const Map<int, (String, String)> _featureLabels = {
    _specularFeature: ('specularMap', 'specularTexture'),
    _clearcoatFeature: ('clearcoat', 'clearcoat'),
    _sheenFeature: ('sheen', 'sheenColor'),
    _transmissionFeature: ('transmission', 'transmission'),
    _diffuseTransmissionFeature: ('diffuseTransmission', 'diffuseTransmission'),
    _iridescenceFeature: ('iridescence', 'iridescence'),
    _anisotropyFeature: ('anisotropy', 'anisotropy'),
    _lightmapFeature: ('lightmap', 'lightmapTexture'),
    _parallaxFeature: ('parallaxOcclusion', 'parallaxScale'),
    _triplanarFeature: ('triplanar', 'triplanarScale'),
    _normalMapFeature: ('normalMap', 'normalTexture'),
  };

  static final Expando<int> _definitionFeatureBits = Expando();

  static int _featureBitsOf(FmatDefinition<PhysicallyBasedFeature> definition) {
    final cached = _definitionFeatureBits[definition];
    if (cached != null) return cached;
    if (definition.source != source) {
      throw ArgumentError(
        '$definition is not a definition of PhysicallyBasedMaterial.source.',
      );
    }
    var bits = 0;
    for (final feature in definition.features) {
      final bit = _featureBitByName[feature.name];
      if (bit == null) {
        throw ArgumentError(
          'PhysicallyBasedMaterial has no feature named "${feature.name}".',
        );
      }
      bits |= bit;
    }
    return _definitionFeatureBits[definition] = bits;
  }

  static String _describeFeatures(int bits) => [
    for (final MapEntry(:key, :value) in _featureLabels.entries)
      if ((bits & key) != 0) 'PhysicallyBasedFeature.${value.$1}',
  ].join(', ');

  // The features of [_definition], as [_featureBitByName] bits.
  int _definedFeatures = 0;

  // Throws when the definition lacks the feature [bit], which the property
  // being set needs.
  void _requireFeature(int bit) {
    if ((_definedFeatures & bit) != 0) return;
    final (feature, property) = _featureLabels[bit]!;
    throw StateError(
      'PhysicallyBasedMaterial.$property needs PhysicallyBasedFeature.$feature '
      "in the material's definition. Pass a definition that lists it, "
      'FmatMaterial.define(PhysicallyBasedMaterial.source, features: const '
      '{PhysicallyBasedFeature.$feature}), as the constructor\'s definition.',
    );
  }

  // The features the current property values need.
  int _usedFeatures() {
    var bits = 0;
    if (normalTexture != null) bits |= _normalMapFeature;
    if (specularTexture != null || specularColorTexture != null) {
      bits |= _specularFeature;
    }
    if (clearcoat > 0.0) bits |= _clearcoatFeature;
    if (_hasSheen(sheenColor)) bits |= _sheenFeature;
    if (transmission > 0.0) bits |= _transmissionFeature;
    if (diffuseTransmission > 0.0) bits |= _diffuseTransmissionFeature;
    if (iridescence > 0.0) bits |= _iridescenceFeature;
    if (anisotropy != 0.0) bits |= _anisotropyFeature;
    if (lightmapTexture != null) bits |= _lightmapFeature;
    if (parallaxScale > 0.0) bits |= _parallaxFeature;
    if (triplanarScale > 0.0) bits |= _triplanarFeature;
    return bits;
  }

  /// Creates a material from normalized imported properties, with the
  /// definition [definitionFor] gives them.
  ///
  /// Waits for the physical shader bundle only when the descriptor uses an
  /// extension; a plain metallic-roughness material draws with the base
  /// bundle's standard shader.
  @internal
  static Future<PhysicallyBasedMaterial> fromDescriptor(
    PhysicalMaterialDescriptor descriptor,
  ) async {
    final material = PhysicallyBasedMaterial(
      definition: definitionFor(descriptor),
    );
    material._applyDescriptor(descriptor);
    if (material._usesPhysicalVariant) {
      await initializeStaticResources();
      material._ensurePreparedVariant();
    }
    return material;
  }

  /// Loads the shader variants shared by all physically based materials.
  @internal
  static Future<void> initializeStaticResources() =>
      initializePhysicalMaterialResources();

  /// The raw slot sources, for serialization. Same values as the public slot
  /// fields ([baseColorTexture] and friends).
  @internal
  TextureSource? get baseColorTextureSource => baseColorTexture;
  @internal
  TextureSource? get metallicRoughnessTextureSource => metallicRoughnessTexture;
  @internal
  TextureSource? get normalTextureSource => normalTexture;
  @internal
  TextureSource? get emissiveTextureSource => emissiveTexture;
  @internal
  TextureSource? get occlusionTextureSource => occlusionTexture;

  /// The albedo (base color) texture, sampled in linear space and
  /// multiplied by [baseColorFactor]. Defaults to white when null.
  ///
  /// Accepts a [Texture2D] or a `RenderTexture` (sampled live).
  TextureSource? get baseColorTexture => _baseColorTexture;
  TextureSource? _baseColorTexture;
  set baseColorTexture(TextureSource? value) {
    if (identical(_baseColorTexture, value)) return;
    _baseColorTexture = value;
    _markMaterialDataDirty();
  }

  /// UV transform applied to [baseColorTexture].
  TextureTransform get baseColorTextureTransform => _baseColorTextureTransform;
  TextureTransform _baseColorTextureTransform = TextureTransform();
  set baseColorTextureTransform(TextureTransform value) {
    _baseColorTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [baseColorTexture].
  int get baseColorTextureTexCoord => _baseColorTextureTexCoord;
  int _baseColorTextureTexCoord = 0;
  set baseColorTextureTexCoord(int value) {
    _baseColorTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Linear RGBA tint multiplied with [baseColorTexture]. Alpha controls
  /// translucency: values below `1` push the material into the depth-
  /// sorted translucent pass.
  ///
  /// Flutter colors are sRGB; set one with [setBaseColor].
  Vector4 get baseColorFactor => _baseColorFactor;
  Vector4 _baseColorFactor = Colors.white;
  set baseColorFactor(Vector4 value) {
    _baseColorFactor = value;
    _markMaterialDataDirty();
  }

  /// Sets [baseColorFactor] from a Flutter [Rgba], decoding it from sRGB.
  void setBaseColor(Rgba color) => baseColorFactor = color.toLinearRgba();

  /// How strongly per-vertex colors influence the final albedo. `0`
  /// disables vertex color contribution; `1` (the default) fully
  /// applies it.
  double vertexColorWeight = 1.0;

  /// The combined metallic-roughness texture (B = metallic,
  /// G = roughness). Defaults to white when null.
  ///
  /// Accepts a [Texture2D] or a `RenderTexture` (sampled live).
  TextureSource? get metallicRoughnessTexture => _metallicRoughnessTexture;
  TextureSource? _metallicRoughnessTexture;
  set metallicRoughnessTexture(TextureSource? value) {
    if (identical(_metallicRoughnessTexture, value)) return;
    _metallicRoughnessTexture = value;
    _markMaterialDataDirty();
  }

  /// UV transform applied to [metallicRoughnessTexture].
  TextureTransform get metallicRoughnessTextureTransform =>
      _metallicRoughnessTextureTransform;
  TextureTransform _metallicRoughnessTextureTransform = TextureTransform();
  set metallicRoughnessTextureTransform(TextureTransform value) {
    _metallicRoughnessTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [metallicRoughnessTexture].
  int get metallicRoughnessTextureTexCoord => _metallicRoughnessTextureTexCoord;
  int _metallicRoughnessTextureTexCoord = 0;
  set metallicRoughnessTextureTexCoord(int value) {
    _metallicRoughnessTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Scalar multiplier applied to the metallic channel. `0` is fully
  /// dielectric, `1` is fully metallic.
  double get metallicFactor => _metallicFactor;
  double _metallicFactor = 1.0;
  set metallicFactor(double value) {
    _metallicFactor = value;
    _markMaterialDataDirty();
  }

  /// Scalar multiplier applied to the roughness channel. `0` is a
  /// perfect mirror, `1` is fully diffuse.
  double get roughnessFactor => _roughnessFactor;
  double _roughnessFactor = 1.0;
  set roughnessFactor(double value) {
    _roughnessFactor = value;
    _markMaterialDataDirty();
  }

  /// Tangent-space normal map. Defaults to a flat normal when null.
  ///
  /// Accepts a [Texture2D] (usually with [TextureContent.normal]) or a
  /// `RenderTexture` (sampled live).
  ///
  /// Needs [PhysicallyBasedFeature.normalMap] in the [definition].
  TextureSource? get normalTexture => _normalTexture;
  TextureSource? _normalTexture;
  set normalTexture(TextureSource? value) {
    if (identical(_normalTexture, value)) return;
    if (value != null) _requireFeature(_normalMapFeature);
    _normalTexture = value;
    // The parallax height rides it, so it can switch the parallax entries.
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [normalTexture].
  TextureTransform get normalTextureTransform => _normalTextureTransform;
  TextureTransform _normalTextureTransform = TextureTransform();
  set normalTextureTransform(TextureTransform value) {
    _normalTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [normalTexture].
  int get normalTextureTexCoord => _normalTextureTexCoord;
  int _normalTextureTexCoord = 0;
  set normalTextureTexCoord(int value) {
    _normalTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Strength of [normalTexture]'s perturbation. `1` is the unmodified
  /// map.
  double get normalScale => _normalScale;
  double _normalScale = 1.0;
  set normalScale(double value) {
    _normalScale = value;
    _markMaterialDataDirty();
  }

  /// Depth of the parallax occlusion height field in UV units of
  /// [normalTexture], `0` for none (the default).
  ///
  /// The height field rides the alpha channel of [normalTexture], `1` at the
  /// surface and `0` at the deepest point, so it needs no texture of its own;
  /// a normal map with an opaque alpha is flat. Each fragment marches the view
  /// ray through the field and every material texture is then sampled where
  /// the ray lands, so bricks, tiles, and cobbles occlude each other at
  /// grazing angles. `0.02` to `0.08` suits most surfaces.
  ///
  /// The effect lives in its own shaders, which load the first time a
  /// material turns it on (a scene holds its previous frame meanwhile, and
  /// `Scene.preload` loads them up front), so materials without it pay
  /// nothing. Changing the depth between nonzero values never switches
  /// shaders; animate toward a small depth rather than `0` to avoid a switch.
  /// A build that sets `parallax_occlusion: false` under the
  /// `material_features` hook user-define leaves the shaders out, and this
  /// then does nothing.
  ///
  /// Needs [PhysicallyBasedFeature.parallaxOcclusion] in the [definition].
  double get parallaxScale => _parallaxScale;
  double _parallaxScale = 0.0;
  set parallaxScale(double value) {
    final clamped = math.max(value, 0.0);
    if (clamped == _parallaxScale) return;
    if (clamped > 0.0) _requireFeature(_parallaxFeature);
    final variant = (clamped > 0.0) != (_parallaxScale > 0.0);
    _parallaxScale = clamped;
    _markMaterialDataDirty(variant: variant);
  }

  /// Most layers one parallax march takes, `4` to `64`. Defaults to `32`.
  ///
  /// The count otherwise follows how many texels the march crosses, so
  /// head-on and distant surfaces take few layers and this caps grazing ones.
  /// Unused while [parallaxScale] is `0`.
  int get parallaxMaxSteps => _parallaxMaxSteps;
  int _parallaxMaxSteps = 32;
  set parallaxMaxSteps(int value) {
    _parallaxMaxSteps = value.clamp(4, 64);
    _markMaterialDataDirty();
  }

  /// How strongly the parallax relief shadows itself from the directional
  /// light, `0` (the default) to `1`. A second march from each hit toward the
  /// light darkens the sun where the relief blocks it, which grounds deep
  /// mortar lines and cobbles. Unused while [parallaxScale] is `0`.
  double get parallaxShadowStrength => _parallaxShadowStrength;
  double _parallaxShadowStrength = 0.0;
  set parallaxShadowStrength(double value) {
    _parallaxShadowStrength = value.clamp(0.0, 1.0);
    _markMaterialDataDirty();
  }

  /// Cuts the surface's outline along its parallax relief, or null (the
  /// default) for a surface whose relief continues past its edges.
  ///
  /// Unused while [parallaxScale] is `0`. A silhouetted surface draws like an
  /// alpha-masked one: a coverage pre-draw cuts it, and the depth prepass and
  /// shadow maps cut it the same way, at the cost of early depth testing for
  /// its own draws. A build that sets `parallax_silhouette: false` under the
  /// `material_features` hook user-define leaves the silhouette shaders out,
  /// and this then does nothing.
  ParallaxSilhouette? get parallaxSilhouette => _parallaxSilhouette;
  ParallaxSilhouette? _parallaxSilhouette;
  set parallaxSilhouette(ParallaxSilhouette? value) {
    if (value == _parallaxSilhouette) return;
    _parallaxSilhouette = value;
    _markMaterialDataDirty();
  }

  /// How many times the textures repeat per world unit when every slot is
  /// read by triplanar projection, `0` (the default) to read them by the
  /// mesh's UVs.
  ///
  /// Triplanar mapping projects each texture along the three world axes and
  /// blends the three by the surface normal, so a mesh needs no UVs and a
  /// texture never stretches. It suits terrain, rocks and level geometry.
  /// Every slot is projected, the normal map included, three reads for each
  /// one. A texture reads upright and unmirrored from outside the surface,
  /// its top toward +Y on walls and toward -Z on floors and ceilings. The
  /// slots' UV transforms are not applied, and anisotropy is off, since its
  /// direction comes from the mesh's tangents. [triplanarSpace] says whether
  /// the projection is fixed in the world or to the mesh.
  ///
  /// The effect lives in its own shaders, which load the first time a
  /// material turns it on (a scene holds its previous frame meanwhile, and
  /// `Scene.preload` loads them up front), so materials without it pay
  /// nothing. Changing the value between nonzero ones never switches
  /// shaders. A build that sets `triplanar: false` under the
  /// `material_features` hook user-define leaves the shaders out, and this
  /// then does nothing.
  ///
  /// A transmissive material and one with a lightmap have no triplanar
  /// shaders and draw by their UVs. Parallax occlusion needs UVs, so a
  /// material with both draws without parallax.
  ///
  /// Needs [PhysicallyBasedFeature.triplanar] in the [definition].
  double get triplanarScale => _triplanarScale;
  double _triplanarScale = 0.0;
  set triplanarScale(double value) {
    final clamped = math.max(value, 0.0);
    if (clamped == _triplanarScale) return;
    if (clamped > 0.0) _requireFeature(_triplanarFeature);
    final variant = (clamped > 0.0) != (_triplanarScale > 0.0);
    _triplanarScale = clamped;
    _markMaterialDataDirty(variant: variant);
  }

  /// The space the triplanar mapping is fixed in. Defaults to
  /// [TriplanarSpace.world], where textures line up across meshes that touch
  /// and slide across a mesh that moves.
  ///
  /// [TriplanarSpace.object] fixes it to the mesh, so the textures follow a
  /// mesh as it moves, each instance of an instanced mesh, and a skinned or
  /// morphed mesh from its rest pose. A mesh whose geometry builds its
  /// vertices in a shader of its own has no rest pose to read and is mapped
  /// wrongly. Unused while [triplanarScale] is `0`.
  TriplanarSpace get triplanarSpace => _triplanarSpace;
  TriplanarSpace _triplanarSpace = TriplanarSpace.world;
  set triplanarSpace(TriplanarSpace value) {
    if (value == _triplanarSpace) return;
    _triplanarSpace = value;
    _markMaterialDataDirty();
  }

  /// How tightly the three triplanar projections blend where the surface
  /// turns from one axis to the next, `1` to `64`. Defaults to `4`, and a
  /// higher value narrows the blend. Unused while [triplanarScale] is `0`.
  double get triplanarSharpness => _triplanarSharpness;
  double _triplanarSharpness = 4.0;
  set triplanarSharpness(double value) {
    _triplanarSharpness = value.clamp(1.0, 64.0);
    _markMaterialDataDirty();
  }

  /// Optional emissive texture. Defaults to white when null and is
  /// gated by [emissiveFactor].
  ///
  /// Accepts a [Texture2D] or a `RenderTexture` (sampled live).
  TextureSource? get emissiveTexture => _emissiveTexture;
  TextureSource? _emissiveTexture;
  set emissiveTexture(TextureSource? value) {
    if (identical(_emissiveTexture, value)) return;
    _emissiveTexture = value;
    _markMaterialDataDirty();
  }

  /// Linear RGBA emissive tint. Alpha is unused; the default
  /// `Vector4.zero()` disables emission. Flutter colors are sRGB; set one
  /// with [setEmissiveColor].
  Vector4 get emissiveFactor => _emissiveFactor;
  Vector4 _emissiveFactor = Vector4.zero();
  set emissiveFactor(Vector4 value) {
    _emissiveFactor = value;
    _markMaterialDataDirty();
  }

  /// Sets [emissiveFactor] from a Flutter [Rgba], decoding it from sRGB.
  /// Scale it past `1` with [emissiveStrength].
  void setEmissiveColor(Rgba color) => emissiveFactor = color.toLinearRgba();

  /// Multiplier for emissive radiance. Values above `1` produce HDR emission.
  double get emissiveStrength => _emissiveStrength;
  double _emissiveStrength = 1.0;
  set emissiveStrength(double value) {
    _emissiveStrength = value;
    _markMaterialDataDirty();
  }

  /// UV transform applied to [emissiveTexture].
  TextureTransform get emissiveTextureTransform => _emissiveTextureTransform;
  TextureTransform _emissiveTextureTransform = TextureTransform();
  set emissiveTextureTransform(TextureTransform value) {
    _emissiveTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [emissiveTexture].
  int get emissiveTextureTexCoord => _emissiveTextureTexCoord;
  int _emissiveTextureTexCoord = 0;
  set emissiveTextureTexCoord(int value) {
    _emissiveTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Optional ambient-occlusion texture (R channel). Defaults to white
  /// when null.
  ///
  /// Accepts a [Texture2D] or a `RenderTexture` (sampled live).
  TextureSource? get occlusionTexture => _occlusionTexture;
  TextureSource? _occlusionTexture;
  set occlusionTexture(TextureSource? value) {
    if (identical(_occlusionTexture, value)) return;
    _occlusionTexture = value;
    _markMaterialDataDirty();
  }

  /// UV transform applied to [occlusionTexture].
  TextureTransform get occlusionTextureTransform => _occlusionTextureTransform;
  TextureTransform _occlusionTextureTransform = TextureTransform();
  set occlusionTextureTransform(TextureTransform value) {
    _occlusionTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [occlusionTexture].
  int get occlusionTextureTexCoord => _occlusionTextureTexCoord;
  int _occlusionTextureTexCoord = 0;
  set occlusionTextureTexCoord(int value) {
    _occlusionTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Strength of [occlusionTexture]'s effect. `0` ignores the map; `1`
  /// applies it fully.
  double get occlusionStrength => _occlusionStrength;
  double _occlusionStrength = 1.0;
  set occlusionStrength(double value) {
    _occlusionStrength = value;
    _markMaterialDataDirty();
  }

  /// Baked indirect diffuse light, in linear radiance unless [lightmapRgbm] is
  /// set. Null (the default) leaves the material lit by the environment alone.
  ///
  /// A bound lightmap replaces the environment's spherical-harmonics diffuse
  /// ambient for this material rather than adding to it, so the baked bounce
  /// is not counted twice. Specular image-based lighting, the analytic lights,
  /// and [occlusionTexture] are unaffected.
  ///
  /// Selects a shader variant that carries the lightmap sampler, so binding
  /// one costs a pipeline the first time it is drawn. Not available on
  /// transmissive materials.
  ///
  /// Accepts a [Texture2D] or a `RenderTexture` (sampled live).
  ///
  /// Needs [PhysicallyBasedFeature.lightmap] in the [definition].
  // TODO(lightmap-serialization): carry the slot through the `.fscene` codecs
  // (lib/src/fscene/realize/) and the editor's material copy, which round-trip
  // every other texture slot.
  TextureSource? get lightmapTexture => _lightmapTexture;
  TextureSource? _lightmapTexture;
  set lightmapTexture(TextureSource? value) {
    if (identical(_lightmapTexture, value)) return;
    if (value != null) _requireFeature(_lightmapFeature);
    _lightmapTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [lightmapTexture].
  TextureTransform get lightmapTextureTransform => _lightmapTextureTransform;
  TextureTransform _lightmapTextureTransform = TextureTransform();
  set lightmapTextureTransform(TextureTransform value) {
    _lightmapTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [lightmapTexture]. Defaults to `1`,
  /// the channel bakers reserve for the non-overlapping lightmap unwrap.
  int get lightmapTextureTexCoord => _lightmapTextureTexCoord;
  int _lightmapTextureTexCoord = 1;
  set lightmapTextureTexCoord(int value) {
    _lightmapTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Multiplier applied to the decoded [lightmapTexture] radiance.
  double get lightmapIntensity => _lightmapIntensity;
  double _lightmapIntensity = 1.0;
  set lightmapIntensity(double value) {
    _lightmapIntensity = value;
    _markMaterialDataDirty();
  }

  /// Whether [lightmapTexture] is RGBM-encoded, an HDR bake packed into an LDR
  /// image with the shared multiplier in the alpha channel. `false` (the
  /// default) reads the texture as linear radiance.
  bool get lightmapRgbm => _lightmapRgbm;
  bool _lightmapRgbm = false;
  set lightmapRgbm(bool value) {
    if (_lightmapRgbm == value) return;
    _lightmapRgbm = value;
    _markMaterialDataDirty();
  }

  /// Per-material image-based-lighting environment, overriding the
  /// scene-wide `Scene.environment` when set.
  EnvironmentMap? environment;

  /// How the material's alpha is interpreted; see [AlphaMode].
  ///
  /// [AlphaMode.blend] always routes the material through the
  /// translucent pass regardless of [baseColorFactor]'s alpha.
  AlphaMode get alphaMode => _alphaMode;
  AlphaMode _alphaMode = AlphaMode.opaque;
  set alphaMode(AlphaMode value) {
    if (_alphaMode == value) return;
    _alphaMode = value;
    _markMaterialDataDirty();
  }

  /// Whether the material casts a shadow while it is not opaque.
  ///
  /// A blended material casts none by default. Set this on one that fades in
  /// or out, so its shadow stays for as long as it is drawn. The shadow is the
  /// whole shape's, whatever the alpha.
  @override
  bool castsShadowWhenTranslucent = false;

  /// Alpha-test threshold used when [alphaMode] is [AlphaMode.mask]:
  /// fragments whose alpha falls below this are discarded.
  double get alphaCutoff => _alphaCutoff;
  double _alphaCutoff = 0.5;
  set alphaCutoff(double value) {
    _alphaCutoff = value;
    _markMaterialDataDirty();
  }

  /// Dielectric specular weight texture.
  ///
  /// Needs [PhysicallyBasedFeature.specularMap] in the [definition].
  TextureSource? get specularTexture => _specularTexture;
  TextureSource? _specularTexture;
  set specularTexture(TextureSource? value) {
    if (identical(_specularTexture, value)) return;
    if (value != null) _requireFeature(_specularFeature);
    _specularTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [specularTexture].
  TextureTransform get specularTextureTransform => _specularTextureTransform;
  TextureTransform _specularTextureTransform = TextureTransform();
  set specularTextureTransform(TextureTransform value) {
    _specularTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [specularTexture].
  int get specularTextureTexCoord => _specularTextureTexCoord;
  int _specularTextureTexCoord = 0;
  set specularTextureTexCoord(int value) {
    _specularTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Dielectric specular weight.
  double get specular => _specular;
  double _specular = 1.0;
  set specular(double value) {
    _specular = value.clamp(0.0, 1.0);
    _markMaterialDataDirty(variant: true);
  }

  /// Dielectric specular color texture.
  ///
  /// Needs [PhysicallyBasedFeature.specularMap] in the [definition].
  TextureSource? get specularColorTexture => _specularColorTexture;
  TextureSource? _specularColorTexture;
  set specularColorTexture(TextureSource? value) {
    if (identical(_specularColorTexture, value)) return;
    if (value != null) _requireFeature(_specularFeature);
    _specularColorTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [specularColorTexture].
  TextureTransform get specularColorTextureTransform =>
      _specularColorTextureTransform;
  TextureTransform _specularColorTextureTransform = TextureTransform();
  set specularColorTextureTransform(TextureTransform value) {
    _specularColorTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [specularColorTexture].
  int get specularColorTextureTexCoord => _specularColorTextureTexCoord;
  int _specularColorTextureTexCoord = 0;
  set specularColorTextureTexCoord(int value) {
    _specularColorTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Linear dielectric specular color.
  Vector4 get specularColor => _specularColor;
  Vector4 _specularColor = Vector4.all(1.0);
  set specularColor(Vector4 value) {
    _specularColor = value;
    _markMaterialDataDirty(variant: true);
  }

  /// Index of refraction.
  double get ior => _ior;
  double _ior = 1.5;
  set ior(double value) {
    _ior = math.max(value, 1.0);
    _markMaterialDataDirty(variant: true);
  }

  /// Clearcoat weight texture.
  TextureSource? get clearcoatTexture => _clearcoatTexture;
  TextureSource? _clearcoatTexture;
  set clearcoatTexture(TextureSource? value) {
    if (identical(_clearcoatTexture, value)) return;
    _clearcoatTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [clearcoatTexture].
  TextureTransform get clearcoatTextureTransform => _clearcoatTextureTransform;
  TextureTransform _clearcoatTextureTransform = TextureTransform();
  set clearcoatTextureTransform(TextureTransform value) {
    _clearcoatTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [clearcoatTexture].
  int get clearcoatTextureTexCoord => _clearcoatTextureTexCoord;
  int _clearcoatTextureTexCoord = 0;
  set clearcoatTextureTexCoord(int value) {
    _clearcoatTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Clearcoat layer weight.
  ///
  /// Needs [PhysicallyBasedFeature.clearcoat] in the [definition].
  double get clearcoat => _clearcoat;
  double _clearcoat = 0.0;
  set clearcoat(double value) {
    if (value > 0.0) _requireFeature(_clearcoatFeature);
    _clearcoat = value.clamp(0.0, 1.0);
    _markMaterialDataDirty(variant: true);
  }

  /// Clearcoat roughness texture.
  TextureSource? get clearcoatRoughnessTexture => _clearcoatRoughnessTexture;
  TextureSource? _clearcoatRoughnessTexture;
  set clearcoatRoughnessTexture(TextureSource? value) {
    if (identical(_clearcoatRoughnessTexture, value)) return;
    _clearcoatRoughnessTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [clearcoatRoughnessTexture].
  TextureTransform get clearcoatRoughnessTextureTransform =>
      _clearcoatRoughnessTextureTransform;
  TextureTransform _clearcoatRoughnessTextureTransform = TextureTransform();
  set clearcoatRoughnessTextureTransform(TextureTransform value) {
    _clearcoatRoughnessTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [clearcoatRoughnessTexture].
  int get clearcoatRoughnessTextureTexCoord =>
      _clearcoatRoughnessTextureTexCoord;
  int _clearcoatRoughnessTextureTexCoord = 0;
  set clearcoatRoughnessTextureTexCoord(int value) {
    _clearcoatRoughnessTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Clearcoat perceptual roughness.
  double get clearcoatRoughness => _clearcoatRoughness;
  double _clearcoatRoughness = 0.0;
  set clearcoatRoughness(double value) {
    _clearcoatRoughness = value.clamp(0.0, 1.0);
    _markMaterialDataDirty();
  }

  /// Clearcoat tangent-space normal texture.
  TextureSource? get clearcoatNormalTexture => _clearcoatNormalTexture;
  TextureSource? _clearcoatNormalTexture;
  set clearcoatNormalTexture(TextureSource? value) {
    if (identical(_clearcoatNormalTexture, value)) return;
    _clearcoatNormalTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [clearcoatNormalTexture].
  TextureTransform get clearcoatNormalTextureTransform =>
      _clearcoatNormalTextureTransform;
  TextureTransform _clearcoatNormalTextureTransform = TextureTransform();
  set clearcoatNormalTextureTransform(TextureTransform value) {
    _clearcoatNormalTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [clearcoatNormalTexture].
  int get clearcoatNormalTextureTexCoord => _clearcoatNormalTextureTexCoord;
  int _clearcoatNormalTextureTexCoord = 0;
  set clearcoatNormalTextureTexCoord(int value) {
    _clearcoatNormalTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Clearcoat normal-map strength on each tangent axis.
  Vector2 get clearcoatNormalScale => _clearcoatNormalScale;
  Vector2 _clearcoatNormalScale = Vector2.all(1.0);
  set clearcoatNormalScale(Vector2 value) {
    _clearcoatNormalScale = value;
    _markMaterialDataDirty();
  }

  /// Sheen color texture.
  TextureSource? get sheenColorTexture => _sheenColorTexture;
  TextureSource? _sheenColorTexture;
  set sheenColorTexture(TextureSource? value) {
    if (identical(_sheenColorTexture, value)) return;
    _sheenColorTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [sheenColorTexture].
  TextureTransform get sheenColorTextureTransform =>
      _sheenColorTextureTransform;
  TextureTransform _sheenColorTextureTransform = TextureTransform();
  set sheenColorTextureTransform(TextureTransform value) {
    _sheenColorTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [sheenColorTexture].
  int get sheenColorTextureTexCoord => _sheenColorTextureTexCoord;
  int _sheenColorTextureTexCoord = 0;
  set sheenColorTextureTexCoord(int value) {
    _sheenColorTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Linear sheen color.
  ///
  /// Needs [PhysicallyBasedFeature.sheen] in the [definition].
  Vector4 get sheenColor => _sheenColor;
  Vector4 _sheenColor = Vector4.zero();
  set sheenColor(Vector4 value) {
    if (_hasSheen(value)) _requireFeature(_sheenFeature);
    _sheenColor = value;
    _markMaterialDataDirty(variant: true);
  }

  /// Sheen roughness texture.
  TextureSource? get sheenRoughnessTexture => _sheenRoughnessTexture;
  TextureSource? _sheenRoughnessTexture;
  set sheenRoughnessTexture(TextureSource? value) {
    if (identical(_sheenRoughnessTexture, value)) return;
    _sheenRoughnessTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [sheenRoughnessTexture].
  TextureTransform get sheenRoughnessTextureTransform =>
      _sheenRoughnessTextureTransform;
  TextureTransform _sheenRoughnessTextureTransform = TextureTransform();
  set sheenRoughnessTextureTransform(TextureTransform value) {
    _sheenRoughnessTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [sheenRoughnessTexture].
  int get sheenRoughnessTextureTexCoord => _sheenRoughnessTextureTexCoord;
  int _sheenRoughnessTextureTexCoord = 0;
  set sheenRoughnessTextureTexCoord(int value) {
    _sheenRoughnessTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Sheen perceptual roughness.
  double get sheenRoughness => _sheenRoughness;
  double _sheenRoughness = 0.0;
  set sheenRoughness(double value) {
    _sheenRoughness = value.clamp(0.0, 1.0);
    _markMaterialDataDirty();
  }

  /// Specular transmission texture.
  TextureSource? get transmissionTexture => _transmissionTexture;
  TextureSource? _transmissionTexture;
  set transmissionTexture(TextureSource? value) {
    if (identical(_transmissionTexture, value)) return;
    _transmissionTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [transmissionTexture].
  TextureTransform get transmissionTextureTransform =>
      _transmissionTextureTransform;
  TextureTransform _transmissionTextureTransform = TextureTransform();
  set transmissionTextureTransform(TextureTransform value) {
    _transmissionTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [transmissionTexture].
  int get transmissionTextureTexCoord => _transmissionTextureTexCoord;
  int _transmissionTextureTexCoord = 0;
  set transmissionTextureTexCoord(int value) {
    _transmissionTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Specular transmission weight.
  ///
  /// Needs [PhysicallyBasedFeature.transmission] in the [definition].
  double get transmission => _transmission;
  double _transmission = 0.0;
  set transmission(double value) {
    final next = value.clamp(0.0, 1.0);
    if (next > 0.0) _requireFeature(_transmissionFeature);
    _transmission = next;
    _markMaterialDataDirty(variant: true);
  }

  /// Diffuse transmission weight texture.
  TextureSource? get diffuseTransmissionTexture => _diffuseTransmissionTexture;
  TextureSource? _diffuseTransmissionTexture;
  set diffuseTransmissionTexture(TextureSource? value) {
    if (identical(_diffuseTransmissionTexture, value)) return;
    _diffuseTransmissionTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [diffuseTransmissionTexture].
  TextureTransform get diffuseTransmissionTextureTransform =>
      _diffuseTransmissionTextureTransform;
  TextureTransform _diffuseTransmissionTextureTransform = TextureTransform();
  set diffuseTransmissionTextureTransform(TextureTransform value) {
    _diffuseTransmissionTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [diffuseTransmissionTexture].
  int get diffuseTransmissionTextureTexCoord =>
      _diffuseTransmissionTextureTexCoord;
  int _diffuseTransmissionTextureTexCoord = 0;
  set diffuseTransmissionTextureTexCoord(int value) {
    _diffuseTransmissionTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Diffuse transmission weight.
  ///
  /// Needs [PhysicallyBasedFeature.diffuseTransmission] in the [definition].
  double get diffuseTransmission => _diffuseTransmission;
  double _diffuseTransmission = 0.0;
  set diffuseTransmission(double value) {
    if (value > 0.0) _requireFeature(_diffuseTransmissionFeature);
    _diffuseTransmission = value.clamp(0.0, 1.0);
    _markMaterialDataDirty(variant: true);
  }

  /// Diffuse transmission color texture.
  TextureSource? get diffuseTransmissionColorTexture =>
      _diffuseTransmissionColorTexture;
  TextureSource? _diffuseTransmissionColorTexture;
  set diffuseTransmissionColorTexture(TextureSource? value) {
    if (identical(_diffuseTransmissionColorTexture, value)) return;
    _diffuseTransmissionColorTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [diffuseTransmissionColorTexture].
  TextureTransform get diffuseTransmissionColorTextureTransform =>
      _diffuseTransmissionColorTextureTransform;
  TextureTransform _diffuseTransmissionColorTextureTransform =
      TextureTransform();
  set diffuseTransmissionColorTextureTransform(TextureTransform value) {
    _diffuseTransmissionColorTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [diffuseTransmissionColorTexture].
  int get diffuseTransmissionColorTextureTexCoord =>
      _diffuseTransmissionColorTextureTexCoord;
  int _diffuseTransmissionColorTextureTexCoord = 0;
  set diffuseTransmissionColorTextureTexCoord(int value) {
    _diffuseTransmissionColorTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Linear diffuse transmission color.
  Vector4 get diffuseTransmissionColor => _diffuseTransmissionColor;
  Vector4 _diffuseTransmissionColor = Vector4.all(1.0);
  set diffuseTransmissionColor(Vector4 value) {
    _diffuseTransmissionColor = value;
    _markMaterialDataDirty();
  }

  /// Volume thickness texture.
  TextureSource? get thicknessTexture => _thicknessTexture;
  TextureSource? _thicknessTexture;
  set thicknessTexture(TextureSource? value) {
    if (identical(_thicknessTexture, value)) return;
    _thicknessTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [thicknessTexture].
  TextureTransform get thicknessTextureTransform => _thicknessTextureTransform;
  TextureTransform _thicknessTextureTransform = TextureTransform();
  set thicknessTextureTransform(TextureTransform value) {
    _thicknessTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [thicknessTexture].
  int get thicknessTextureTexCoord => _thicknessTextureTexCoord;
  int _thicknessTextureTexCoord = 0;
  set thicknessTextureTexCoord(int value) {
    _thicknessTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Volume thickness in scene units.
  double get thickness => _thickness;
  double _thickness = 0.0;
  set thickness(double value) {
    _thickness = math.max(value, 0.0);
    _markMaterialDataDirty();
  }

  /// Distance at which volume attenuation reaches [attenuationColor].
  double get attenuationDistance => _attenuationDistance;
  double _attenuationDistance = double.infinity;
  set attenuationDistance(double value) {
    _attenuationDistance = value;
    _markMaterialDataDirty();
  }

  /// Linear volume attenuation color.
  Vector4 get attenuationColor => _attenuationColor;
  Vector4 _attenuationColor = Vector4.all(1.0);
  set attenuationColor(Vector4 value) {
    _attenuationColor = value;
    _markMaterialDataDirty();
  }

  /// Chromatic transmission spread.
  double get dispersion => _dispersion;
  double _dispersion = 0.0;
  set dispersion(double value) {
    _dispersion = math.max(value, 0.0);
    _markMaterialDataDirty();
  }

  /// Iridescence weight texture.
  TextureSource? get iridescenceTexture => _iridescenceTexture;
  TextureSource? _iridescenceTexture;
  set iridescenceTexture(TextureSource? value) {
    if (identical(_iridescenceTexture, value)) return;
    _iridescenceTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [iridescenceTexture].
  TextureTransform get iridescenceTextureTransform =>
      _iridescenceTextureTransform;
  TextureTransform _iridescenceTextureTransform = TextureTransform();
  set iridescenceTextureTransform(TextureTransform value) {
    _iridescenceTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [iridescenceTexture].
  int get iridescenceTextureTexCoord => _iridescenceTextureTexCoord;
  int _iridescenceTextureTexCoord = 0;
  set iridescenceTextureTexCoord(int value) {
    _iridescenceTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Iridescence layer weight.
  ///
  /// Needs [PhysicallyBasedFeature.iridescence] in the [definition].
  double get iridescence => _iridescence;
  double _iridescence = 0.0;
  set iridescence(double value) {
    if (value > 0.0) _requireFeature(_iridescenceFeature);
    _iridescence = value.clamp(0.0, 1.0);
    _markMaterialDataDirty(variant: true);
  }

  /// Iridescent film index of refraction.
  double get iridescenceIor => _iridescenceIor;
  double _iridescenceIor = 1.3;
  set iridescenceIor(double value) {
    _iridescenceIor = math.max(value, 1.0);
    _markMaterialDataDirty();
  }

  /// Iridescent film-thickness texture.
  TextureSource? get iridescenceThicknessTexture =>
      _iridescenceThicknessTexture;
  TextureSource? _iridescenceThicknessTexture;
  set iridescenceThicknessTexture(TextureSource? value) {
    if (identical(_iridescenceThicknessTexture, value)) return;
    _iridescenceThicknessTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [iridescenceThicknessTexture].
  TextureTransform get iridescenceThicknessTextureTransform =>
      _iridescenceThicknessTextureTransform;
  TextureTransform _iridescenceThicknessTextureTransform = TextureTransform();
  set iridescenceThicknessTextureTransform(TextureTransform value) {
    _iridescenceThicknessTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [iridescenceThicknessTexture].
  int get iridescenceThicknessTextureTexCoord =>
      _iridescenceThicknessTextureTexCoord;
  int _iridescenceThicknessTextureTexCoord = 0;
  set iridescenceThicknessTextureTexCoord(int value) {
    _iridescenceThicknessTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Minimum iridescent film thickness in nanometres.
  double get iridescenceThicknessMinimum => _iridescenceThicknessMinimum;
  double _iridescenceThicknessMinimum = 100.0;
  set iridescenceThicknessMinimum(double value) {
    _iridescenceThicknessMinimum = value;
    _markMaterialDataDirty();
  }

  /// Maximum iridescent film thickness in nanometres.
  double get iridescenceThicknessMaximum => _iridescenceThicknessMaximum;
  double _iridescenceThicknessMaximum = 400.0;
  set iridescenceThicknessMaximum(double value) {
    _iridescenceThicknessMaximum = value;
    _markMaterialDataDirty();
  }

  /// Anisotropy direction and strength texture.
  TextureSource? get anisotropyTexture => _anisotropyTexture;
  TextureSource? _anisotropyTexture;
  set anisotropyTexture(TextureSource? value) {
    if (identical(_anisotropyTexture, value)) return;
    _anisotropyTexture = value;
    _markMaterialDataDirty(variant: true);
  }

  /// UV transform applied to [anisotropyTexture].
  TextureTransform get anisotropyTextureTransform =>
      _anisotropyTextureTransform;
  TextureTransform _anisotropyTextureTransform = TextureTransform();
  set anisotropyTextureTransform(TextureTransform value) {
    _anisotropyTextureTransform = value;
    _markMaterialDataDirty();
  }

  /// Texture-coordinate channel used by [anisotropyTexture].
  int get anisotropyTextureTexCoord => _anisotropyTextureTexCoord;
  int _anisotropyTextureTexCoord = 0;
  set anisotropyTextureTexCoord(int value) {
    _anisotropyTextureTexCoord = value.clamp(0, 1);
    _markMaterialDataDirty();
  }

  /// Anisotropic reflection strength.
  ///
  /// Needs [PhysicallyBasedFeature.anisotropy] in the [definition].
  double get anisotropy => _anisotropy;
  double _anisotropy = 0.0;
  set anisotropy(double value) {
    if (value > 0.0) _requireFeature(_anisotropyFeature);
    _anisotropy = value.clamp(0.0, 1.0);
    _markMaterialDataDirty(variant: true);
  }

  /// Anisotropy direction rotation in radians.
  double get anisotropyRotation => _anisotropyRotation;
  double _anisotropyRotation = 0.0;
  set anisotropyRotation(double value) {
    _anisotropyRotation = value;
    _markMaterialDataDirty();
  }

  static const int _specularFeature = 1 << 0;
  static const int _clearcoatFeature = 1 << 1;
  static const int _sheenFeature = 1 << 2;
  static const int _transmissionFeature = 1 << 3;
  static const int _diffuseTransmissionFeature = 1 << 4;
  static const int _iridescenceFeature = 1 << 5;
  static const int _anisotropyFeature = 1 << 6;
  // Outside the 0x7f physical-feature mask below: a lightmap picks a shader
  // variant without pulling the material onto the physical path.
  static const int _lightmapFeature = 1 << 7;
  // Also outside the mask: parallax picks its own standard entries, and its
  // own twins of the physical ones.
  static const int _parallaxFeature = 1 << 8;
  // Outside the mask too: triplanar mapping picks its own entries the same
  // way.
  static const int _triplanarFeature = 1 << 10;
  // Not part of [_variantKey]: every shader samples the normal map.
  // TODO(shader-variants-normal-map): build variants without it.
  static const int _normalMapFeature = 1 << 9;
  // The features one opaque physical shader carries together, so a
  // definition that lists any draws with it whatever the values are.
  static const int _extensionFeatures =
      _specularFeature |
      _clearcoatFeature |
      _sheenFeature |
      _diffuseTransmissionFeature |
      _iridescenceFeature |
      _anisotropyFeature;

  int _variantKey = 0;
  bool _materialDataDirty = true;
  PhysicalMaterialVariant? _preparedVariant;

  void _markMaterialDataDirty({bool variant = false}) {
    _materialDataDirty = true;
    if (!variant) return;
    final previousTransmission = _usesTransmissionVariant;
    _variantKey = _computeVariantKey();
    _requestParallaxShadersIfNeeded();
    _requestTriplanarShadersIfNeeded();
    _updateStandardShaderNames();
    _requestPhysicalAssetsIfNeeded();
    if (previousTransmission != _usesTransmissionVariant) {
      markMaterialSceneInputsChanged();
    }
  }

  /// Whether the scalar specular inputs differ from the glTF defaults, in
  /// which case the standard shader's dielectric F0 carries their product.
  bool get _hasScalarSpecularConfiguration =>
      ior != 1.5 ||
      specular != 1.0 ||
      specularColor.x != 1.0 ||
      specularColor.y != 1.0 ||
      specularColor.z != 1.0;

  /// The dielectric specular reflectance at normal incidence the standard
  /// shader path uses for these inputs, `clamp(((ior - 1) / (ior + 1))^2 *
  /// specularColor * specular, 0, 1)` per `KHR_materials_ior` and
  /// `KHR_materials_specular`, which is the same product the physical shader
  /// forms from its material inputs. Returns 0.04 for the defaults.
  @visibleForTesting
  static Vector3 dielectricSpecularF0({
    required double ior,
    required double specular,
    required Vector4 specularColor,
  }) {
    final clampedIor = math.max(ior, 1.0);
    final iorF0 = math.pow((clampedIor - 1.0) / (clampedIor + 1.0), 2.0);
    return Vector3(
      (iorF0 * specularColor.x * specular).clamp(0.0, 1.0).toDouble(),
      (iorF0 * specularColor.y * specular).clamp(0.0, 1.0).toDouble(),
      (iorF0 * specularColor.z * specular).clamp(0.0, 1.0).toDouble(),
    );
  }

  int _computeVariantKey() {
    // The extensions come from the definition, so changing a value never
    // moves a material between the standard and physical shaders. Scalar
    // ior, specular factor, and specular color fold into the standard
    // shader's dielectric F0 (see dielectricSpecularF0), so only a specular
    // texture is an extension.
    var key = _definedFeatures & _extensionFeatures;
    // Transmission, a lightmap and parallax each draw with shaders of their
    // own layout, picked while the value that needs them is set.
    // TODO(shader-variants-layout-features): pick these from the definition
    // too, once each has a neutral binding for a material that leaves it
    // unset.
    if (transmission > 0.0) key |= _transmissionFeature;
    if (lightmapTexture != null) key |= _lightmapFeature;
    if (parallaxScale > 0.0 && normalTexture != null) key |= _parallaxFeature;
    if (triplanarScale > 0.0) key |= _triplanarFeature;

    final textures = <TextureSource?>[
      specularTexture,
      specularColorTexture,
      clearcoatTexture,
      clearcoatRoughnessTexture,
      clearcoatNormalTexture,
      sheenColorTexture,
      sheenRoughnessTexture,
      transmissionTexture,
      diffuseTransmissionTexture,
      diffuseTransmissionColorTexture,
      thicknessTexture,
      iridescenceTexture,
      iridescenceThicknessTexture,
      anisotropyTexture,
    ];
    for (var i = 0; i < textures.length; i++) {
      if (textures[i] != null) key |= 1 << (16 + i);
    }
    return key;
  }

  /// The feature bitmask that selects this material's shader variant.
  @internal
  @visibleForTesting
  int get variantKey => _variantKey;

  bool get _usesPhysicalVariant => (_variantKey & 0x7f) != 0;

  // Starts the physical bundle loading as soon as a feature needs it, usually
  // during setup, so it is in before the first frame.
  void _requestPhysicalAssetsIfNeeded() {
    if (_usesPhysicalVariant && !physicalMaterialResourcesReady) {
      requestPhysicalMaterialResources();
    }
  }

  @internal
  @override
  bool get awaitsDeferredResources =>
      (_usesPhysicalVariant &&
          physicalVariantShadersAwaited(
            transmissive: _usesTransmissionVariant,
            layout: _surfaceLayout,
          )) ||
      (_wantsParallax && !parallaxShaderLibraryReady) ||
      (_wantsTriplanar && !triplanarShaderBundle.ready);

  /// The bit [variantKey] sets when parallax occlusion is on.
  @internal
  @visibleForTesting
  static int get parallaxVariantBit => _parallaxFeature;

  // Whether the material asks for parallax and the build has it. The shaders
  // may still be loading; [_usesParallaxVariant] says whether they draw.
  bool get _wantsParallax {
    if ((_variantKey & _parallaxFeature) == 0) return false;
    if (materialFeatureCompiledOut(MaterialFeature.parallaxOcclusion)) {
      warnMaterialFeatureCompiledOut(MaterialFeature.parallaxOcclusion);
      return false;
    }
    return true;
  }

  // Whether this material draws with the parallax entries now. Transmission
  // has no parallax twins.
  // TODO(parallax-transmission): give PhysicalTransmission parallax twins.
  bool get _usesParallaxVariant =>
      _wantsParallax &&
      parallaxShaderLibraryReady &&
      !_usesTransmissionVariant &&
      !_usesLightmapVariant &&
      !_wantsTriplanar;

  /// The bit [variantKey] sets when triplanar mapping is on.
  @internal
  @visibleForTesting
  static int get triplanarVariantBit => _triplanarFeature;

  // Whether the material asks for triplanar mapping and the build has it.
  // The shaders may still be loading; [_usesTriplanarVariant] says whether
  // they draw.
  bool get _wantsTriplanar {
    if ((_variantKey & _triplanarFeature) == 0) return false;
    if (materialFeatureCompiledOut(MaterialFeature.triplanar)) {
      warnMaterialFeatureCompiledOut(MaterialFeature.triplanar);
      return false;
    }
    return true;
  }

  // Whether this material draws with the triplanar entries now. Transmission
  // and a lightmap have no triplanar twins.
  // TODO(triplanar-transmission): give PhysicalTransmission triplanar twins.
  // TODO(triplanar-lightmap): add lightmap twins to the triplanar entries,
  // for baked ground with no UVs of its own.
  bool get _usesTriplanarVariant =>
      _wantsTriplanar &&
      triplanarShaderBundle.ready &&
      !_usesTransmissionVariant &&
      !_usesLightmapVariant;

  // Starts the triplanar bundle loading once a material wants it, and picks
  // the triplanar entries when it lands.
  void _requestTriplanarShadersIfNeeded() {
    if (!_wantsTriplanar || triplanarShaderBundle.ready) return;
    triplanarShaderBundle.request();
    final load = triplanarShaderBundle.load;
    if (load == null || identical(load, _triplanarLoadListened)) return;
    _triplanarLoadListened = load;
    load.then((_) => _markMaterialDataDirty(variant: true));
  }

  Future<void>? _triplanarLoadListened;

  // Whether the silhouette cuts this material's draws.
  bool get _usesParallaxSilhouette {
    if (_parallaxSilhouette == null || !_usesParallaxVariant) return false;
    if (materialFeatureCompiledOut(MaterialFeature.parallaxSilhouette)) {
      warnMaterialFeatureCompiledOut(MaterialFeature.parallaxSilhouette);
      return false;
    }
    return true;
  }

  // Starts the parallax bundle loading once a material wants it, and picks
  // the parallax entries when it lands.
  void _requestParallaxShadersIfNeeded() {
    if (!_wantsParallax || parallaxShaderLibraryReady) return;
    requestParallaxShaderLibrary();
    final load = parallaxShaderLibraryLoad;
    if (load == null || identical(load, _parallaxLoadListened)) return;
    _parallaxLoadListened = load;
    load.then((_) => _markMaterialDataDirty(variant: true));
  }

  Future<void>? _parallaxLoadListened;

  /// The bit [variantKey] sets when a baked lightmap is bound.
  @internal
  @visibleForTesting
  static int get lightmapVariantBit => _lightmapFeature;

  // A bake is baked into the surface, not refracted through it, so only the
  // opaque material ships lightmap entries.
  // TODO(lightmap-transmission): generate them for the transmission material
  // too if a transmissive lightmapped surface ever comes up.
  bool get _usesLightmapVariant =>
      (_variantKey & _lightmapFeature) != 0 && !_usesTransmissionVariant;

  /// Whether serialization must preserve physical extension state.
  @internal
  bool get hasPhysicalConfiguration =>
      ((_usedFeatures() | _definedFeatures) & 0x7f) != 0 ||
      _hasScalarSpecularConfiguration ||
      clearcoatRoughness != 0.0 ||
      clearcoatNormalScale != Vector2.all(1.0) ||
      sheenRoughness != 0.0 ||
      thickness != 0.0 ||
      attenuationDistance != double.infinity ||
      attenuationColor != Vector4.all(1.0) ||
      dispersion != 0.0 ||
      iridescenceIor != 1.3 ||
      iridescenceThicknessMinimum != 100.0 ||
      iridescenceThicknessMaximum != 400.0 ||
      anisotropyRotation != 0.0;

  bool get _usesTransmissionVariant =>
      (_variantKey & _transmissionFeature) != 0;

  // The family of entries this material draws with now. A feature whose
  // shaders have not arrived, or that another one overrides, is not in it.
  SurfaceLayout get _surfaceLayout => _usesTriplanarVariant
      ? SurfaceLayout.triplanar
      : _usesParallaxVariant
      ? SurfaceLayout.parallax
      : _usesLightmapVariant
      ? SurfaceLayout.lightmap
      : SurfaceLayout.plain;

  // The family the standard-path entries are set to, swapped when a lightmap
  // is bound so the shader that samples it is also the one the lightmap is
  // bound to, and when parallax turns on.
  SurfaceLayout _standardLayout = SurfaceLayout.plain;

  void _updateStandardShaderNames() {
    if (_usesLightmapVariant && _wantsParallax) _warnParallaxLightmap();
    if (_wantsTriplanar &&
        (_usesLightmapVariant || _usesTransmissionVariant || _wantsParallax)) {
      _warnTriplanarWithAnotherLayout();
    }
    final layout = _surfaceLayout;
    if (layout == _standardLayout) return;
    _standardLayout = layout;
    _setStandardShaderNames(layout);
  }

  // A lightmap wins over parallax, which has no lightmap entries, since
  // dropping the bake would change the lighting rather than the detail.
  // TODO(parallax-lightmap): add lightmap twins to the parallax entries.
  bool _warnedParallaxLightmap = false;
  void _warnParallaxLightmap() {
    if (_warnedParallaxLightmap) return;
    _warnedParallaxLightmap = true;
    debugPrint(
      'PhysicallyBasedMaterial "$name" has a lightmap and parallaxScale, and '
      'parallax has no lightmap shaders yet, so it draws without parallax.',
    );
  }

  // A lightmap and transmission win over triplanar mapping, which has no
  // entries for either, and triplanar mapping wins over parallax, which
  // marches in UVs a triplanar surface does not use.
  bool _warnedTriplanarLayout = false;
  void _warnTriplanarWithAnotherLayout() {
    if (_warnedTriplanarLayout) return;
    _warnedTriplanarLayout = true;
    debugPrint(
      'PhysicallyBasedMaterial "$name" has triplanarScale and a lightmap, '
      'transmission or parallaxScale. A lightmapped or transmissive material '
      'draws without triplanar mapping, and a triplanar one without '
      'parallax.',
    );
  }

  // The standard entry families, shared by every material on them and made
  // when one first draws with them.
  static final Map<SurfaceLayout, FragmentVariants> _standardFamilies = {};

  static FragmentVariants _standardFamily(SurfaceLayout layout) =>
      _standardFamilies[layout] ??= FragmentVariants.named(
        withDebugViewTwins(
          standardFragmentVariants(layout.standardPrefix, layout.bit),
        ),
        family: layout.standardPrefix,
      );

  void _setStandardShaderNames(SurfaceLayout layout) {
    setFragmentVariantFamily(_standardFamily(layout));
  }

  @override
  int get materialShaderFeatureBits => _standardLayout.bit;

  @override
  EnvironmentMap drawEnvironment(Lighting lighting) =>
      environment ?? lighting.environmentMap;

  void _ensurePreparedVariant() {
    if (!_materialDataDirty) return;
    if (!_usesPhysicalVariant) {
      _preparedVariant = null;
      _materialDataDirty = false;
      return;
    }
    final lightmapped = _usesLightmapVariant;
    final layout = _surfaceLayout;
    if (!physicalVariantShadersReady(
      transmissive: _usesTransmissionVariant,
      layout: layout,
    )) {
      // Draws with the standard shader until its shaders arrive. A scene
      // holds its frames while the load is in flight, so this shows only if
      // the load failed or a capture runs during it. Stays dirty to prepare
      // later.
      return;
    }
    if (lightmapTexture != null && !lightmapped) {
      debugPrint(
        'PhysicallyBasedMaterial "$name" is transmissive, which has no baked '
        'lightmap variant, so its lightmapTexture is ignored. '
        'TODO(lightmap-transmission): generate the lightmap entries for the '
        'transmission material.',
      );
    }
    final descriptor = _toDescriptor();
    final prepared = _preparedVariant;
    if (prepared == null ||
        prepared.transmissive != _usesTransmissionVariant ||
        prepared.layout != layout) {
      _preparedVariant = PhysicalMaterialVariant.fromDescriptor(
        descriptor,
        layout: layout,
      );
    } else {
      prepared.updateDescriptor(descriptor);
    }
    // The definition's extensions pick the variant, so a value never does.
    _preparedVariant!.extensionBits = physicalExtensionBitsOf([
      for (final feature in _definition.features) feature.name,
    ]);
    _preparedVariant!.setLightmap(
      _texture(
        lightmapTexture,
        lightmapTextureTransform,
        lightmapTextureTexCoord,
      ),
      intensity: lightmapIntensity,
      rgbm: lightmapRgbm,
    );
    _materialDataDirty = false;
  }

  PhysicalTexture _texture(
    TextureSource? source,
    TextureTransform transform,
    int texCoord,
  ) =>
      PhysicalTexture(source: source, transform: transform, texCoord: texCoord);

  PhysicalMaterialDescriptor _toDescriptor() => PhysicalMaterialDescriptor(
    name: name,
    baseColorTexture: _texture(
      baseColorTexture,
      baseColorTextureTransform,
      baseColorTextureTexCoord,
    ),
    baseColor: baseColorFactor,
    metallicRoughnessTexture: _texture(
      metallicRoughnessTexture,
      metallicRoughnessTextureTransform,
      metallicRoughnessTextureTexCoord,
    ),
    metallic: metallicFactor,
    roughness: roughnessFactor,
    normalTexture: _texture(
      normalTexture,
      normalTextureTransform,
      normalTextureTexCoord,
    ),
    normalScale: normalScale,
    occlusionTexture: _texture(
      occlusionTexture,
      occlusionTextureTransform,
      occlusionTextureTexCoord,
    ),
    occlusionStrength: occlusionStrength,
    emissiveTexture: _texture(
      emissiveTexture,
      emissiveTextureTransform,
      emissiveTextureTexCoord,
    ),
    emissive: emissiveFactor,
    emissiveStrength: emissiveStrength,
    specularTexture: _texture(
      specularTexture,
      specularTextureTransform,
      specularTextureTexCoord,
    ),
    specular: specular,
    specularColorTexture: _texture(
      specularColorTexture,
      specularColorTextureTransform,
      specularColorTextureTexCoord,
    ),
    specularColor: specularColor,
    ior: ior,
    clearcoatTexture: _texture(
      clearcoatTexture,
      clearcoatTextureTransform,
      clearcoatTextureTexCoord,
    ),
    clearcoat: clearcoat,
    clearcoatRoughnessTexture: _texture(
      clearcoatRoughnessTexture,
      clearcoatRoughnessTextureTransform,
      clearcoatRoughnessTextureTexCoord,
    ),
    clearcoatRoughness: clearcoatRoughness,
    clearcoatNormalTexture: _texture(
      clearcoatNormalTexture,
      clearcoatNormalTextureTransform,
      clearcoatNormalTextureTexCoord,
    ),
    clearcoatNormalScale: clearcoatNormalScale,
    sheenColorTexture: _texture(
      sheenColorTexture,
      sheenColorTextureTransform,
      sheenColorTextureTexCoord,
    ),
    sheenColor: sheenColor,
    sheenRoughnessTexture: _texture(
      sheenRoughnessTexture,
      sheenRoughnessTextureTransform,
      sheenRoughnessTextureTexCoord,
    ),
    sheenRoughness: sheenRoughness,
    transmissionTexture: _texture(
      transmissionTexture,
      transmissionTextureTransform,
      transmissionTextureTexCoord,
    ),
    transmission: transmission,
    diffuseTransmissionTexture: _texture(
      diffuseTransmissionTexture,
      diffuseTransmissionTextureTransform,
      diffuseTransmissionTextureTexCoord,
    ),
    diffuseTransmission: diffuseTransmission,
    diffuseTransmissionColorTexture: _texture(
      diffuseTransmissionColorTexture,
      diffuseTransmissionColorTextureTransform,
      diffuseTransmissionColorTextureTexCoord,
    ),
    diffuseTransmissionColor: diffuseTransmissionColor,
    thicknessTexture: _texture(
      thicknessTexture,
      thicknessTextureTransform,
      thicknessTextureTexCoord,
    ),
    thickness: thickness,
    attenuationDistance: attenuationDistance,
    attenuationColor: attenuationColor,
    dispersion: dispersion,
    iridescenceTexture: _texture(
      iridescenceTexture,
      iridescenceTextureTransform,
      iridescenceTextureTexCoord,
    ),
    iridescence: iridescence,
    iridescenceIor: iridescenceIor,
    iridescenceThicknessTexture: _texture(
      iridescenceThicknessTexture,
      iridescenceThicknessTextureTransform,
      iridescenceThicknessTextureTexCoord,
    ),
    iridescenceThicknessMinimum: iridescenceThicknessMinimum,
    iridescenceThicknessMaximum: iridescenceThicknessMaximum,
    anisotropyTexture: _texture(
      anisotropyTexture,
      anisotropyTextureTransform,
      anisotropyTextureTexCoord,
    ),
    anisotropy: anisotropy,
    anisotropyRotation: anisotropyRotation,
    parallaxScale: parallaxScale,
    parallaxMaxSteps: parallaxMaxSteps,
    parallaxShadowStrength: parallaxShadowStrength,
    parallaxSilhouette: parallaxSilhouette,
    triplanarScale: triplanarScale,
    triplanarSharpness: triplanarSharpness,
    triplanarSpace: triplanarSpace,
    alphaMode: alphaMode,
    alphaCutoff: alphaCutoff,
    doubleSided: doubleSided,
  );

  void _applyDescriptor(PhysicalMaterialDescriptor descriptor) {
    name = descriptor.name;
    _applyTexture(
      descriptor.baseColorTexture,
      (source) => _baseColorTexture = source,
      (transform) => baseColorTextureTransform = transform,
      (texCoord) => baseColorTextureTexCoord = texCoord,
    );
    _baseColorFactor = descriptor.baseColor;
    _applyTexture(
      descriptor.metallicRoughnessTexture,
      (source) => _metallicRoughnessTexture = source,
      (transform) => metallicRoughnessTextureTransform = transform,
      (texCoord) => metallicRoughnessTextureTexCoord = texCoord,
    );
    _metallicFactor = descriptor.metallic;
    _roughnessFactor = descriptor.roughness;
    _applyTexture(
      descriptor.normalTexture,
      (source) => _normalTexture = source,
      (transform) => normalTextureTransform = transform,
      (texCoord) => normalTextureTexCoord = texCoord,
    );
    _normalScale = descriptor.normalScale;
    _applyTexture(
      descriptor.occlusionTexture,
      (source) => _occlusionTexture = source,
      (transform) => occlusionTextureTransform = transform,
      (texCoord) => occlusionTextureTexCoord = texCoord,
    );
    _occlusionStrength = descriptor.occlusionStrength;
    _applyTexture(
      descriptor.emissiveTexture,
      (source) => _emissiveTexture = source,
      (transform) => emissiveTextureTransform = transform,
      (texCoord) => emissiveTextureTexCoord = texCoord,
    );
    _emissiveFactor = descriptor.emissive;
    _emissiveStrength = descriptor.emissiveStrength;
    _applyAdvancedDescriptor(descriptor);
    _alphaMode = descriptor.alphaMode;
    _alphaCutoff = descriptor.alphaCutoff;
    doubleSided = descriptor.doubleSided;
    _variantKey = _computeVariantKey();
    _requestParallaxShadersIfNeeded();
    _requestTriplanarShadersIfNeeded();
    _updateStandardShaderNames();
    _requestPhysicalAssetsIfNeeded();
    _materialDataDirty = true;
  }

  void _applyAdvancedDescriptor(PhysicalMaterialDescriptor d) {
    _applyTextureSlot(
      d.specularTexture,
      (v) => _specularTexture = v,
      (v) => specularTextureTransform = v,
      (v) => specularTextureTexCoord = v,
    );
    _specular = d.specular;
    _applyTextureSlot(
      d.specularColorTexture,
      (v) => _specularColorTexture = v,
      (v) => specularColorTextureTransform = v,
      (v) => specularColorTextureTexCoord = v,
    );
    _specularColor = d.specularColor;
    _ior = d.ior;
    _applyTextureSlot(
      d.clearcoatTexture,
      (v) => _clearcoatTexture = v,
      (v) => clearcoatTextureTransform = v,
      (v) => clearcoatTextureTexCoord = v,
    );
    _clearcoat = d.clearcoat;
    _applyTextureSlot(
      d.clearcoatRoughnessTexture,
      (v) => _clearcoatRoughnessTexture = v,
      (v) => clearcoatRoughnessTextureTransform = v,
      (v) => clearcoatRoughnessTextureTexCoord = v,
    );
    _clearcoatRoughness = d.clearcoatRoughness;
    _applyTextureSlot(
      d.clearcoatNormalTexture,
      (v) => _clearcoatNormalTexture = v,
      (v) => clearcoatNormalTextureTransform = v,
      (v) => clearcoatNormalTextureTexCoord = v,
    );
    clearcoatNormalScale = d.clearcoatNormalScale;
    _applyTextureSlot(
      d.sheenColorTexture,
      (v) => _sheenColorTexture = v,
      (v) => sheenColorTextureTransform = v,
      (v) => sheenColorTextureTexCoord = v,
    );
    _sheenColor = d.sheenColor;
    _applyTextureSlot(
      d.sheenRoughnessTexture,
      (v) => _sheenRoughnessTexture = v,
      (v) => sheenRoughnessTextureTransform = v,
      (v) => sheenRoughnessTextureTexCoord = v,
    );
    sheenRoughness = d.sheenRoughness;
    _applyTextureSlot(
      d.transmissionTexture,
      (v) => _transmissionTexture = v,
      (v) => transmissionTextureTransform = v,
      (v) => transmissionTextureTexCoord = v,
    );
    _transmission = d.transmission;
    _applyTextureSlot(
      d.diffuseTransmissionTexture,
      (v) => _diffuseTransmissionTexture = v,
      (v) => diffuseTransmissionTextureTransform = v,
      (v) => diffuseTransmissionTextureTexCoord = v,
    );
    _diffuseTransmission = d.diffuseTransmission;
    _applyTextureSlot(
      d.diffuseTransmissionColorTexture,
      (v) => _diffuseTransmissionColorTexture = v,
      (v) => diffuseTransmissionColorTextureTransform = v,
      (v) => diffuseTransmissionColorTextureTexCoord = v,
    );
    diffuseTransmissionColor = d.diffuseTransmissionColor;
    _applyTextureSlot(
      d.thicknessTexture,
      (v) => _thicknessTexture = v,
      (v) => thicknessTextureTransform = v,
      (v) => thicknessTextureTexCoord = v,
    );
    thickness = d.thickness;
    attenuationDistance = d.attenuationDistance;
    attenuationColor = d.attenuationColor;
    dispersion = d.dispersion;
    _applyTextureSlot(
      d.iridescenceTexture,
      (v) => _iridescenceTexture = v,
      (v) => iridescenceTextureTransform = v,
      (v) => iridescenceTextureTexCoord = v,
    );
    _iridescence = d.iridescence;
    iridescenceIor = d.iridescenceIor;
    _applyTextureSlot(
      d.iridescenceThicknessTexture,
      (v) => _iridescenceThicknessTexture = v,
      (v) => iridescenceThicknessTextureTransform = v,
      (v) => iridescenceThicknessTextureTexCoord = v,
    );
    iridescenceThicknessMinimum = d.iridescenceThicknessMinimum;
    iridescenceThicknessMaximum = d.iridescenceThicknessMaximum;
    _applyTextureSlot(
      d.anisotropyTexture,
      (v) => _anisotropyTexture = v,
      (v) => anisotropyTextureTransform = v,
      (v) => anisotropyTextureTexCoord = v,
    );
    _anisotropy = d.anisotropy;
    anisotropyRotation = d.anisotropyRotation;
    _parallaxScale = d.parallaxScale;
    _parallaxMaxSteps = d.parallaxMaxSteps.clamp(4, 64);
    _parallaxShadowStrength = d.parallaxShadowStrength.clamp(0.0, 1.0);
    _parallaxSilhouette = d.parallaxSilhouette;
    _triplanarScale = math.max(d.triplanarScale, 0.0);
    _triplanarSharpness = d.triplanarSharpness.clamp(1.0, 64.0);
    _triplanarSpace = d.triplanarSpace;
  }

  void _applyTexture(
    PhysicalTexture texture,
    void Function(TextureSource?) setSource,
    void Function(TextureTransform) setTransform,
    void Function(int) setTexCoord,
  ) => _applyTextureSlot(texture, setSource, setTransform, setTexCoord);

  void _applyTextureSlot(
    PhysicalTexture texture,
    void Function(TextureSource?) setSource,
    void Function(TextureTransform) setTransform,
    void Function(int) setTexCoord,
  ) {
    setSource(texture.source);
    setTransform(texture.transform);
    setTexCoord(texture.texCoord);
  }

  @override
  gpu.Shader get fragmentShader {
    _ensurePreparedVariant();
    return _preparedVariant?.fragmentShader ?? super.fragmentShader;
  }

  // The prepared physical variant draws this material, glyph quads included
  // when it has text variants (the opaque one does).
  // TODO(text-transmission): transmissive text draws with the standard
  // shading, as the transmission bundle entry has no text variant.
  PhysicalMaterialVariant? _variantFor(Lighting lighting) {
    _ensurePreparedVariant();
    final variant = _preparedVariant;
    if (lighting.drawsTextGlyphs && !(variant?.supportsTextGlyphs ?? false)) {
      return null;
    }
    return variant;
  }

  @override
  gpu.Shader fragmentShaderForLighting(Lighting lighting) {
    final variant = _variantFor(lighting);
    if (variant == null) return super.fragmentShaderForLighting(lighting);
    // The variant's shadow need comes from the drawing node.
    variant.drawReceivesShadows = drawReceivesShadows;
    return variant.fragmentShaderForLighting(lighting);
  }

  // A prepared variant's shaders are loaded before it is made.
  @internal
  @override
  bool fragmentShaderAwaited(Lighting lighting) =>
      _variantFor(lighting) == null && super.fragmentShaderAwaited(lighting);

  // The filtered pyramid is only sampled when the lod fraction is nonzero
  // (a rough surface behind a refractive index), so smooth glass declares
  // the sharp capture alone and skips the per-batch filter passes.
  @override
  Set<RenderInput> get sceneInputs => transmission > 0.0
      ? sceneColorSampleFilterLodFraction > 0.0
            ? const {
                RenderInput.opaqueSceneColor,
                RenderInput.filteredSceneColor,
              }
            : const {RenderInput.opaqueSceneColor}
      : const {};

  @override
  double get sceneColorSampleBoundsExpansion => thickness;

  @override
  double get sceneColorSampleFilterLodFraction =>
      roughnessFactor * (ior * 2.0 - 2.0).clamp(0.0, 1.0).toDouble();

  @override
  bool get translucentDepthWrite => transmission > 0.0;

  /// Strength of geometric specular antialiasing.
  ///
  /// A normal map or high-curvature surface carries more normal detail than a
  /// pixel can resolve, which the specular highlight turns into shimmer as the
  /// camera or surface moves. This estimates that sub-pixel normal variation
  /// from screen-space derivatives and widens the effective roughness to
  /// suppress it (Kaplanyan/Tokuyoshi). `0` disables the effect; the default
  /// (`0.15`) matches the common recommendation.
  double specularAntiAliasingVariance = 0.15;

  /// Upper bound on the extra roughness [specularAntiAliasingVariance] may add,
  /// in the squared-roughness domain. Caps the effect so strongly varying
  /// normals cannot over-roughen a surface. Default `0.2`.
  double specularAntiAliasingThreshold = 0.2;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    final text = lighting.drawsTextGlyphs;
    final prepared = _variantFor(lighting);
    if (prepared != null) {
      prepared
        ..name = name
        ..doubleSided = doubleSided
        ..depthBias = depthBias
        ..depthLayer = depthLayer
        ..renderOrder = renderOrder
        ..lodFade = lodFade
        ..receivesContactShadows = receivesContactShadows
        ..lightListOffset = lightListOffset
        ..lightListCount = lightListCount
        ..lightChannelMask = lightChannelMask
        ..drawReceivesShadows = drawReceivesShadows
        ..drawWindingOrder = drawWindingOrder
        ..modelScaleX = modelScaleX
        ..modelScaleY = modelScaleY
        ..modelScaleZ = modelScaleZ
        ..environment = environment;
      prepared.bind(pass, transientsBuffer, lighting);
      return;
    }
    super.bind(pass, transientsBuffer, lighting);

    // The variant the pipeline was built from, which differs from
    // [fragmentShader] when the bound environment picks the cube radiance
    // layout. Slots must come from the shader actually drawn with.
    final shader = fragmentShaderForLighting(lighting);
    final env = drawEnvironment(lighting);

    // FragInfo std140 layout (624 bytes / 156 floats). EngineLightingUniforms
    // packs the shared engine lighting, image-based-lighting, and shadow
    // fields (identical for every lit material); this material fills only its
    // own, disjoint fields:
    //   [0..3]    vec4  color
    //   [4..7]    vec4  emissive_factor
    //   [120]     float vertex_color_weight
    //   [121]     float metallic_factor
    //   [122]     float roughness_factor
    //   [123]     float has_normal_map
    //   [124]     float normal_scale
    //   [125]     float occlusion_strength
    //   [132]     float alpha_mode (0 opaque, 1 mask, 2 blend)
    //   [133]     float alpha_cutoff
    //   [138]     float specular_aa_variance
    //   [139]     float specular_aa_threshold
    // A shared scratch instead of a per-draw allocation; packInto overwrites
    // every slot from its pre-zeroed template, and emplace below copies
    // the bytes out immediately.
    final fragInfo = _fragInfoScratch;
    EngineLightingUniforms.packInto(
      fragInfo,
      lighting,
      env,
      nodeChannelMask: lightChannelMask,
      modelScaleX: modelScaleX,
      modelScaleY: modelScaleY,
      modelScaleZ: modelScaleZ,
      receivesContactShadows: receivesContactShadows,
      receivesShadows: drawReceivesShadows,
    );
    fragInfo[0] = baseColorFactor.r;
    fragInfo[1] = baseColorFactor.g;
    fragInfo[2] = baseColorFactor.b;
    fragInfo[3] = baseColorFactor.a;
    fragInfo[4] = emissiveFactor.r;
    fragInfo[5] = emissiveFactor.g;
    fragInfo[6] = emissiveFactor.b;
    fragInfo[7] = emissiveStrength;
    fragInfo[120] = vertexColorWeight;
    fragInfo[121] = metallicFactor;
    fragInfo[122] = roughnessFactor;
    fragInfo[123] = normalTexture != null ? 1.0 : 0.0;
    fragInfo[124] = normalScale;
    // Without a texture the occlusion is 1 at any strength; 0 lets the shader
    // skip the read.
    fragInfo[125] = occlusionTexture != null ? occlusionStrength : 0.0;
    fragInfo[132] = alphaMode.index.toDouble();
    fragInfo[133] = alphaCutoff;
    fragInfo[138] = specularAntiAliasingVariance;
    fragInfo[139] = specularAntiAliasingThreshold;
    // dielectric_f0 [172..174]: packInto wrote the plain 0.04; a scalar ior,
    // specular factor, or specular color replaces it with their product so
    // the draw stays on the standard shader.
    if (_hasScalarSpecularConfiguration) {
      final f0 = dielectricSpecularF0(
        ior: ior,
        specular: specular,
        specularColor: specularColor,
      );
      fragInfo[EngineLightingUniforms.dielectricF0Index] = f0.x;
      fragInfo[EngineLightingUniforms.dielectricF0Index + 1] = f0.y;
      fragInfo[EngineLightingUniforms.dielectricF0Index + 2] = f0.z;
    }
    fragInfo[EngineLightingUniforms.fadeIndex] = lodFade;
    // radiance_blend.zw [162]/[163]: this item's punctual-light slice
    // (count, offset) into the per-frame light-index buffer.
    fragInfo[162] = lightListCount.toDouble();
    fragInfo[163] = lightListOffset.toDouble();
    pass.bindUniform(
      shader.cachedUniformSlot("FragInfo"),
      transientsBuffer.emplace(_fragInfoBytes),
    );
    // A shader that reads no slot by UVs (a triplanar one) has no use for the
    // transforms, and a backend whose compiler drops the unread block has no
    // slot to bind it to.
    final transforms = shader.cachedUniformSlot('TextureTransforms');
    if (transforms.sizeInBytes != null) {
      pass.bindUniform(
        transforms,
        transientsBuffer.emplace(
          _textureTransforms.packFive(
            baseColorTextureTransform,
            baseColorTextureTexCoord,
            metallicRoughnessTextureTransform,
            metallicRoughnessTextureTexCoord,
            normalTextureTransform,
            normalTextureTexCoord,
            emissiveTextureTransform,
            emissiveTextureTexCoord,
            occlusionTextureTransform,
            occlusionTextureTexCoord,
          ),
        ),
      );
    }

    _bindSlot(pass, shader, 'base_color_texture', baseColorTexture);
    _bindSlot(pass, shader, 'emissive_texture', emissiveTexture);
    _bindSlot(
      pass,
      shader,
      'metallic_roughness_texture',
      metallicRoughnessTexture,
    );
    _bindSlot(pass, shader, 'normal_texture', normalTexture, normal: true);
    _bindSlot(pass, shader, 'occlusion_texture', occlusionTexture);
    // Image-based-lighting atlas, BRDF LUT, and shadow map. Shared with
    // FmatMaterial: the sampler choices (radiance repeat/clamp, LUT
    // clamp/clamp, shadow nearest/clamp) and the white shadow placeholder
    // live in EngineLightingUniforms.
    EngineLightingUniforms.bindEngineTextures(
      pass,
      shader,
      lighting,
      env,
      // The no-shadow twin declares no shadow_map sampler; the same call
      // that picked `shader` above decides whether the slot exists.
      bindShadows: !usesNoShadowVariant(lighting),
      // The text variants leave out SSAO and have no lightmap twin.
      bindSsao: !text,
      bindDiffuseSh: !_usesLightmapVariant || text,
      cubeShader: usesRadianceCubeVariant(lighting),
    );
    // The same condition picked `shader`, so the lightmap goes to a shader
    // that declares its sampler.
    if (_usesLightmapVariant && !text) {
      EngineLightingUniforms.bindLightmap(
        pass,
        shader,
        transientsBuffer,
        texture: resolveTextureSource(lightmapTexture),
        transform: lightmapTextureTransform,
        texCoord: lightmapTextureTexCoord,
        intensity: lightmapIntensity,
        rgbm: lightmapRgbm,
        sampler: textureSourceSampler(lightmapTexture),
      );
    }
    EngineLightingUniforms.bindFog(pass, shader, transientsBuffer, lighting);
    EngineLightingUniforms.bindViewInfo(
      pass,
      shader,
      transientsBuffer,
      lighting,
    );
    if (_standardLayout == SurfaceLayout.parallax) {
      _bindParallaxInfo(pass, shader, transientsBuffer);
    }
    if (_standardLayout == SurfaceLayout.triplanar) {
      _bindTriplanarInfo(
        pass,
        shader,
        transientsBuffer,
        lighting.cameraPosition,
      );
    }
  }

  void _bindTriplanarInfo(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
    Vector3? near,
  ) => bindTriplanarInfo(
    pass,
    shader,
    transientsBuffer,
    scale: triplanarScale,
    sharpness: triplanarSharpness,
    objectSpace: _triplanarSpace == TriplanarSpace.object,
    near: near,
  );

  // A surface mapped in the mesh's own space draws with the vertex stage
  // that passes the rest pose. The position-only depth path reads no slot,
  // so it keeps the engine's.
  // TODO(triplanar-object-space): a geometry that builds its vertices in a
  // shader of its own has no such stage, so its UVs are read as the rest
  // position. Draw it in world space, or give it a way to pass its rest pose.
  // A mesh morphed on the CPU passes its morphed positions, which needs a
  // rest position stream. Opaque casters stop merging across materials in
  // shadow maps, since the merge treats any material vertex stage as needed.
  @internal
  @override
  gpu.Shader? vertexShaderForGeometry(Geometry geometry, {bool depth = false}) {
    if (depth ||
        _triplanarSpace != TriplanarSpace.object ||
        !_usesTriplanarVariant) {
      return null;
    }
    return triplanarRestPoseVertexShader(geometry);
  }

  // That vertex stage reads the standard streams alone.
  @internal
  @override
  VertexAttributeSchema? vertexAttributesFor(gpu.Shader? materialVertex) =>
      VertexAttributeSchema.none;

  @internal
  @override
  void bindVertexStage(
    gpu.RenderPass pass,
    gpu.Shader vertexShader,
    TransientWriter transientsBuffer,
  ) => bindTriplanarVertexStage(pass, vertexShader, transientsBuffer);

  void _bindParallaxInfo(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) => bindParallaxInfo(
    pass,
    shader,
    transientsBuffer,
    scale: parallaxScale,
    maxSteps: parallaxMaxSteps,
    shadowStrength: parallaxShadowStrength,
    silhouette: _usesParallaxSilhouette ? parallaxSilhouette : null,
  );

  // The family whose surface passes draw this material's depth and
  // coverage, or null when the engine's own do. A silhouette cuts them and
  // triplanar mapping reads their slots its own way.
  SurfaceLayout? get _surfacePassLayout => _usesTriplanarVariant
      ? SurfaceLayout.triplanar
      : _usesParallaxSilhouette
      ? SurfaceLayout.parallax
      : null;

  // That family's entry of [pass], from its bundle, or the entry's twin that
  // also tests the clip planes while they cut this material.
  gpu.Shader? _surfacePassShader(SurfacePass pass) {
    final layout = _surfacePassLayout;
    final library = switch (layout) {
      SurfaceLayout.parallax => loadedParallaxShaderLibrary,
      SurfaceLayout.triplanar => triplanarShaderBundle.library,
      _ => null,
    };
    return library?[pass.entryName(
      layout!.suffix,
      clip: clipInUse && FrameClip.current.clips(this),
    )];
  }

  bool get _cutsCoverage =>
      alphaMode == AlphaMode.mask ||
      alphaMode == AlphaMode.hash ||
      _blendsAfterDepth;

  @internal
  @override
  gpu.Shader? get coverageSurfaceShader => switch (_surfacePassLayout) {
    SurfaceLayout.parallax => _surfacePassShader(SurfacePass.coverage),
    // An opaque triplanar surface has nothing to cut.
    SurfaceLayout.triplanar when _cutsCoverage => _surfacePassShader(
      SurfacePass.coverage,
    ),
    _ => null,
  };

  @internal
  @override
  void bindCoverageSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    final forward = lighting.cameraForward;
    _bindSilhouetteSurface(
      pass,
      shader,
      transientsBuffer,
      cameraPosition: lighting.cameraPosition ?? Vector3.zero(),
      cameraForward: forward ?? Vector3(0, 0, -1),
      orthographic: lighting.orthographic && forward != null,
    );
  }

  @internal
  @override
  gpu.Shader? depthSurfaceShader(DepthSurfaceKind kind) {
    final layout = _surfacePassLayout;
    if (layout == null) return null;
    // An opaque triplanar surface writes plain depth. Only the pass that also
    // writes its roughness and base color reads its slots.
    if (layout == SurfaceLayout.triplanar &&
        !_cutsCoverage &&
        kind != DepthSurfaceKind.linearDepthNormal) {
      return null;
    }
    return _surfacePassShader(switch (kind) {
      DepthSurfaceKind.linearDepth => SurfacePass.linearDepth,
      DepthSurfaceKind.linearDepthNormal => SurfacePass.linearDepthNormal,
      DepthSurfaceKind.shadow => SurfacePass.depthOnly,
    });
  }

  @internal
  @override
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
    Matrix4? viewProjection,
  }) {
    _bindSilhouetteSurface(
      pass,
      shader,
      transientsBuffer,
      cameraPosition: cameraPosition,
      cameraForward: cameraForward,
      orthographic: orthographic,
    );
    // The depth-and-normal pass leaves the roughness map to a surface shader.
    if (identical(shader, _surfacePassShader(SurfacePass.linearDepthNormal))) {
      final roughness = resolveTextureSource(metallicRoughnessTexture);
      pass.bindTexture(
        shader.cachedUniformSlot('metallic_roughness_texture'),
        Material.whitePlaceholder(roughness),
        sampler: samplerOrPlaceholder(
          roughness,
          textureSourceSampler(metallicRoughnessTexture) ?? _repeatSampler,
        ),
      );
    }
  }

  static final Float32List _silhouetteScratch = Float32List(16);
  static final ByteData _silhouetteBytes = ByteData.sublistView(
    _silhouetteScratch,
  );

  // Binds what the silhouette coverage and depth shaders read: the alpha
  // mask (or one that keeps everything), the parallax controls, the normal
  // slot's transform and the pass camera, and the normal texture.
  void _bindSilhouetteSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    required bool orthographic,
  }) {
    if (_cutsCoverage) {
      bindDepthAlphaMask(pass, shader, transientsBuffer);
    } else {
      final sampleBaseColorForSsr =
          receiveScreenSpaceReflections &&
          metallicFactor > 0.001 &&
          identical(shader, _surfacePassShader(SurfacePass.linearDepthNormal));
      final resolvedBaseColor = sampleBaseColorForSsr
          ? resolveTextureSource(baseColorTexture)
          : null;
      _maskInfoScratch
        ..fillRange(0, _maskInfoScratch.length, 0)
        ..[0] = -1.0
        ..[1] = 1.0;
      if (resolvedBaseColor != null) {
        packTextureTransformRecord(
          _maskInfoScratch,
          4,
          baseColorTextureTransform,
          baseColorTextureTexCoord,
        );
      } else {
        _maskInfoScratch
          ..[6] = 1.0
          ..[7] = 1.0
          ..[8] = 1.0;
      }
      pass.bindUniform(
        shader.cachedUniformSlot('MaskInfo'),
        transientsBuffer.emplace(_maskInfoBytes),
      );
      pass.bindTexture(
        shader.cachedUniformSlot('mask_texture'),
        Material.whitePlaceholder(resolvedBaseColor),
        sampler: samplerOrPlaceholder(
          resolvedBaseColor,
          textureSourceSampler(baseColorTexture) ?? _repeatSampler,
        ),
      );
    }
    if (_surfacePassLayout == SurfaceLayout.triplanar) {
      _bindTriplanarInfo(pass, shader, transientsBuffer, cameraPosition);
      return;
    }
    _bindParallaxInfo(pass, shader, transientsBuffer);
    final surface = _silhouetteScratch
      ..fillRange(0, _silhouetteScratch.length, 0);
    packTextureTransformRecord(
      surface,
      0,
      normalTextureTransform,
      normalTextureTexCoord,
    );
    surface
      ..[8] = cameraPosition.x
      ..[9] = cameraPosition.y
      ..[10] = cameraPosition.z
      ..[12] = cameraForward.x
      ..[13] = cameraForward.y
      ..[14] = cameraForward.z
      ..[15] = orthographic ? 1.0 : 0.0;
    pass.bindUniform(
      shader.cachedUniformSlot('ParallaxSurfaceInfo'),
      transientsBuffer.emplace(_silhouetteBytes),
    );
    _bindSlot(pass, shader, 'normal_texture', normalTexture, normal: true);
  }

  static final Float32List _fragInfoScratch = Float32List(
    EngineLightingUniforms.fragInfoFloatCount,
  );
  static final ByteData _fragInfoBytes = ByteData.sublistView(_fragInfoScratch);

  final TextureTransformCache _textureTransforms =
      TextureTransformCache.standardFive();

  static final gpu.SamplerOptions _repeatSampler = gpu.SamplerOptions(
    widthAddressMode: gpu.SamplerAddressMode.repeat,
    heightAddressMode: gpu.SamplerAddressMode.repeat,
  );

  // Binds one texture slot, substituting the neutral placeholder when the
  // slot is empty (or its render texture has no completed frame yet). A
  // RenderTexture source brings its own sampler; static textures use the
  // material's repeat default.
  void _bindSlot(
    gpu.RenderPass pass,
    gpu.Shader shader,
    String name,
    TextureSource? source, {
    bool normal = false,
  }) {
    final resolved = resolveTextureSource(source);
    pass.bindTexture(
      shader.cachedUniformSlot(name),
      normal
          ? Material.normalPlaceholder(resolved)
          : Material.whitePlaceholder(resolved),
      sampler: samplerOrPlaceholder(
        resolved,
        textureSourceSampler(source) ?? _repeatSampler,
      ),
    );
  }

  @override
  gpu.Texture? get reflectionRoughnessTexture =>
      resolveTextureSource(metallicRoughnessTexture);

  @override
  TextureTransform get reflectionRoughnessTextureTransform =>
      metallicRoughnessTextureTransform;

  @override
  int get reflectionRoughnessTextureTexCoord =>
      metallicRoughnessTextureTexCoord;

  @override
  gpu.SamplerOptions? get reflectionRoughnessTextureSampler =>
      textureSourceSampler(metallicRoughnessTexture);

  @override
  double get reflectionRoughnessFactor => roughnessFactor;

  @override
  double get reflectionMetallicFactor => metallicFactor;

  @override
  Vector3 get reflectionBaseColor => baseColorFactor.xyz;

  @override
  gpu.Texture? get reflectionBaseColorTexture =>
      resolveTextureSource(baseColorTexture);

  @override
  TextureTransform get reflectionBaseColorTextureTransform =>
      baseColorTextureTransform;

  @override
  int get reflectionBaseColorTextureTexCoord => baseColorTextureTexCoord;

  @override
  gpu.SamplerOptions? get reflectionBaseColorTextureSampler =>
      textureSourceSampler(baseColorTexture);

  // A subclass may read the draw's transform, so only the class itself. An
  // opaque draw reads no model scale, which only volume thickness uses.
  // Triplanar mapping fixed to the mesh reads each mesh's rest pose, which a
  // bake into world space loses.
  @override
  bool get bakesIntoStaticBatch =>
      runtimeType == PhysicallyBasedMaterial &&
      !(_triplanarScale > 0.0 && _triplanarSpace == TriplanarSpace.object);

  @override
  // A surface pass family's own depth and coverage shaders apply the mask
  // too.
  bool get depthAlphaMasked => _cutsCoverage && _surfacePassLayout == null;

  // Whether this blends only its nearest layer, whose depth draw cuts at
  // [alphaCutoff] like a masked material's.
  bool get _blendsAfterDepth =>
      alphaMode == AlphaMode.blend &&
      blending == MaterialBlending.depthPrepass &&
      blendState == null;

  @override
  bool get lodCrossFades => true;

  static final Float32List _maskInfoScratch = Float32List(12);
  static final ByteData _maskInfoBytes = ByteData.sublistView(_maskInfoScratch);

  // Packs the mask a cut depth or coverage draw reads. It mirrors the
  // coverage the color pass tests in Surface(), texture.a * weighted
  // vertex-color alpha * baseColorFactor alpha.
  void _packDepthAlphaMask() {
    final params = _maskInfoScratch
      ..[0] = alphaCutoff
      // The cutoff shapes a blended surface by its texture, and the color
      // factor then fades all of it, so a fade never cuts the surface away.
      ..[1] = _blendsAfterDepth ? 1.0 : baseColorFactor.a
      ..[2] = vertexColorWeight
      ..[3] = alphaMode == AlphaMode.hash ? 1.0 : 0.0;
    packTextureTransformRecord(
      params,
      4,
      baseColorTextureTransform,
      baseColorTextureTexCoord,
    );
  }

  /// The packed `MaskInfo` this material's depth and coverage draws cut
  /// with, whichever shaders draw them, or null when they cut nothing.
  @visibleForTesting
  Float32List? get debugDepthAlphaMask {
    if (!_cutsCoverage) return null;
    _packDepthAlphaMask();
    return Float32List.fromList(_maskInfoScratch);
  }

  @override
  void bindDepthAlphaMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    _packDepthAlphaMask();
    pass.bindUniform(
      shader.cachedUniformSlot('MaskInfo'),
      transientsBuffer.emplace(_maskInfoBytes),
    );
    final resolved = resolveTextureSource(baseColorTexture);
    pass.bindTexture(
      shader.cachedUniformSlot('mask_texture'),
      Material.whitePlaceholder(resolved),
      sampler: samplerOrPlaceholder(
        resolved,
        textureSourceSampler(baseColorTexture) ?? _repeatSampler,
      ),
    );
  }

  @override
  bool isOpaque() {
    // BLEND always goes through the translucent pass. HASH always draws in the
    // opaque pass with coverage pre-draw regardless of baseColorFactor.a.
    // OPAQUE and MASK draw in the opaque pass unless baseColorFactor.a < 1.0.
    if (transmission > 0.0 || alphaMode == AlphaMode.blend) return false;
    if (alphaMode == AlphaMode.hash) return true;
    return baseColorFactor.a >= 1.0;
  }
}
