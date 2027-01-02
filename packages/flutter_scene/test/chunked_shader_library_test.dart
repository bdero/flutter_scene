// A shader library whose chunks arrive on first use, and the lit variant
// choice while one is on its way.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
// ignore_for_file: invalid_use_of_visible_for_testing_member
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene3d/src/chunked_shader_library.dart';
import 'package:scene3d/src/material/fragment_variants.dart';
import 'package:scene3d/src/material/shader_features.dart';
import 'package:scene3d/src/shader_chunks.dart';
import 'package:scene3d/src/shader_variants/exact_variants.dart';
import 'package:scene3d/src/shader_variants/variant_index.dart';
import 'package:scene3d/src/shaders.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;

final class _FakeShader extends gpu.Shader {
  _FakeShader(this.label);

  final String label;

  @override
  String toString() => label;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeLibrary extends gpu.ShaderLibrary {
  _FakeLibrary(Iterable<String> names)
    : shaders = {for (final name in names) name: _FakeShader(name)};

  final Map<String, gpu.Shader> shaders;

  @override
  gpu.Shader? operator [](String shaderName) => shaders[shaderName];
}

// Chunk loads a test finishes by hand.
final class _Loads {
  final Map<String, Completer<gpu.ShaderLibrary?>> pending = {};
  final List<String> asked = [];

  Future<gpu.ShaderLibrary?> call(String key) {
    asked.add(key);
    return (pending[key] = Completer()).future;
  }

  Future<void> finish(String key, Iterable<String> names) async {
    pending.remove(key)!.complete(_FakeLibrary(names));
    await pumpEventQueue();
  }

  Future<void> fail(String key) async {
    pending.remove(key)!.completeError(StateError('offline'));
    await pumpEventQueue();
  }
}

ChunkedShaderLibrary _library(_Loads loads) => ChunkedShaderLibrary(
  core: _FakeLibrary(['UnskinnedVertex', 'ResolvePlainFragment']),
  chunkKeys: {
    'StandardCubeFragment': 'cube.shaderbundle',
    'StandardLeanCubeFragment': 'lean_cube.shaderbundle',
    ShaderChunk.fxaa: 'fxaa.shaderbundle',
  },
  chunkOf: (entry) => engineShaderChunkOf('base', entry),
  load: loads.call,
);

void main() {
  tearDown(debugResetBaseShaderLibrary);

  test('a chunk loads once and its shaders appear when it lands', () async {
    final loads = _Loads();
    final library = _library(loads);
    expect(library['UnskinnedVertex'], isNotNull);
    expect(library['FxaaFragment'], isNull);
    expect(library.awaits('FxaaFragment'), isTrue);
    expect(library.pendingLoad, isNull);
    expect(ChunkedShaderLibrary.hasUnloadedChunks, isTrue);

    final before = ChunkedShaderLibrary.generation;
    library
      ..request(ShaderChunk.fxaa)
      ..request(ShaderChunk.fxaa);
    expect(loads.asked, ['fxaa.shaderbundle']);
    final settled = library.pendingLoad;
    expect(settled, isNotNull);
    expect(library.pendingLoad, same(settled));
    expect(library['FxaaFragment'], isNull);

    await loads.finish('fxaa.shaderbundle', ['FxaaFragment']);
    await settled;
    expect(library['FxaaFragment'], isNotNull);
    expect(library.awaits('FxaaFragment'), isFalse);
    expect(library.isLoaded(ShaderChunk.fxaa), isTrue);
    expect(library.pendingLoad, isNull);
    expect(ChunkedShaderLibrary.generation, before + 1);
  });

  test('an entry of a chunk the build left out is not waited on', () {
    final library = _library(_Loads());
    // No such chunk in this build, so the lookup falls to the core.
    expect(library.awaits('TaaFragment'), isFalse);
    expect(library.isLoaded(ShaderChunk.taa), isTrue);
    expect(library['TaaFragment'], isNull);
  });

  test('a failed load stops being waited on and load() retries it', () async {
    final loads = _Loads();
    final library = _library(loads)..request(ShaderChunk.fxaa);
    await loads.fail('fxaa.shaderbundle');
    expect(library.awaits('FxaaFragment'), isFalse);
    expect(library.pendingLoad, isNull);
    // Not asked for again from a draw.
    library.request(ShaderChunk.fxaa);
    expect(loads.asked, hasLength(1));

    final retry = library.load([ShaderChunk.fxaa]);
    expect(loads.asked, hasLength(2));
    await loads.finish('fxaa.shaderbundle', ['FxaaFragment']);
    await retry;
    expect(library['FxaaFragment'], isNotNull);
  });

  group('a lit variant still on its way', () {
    final shadows = ShaderFeature3D.shadows.bit | shadowPathFeatureBits;
    final cube = ShaderFeature3D.radianceCube.bit;
    final blending = ShaderFeature3D.cascadeBlending.bit;
    final lean = baseLightingFeatureBits | (shadows & ~blending) | cube;
    final full = lean | leanLightingFeatureBits | blending;

    late _Loads loads;
    late ChunkedShaderLibrary library;
    late FragmentVariants variants;

    setUp(() {
      loads = _Loads();
      library = _library(loads);
      debugResetBaseShaderLibrary(library);
      variants = FragmentVariants.named(
        standardFragmentVariants('Standard', 0).where((variant) {
          return variant.name == 'StandardCubeFragment' ||
              variant.name == 'StandardLeanCubeFragment';
        }).toList(),
      );
    });

    test('has no shader until it arrives, then draws', () async {
      expect(variants.awaits(lean), isTrue);
      expect(loads.asked, ['lean_cube.shaderbundle']);
      // Asking again starts nothing more.
      expect(variants.awaits(lean), isTrue);
      expect(loads.asked, hasLength(1));

      await loads.finish('lean_cube.shaderbundle', [
        'StandardLeanCubeFragment',
      ]);
      expect(variants.awaits(lean), isFalse);
      final variant = variants.resolve(lean);
      expect(variant.name, 'StandardLeanCubeFragment');
      expect('${variants.shaderOf(variant)}', 'StandardLeanCubeFragment');
    });

    test('draws with a loaded variant that covers it meanwhile', () async {
      library.request('StandardCubeFragment');
      await loads.finish('cube.shaderbundle', ['StandardCubeFragment']);

      // The lean variant is the better fit and is fetched, but the full one
      // draws the same picture, so nothing waits.
      expect(variants.awaits(lean), isFalse);
      expect(loads.asked, contains('lean_cube.shaderbundle'));
      expect(variants.resolve(lean).name, 'StandardCubeFragment');

      await loads.finish('lean_cube.shaderbundle', [
        'StandardLeanCubeFragment',
      ]);
      expect(variants.resolve(lean).name, 'StandardLeanCubeFragment');
    });

    test('does not draw with a loaded variant that lacks a feature', () async {
      library.request('StandardLeanCubeFragment');
      await loads.finish('lean_cube.shaderbundle', [
        'StandardLeanCubeFragment',
      ]);
      // A draw that needs ambient occlusion cannot use the lean variant.
      final need = full;
      expect(variants.awaits(need), isTrue);
      expect(loads.asked, contains('cube.shaderbundle'));
      await loads.finish('cube.shaderbundle', ['StandardCubeFragment']);
      expect(variants.awaits(need), isFalse);
      expect(variants.resolve(need).name, 'StandardCubeFragment');
    });

    test('falls back for good when its load fails', () async {
      library.request('StandardCubeFragment');
      await loads.finish('cube.shaderbundle', ['StandardCubeFragment']);
      expect(variants.awaits(lean), isFalse);
      await loads.fail('lean_cube.shaderbundle');
      expect(variants.awaits(lean), isFalse);
      expect(variants.resolve(lean).name, 'StandardCubeFragment');
    });
  });

  group("one of the app's own variants still on its way", () {
    final shadows = ShaderFeature3D.shadows.bit | shadowPathFeatureBits;
    final cube = ShaderFeature3D.radianceCube.bit;
    final lean = baseLightingFeatureBits | shadows | cube;
    // What the app draws with, which no generic variant carries exactly.
    final own = lean | ShaderFeature3D.ambientOcclusion.bit;

    late _Loads loads;
    late ChunkedShaderLibrary generic;
    late FragmentVariants variants;

    setUp(() {
      loads = _Loads();
      generic = _library(loads);
      debugResetBaseShaderLibrary(generic);
      resetExactShaderVariantsForTesting(
        exactShaderVariantsFrom(
          ShaderVariantIndex(
            genericStamp: 'generic',
            variants: [
              ShaderVariantIndexEntry(
                entry: 'Standard_own',
                family: 'Standard',
                features: [
                  for (final feature in shaderFeatures3D.featuresOf(
                    ShaderKey.lanes(own, 0),
                  ))
                    feature.name,
                ],
              ),
            ],
          ),
          ChunkedShaderLibrary(
            core: _FakeLibrary(const []),
            chunkKeys: {'Standard_own': 'own.shaderbundle'},
            chunkOf: (entry) => entry,
            load: loads.call,
          ),
        ),
      );
      variants = FragmentVariants.named(
        standardFragmentVariants('Standard', 0).where((variant) {
          return variant.name == 'StandardCubeFragment' ||
              variant.name == 'StandardLeanCubeFragment';
        }).toList(),
        family: 'Standard',
      );
    });

    tearDown(resetExactShaderVariantsForTesting);

    test('is fetched alone, and draws once it arrives', () async {
      expect(variants.awaits(own), isTrue);
      expect(loads.asked, ['own.shaderbundle']);
      expect(shaderChunksLoad, isNotNull);

      await loads.finish('own.shaderbundle', ['Standard_own']);
      expect(shaderChunksLoad, isNull);
      expect(variants.awaits(own), isFalse);
      final variant = variants.resolve(own);
      expect(variant.name, 'Standard_own');
      expect('${variants.shaderOf(variant)}', 'Standard_own');
    });

    test('draws with a loaded generic variant meanwhile', () async {
      generic.request('StandardCubeFragment');
      await loads.finish('cube.shaderbundle', ['StandardCubeFragment']);

      expect(variants.awaits(own), isFalse);
      expect(loads.asked, contains('own.shaderbundle'));
      expect(variants.resolve(own).name, 'StandardCubeFragment');

      await loads.finish('own.shaderbundle', ['Standard_own']);
      expect(variants.resolve(own).name, 'Standard_own');
    });

    test('gives way to the generic one when its load fails', () async {
      expect(variants.awaits(own), isTrue);
      await loads.fail('own.shaderbundle');
      expect(variants.awaits(own), isTrue);
      expect(loads.asked, contains('cube.shaderbundle'));
      await loads.finish('cube.shaderbundle', ['StandardCubeFragment']);
      expect(variants.resolve(own).name, 'StandardCubeFragment');
    });
  });
}
