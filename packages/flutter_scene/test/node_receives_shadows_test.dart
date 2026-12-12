// Covers Node.receivesShadows from the node to the draw: the default, the
// render item mirroring it, clones keeping it, the shader features and
// variant a non-receiving draw resolves to, the FragInfo shadow gates it
// clears, and (with a GPU) the no-shadow shader a material picks.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_world_3d/src/material/engine_lighting.dart';
import 'package:scene_world_3d/src/material/fragment_variants.dart';
import 'package:scene_world_3d/src/material/shader_features.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:scene_world_3d/src/shader_variants/exact_variants.dart';
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

final class _FakeShader extends gpu.Shader {
  _FakeShader(this.label);

  final String label;

  @override
  String toString() => label;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeLibrary extends gpu.ShaderLibrary {
  _FakeLibrary(this.shaders);

  final Map<String, gpu.Shader> shaders;

  @override
  gpu.Shader? operator [](String shaderName) => shaders[shaderName];
}

const String _family = 'app/shaders/ground[]';

final int _shadows = ShaderFeature3D.shadows.bit;
final int _occlusion = ShaderFeature3D.ambientOcclusion.bit;
final int _spot = ShaderFeature3D.spotShadows.bit;

// A frame with a shadow atlas, spot shadows and ambient occlusion.
int _need({required bool receives}) => neededShaderFeatureBits(
  material: 0,
  shadows: true,
  receivesShadows: receives,
  radianceCube: false,
  debugViews: false,
  text: false,
  lighting: _occlusion | _spot,
);

void _loadExact(Map<String, int> entries) {
  resetExactShaderVariantsForTesting(
    exactShaderVariantsFrom(
      ShaderVariantIndex(
        genericStamp: 'generic',
        variants: [
          for (final MapEntry(:key, :value) in entries.entries)
            ShaderVariantIndexEntry(
              entry: key,
              family: _family,
              features: [
                for (final feature in shaderFeatures3D.featuresOf(
                  ShaderKey.lanes(value, 0),
                ))
                  feature.name,
              ],
              beside: 'materials',
              besidePackage: 'app',
            ),
        ],
      ),
      _FakeLibrary({for (final name in entries.keys) name: _FakeShader(name)}),
    ),
  );
}

class _StubGeometry extends Geometry {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    throw UnsupportedError('Stub geometry is not renderable');
  }
}

class _StubMaterial extends Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    throw UnsupportedError('Stub material is not renderable');
  }
}

RenderItem _itemOf(RenderScene scene, Node node) =>
    scene.items.firstWhere((item) => identical(item.sourceNode, node));

void main() {
  // Without a binding gpuAvailable() is false everywhere.
  TestWidgetsFlutterBinding.ensureInitialized();
  final gpuSkip = gpuAvailable() ? false : 'Requires a GPU device.';

  test('nodes receive shadows by default', () {
    expect(Node().receivesShadows, isTrue);
    final item = RenderItem(
      geometry: _StubGeometry(),
      material: _StubMaterial(),
    );
    expect(item.receivesShadows, isTrue);
    expect(_StubMaterial().drawReceivesShadows, isTrue);
  });

  test('mesh and instanced render items mirror the node each frame', () {
    final renderScene = RenderScene();
    final root = Node()..debugMountInto(renderScene);
    final meshNode = Node(mesh: Mesh(_StubGeometry(), _StubMaterial()));
    // A static node takes the early-out when nothing else changed.
    final staticNode = Node(mesh: Mesh(_StubGeometry(), _StubMaterial()))
      ..shadowStatic = true;
    final instancedNode = Node()
      ..addComponent(
        InstancedMeshComponent(
          InstancedMesh(geometry: _StubGeometry(), material: _StubMaterial())
            ..addInstance(Matrix4.identity()),
        ),
      );
    root
      ..add(meshNode)
      ..add(staticNode)
      ..add(instancedNode);

    root.scenePrePass(0);
    for (final node in [meshNode, staticNode, instancedNode]) {
      expect(_itemOf(renderScene, node).receivesShadows, isTrue);
    }

    for (final node in [meshNode, staticNode, instancedNode]) {
      node.receivesShadows = false;
    }
    root.scenePrePass(0);
    for (final node in [meshNode, staticNode, instancedNode]) {
      final item = _itemOf(renderScene, node);
      expect(item.receivesShadows, isFalse, reason: node.toString());
      // Receiving is independent of casting.
      expect(item.castsShadows, isTrue);
    }
  });

  test('clones keep the shadow settings', () {
    final node = Node()
      ..receivesShadows = false
      ..shadowCastingMode = ShadowCastingMode.shadowsOnly
      ..add(Node()..receivesShadows = false);
    final copy = node.clone();
    expect(copy.receivesShadows, isFalse);
    expect(copy.shadowCastingMode, ShadowCastingMode.shadowsOnly);
    expect(copy.children.single.receivesShadows, isFalse);
  });

  group('shader features', () {
    tearDown(resetExactShaderVariantsForTesting);

    // The generic pair a lit material carries, with and without the atlas.
    FragmentVariants generic() => FragmentVariants([
      FragmentVariant.loaded(
        ShaderKey.lanes(
          leanLightingFeatureBits | _shadows | shadowPathFeatureBits,
          0,
        ),
        _FakeShader('shadowed'),
      ),
      FragmentVariant.loaded(
        ShaderKey.lanes(leanLightingFeatureBits, 0),
        _FakeShader('unshadowed'),
      ),
    ], family: _family);

    test('a non-receiving draw needs no part of shadow sampling', () {
      expect(_need(receives: true), _occlusion | _spot | _shadows);
      expect(_need(receives: false), _occlusion);
    });

    test('a non-receiving draw resolves to a generic no-shadow variant', () {
      final variants = generic();
      expect(
        '${variants.shaderOf(variants.resolve(_need(receives: true)))}',
        'shadowed',
      );
      expect(
        '${variants.shaderOf(variants.resolve(_need(receives: false)))}',
        'unshadowed',
      );
    });

    test('a non-receiving draw resolves to an exact no-shadow variant '
        'without counting a fallback', () {
      _loadExact({
        'Ground_shadowed': _occlusion | _spot | _shadows,
        'Ground_plain': _occlusion,
      });
      final variants = generic();
      final fallbacks = genericVariantFallbackCount;
      expect(variants.resolve(_need(receives: true)).name, 'Ground_shadowed');
      final unreceived = variants.resolve(_need(receives: false));
      expect(unreceived.name, 'Ground_plain');
      expect('${variants.shaderOf(unreceived)}', 'Ground_plain');
      expect(genericVariantFallbackCount, fallbacks);
    });
  });

  test('a non-receiving draw clears every shadow gate and nothing else', () {
    final fragInfo = Float32List(EngineLightingUniforms.fragInfoFloatCount)
      ..fillRange(0, EngineLightingUniforms.fragInfoFloatCount, 1.0);
    EngineLightingUniforms.clearShadowReceiving(fragInfo);
    const gates = {12, 128, 167};
    for (var i = 0; i < fragInfo.length; i++) {
      expect(fragInfo[i], gates.contains(i) ? 0.0 : 1.0, reason: 'slot $i');
    }
  });

  group('with a GPU', () {
    setUpAll(() async {
      if (kIsWeb) await gpu.initializeGpuBackend();
      if (gpuAvailable()) await Scene.initializeStaticResources();
    });

    Lighting shadowedLighting() => Lighting(
      environmentMap: EnvironmentMap.empty(),
      directionalLight: DirectionalLight(direction: Vector3(0, -1, 0)),
      shadowMap: Material.getWhitePlaceholderTexture(),
      cascades: [
        ShadowCascade(
          lightSpaceMatrix: Matrix4.identity(),
          splitDistance: 10,
          boxSize: 10,
        ),
      ],
      spotShadowCount: 1,
      ssaoContactShadows: true,
    );

    test('packInto clears the shadow gates only for a non-receiving draw', () {
      final lighting = shadowedLighting();
      final fragInfo = Float32List(EngineLightingUniforms.fragInfoFloatCount);
      EngineLightingUniforms.packInto(
        fragInfo,
        lighting,
        lighting.environmentMap,
      );
      expect([fragInfo[12], fragInfo[128], fragInfo[167]], [1.0, 1.0, 1.0]);
      EngineLightingUniforms.packInto(
        fragInfo,
        lighting,
        lighting.environmentMap,
        receivesShadows: false,
      );
      expect([fragInfo[12], fragInfo[128], fragInfo[167]], [0.0, 0.0, 0.0]);
    }, skip: gpuSkip);

    test('a non-receiving draw takes the no-shadow shader', () {
      final lighting = shadowedLighting();
      final unshadowed = Lighting(environmentMap: lighting.environmentMap);
      final material = PhysicallyBasedMaterial();
      final noShadow = material.fragmentShaderForLighting(unshadowed);

      expect(material.samplesShadows(lighting), isTrue);
      expect(material.usesNoShadowVariant(lighting), isFalse);
      expect(material.fragmentShaderForLighting(lighting), isNot(noShadow));

      material.drawReceivesShadows = false;
      expect(material.samplesShadows(lighting), isFalse);
      expect(material.usesNoShadowVariant(lighting), isTrue);
      expect(material.fragmentShaderForLighting(lighting), same(noShadow));
    }, skip: gpuSkip);
  });
}
