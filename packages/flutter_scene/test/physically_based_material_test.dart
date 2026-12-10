import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/engine_lighting.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/material.dart' as material_internal;
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/parallax_shaders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

class _FakeTextureSource implements TextureSource {
  _FakeTextureSource({gpu.SamplerOptions? sampler}) : _sampler = sampler;

  final gpu.SamplerOptions? _sampler;

  @override
  gpu.SamplerOptions get sampledSampler => _sampler ?? gpu.SamplerOptions();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

// A material whose definition is the standard one plus [features].
PhysicallyBasedMaterial _material(
  Set<PhysicallyBasedFeature> features, {
  TextureSource? normalTexture,
}) => PhysicallyBasedMaterial(
  definition: FmatMaterial.define(
    PhysicallyBasedMaterial.source,
    features: {PhysicallyBasedFeature.normalMap, ...features},
  ),
  normalTexture: normalTexture,
);

void main() {
  test('a material draws with the standard definition unless given one', () {
    expect(
      PhysicallyBasedMaterial().definition,
      same(PhysicallyBasedMaterial.standard),
    );
    expect(PhysicallyBasedMaterial.standard.features, {
      PhysicallyBasedFeature.normalMap,
    });
    final glossy = FmatMaterial.define(
      PhysicallyBasedMaterial.source,
      features: const {PhysicallyBasedFeature.clearcoat},
    );
    expect(PhysicallyBasedMaterial(definition: glossy).definition, glossy);
    // The same source and features are the same definition.
    expect(
      FmatMaterial.define(
        PhysicallyBasedMaterial.source,
        features: {PhysicallyBasedFeature.clearcoat},
      ),
      same(glossy),
    );
  });

  test('a property throws when the definition lacks its feature', () {
    final texture = _FakeTextureSource();
    final material = PhysicallyBasedMaterial();
    final setters = <String, void Function()>{
      'specularMap': () => material.specularTexture = texture,
      'clearcoat': () => material.clearcoat = 0.5,
      'sheen': () => material.sheenColor = Vector4(0.1, 0.0, 0.0, 1.0),
      'transmission': () => material.transmission = 0.5,
      'diffuseTransmission': () => material.diffuseTransmission = 0.5,
      'iridescence': () => material.iridescence = 0.5,
      'anisotropy': () => material.anisotropy = 0.5,
      'lightmap': () => material.lightmapTexture = texture,
      'parallaxOcclusion': () => material.parallaxScale = 0.05,
    };
    for (final MapEntry(key: feature, value: set) in setters.entries) {
      expect(
        set,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('PhysicallyBasedFeature.$feature'),
          ),
        ),
        reason: feature,
      );
    }
    expect(material.variantKey, 0);

    // The value that leaves a feature unused needs nothing.
    material
      ..clearcoat = 0.0
      ..sheenColor = Vector4(0.0, 0.0, 0.0, 1.0)
      ..transmission = 0.0
      ..lightmapTexture = null
      ..parallaxScale = 0.0;

    // The standard definition has a normal map, and one without it does not.
    material.normalTexture = texture;
    final flat = PhysicallyBasedMaterial(
      definition: FmatMaterial.define(PhysicallyBasedMaterial.source),
    );
    expect(() => flat.normalTexture = texture, throwsStateError);
    expect(
      () => PhysicallyBasedMaterial(
        definition: flat.definition,
        normalTexture: texture,
      ),
      throwsStateError,
    );
  });

  test('a definition must be one of the material type and its features', () {
    expect(
      () => PhysicallyBasedMaterial(
        definition: FmatMaterial.define(
          const FmatSource<PhysicallyBasedFeature>('shaders/other.fmat'),
        ),
      ),
      throwsArgumentError,
    );
    expect(
      () => PhysicallyBasedMaterial(
        definition: FmatMaterial.define(
          PhysicallyBasedMaterial.source,
          features: {'glitter' as PhysicallyBasedFeature},
        ),
      ),
      throwsArgumentError,
    );
  });

  test('an extension in the definition picks the shader, not its value', () {
    final material = _material({PhysicallyBasedFeature.clearcoat});
    expect(material.variantKey & 0x7f, isNot(0));
    final key = material.variantKey;
    material.clearcoat = 0.8;
    expect(material.variantKey, key);
    material.clearcoat = 0.0;
    expect(material.variantKey, key);
  });

  test('assigning a definition checks the properties already set', () {
    final glossy = FmatMaterial.define(
      PhysicallyBasedMaterial.source,
      features: const {PhysicallyBasedFeature.clearcoat},
    );
    final material = PhysicallyBasedMaterial(definition: glossy)
      ..clearcoat = 0.5;
    expect(
      () => material.definition = PhysicallyBasedMaterial.standard,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('PhysicallyBasedFeature.clearcoat'),
        ),
      ),
    );
    expect(material.definition, same(glossy));

    material
      ..clearcoat = 0.0
      ..definition = PhysicallyBasedMaterial.standard;
    expect(material.variantKey & 0x7f, 0);
    expect(() => material.clearcoat = 0.5, throwsStateError);
  });

  test('serialization keeps the features no value implies', () {
    expect(PhysicallyBasedMaterial().unusedFeatureNames, isEmpty);
    final material = _material({
      PhysicallyBasedFeature.clearcoat,
      PhysicallyBasedFeature.sheen,
    })..clearcoat = 0.5;
    expect(material.unusedFeatureNames, 'sheen');
    expect(material.hasPhysicalConfiguration, isTrue);
    expect(PhysicallyBasedFeature.parseList('sheen, clearcoat,unknown'), {
      PhysicallyBasedFeature.sheen,
      PhysicallyBasedFeature.clearcoat,
    });
  });

  test('one material exposes core and layered physical properties', () {
    final material =
        _material({
            PhysicallyBasedFeature.clearcoat,
            PhysicallyBasedFeature.sheen,
            PhysicallyBasedFeature.anisotropy,
            PhysicallyBasedFeature.iridescence,
          })
          ..baseColorFactor = Vector4(0.2, 0.3, 0.4, 1.0)
          ..metallicFactor = 0.25
          ..roughnessFactor = 0.6
          ..clearcoat = 0.8
          ..clearcoatRoughness = 0.15
          ..sheenColor = Vector4(0.1, 0.2, 0.3, 1.0)
          ..anisotropy = 0.5
          ..iridescence = 0.4;

    expect(material.baseColorFactor, Vector4(0.2, 0.3, 0.4, 1.0));
    expect(material.metallicFactor, 0.25);
    expect(material.roughnessFactor, 0.6);
    expect(material.clearcoat, 0.8);
    expect(material.clearcoatRoughness, 0.15);
    expect(material.sheenColor, Vector4(0.1, 0.2, 0.3, 1.0));
    expect(material.anisotropy, 0.5);
    expect(material.iridescence, 0.4);
    expect(material.isOpaque(), isTrue);
  });

  test('parallax occlusion is off by default and clamps its controls', () {
    final material = PhysicallyBasedMaterial();
    expect(material.parallaxScale, 0.0);
    expect(material.parallaxMaxSteps, 32);
    expect(material.parallaxShadowStrength, 0.0);
    expect(material.parallaxSilhouette, isNull);

    material
      ..parallaxScale = -1.0
      ..parallaxMaxSteps = 1
      ..parallaxShadowStrength = 3.0;
    expect(material.parallaxScale, 0.0);
    expect(material.parallaxMaxSteps, 4);
    expect(material.parallaxShadowStrength, 1.0);
    material.parallaxMaxSteps = 200;
    expect(material.parallaxMaxSteps, 64);
  });

  test('only the 0 and nonzero edge of parallaxScale switches variants', () {
    final material = _material({
      PhysicallyBasedFeature.parallaxOcclusion,
    }, normalTexture: _FakeTextureSource());
    final bit = PhysicallyBasedMaterial.parallaxVariantBit;
    expect(material.variantKey & bit, 0);
    material.parallaxScale = 0.05;
    expect(material.variantKey & bit, bit);
    material.parallaxScale = 0.08;
    expect(material.variantKey & bit, bit);
    material.parallaxScale = 0.0;
    expect(material.variantKey & bit, 0);

    // The height rides the normal texture, so without one there is none.
    final flat = _material({PhysicallyBasedFeature.parallaxOcclusion})
      ..parallaxScale = 0.05;
    expect(flat.variantKey & bit, 0);

    // Parallax picks its own entries without the physical path.
    material.parallaxScale = 0.05;
    expect(material.hasPhysicalConfiguration, isFalse);
    expect(material.isOpaque(), isTrue);
  });

  test('a silhouette takes over the alpha mask once parallax draws', () {
    addTearDown(resetParallaxShaderLibraryForTesting);
    final material = _material({
      PhysicallyBasedFeature.parallaxOcclusion,
    }, normalTexture: _FakeTextureSource())..alphaMode = AlphaMode.mask;
    expect(material.depthAlphaMasked, isTrue);
    material
      ..parallaxScale = 0.05
      ..parallaxSilhouette = ParallaxSilhouette.unit;
    // Still loading: the material waits and keeps the plain mask.
    debugParallaxShaderLibraryReadyOverride = false;
    expect(material.awaitsDeferredResources, isTrue);
    expect(material.depthAlphaMasked, isTrue);
    // Loaded: its silhouette depth shaders apply the mask too.
    debugParallaxShaderLibraryReadyOverride = true;
    expect(material.awaitsDeferredResources, isFalse);
    expect(material.depthAlphaMasked, isFalse);
  });

  test('ParallaxSilhouette compares by value', () {
    expect(
      ParallaxSilhouette.bounds(Vector2.zero(), Vector2.all(1)),
      ParallaxSilhouette.unit,
    );
    final tiles = ParallaxSilhouette.tiles(Vector2.all(1 / 16));
    expect(tiles.isTiled, isTrue);
    expect(tiles.max, Vector2.all(1 / 16));
    expect(tiles, isNot(ParallaxSilhouette.unit));
  });

  test('transmission updates opacity and cached render requirements', () {
    final revision = material_internal.materialSceneInputsRevision;
    final material = _material({PhysicallyBasedFeature.transmission})
      ..transmission = 0.75;

    expect(material.isOpaque(), isFalse);
    expect(material.sceneInputs, hasLength(2));
    expect(material.translucentDepthWrite, isTrue);
    expect(material_internal.materialSceneInputsRevision, revision + 1);

    material.transmission = 0.5;
    expect(material_internal.materialSceneInputsRevision, revision + 1);

    material.transmission = 0.0;

    expect(material.isOpaque(), isTrue);
    expect(material.sceneInputs, isEmpty);
    expect(material.translucentDepthWrite, isFalse);
    expect(material_internal.materialSceneInputsRevision, revision + 2);
  });

  test('smooth transmission declares only the sharp scene color', () {
    final material = _material({PhysicallyBasedFeature.transmission})
      ..transmission = 1
      ..roughnessFactor = 0.0;
    expect(material.sceneInputs, {RenderInput.opaqueSceneColor});

    // An index of refraction of 1 bends nothing, so roughness filters nothing.
    material
      ..roughnessFactor = 0.5
      ..ior = 1.0;
    expect(material.sceneInputs, {RenderInput.opaqueSceneColor});

    material.ior = 1.5;
    expect(material.sceneInputs, {
      RenderInput.opaqueSceneColor,
      RenderInput.filteredSceneColor,
    });
  });

  test('transmission reports a conservative scene-color sample footprint', () {
    final material = _material({PhysicallyBasedFeature.transmission})
      ..transmission = 1
      ..thickness = 0.7
      ..roughnessFactor = 0.08
      ..ior = 1.45;

    expect(material.sceneColorSampleBoundsExpansion, 0.7);
    expect(material.sceneColorSampleFilterLodFraction, closeTo(0.072, 1e-9));
  });

  test('the lightmap slot defaults to UV1 and an identity transform', () {
    final material = PhysicallyBasedMaterial();

    expect(material.lightmapTexture, isNull);
    expect(material.lightmapTextureTexCoord, 1);
    expect(material.lightmapTextureTransform.isIdentity, isTrue);
    expect(material.lightmapIntensity, 1.0);
    expect(material.lightmapRgbm, isFalse);
  });

  test('the lightmap slot round-trips its transform and texcoord', () {
    final texture = _FakeTextureSource();
    final transform = TextureTransform(
      offset: Vector2(0.25, 0.5),
      scale: Vector2(2.0, 3.0),
      rotation: 0.75,
    );
    final material = _material({PhysicallyBasedFeature.lightmap})
      ..lightmapTexture = texture
      ..lightmapTextureTransform = transform
      ..lightmapTextureTexCoord = 0
      ..lightmapIntensity = 2.5
      ..lightmapRgbm = true;

    expect(material.lightmapTexture, same(texture));
    expect(material.lightmapTextureTransform, same(transform));
    expect(material.lightmapTextureTexCoord, 0);
    expect(material.lightmapIntensity, 2.5);
    expect(material.lightmapRgbm, isTrue);

    material.lightmapTextureTexCoord = 7;
    expect(material.lightmapTextureTexCoord, 1);
  });

  test('binding a lightmap flips the variant key without going physical', () {
    final material = _material({PhysicallyBasedFeature.lightmap});
    final bit = PhysicallyBasedMaterial.lightmapVariantBit;

    expect(material.variantKey & bit, 0);

    material.lightmapTexture = _FakeTextureSource();
    expect(material.variantKey & bit, bit);
    // The lightmap bit sits outside the physical-feature mask, so a plain
    // lightmapped material keeps the standard shader path.
    expect(material.variantKey & 0x7f, 0);
    expect(material.hasPhysicalConfiguration, isFalse);

    material.lightmapTexture = null;
    expect(material.variantKey & bit, 0);
  });

  test('the lightmap uniform carries the transform, intensity, and rgbm', () {
    final info = Float32List(12);
    EngineLightingUniforms.packLightmapInfo(
      info,
      transform: TextureTransform(
        offset: Vector2(0.25, 0.5),
        scale: Vector2(2.0, 3.0),
      ),
      texCoord: 1,
      intensity: 2.5,
      rgbm: true,
    );

    expect(info.sublist(0, 4), [0.25, 0.5, 2.0, 3.0]);
    expect(info[4], 1.0); // cos(0)
    expect(info[5], 0.0); // sin(0)
    expect(info[6], 1.0); // UV set
    expect(info[7], 1.0); // RGBM decode
    expect(info[8], 2.5); // intensity

    EngineLightingUniforms.packLightmapInfo(
      info,
      transform: TextureTransform(),
      texCoord: 0,
      intensity: 1.0,
      rgbm: false,
    );
    expect(info[6], 0.0);
    expect(info[7], 0.0);
  });

  test('scalar ior and specular stay on the standard shader', () {
    final material = PhysicallyBasedMaterial()
      ..ior = 2.0
      ..specular = 0.5
      ..specularColor = Vector4(0.9, 0.8, 0.7, 1.0);

    // No physical feature bit, so the draw keeps the standard shader.
    expect(material.variantKey & 0x7f, 0);
    // Serialization still has to preserve them.
    expect(material.hasPhysicalConfiguration, isTrue);

    // A specular texture is what needs the physical variant.
    final textured = _material({PhysicallyBasedFeature.specularMap});
    expect(textured.variantKey & 0x7f, isNot(0));
    textured
      ..specularTexture = _FakeTextureSource()
      ..specularColorTexture = _FakeTextureSource();
  });

  test('the folded dielectric F0 matches the physical formula', () {
    final defaults = PhysicallyBasedMaterial.dielectricSpecularF0(
      ior: 1.5,
      specular: 1.0,
      specularColor: Vector4.all(1.0),
    );
    expect(
      defaults.x,
      closeTo(EngineLightingUniforms.defaultDielectricF0, 1e-7),
    );
    expect(
      defaults.y,
      closeTo(EngineLightingUniforms.defaultDielectricF0, 1e-7),
    );
    expect(
      defaults.z,
      closeTo(EngineLightingUniforms.defaultDielectricF0, 1e-7),
    );

    // ((2 - 1) / (2 + 1))^2 = 1 / 9.
    final glass = PhysicallyBasedMaterial.dielectricSpecularF0(
      ior: 2.0,
      specular: 1.0,
      specularColor: Vector4.all(1.0),
    );
    expect(glass.x, closeTo(1 / 9, 1e-7));

    // The specular factor and color scale the F0 per channel.
    final tinted = PhysicallyBasedMaterial.dielectricSpecularF0(
      ior: 1.5,
      specular: 0.5,
      specularColor: Vector4(1.0, 0.5, 0.0, 1.0),
    );
    expect(tinted.x, closeTo(0.02, 1e-7));
    expect(tinted.y, closeTo(0.01, 1e-7));
    expect(tinted.z, 0.0);

    // Vector3 stores float32, hence the tolerances above. Clamped to [0, 1]
    // like the shader, and an ior below 1 reads as 1.
    final clamped = PhysicallyBasedMaterial.dielectricSpecularF0(
      ior: 100.0,
      specular: 1.0,
      specularColor: Vector4.all(30.0),
    );
    expect(clamped.x, 1.0);
    final air = PhysicallyBasedMaterial.dielectricSpecularF0(
      ior: 0.5,
      specular: 1.0,
      specularColor: Vector4.all(1.0),
    );
    expect(air.x, 0.0);
  });

  test(
    'reflectionBaseColorTexture forwards baseColorTexture slot metadata',
    () {
      final sampler = gpu.SamplerOptions(
        widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
        heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
      );
      final transform = TextureTransform(
        offset: Vector2(0.25, 0.5),
        scale: Vector2(2.0, 3.0),
        rotation: 0.5,
      );
      final material =
          PhysicallyBasedMaterial(
              baseColorTexture: _FakeTextureSource(sampler: sampler),
            )
            ..baseColorFactor = Vector4(0.8, 0.6, 0.2, 1.0)
            ..baseColorTextureTransform = transform
            ..baseColorTextureTexCoord = 1;

      expect(material.reflectionBaseColor, Vector3(0.8, 0.6, 0.2));
      expect(material.reflectionBaseColorTextureTransform, same(transform));
      expect(material.reflectionBaseColorTextureTexCoord, 1);
      expect(material.reflectionBaseColorTextureSampler, same(sampler));

      final unlit = UnlitMaterial();
      expect(unlit.reflectionBaseColorTexture, isNull);
      expect(unlit.reflectionBaseColorTextureSampler, isNull);
    },
  );
}
