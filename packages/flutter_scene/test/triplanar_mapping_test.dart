// Triplanar mapping on the built-in material: its feature and controls, the
// shaders a material draws with, the bundle that holds them, and the rule
// that a material without it compiles none of it.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/material_features.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/standard_entries.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/material/parallax_shaders.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/material/triplanar_shaders.dart';

import 'package:vector_math/vector_math.dart';

import 'support/engine_manifest.dart';
import 'support/engine_root_io.dart';

class _FakeTextureSource implements TextureSource {
  @override
  gpu.SamplerOptions get sampledSampler => gpu.SamplerOptions();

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

final RegExp _triplanarIdentifier = RegExp(
  r'Triplanar(Info|Mapping|Slot|Weights|Normal|Plane|Side)|SampleTriplanar|'
  r'triplanar_(info|mapping)',
);

// The lines of [source] outside every `#if` block on a triplanar define,
// keeping the other side of such a block.
List<String> _linesOutsideTriplanarDefines(String source) {
  final outside = <String>[];
  // Per open conditional: whether it is a triplanar one, and whether its
  // current branch is the triplanar side.
  final stack = <(bool, bool)>[];
  bool inTriplanar() => stack.any((frame) => frame.$1 && frame.$2);
  for (final line in const LineSplitter().convert(source)) {
    final directive = line.trim();
    if (directive.startsWith('#if')) {
      stack.add((directive.contains('FLUTTER_SCENE_TRIPLANAR'), true));
      continue;
    }
    if (directive.startsWith('#elif')) {
      final (triplanar, _) = stack.removeLast();
      // An `#elif` on another define is the other side of a triplanar block.
      stack.add((
        triplanar || directive.contains('FLUTTER_SCENE_TRIPLANAR'),
        directive.contains('FLUTTER_SCENE_TRIPLANAR'),
      ));
      continue;
    }
    if (directive.startsWith('#else')) {
      final (triplanar, _) = stack.removeLast();
      stack.add((triplanar, false));
      continue;
    }
    if (directive.startsWith('#endif')) {
      stack.removeLast();
      continue;
    }
    if (!inTriplanar()) outside.add(line);
  }
  return outside;
}

void main() {
  tearDown(() {
    triplanarShaderBundle.resetForTesting();
    resetParallaxShaderLibraryForTesting();
  });

  test('triplanar mapping is off by default and clamps its controls', () {
    final material = _material({PhysicallyBasedFeature.triplanar});
    expect(material.triplanarScale, 0.0);
    expect(material.triplanarSharpness, 4.0);
    material
      ..triplanarScale = -2.0
      ..triplanarSharpness = 0.0;
    expect(material.triplanarScale, 0.0);
    expect(material.triplanarSharpness, 1.0);
    material.triplanarSharpness = 500.0;
    expect(material.triplanarSharpness, 64.0);
  });

  test('triplanarScale needs the feature in the definition', () {
    final material = PhysicallyBasedMaterial();
    expect(
      () => material.triplanarScale = 1.0,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('PhysicallyBasedFeature.triplanar'),
        ),
      ),
    );
    // Leaving it unused needs nothing.
    material.triplanarScale = 0.0;
    expect(material.variantKey, 0);
  });

  test('only the 0 and nonzero edge of triplanarScale switches variants', () {
    final material = _material({PhysicallyBasedFeature.triplanar});
    final bit = PhysicallyBasedMaterial.triplanarVariantBit;
    expect(material.variantKey & bit, 0);
    material.triplanarScale = 1.0;
    expect(material.variantKey & bit, bit);
    material.triplanarScale = 2.5;
    expect(material.variantKey & bit, bit);
    material.triplanarScale = 0.0;
    expect(material.variantKey & bit, 0);

    // Triplanar picks its own entries without the physical path.
    material.triplanarScale = 1.0;
    expect(material.hasPhysicalConfiguration, isFalse);
    expect(material.isOpaque(), isTrue);
  });

  test('a material draws with the triplanar entries once they load', () {
    final material = _material({PhysicallyBasedFeature.triplanar})
      ..triplanarScale = 1.0;
    // Still loading: it waits and draws with the plain entries.
    triplanarShaderBundle.debugReadyOverride = false;
    expect(material.awaitsDeferredResources, isTrue);
    material.roughnessFactor = 0.4;
    expect(material.materialShaderFeatureBits, 0);
    // Loaded: the next change of variant picks the triplanar family.
    triplanarShaderBundle.debugReadyOverride = true;
    expect(material.awaitsDeferredResources, isFalse);
    material
      ..triplanarScale = 0.0
      ..triplanarScale = 1.0;
    expect(material.materialShaderFeatureBits, ShaderFeature3D.triplanar.bit);
    material.triplanarScale = 0.0;
    expect(material.materialShaderFeatureBits, 0);
  });

  test('a lightmap wins over triplanar mapping, which wins over parallax', () {
    triplanarShaderBundle.debugReadyOverride = true;
    debugParallaxShaderLibraryReadyOverride = true;
    final texture = _FakeTextureSource();

    final baked = _material({
      PhysicallyBasedFeature.triplanar,
      PhysicallyBasedFeature.lightmap,
    })..triplanarScale = 1.0;
    expect(baked.materialShaderFeatureBits, ShaderFeature3D.triplanar.bit);
    baked.lightmapTexture = texture;
    expect(baked.materialShaderFeatureBits, ShaderFeature3D.lightmap.bit);

    final relief = _material({
      PhysicallyBasedFeature.triplanar,
      PhysicallyBasedFeature.parallaxOcclusion,
    }, normalTexture: texture)..parallaxScale = 0.05;
    expect(
      relief.materialShaderFeatureBits,
      ShaderFeature3D.parallaxOcclusion.bit,
    );
    relief.triplanarScale = 1.0;
    expect(relief.materialShaderFeatureBits, ShaderFeature3D.triplanar.bit);
  });

  test('a triplanar cutout hands its mask to its own depth shaders', () {
    final material = _material({PhysicallyBasedFeature.triplanar})
      ..alphaMode = AlphaMode.mask;
    expect(material.depthAlphaMasked, isTrue);
    material.triplanarScale = 1.0;
    // Still loading: it keeps the plain mask.
    triplanarShaderBundle.debugReadyOverride = false;
    expect(material.depthAlphaMasked, isTrue);
    // Loaded: its own depth and coverage entries apply the mask.
    triplanarShaderBundle.debugReadyOverride = true;
    expect(material.depthAlphaMasked, isFalse);
  });

  test('a depth pre-pass blend cuts its depth draw at the cutoff, in '
      'whichever shaders draw it', () {
    PhysicallyBasedMaterial blended(
      Set<PhysicallyBasedFeature> features, {
      TextureSource? normalTexture,
    }) => _material(features, normalTexture: normalTexture)
      ..alphaMode = AlphaMode.blend
      ..alphaCutoff = 0.3
      ..baseColorFactor = Vector4(1, 1, 1, 0.5);

    // The cutoff reads the texture alone, so the color factor's fade never
    // cuts the surface away.
    void expectCut(PhysicallyBasedMaterial material) {
      final mask = material.debugDepthAlphaMask;
      expect(mask, isNotNull);
      expect(mask![0], closeTo(0.3, 1e-6));
      expect(mask[1], 1.0);
    }

    final plain = blended({});
    expect(plain.debugDepthAlphaMask, isNull);
    expect(plain.depthAlphaMasked, isFalse);
    plain.blending = MaterialBlending.depthPrepass;
    expectCut(plain);
    // The engine's coverage shader applies a plain surface's mask.
    expect(plain.depthAlphaMasked, isTrue);
    // A custom blend state draws as given, with no depth draw ahead of it.
    plain.blendState = MaterialBlendState.premultiplied;
    expect(plain.debugDepthAlphaMask, isNull);
    expect(plain.depthAlphaMasked, isFalse);

    triplanarShaderBundle.debugReadyOverride = true;
    final triplanar = blended({PhysicallyBasedFeature.triplanar})
      ..triplanarScale = 1.0
      ..blending = MaterialBlending.depthPrepass;
    expectCut(triplanar);
    // Its own family's coverage and depth entries apply the mask.
    expect(triplanar.depthAlphaMasked, isFalse);

    debugParallaxShaderLibraryReadyOverride = true;
    final silhouette =
        blended({
            PhysicallyBasedFeature.parallaxOcclusion,
          }, normalTexture: _FakeTextureSource())
          ..parallaxScale = 0.05
          ..parallaxSilhouette = ParallaxSilhouette.unit
          ..blending = MaterialBlending.depthPrepass;
    expectCut(silhouette);
    expect(silhouette.depthAlphaMasked, isFalse);
    silhouette.blending = MaterialBlending.normal;
    expect(silhouette.debugDepthAlphaMask, isNull);
  });

  test('only a mapping fixed in the world bakes into a static batch', () {
    final material = _material({PhysicallyBasedFeature.triplanar});
    expect(material.bakesIntoStaticBatch, isTrue);
    material.triplanarScale = 1.0;
    expect(material.bakesIntoStaticBatch, isTrue);
    // A batch is baked in world space, which loses each mesh's rest pose.
    material.triplanarSpace = TriplanarSpace.object;
    expect(material.bakesIntoStaticBatch, isFalse);
    material.triplanarScale = 0.0;
    expect(material.bakesIntoStaticBatch, isTrue);
  });

  test('the triplanar bundle twins the standard entries and the surface '
      'passes', () {
    enterEngineRoot();
    final manifest = engineManifest('triplanar').cast<String, Object?>();
    final base = engineManifest('base').cast<String, Object?>();
    final passes = {
      for (final pass in SurfacePass.values) ...[
        pass.entryName('Triplanar'),
        pass.entryName('Triplanar', clip: true),
      ],
    };
    final vertices = {
      for (final vertex in RestPoseVertex.values) vertex.entryName('Triplanar'),
    };
    final lit = manifest.keys.where(
      (name) => !passes.contains(name) && !vertices.contains(name),
    );
    expect(lit, hasLength(8));
    // Each kind of mesh has a vertex stage that passes its rest pose.
    for (final vertex in RestPoseVertex.values) {
      final entry = manifest[vertex.entryName('Triplanar')]! as Map;
      expect(entry['type'], 'vertex', reason: vertex.name);
      expect(entry['file'], vertex.sourceFile, reason: vertex.name);
      expect(entry['defines'], ['FLUTTER_SCENE_REST_POSE_VARYINGS']);
      expect(File(entry['file'] as String).existsSync(), isTrue);
      expect(
        triplanarShaderBundle.holds(vertex.entryName('Triplanar')),
        isTrue,
      );
    }
    expect(manifest.keys.toSet().containsAll(passes), isTrue);
    for (final name in lit) {
      final twin = name.replaceFirst('Triplanar', '');
      expect(base.keys, contains(twin), reason: name);
      final entry = manifest[name]! as Map;
      final twinEntry = base[twin]! as Map;
      expect(entry['file'], twinEntry['file'], reason: name);
      expect((entry['defines'] as List).toSet(), {
        'FLUTTER_SCENE_TRIPLANAR',
        ...twinEntry['defines'] as List,
      }, reason: name);
      expect(triplanarShaderBundle.holds(name), isTrue, reason: name);
    }
    for (final pass in SurfacePass.values) {
      final entry = manifest[pass.entryName('Triplanar')]! as Map;
      expect(entry['file'], pass.sourceFile, reason: pass.name);
      expect(entry['defines'], ['FLUTTER_SCENE_TRIPLANAR']);
      expect(triplanarShaderBundle.holds(pass.entryName('Triplanar')), isTrue);
      // Its twin also cuts at the clip planes.
      final clipName = pass.entryName('Triplanar', clip: true);
      final clip = manifest[clipName]! as Map;
      expect(clip['file'], pass.sourceFile, reason: pass.name);
      expect(clip['defines'], [
        'FLUTTER_SCENE_TRIPLANAR',
        'FLUTTER_SCENE_CLIP_PLANES',
      ]);
      expect(triplanarShaderBundle.holds(clipName), isTrue);
    }
    expect(manifest.keys, contains(triplanarBundleProbeName));
    // The base and parallax entries are not this bundle's.
    expect(triplanarShaderBundle.holds('StandardFragment'), isFalse);
    expect(triplanarShaderBundle.holds('StandardParallaxFragment'), isFalse);
  });

  test('the physical bundle twins only the opaque material', () {
    enterEngineRoot();
    Map<String, String> entries(String file, {required bool triplanar}) =>
        emitFragmentShaderVariants(
          compileFmat(File(file).readAsStringSync(), fileName: file),
          generateShadowVariant: true,
          generateTriplanarVariant: triplanar,
        );
    final opaque = entries(
      'assets/materials/physical_opaque.fmat',
      triplanar: true,
    );
    final twins = opaque.keys.where((name) => name.contains('Triplanar'));
    expect(twins, {
      'PhysicalOpaqueTriplanar',
      'PhysicalOpaqueTriplanarCube',
      'PhysicalOpaqueTriplanarShadow',
      'PhysicalOpaqueTriplanarShadowCube',
    });
    for (final name in opaque.keys) {
      expect(
        opaque[name]!.contains('#define FLUTTER_SCENE_TRIPLANAR\n'),
        name.contains('Triplanar'),
        reason: name,
      );
    }
    expect(
      entries(
        'assets/materials/physical_opaque.fmat',
        triplanar: false,
      ).keys.where((name) => name.contains('Triplanar')),
      isEmpty,
    );
  });

  test('every triplanar surface reads its planes from the include', () {
    enterEngineRoot();
    final include = File('shaders/triplanar.glsl').readAsStringSync();
    // Upright and unmirrored from outside: v runs against +y on a wall, and
    // the top of the image points at -z on a floor or a ceiling.
    expect(
      include,
      contains('return vec2(-side.x * position.z, -position.y);'),
    );
    expect(include, contains('return vec2(side.y * position.x, position.z);'));
    expect(include, contains('return vec2(side.z * position.x, -position.y);'));
    // A normal map's slopes lie along the same directions.
    final gradient = File('shaders/surface_gradient.glsl').readAsStringSync();
    expect(gradient, contains('vec3 grad_x = vec3(0.0, gx.y, -s.x * gx.x);'));
    expect(gradient, contains('vec3 grad_y = vec3(s.y * gy.x, 0.0, -gy.y);'));
    expect(gradient, contains('vec3 grad_z = vec3(s.z * gz.x, gz.y, 0.0);'));
    // The include's own samplers, the built-in material and terrain all go
    // through those functions, so none can turn a plane its own way.
    final planeCall = RegExp(r'TriplanarPlane[XYZ]\(');
    expect(planeCall.allMatches(include), hasLength(3 + 3 + 3));
    for (final path in [
      'shaders/material_slots.glsl',
      'shaders/terrain_surface.glsl',
    ]) {
      final source = File(path).readAsStringSync();
      expect(planeCall.hasMatch(source), isTrue, reason: path);
      expect(
        source,
        isNot(contains('highp vec2 TriplanarPlane')),
        reason: path,
      );
    }
  });

  test('triplanar code in shared shaders sits behind its define', () {
    // What keeps every entry without the feature compiling to what it did
    // before the feature existed.
    enterEngineRoot();
    for (final path in [
      'shaders/flutter_scene_standard.frag',
      'shaders/depth_mask.glsl',
      'shaders/flutter_scene_linear_depth_normal_masked.frag',
      'shaders/material_slots.glsl',
      'assets/materials/physical_opaque.fmat',
      'assets/materials/physical_transmission.fmat',
    ]) {
      for (final line in _linesOutsideTriplanarDefines(
        File(path).readAsStringSync(),
      )) {
        expect(
          line.split('//').first,
          isNot(contains(_triplanarIdentifier)),
          reason: '$path: $line',
        );
      }
    }
    // Nothing at all where no slot is read.
    expect(
      File('shaders/material_slots.glsl').readAsStringSync(),
      contains('#else\n#define SLOT_MAPPING_BEGIN\n#endif'),
    );
  });

  test('the mapping is in world space unless the material says object', () {
    final material = _material({PhysicallyBasedFeature.triplanar})
      ..triplanarScale = 1.0;
    expect(material.triplanarSpace, TriplanarSpace.world);
    triplanarShaderBundle.debugReadyOverride = true;
    material
      ..triplanarScale = 0.0
      ..triplanarScale = 1.0;
    final geometry = UnskinnedGeometry();
    // World space draws with the engine's own vertex stages.
    expect(material.vertexShaderForGeometry(geometry), isNull);
    material.triplanarSpace = TriplanarSpace.object;
    expect(material.triplanarSpace, TriplanarSpace.object);
    // The position-only depth path reads no slot in either space.
    expect(material.vertexShaderForGeometry(geometry, depth: true), isNull);
  });

  test('the rest pose is written only under its define', () {
    enterEngineRoot();
    for (final path in [
      'shaders/flutter_scene_unskinned_body.glsl',
      'shaders/flutter_scene_skinned_body.glsl',
    ]) {
      final source = File(path).readAsStringSync();
      final start = source.indexOf('#ifdef FLUTTER_SCENE_REST_POSE_VARYINGS');
      expect(start, isNonNegative, reason: path);
      final end = source.indexOf('#endif', start);
      final block = source.substring(start, end);
      expect(block, contains('v_texture_coords = position.xy;'));
      expect(block, contains('v_tangent = vec4(UnitOrZero(normal), 0.0);'));
      // The attributes it stops reading stay in the vertex layout.
      expect(block, contains('vertex_keep_alive.keep_alive.x'));
      final outside = source.substring(0, start) + source.substring(end);
      expect(
        outside,
        isNot(contains('v_texture_coords = position')),
        reason: path,
      );
    }
  });

  test(
    'a world space mapping measures from a whole repeat near the camera',
    () {
      // Half a unit a repeat: the origin lands on the half-unit grid.
      expect(triplanarOrigin(10000.2, 2.0), 10000.0);
      expect(triplanarOrigin(10000.3, 2.0), 10000.5);
      expect(triplanarOrigin(-3.74, 2.0), -3.5);
      // Never more than half a repeat from the camera.
      for (final near in [0.0, 12345.678, -98765.4321]) {
        for (final scale in [0.25, 1.0, 7.5]) {
          final origin = triplanarOrigin(near, scale);
          expect((near - origin).abs(), lessThanOrEqualTo(0.5 / scale + 1e-9));
          expect(
            origin * scale,
            closeTo((origin * scale).roundToDouble(), 1e-6),
          );
        }
      }
      expect(triplanarOrigin(5.0, 0.0), 0.0);
    },
  );

  test('anisotropy is off under triplanar mapping', () {
    enterEngineRoot();
    final source = File(
      'assets/materials/physical_opaque.fmat',
    ).readAsStringSync();
    expect(source, contains('#ifdef FLUTTER_SCENE_TRIPLANAR\n'));
    final block = source.substring(
      source.lastIndexOf('#ifdef FLUTTER_SCENE_TRIPLANAR'),
    );
    expect(
      block.substring(0, block.indexOf('#endif')),
      contains('material.anisotropy = 0.0;'),
    );
  });

  test('material_features can leave triplanar mapping out', () {
    expect(parseCompiledOutMaterialFeatures({'triplanar': false}), {
      MaterialFeature.triplanar,
    });
    expect(
      MaterialFeature.triplanar.markerEntryName,
      'MaterialFeatureOffTriplanar',
    );
  });
}
