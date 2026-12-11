// The variants a link hook built for one definition of an app's `.fmat`
// joining the ones the material loaded with.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
// ignore_for_file: invalid_use_of_protected_member
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_world_3d/src/material/fmat_material.dart';
import 'package:scene_world_3d/src/material/fragment_variants.dart';
import 'package:scene_world_3d/src/material/shader_features.dart';
import 'package:scene_world_3d/src/shader_variants/exact_variants.dart';
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';

final class _FakeSlot extends gpu.UniformSlot {
  @override
  int? get sizeInBytes => 16;

  @override
  int? getMemberOffsetInBytes(String memberName) => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeShader extends gpu.Shader {
  _FakeShader(this.label);

  final String label;

  @override
  gpu.UniformSlot getUniformSlot(String uniformName) => _FakeSlot();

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

const String _family = 'app/shaders/glow[rim]';

final int _shadows = ShaderFeature3D.shadows.bit;
final int _occlusion = ShaderFeature3D.ambientOcclusion.bit;

// What a lit app material's one entry carries.
final int _generic = leanLightingFeatureBits | _shadows | shadowPathFeatureBits;

List<String> _names(int bits) => [
  for (final feature in shaderFeatures3D.featuresOf(ShaderKey.lanes(bits, 0)))
    feature.name,
];

void _loadExact(Map<String, int> entries, {Set<String> missing = const {}}) {
  resetExactShaderVariantsForTesting(
    exactShaderVariantsFrom(
      ShaderVariantIndex(
        genericStamp: 'generic',
        variants: [
          for (final MapEntry(:key, :value) in entries.entries)
            ShaderVariantIndexEntry(
              entry: key,
              family: _family,
              features: _names(value),
              beside: 'materials',
              besidePackage: 'app',
            ),
        ],
      ),
      _FakeLibrary({
        for (final name in entries.keys)
          if (!missing.contains(name)) name: _FakeShader(name),
      }),
    ),
  );
}

void main() {
  tearDown(resetExactShaderVariantsForTesting);

  FragmentVariants material({String? family = _family}) => FragmentVariants([
    FragmentVariant.loaded(ShaderKey.lanes(_generic, 0), _FakeShader('own')),
  ], family: family);

  test('a variant carrying what the loaded shader carries replaces it', () {
    _loadExact({'Glow_all': _generic, 'Glow_occlusion': _occlusion});
    final variants = material();
    final fallbacks = genericVariantFallbackCount;

    final all = variants.resolve(_generic);
    expect(all.name, 'Glow_all');
    expect('${variants.shaderOf(all)}', 'Glow_all');

    final lean = variants.resolve(_occlusion);
    expect(lean.name, 'Glow_occlusion');
    expect('${variants.shaderOf(lean)}', 'Glow_occlusion');
    expect(genericVariantFallbackCount, fallbacks);
  });

  test('the loaded shader stays when the bundle lacks the variant', () {
    _loadExact({'Glow_all': _generic}, missing: {'Glow_all'});
    final variants = material();
    expect('${variants.shaderOf(variants.resolve(_generic))}', 'own');
  });

  test('another definition of the material keeps its own shader', () {
    _loadExact({'Glow_all': _generic, 'Glow_occlusion': _occlusion});
    final variants = material(family: 'app/shaders/glow[]');
    expect('${variants.shaderOf(variants.resolve(_occlusion))}', 'own');
  });

  test("the app's variant wins a tie, and a generic one counts as a "
      'fallback only when none of the app\'s could have drawn', () {
    final pcss = ShaderFeature3D.pcssShadows.bit;
    final spot = ShaderFeature3D.spotShadows.bit;
    final sun =
        pcss |
        ShaderFeature3D.varianceShadows.bit |
        ShaderFeature3D.shadowTransmission.bit;
    // Built for a sun's shadows and ambient occlusion, beside a shader that
    // samples every kind of shadow and nothing else.
    _loadExact({'Glow_sun': _shadows | _occlusion | sun});
    final variants = FragmentVariants([
      FragmentVariant.loaded(
        ShaderKey.lanes(_shadows | shadowPathFeatureBits, 0),
        _FakeShader('own'),
      ),
    ], family: _family);
    final fallbacks = genericVariantFallbackCount;

    // Three features too many either way.
    expect(variants.resolve(_shadows | pcss).name, 'Glow_sun');
    expect(genericVariantFallbackCount, fallbacks);

    // A spot light's shadow, which only the generic shader samples.
    expect('${variants.shaderOf(variants.resolve(_shadows | spot))}', 'own');
    expect(genericVariantFallbackCount, fallbacks + 1);
  });

  test('a generic variant that carries less than the app\'s is no '
      'fallback', () {
    final sun =
        ShaderFeature3D.pcssShadows.bit |
        ShaderFeature3D.varianceShadows.bit |
        ShaderFeature3D.shadowTransmission.bit;
    _loadExact({'Glow_sun': _shadows | _occlusion | sun});
    final variants = FragmentVariants([
      FragmentVariant.loaded(
        ShaderKey.lanes(_shadows | ShaderFeature3D.pcssShadows.bit, 0),
        _FakeShader('own'),
      ),
    ], family: _family);
    final fallbacks = genericVariantFallbackCount;
    expect('${variants.shaderOf(variants.resolve(_shadows))}', 'own');
    expect(genericVariantFallbackCount, fallbacks);
  });

  test('a loaded material asks for the family of its source and its '
      "definition's features", () {
    final material = FmatMaterial.loaded(
      fragmentShader: _FakeShader('own'),
      metadata: const {
        'shading_model': 'lit',
        'features': ['rim', 'pulse'],
      },
    );
    expect(material.fragmentVariantFamilyName, isNull);
    material.setVariantSource('app', 'shaders/glow.fmat');
    expect(material.fragmentVariantFamilyName, 'app/shaders/glow[]');
    material.definition = FmatDefinition.unrecorded(
      const FmatSource('shaders/glow.fmat'),
      const {FmatFeature('rim')},
    );
    expect(material.fragmentVariantFamilyName, _family);
    material.definition = null;
    expect(material.fragmentVariantFamilyName, 'app/shaders/glow[]');
  });
}
