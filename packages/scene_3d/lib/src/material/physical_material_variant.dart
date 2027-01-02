import 'dart:convert';
import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:vector_math/vector_math.dart';

import '../fmat/fmat_emitter.dart' show radianceCubeEntryName;
import 'package:scene_core/src/generated_assets/generated_asset_fetch.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import '../chunked_shader_library.dart';
import '../light.dart' show Lighting;
import '../shader_chunks.dart';
import '../shader_variants/engine_sources.dart' show physicalMaterialBundleId;
import '../shaders.dart' show litShadersLoadOnFirstUse;
import '../render/frame_transients.dart';
import 'engine_lighting.dart';
import 'parallax_shaders.dart' show bindParallaxInfo;
import 'parallax_silhouette.dart';
import 'physical_material.dart';
import 'physically_based_material.dart' show AlphaMode, TextureTransform;
import 'fmat_material.dart';
import 'surface_layout.dart';
import 'triplanar_shaders.dart' show bindTriplanarInfo;
import 'triplanar_space.dart';
import 'shader_features.dart'
    show ShaderFeature3D, physicalExtensionFeatureBits;
import 'package:scene_3d/src/material/shader_interface.dart'
    show markEngineShaderLibrary;

/// Nothing generated the bundle, which means the build ran without hooks.
const _missingMessage =
    'The physical material shaders are missing. flutter_scene\'s build hook '
    'compiles them during the build, so this is a build that ran without '
    'hooks. Rebuild with a Flutter version that runs package build hooks.';

/// A physical-bundle entry every build contains, in the part that loads
/// with the bundle, used to tell a bundle this engine can read from one it
/// cannot.
@visibleForTesting
const String physicalBundleProbeName = 'ShadowCatcher';

/// The bundle loaded, but this engine cannot unpack anything in it, which the
/// engine also reports per lookup as `Failed to unpack shader "..." from
/// bundle`.
@visibleForTesting
String physicalBundleUnusableMessage(String key) =>
    'The physical material shader bundle ($key) loaded but holds no shader this '
    'build can read, so every physically based material would silently draw '
    'nothing. Two things cause that. The build trims every bundle to the '
    'backends its target needs, and this one was trimmed for a different '
    'target than the one running (this app needs $currentShaderTarget), which '
    'happens when one $generatedAssetsEntry tree is shared by builds for '
    'different platforms. Or it was compiled by a different Flutter engine, '
    'which the bundle format is tied to. Both are fixed by rebuilding, so run '
    '`flutter clean`, delete $generatedAssetsEntry, and build again.';

Future<_PhysicalAssets>? _physicalAssetsFuture;
_PhysicalAssets? _physicalAssets;

// Set when a load a material asked for fails, so the materials that keep
// asking every frame do not reload and re-report it. An explicit
// [initializePhysicalMaterialResources] clears it.
bool _physicalAssetsFailed = false;

final class _PhysicalAssets {
  const _PhysicalAssets(this.library, this.metadata);

  final gpu.ShaderLibrary library;
  final Map<String, Object?> metadata;
}

Future<_PhysicalAssets> _loadPhysicalAssets() =>
    _physicalAssetsFuture ??= _loadPhysicalAssetsAndResetOnFailure().then(
      (assets) => _physicalAssets = assets,
    );

Future<_PhysicalAssets> _loadPhysicalAssetsAndResetOnFailure() async {
  try {
    return await _loadPhysicalAssetsUncached();
  } catch (_) {
    _physicalAssetsFuture = null;
    _physicalAssets = null;
    rethrow;
  }
}

/// The physical bundle's keys: the app's own generated tree, then
/// flutter_scene's, which its own hook always fills. Null when nothing built
/// it.
@visibleForTesting
Future<({String bundle, String sidecar})?> resolvePhysicalBundleKeys({
  AssetSource? bundle,
}) async {
  final index = await loadGeneratedAssetIndex(bundle);
  final generatedBundle = index.resolveFirstKey(
    GeneratedAssetFamily.material,
    'physical#shaderbundle',
    package: engineAssetPackage,
  );
  final generatedSidecar = index.resolveFirstKey(
    GeneratedAssetFamily.material,
    'physical#sidecar',
    package: engineAssetPackage,
  );
  if (generatedBundle == null || generatedSidecar == null) return null;
  return (bundle: generatedBundle, sidecar: generatedSidecar);
}

Future<_PhysicalAssets> _loadPhysicalAssetsUncached() async {
  final keys = await resolvePhysicalBundleKeys();
  if (keys == null) {
    final built = (await loadGeneratedAssetIndex()).targetsOf(
      GeneratedAssetFamily.material,
      'physical#shaderbundle',
      package: engineAssetPackage,
    );
    throw StateError(
      built.isEmpty
          ? _missingMessage
          : 'The physical material shaders were trimmed for '
                '${built.join(', ')}, but this app runs on '
                '$currentShaderTarget, and a bundle trimmed to one set of '
                'backends cannot be read by another. '
                'The build that should have produced it did not run or did not '
                'finish. Rebuild the app, and delete $generatedAssetsEntry '
                'first if it was written by an older flutter_scene.',
    );
  }
  final library = await gpu.loadShaderLibraryAsync(keys.bundle);
  if (library != null) markEngineShaderLibrary(library);
  if (library == null) {
    throw StateError(
      'Could not load the physical shader bundle "${keys.bundle}". It is '
      'compiled for the engine that built the app, so rebuild after changing '
      'Flutter versions.',
    );
  }
  // A bundle this engine cannot unpack still loads, with every lookup in it
  // returning null. Fail here rather than let the scene report itself ready and
  // then draw nothing.
  if (library[physicalBundleProbeName] == null) {
    throw StateError(physicalBundleUnusableMessage(keys.bundle));
  }
  final sidecar = jsonDecode(await loadGeneratedAssetString(keys.sidecar));
  final metadata = (sidecar as Map).cast<String, Object?>();
  // A target that fetches its shaders gets the bundle in chunks, one for the
  // entries each kind of material variant is prepared from.
  final chunkKeys = (await loadGeneratedAssetIndex()).chunkKeysOf(
    GeneratedAssetFamily.material,
    'physical#shaderbundle',
    package: engineAssetPackage,
  );
  if (chunkKeys.isEmpty) return _PhysicalAssets(library, metadata);
  final chunked = ChunkedShaderLibrary(
    core: library,
    chunkKeys: chunkKeys,
    chunkOf: (entry) => engineShaderChunkOf(physicalMaterialBundleId, entry),
    onLoaded: markEngineShaderLibrary,
  );
  if (!litShadersLoadOnFirstUse) await chunked.load(chunked.chunks);
  return _PhysicalAssets(chunked, metadata);
}

// The chunks a variant drawing with [entry] is prepared from, which are its
// own and the one holding its text twins when a build ships them.
List<String> _variantChunks(_PhysicalAssets assets, String entry) {
  final library = assets.library;
  if (library is! ChunkedShaderLibrary) return const [];
  final material = entry.startsWith('PhysicalTransmission')
      ? 'PhysicalTransmission'
      : 'PhysicalOpaque';
  final text = (assets.metadata[material] as Map?)?['text'];
  return [?library.chunkOf(entry), if (text is String) ?library.chunkOf(text)];
}

String _variantEntry({
  required bool transmissive,
  required SurfaceLayout layout,
}) =>
    layout.entryName(transmissive ? 'PhysicalTransmission' : 'PhysicalOpaque');

/// Whether the shaders of the variant [transmissive] and [layout] select have
/// loaded, so [PhysicalMaterialVariant.fromDescriptor] can prepare it. While
/// they have not, starts them loading.
@internal
bool physicalVariantShadersReady({
  required bool transmissive,
  required SurfaceLayout layout,
}) {
  if (debugPhysicalMaterialResourcesReadyOverride case final ready?) {
    return ready;
  }
  final assets = _physicalAssets;
  if (assets == null) {
    requestPhysicalMaterialResources();
    return false;
  }
  final library = assets.library;
  if (library is! ChunkedShaderLibrary) return true;
  var ready = true;
  final entry = _variantEntry(transmissive: transmissive, layout: layout);
  for (final chunk in _variantChunks(assets, entry)) {
    if (library.isLoaded(chunk)) continue;
    library.request(chunk);
    ready = false;
  }
  return ready;
}

/// Whether the variant [transmissive] and [layout] select is waiting on
/// shaders that are still to arrive. False once their load failed, when the
/// material draws with the standard shader for good.
@internal
bool physicalVariantShadersAwaited({
  required bool transmissive,
  required SurfaceLayout layout,
}) {
  if (debugPhysicalMaterialResourcesReadyOverride case final ready?) {
    return !ready;
  }
  final assets = _physicalAssets;
  if (assets == null) return true;
  final library = assets.library;
  if (library is! ChunkedShaderLibrary) return false;
  final entry = _variantEntry(transmissive: transmissive, layout: layout);
  return _variantChunks(assets, entry).any(library.awaitsChunk);
}

/// Completes when the physical bundle's chunk loads in flight settle, or
/// null when none is in flight. Never completes with an error.
@internal
Future<void>? get physicalShaderChunksLoad =>
    switch (_physicalAssets?.library) {
      final ChunkedShaderLibrary chunked => chunked.pendingLoad,
      _ => null,
    };

/// Loads the internal shader variants used by physically based materials.
///
/// The bundle loads on first use rather than with
/// `Scene.initializeStaticResources`, so an app whose materials never take the
/// physical path never reads it. This is the explicit form (`Scene.preload`),
/// which retries after a failure and throws it. Materials use
/// [requestPhysicalMaterialResources].
@internal
Future<void> initializePhysicalMaterialResources() async {
  _physicalAssetsFailed = false;
  await _loadPhysicalAssets();
}

/// Starts the physical bundle loading without awaiting it, for a material that
/// has just started needing it.
///
/// A failure is reported once through [FlutterError.reportError] and not
/// retried from here; the materials then draw without it.
@internal
void requestPhysicalMaterialResources() {
  if (_physicalAssets != null ||
      _physicalAssetsFuture != null ||
      _physicalAssetsFailed) {
    return;
  }
  _loadPhysicalAssets().then<void>(
    (_) {},
    onError: (Object error, StackTrace stack) {
      _physicalAssetsFailed = true;
      reportEngineError(
        error,
        stack,
        context:
            'while loading the physical material shaders. Materials that need '
            'them draw with the standard shader, and shadow catchers draw '
            'nothing',
      );
    },
  );
}

/// Loads the physical bundle again if a material's load of it failed, so a
/// view retrying a failed load waits on it rather than keeping the fallback.
@internal
void retryFailedPhysicalMaterialResources() {
  if (!_physicalAssetsFailed) return;
  _physicalAssetsFailed = false;
  requestPhysicalMaterialResources();
}

/// Whether the physical bundle is loading and has not arrived yet.
@internal
bool get physicalMaterialResourcesPending =>
    _physicalAssetsFuture != null && _physicalAssets == null;

/// Completes when an in-flight physical bundle load settles, successfully or
/// not, or null when none is in flight. Never completes with an error.
@internal
Future<void>? get physicalMaterialResourcesLoad {
  if (!physicalMaterialResourcesPending) return null;
  final load = _physicalAssetsFuture!;
  if (!identical(load, _settledLoadSource)) {
    _settledLoadSource = load;
    _settledLoad = load.then<void>((_) {}, onError: (Object _) {});
  }
  return _settledLoad;
}

// The same settled future for one load, so callers can tell repeat asks apart.
Future<_PhysicalAssets>? _settledLoadSource;
Future<void>? _settledLoad;

/// Whether the physical bundle is loaded and materials can be prepared from
/// it synchronously.
@internal
bool get physicalMaterialResourcesReady =>
    debugPhysicalMaterialResourcesReadyOverride ?? _physicalAssets != null;

/// Overrides [physicalMaterialResourcesReady] for tests that exercise a
/// material's behavior once the bundle is in, with no GPU to load it.
@visibleForTesting
bool? debugPhysicalMaterialResourcesReadyOverride;

/// Forgets the loaded bundle and any recorded failure, for tests.
@visibleForTesting
void resetPhysicalMaterialResourcesForTesting() {
  debugPhysicalMaterialResourcesReadyOverride = null;
  _physicalAssetsFuture = null;
  _physicalAssets = null;
  _physicalAssetsFailed = false;
}

/// The loaded physical-bundle shader library and combined sidecar, for the
/// engine materials that ride the same bundle (the shadow catcher). Throws
/// until the bundle has loaded.
@internal
({gpu.ShaderLibrary library, Map<String, Object?> metadata})
requirePhysicalBundleAssets() {
  final assets = _physicalAssets;
  if (assets == null) {
    throw StateError(
      'Physical material resources are not ready. They load when the first '
      'material needs them; await Scene.preload() to load them up front.',
    );
  }
  return (library: assets.library, metadata: assets.metadata);
}

/// A prepared internal shader variant for [PhysicallyBasedMaterial].
@internal
class PhysicalMaterialVariant extends FmatMaterial {
  PhysicalMaterialVariant._({
    required super.fragmentShader,
    required super.metadata,
    required this.transmissive,
    required this.layout,
    required String family,
  }) : super.loaded() {
    fragmentVariantFamilyName = family;
  }

  /// Whether this variant samples the captured scene color.
  final bool transmissive;

  /// The family of entries this variant draws with.
  final SurfaceLayout layout;

  /// Whether this variant reads its diffuse ambient from a baked lightmap.
  bool get lightmapped => layout == SurfaceLayout.lightmap;

  /// Whether this variant marches parallax occlusion.
  bool get parallax => layout == SurfaceLayout.parallax;

  @override
  bool get usesLightmapVariant => lightmapped;

  /// The physical extensions the material's definition lists, as
  /// [ShaderFeature3D] bits, which its draws need. Every one until set. A
  /// value of an extension the definition lacks is zero, so a variant built
  /// without it draws the same.
  int get extensionBits => _extensionBits;
  int _extensionBits = physicalExtensionFeatureBits;
  set extensionBits(int value) {
    _extensionBits = value & physicalExtensionFeatureBits;
  }

  // What the entries this variant draws with were built for, so its keys
  // and its draws' needs both say so. The generic entries carry every
  // extension whatever this says.
  @override
  int get materialShaderFeatureBits =>
      _extensionBits |
      (transmissive ? ShaderFeature3D.transmission.bit : 0) |
      layout.bit;

  /// Creates a prepared variant from already-loaded static resources.
  ///
  /// [layout] selects the family of entries. Only the opaque material ships
  /// a family past [SurfaceLayout.plain].
  static PhysicalMaterialVariant fromDescriptor(
    PhysicalMaterialDescriptor descriptor, {
    SurfaceLayout layout = SurfaceLayout.plain,
  }) {
    final transmissive = descriptor.transmission > 0.0;
    final name = transmissive ? 'PhysicalTransmission' : 'PhysicalOpaque';
    final entry = _variantEntry(transmissive: transmissive, layout: layout);
    final assets = _physicalAssets;
    if (assets == null) {
      throw StateError(
        'Physical material resources are not ready. They load when the first '
        'material needs them; await Scene.preload() to load them up front.',
      );
    }
    gpu.Shader require(String name) {
      final shader = assets.library[name];
      if (shader == null) {
        throw StateError('Physical shader entry "$name" is missing.');
      }
      return shader;
    }

    // The sidecar is keyed by material, not by variant entry.
    final metadata = (assets.metadata[name] as Map).cast<String, Object?>();
    final material =
        PhysicalMaterialVariant._(
            fragmentShader: require(entry),
            metadata: metadata,
            transmissive: transmissive,
            layout: layout,
            family: entry,
          )
          ..setShadowFragmentShader(require('${entry}Shadow'))
          ..setRadianceCubeFragmentShaders(
            require(radianceCubeEntryName(entry)),
            shadow: require(radianceCubeEntryName('${entry}Shadow')),
          );
    // Glyph quads have no lightmap, so both opaque variants share the
    // unlightmapped text entries.
    final text = metadata['text'];
    if (text is String) {
      material.setTextFragmentShaders(
        require(text),
        shadow: require('${text}Shadow'),
        cube: require(radianceCubeEntryName(text)),
        cubeShadow: require(radianceCubeEntryName('${text}Shadow')),
      );
    }
    material.updateDescriptor(descriptor);
    return material;
  }

  /// Updates parameters without rebuilding the shader-backed material.
  void updateDescriptor(PhysicalMaterialDescriptor descriptor) {
    if ((descriptor.transmission > 0.0) != transmissive) {
      throw ArgumentError(
        'A physical material variant cannot change its transmission layout.',
      );
    }
    name = descriptor.name;
    doubleSided = descriptor.doubleSided;
    _parallaxScale = descriptor.parallaxScale;
    _parallaxMaxSteps = descriptor.parallaxMaxSteps;
    _parallaxShadowStrength = descriptor.parallaxShadowStrength;
    _parallaxSilhouette = descriptor.parallaxSilhouette;
    _triplanarScale = descriptor.triplanarScale;
    _triplanarSharpness = descriptor.triplanarSharpness;
    _triplanarObjectSpace = descriptor.triplanarSpace == TriplanarSpace.object;
    _reflectionRoughnessTexture = descriptor.metallicRoughnessTexture;
    _reflectionRoughnessFactor = descriptor.roughness;
    _reflectionMetallicFactor = descriptor.metallic;
    _reflectionBaseColor.setFrom(descriptor.baseColor.xyz);
    _reflectionBaseColorTexture = descriptor.baseColorTexture;
    final isHashed = descriptor.alphaMode == AlphaMode.hash;
    final isCutout = descriptor.alphaMode == AlphaMode.mask || isHashed;
    _isOpaque =
        !transmissive &&
        descriptor.alphaMode != AlphaMode.blend &&
        (isHashed || descriptor.baseColor.a >= 1.0);
    _apply(descriptor);
    configureDepthAlphaMask(
      masked: isCutout,
      hashed: isHashed,
      texture: isCutout ? descriptor.baseColorTexture.source : null,
      transform: descriptor.baseColorTexture.transform,
      texCoord: descriptor.baseColorTexture.texCoord,
      cutoff: descriptor.alphaCutoff,
      alpha: descriptor.baseColor.a,
    );
  }

  bool _isOpaque = true;
  double _parallaxScale = 0.0;
  int _parallaxMaxSteps = 32;
  double _parallaxShadowStrength = 0.0;
  ParallaxSilhouette? _parallaxSilhouette;
  double _triplanarScale = 0.0;
  double _triplanarSharpness = 4.0;
  bool _triplanarObjectSpace = false;
  PhysicalTexture _reflectionRoughnessTexture = PhysicalTexture();
  double _reflectionRoughnessFactor = 1.0;
  double _reflectionMetallicFactor = 0.0;
  final Vector3 _reflectionBaseColor = Vector3(1.0, 1.0, 1.0);
  PhysicalTexture _reflectionBaseColorTexture = PhysicalTexture();

  PhysicalTexture _lightmapTexture = PhysicalTexture(texCoord: 1);
  double _lightmapIntensity = 1.0;
  bool _lightmapRgbm = false;

  /// Sets the baked lightmap this variant samples. Only meaningful when the
  /// variant was built with [lightmapped].
  void setLightmap(
    PhysicalTexture texture, {
    required double intensity,
    required bool rgbm,
  }) {
    _lightmapTexture = texture;
    _lightmapIntensity = intensity;
    _lightmapRgbm = rgbm;
  }

  @override
  void bindLightmap(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    final source = _lightmapTexture.source;
    EngineLightingUniforms.bindLightmap(
      pass,
      shader,
      transientsBuffer,
      texture: source?.sampledTexture,
      transform: _lightmapTexture.transform,
      texCoord: _lightmapTexture.texCoord,
      intensity: _lightmapIntensity,
      rgbm: _lightmapRgbm,
      sampler: source?.sampledSampler,
    );
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    if (layout == SurfaceLayout.triplanar) {
      bindTriplanarInfo(
        pass,
        fragmentShaderForLighting(lighting),
        transientsBuffer,
        scale: _triplanarScale,
        sharpness: _triplanarSharpness,
        objectSpace: _triplanarObjectSpace,
        near: lighting.cameraPosition,
      );
    }
    if (!parallax) return;
    bindParallaxInfo(
      pass,
      fragmentShaderForLighting(lighting),
      transientsBuffer,
      scale: _parallaxScale,
      maxSteps: _parallaxMaxSteps,
      shadowStrength: _parallaxShadowStrength,
      silhouette: _parallaxSilhouette,
    );
  }

  @override
  gpu.Texture? get reflectionRoughnessTexture =>
      _reflectionRoughnessTexture.source?.sampledTexture;

  @override
  TextureTransform get reflectionRoughnessTextureTransform =>
      _reflectionRoughnessTexture.transform;

  @override
  int get reflectionRoughnessTextureTexCoord =>
      _reflectionRoughnessTexture.texCoord;

  @override
  gpu.SamplerOptions? get reflectionRoughnessTextureSampler =>
      _reflectionRoughnessTexture.source?.sampledSampler;

  @override
  double get reflectionRoughnessFactor => _reflectionRoughnessFactor;

  @override
  double get reflectionMetallicFactor => _reflectionMetallicFactor;

  @override
  Vector3 get reflectionBaseColor => _reflectionBaseColor;

  @override
  gpu.Texture? get reflectionBaseColorTexture =>
      _reflectionBaseColorTexture.source?.sampledTexture;

  @override
  TextureTransform get reflectionBaseColorTextureTransform =>
      _reflectionBaseColorTexture.transform;

  @override
  int get reflectionBaseColorTextureTexCoord =>
      _reflectionBaseColorTexture.texCoord;

  @override
  gpu.SamplerOptions? get reflectionBaseColorTextureSampler =>
      _reflectionBaseColorTexture.source?.sampledSampler;

  @override
  bool isOpaque() => _isOpaque;

  void _apply(PhysicalMaterialDescriptor d) {
    parameters
      ..setVec4('base_color_factor', d.baseColor)
      ..setFloat('metallic_factor', d.metallic)
      ..setFloat('roughness_factor', d.roughness)
      ..setFloat('normal_scale', d.normalScale)
      ..setFloat('occlusion_strength', d.occlusionStrength)
      ..setInt('alpha_mode', d.alphaMode.index)
      ..setFloat('alpha_cutoff', d.alphaCutoff)
      ..setVec3('emissive_factor', d.emissive.xyz)
      ..setFloat('emissive_strength', d.emissiveStrength)
      ..setFloat('specular_factor', d.specular)
      ..setVec3('specular_color_factor', d.specularColor.xyz)
      ..setFloat('ior', d.ior)
      ..setFloat('clearcoat', d.clearcoat)
      ..setFloat('clearcoat_roughness', d.clearcoatRoughness)
      ..setVec2('clearcoat_normal_scale', d.clearcoatNormalScale)
      ..setVec3('sheen_color', d.sheenColor.xyz)
      ..setFloat('sheen_roughness', d.sheenRoughness)
      ..setFloat('transmission', d.transmission)
      ..setFloat('diffuse_transmission', d.diffuseTransmission)
      ..setVec3('diffuse_transmission_color', d.diffuseTransmissionColor.xyz)
      ..setFloat('thickness', d.thickness)
      ..setVec3('attenuation_color', d.attenuationColor.xyz)
      ..setFloat(
        'attenuation_distance',
        d.attenuationDistance.isFinite
            ? math.max(d.attenuationDistance, 0.0001)
            : 1.0e20,
      )
      ..setFloat('dispersion', d.dispersion)
      ..setFloat('iridescence', d.iridescence)
      ..setFloat('iridescence_ior', d.iridescenceIor)
      ..setFloat('iridescence_thickness_minimum', d.iridescenceThicknessMinimum)
      ..setFloat('iridescence_thickness_maximum', d.iridescenceThicknessMaximum)
      ..setFloat('anisotropy', d.anisotropy)
      ..setFloat('anisotropy_rotation', d.anisotropyRotation);
    _setTexture('base_color_texture', d.baseColorTexture);
    _setTransform('base_color', d.baseColorTexture);
    _setTexture('metallic_roughness_texture', d.metallicRoughnessTexture);
    _setTransform('metallic_roughness', d.metallicRoughnessTexture);
    _setTexture('normal_texture', d.normalTexture);
    _setTransform('normal', d.normalTexture);
    if (!transmissive) {
      _bindFeatureTextures(d);
    } else {
      _setTexture('emissive_texture', d.emissiveTexture);
      _setTransform('emissive', d.emissiveTexture);
      _bindTransmissionTexture(d);
    }
  }

  void _bindFeatureTextures(PhysicalMaterialDescriptor d) {
    final features = <(int, PhysicalTexture)>[
      (1, d.emissiveTexture),
      (2, d.occlusionTexture),
      if (d.clearcoat > 0.0) ...[
        (7, d.clearcoatNormalTexture),
        (5, d.clearcoatTexture),
        (6, d.clearcoatRoughnessTexture),
      ],
      if (d.sheenColor.xyz.length2 > 0.0) ...[
        (8, d.sheenColorTexture),
        (9, d.sheenRoughnessTexture),
      ],
      if (d.iridescence > 0.0) ...[
        (10, d.iridescenceTexture),
        (11, d.iridescenceThicknessTexture),
      ],
      if (d.anisotropy != 0.0) (12, d.anisotropyTexture),
      if (d.diffuseTransmission > 0.0) ...[
        (14, d.diffuseTransmissionColorTexture),
        (13, d.diffuseTransmissionTexture),
      ],
      (4, d.specularColorTexture),
      (3, d.specularTexture),
    ].where((entry) => entry.$2.source != null).toList();
    if (features.length > 3) {
      debugPrint(
        'PhysicallyBasedMaterial "$name" has ${features.length} material texture '
        'inputs; this shader permutation samples the first three. '
        'TODO(material-permutations): cook a texture-mask-specific shader '
        'per imported material to remove the three-input limit.',
      );
    }
    final first = features.isEmpty ? null : features[0];
    final second = features.length < 2 ? null : features[1];
    final third = features.length < 3 ? null : features[2];
    parameters
      ..setInt('feature_a', first?.$1 ?? 0)
      ..setInt('feature_b', second?.$1 ?? 0)
      ..setInt('feature_c', third?.$1 ?? 0);
    _setTexture('feature_texture_a', first?.$2 ?? PhysicalTexture());
    _setTexture('feature_texture_b', second?.$2 ?? PhysicalTexture());
    _setTexture('feature_texture_c', third?.$2 ?? PhysicalTexture());
    _setTransform('feature_a', first?.$2 ?? PhysicalTexture());
    _setTransform('feature_b', second?.$2 ?? PhysicalTexture());
    _setTransform('feature_c', third?.$2 ?? PhysicalTexture());
  }

  void _bindTransmissionTexture(PhysicalMaterialDescriptor d) {
    final texture = d.thicknessTexture.source != null
        ? d.thicknessTexture
        : d.transmissionTexture;
    parameters.setInt(
      'transmission_texture_kind',
      d.thicknessTexture.source != null
          ? 2
          : d.transmissionTexture.source != null
          ? 1
          : 0,
    );
    _setTexture('transmission_data_texture', texture);
    _setTransform('transmission_data', texture);
    if (d.thicknessTexture.source != null &&
        d.transmissionTexture.source != null) {
      debugPrint(
        'PhysicallyBasedMaterial "$name" uses separate transmission and thickness '
        'textures; thickness takes the shared data slot. '
        'TODO(material-permutations): cook a two-data-texture transmission '
        'variant.',
      );
    }
  }

  void _setTexture(String name, PhysicalTexture texture) {
    final source = texture.source;
    if (source == null) {
      parameters.clearTexture(name);
      return;
    }
    parameters.setTextureSource(name, source);
  }

  void _setTransform(String name, PhysicalTexture texture) {
    final transform = texture.transform;
    parameters
      ..setVec4(
        '${name}_uv_transform',
        Vector4(
          transform.offset.x,
          transform.offset.y,
          transform.scale.x,
          transform.scale.y,
        ),
      )
      ..setFloat('${name}_uv_rotation', transform.rotation)
      ..setInt('${name}_uv_set', texture.texCoord.clamp(0, 1));
  }
}
