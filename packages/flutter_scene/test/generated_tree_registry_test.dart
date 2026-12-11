// The runtime side of the generated tree: the scene, texture, and material
// registries resolve a source path to a tree asset key, and a data asset for the
// same source still wins.

@TestOn('vm')
library;

import 'package:flutter_scene_core/src/flutter/asset_bundle_source.dart';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:scene_world_3d/src/fmat/material_registry.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_world_3d/src/generated_assets/generated_file_names.dart';
import 'package:scene_world_3d/src/importer/scene_registry.dart';
import 'package:scene_world_3d/src/texture/texture_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/base/assets.dart';

const String _manifestKey =
    '$generatedAssetsDirectory/$generatedManifestFileName';

String _treeKey(GeneratedAssetFamily family, String id, String extension) =>
    '$generatedAssetsDirectory/${generatedFileName(family, id, extension)}';

/// Serves an `AssetManifest.bin` over [strings]' keys, plus their contents.
final class _TreeBundle extends CachingAssetBundle {
  _TreeBundle(this.strings, {this.extraKeys = const []});

  final Map<String, String> strings;
  final List<String> extraKeys;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      final manifest = <String, Object>{
        for (final asset in [...strings.keys, ...extraKeys]) asset: <Object>[],
      };
      return const StandardMessageCodec().encodeMessage(manifest)!;
    }
    if (strings[key] case final contents?) {
      return ByteData.sublistView(utf8.encode(contents));
    }
    throw StateError('Unknown asset: $key');
  }
}

/// Cannot list its keys until [ready], like a bundle before the binding.
final class _LateListingSource extends AssetSource {
  _LateListingSource(this.manifest);

  final String manifest;
  bool ready = false;

  @override
  Future<List<String>?> listKeys() async {
    if (!ready) throw StateError('Binding has not yet been initialized.');
    return const [_manifestKey];
  }

  @override
  Future<ByteData> load(String key) async {
    if (key == _manifestKey) return ByteData.sublistView(utf8.encode(manifest));
    throw AssetNotFoundException(key);
  }
}

String _manifest(List<GeneratedAssetEntry> entries) =>
    GeneratedAssetManifest(package: 'example_app', entries: entries).encode();

GeneratedAssetEntry _entry(
  GeneratedAssetFamily family,
  String id,
  String extension, {
  String owner = 'example_app',
}) => GeneratedAssetEntry(
  family: family,
  id: id,
  owner: owner,
  file: generatedFileName(family, id, extension),
  stamp: 'stamp',
);

void main() {
  test('SceneRegistry resolves a source path through the tree', () async {
    final bundle = _TreeBundle({
      _manifestKey: _manifest([
        _entry(GeneratedAssetFamily.scene, 'assets/level', '.fsceneb'),
      ]),
    });
    addTearDown(() => clearGeneratedAssetIndexCache(bundle.assetSource));
    final registry = await SceneRegistry.load(bundle: bundle.assetSource);
    expect(
      registry.resolveKey('assets/level.glb'),
      _treeKey(GeneratedAssetFamily.scene, 'assets/level', '.fsceneb'),
    );
    expect(
      registry.resolveKey('assets/level', package: 'example_app'),
      _treeKey(GeneratedAssetFamily.scene, 'assets/level', '.fsceneb'),
    );
  });

  test('a data asset wins over a tree entry for the same scene', () async {
    const dataAssetKey =
        'packages/example_app/flutter_scene/scene/assets/level.fsceneb';
    final bundle = _TreeBundle(
      {
        _manifestKey: _manifest([
          _entry(GeneratedAssetFamily.scene, 'assets/level', '.fsceneb'),
        ]),
      },
      extraKeys: const [dataAssetKey],
    );
    addTearDown(() => clearGeneratedAssetIndexCache(bundle.assetSource));
    final registry = await SceneRegistry.load(bundle: bundle.assetSource);
    expect(registry.resolveKey('assets/level.glb'), dataAssetKey);
  });

  test('a missing scene names the setup step', () async {
    final bundle = _TreeBundle({_manifestKey: _manifest([])});
    addTearDown(() => clearGeneratedAssetIndexCache(bundle.assetSource));
    final registry = await SceneRegistry.load(bundle: bundle.assetSource);
    expect(
      () => registry.resolveKey('assets/level.glb'),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          allOf(
            contains('flutter_scene:init'),
            contains(generatedAssetsDirectory),
          ),
        ),
      ),
    );
  });

  test('TextureRegistry resolves a source path through the tree', () async {
    final bundle = _TreeBundle({
      _manifestKey: _manifest([
        _entry(GeneratedAssetFamily.texture, 'assets/grid', '.fstex'),
      ]),
    });
    addTearDown(() => clearGeneratedAssetIndexCache(bundle.assetSource));
    final registry = await TextureRegistry.load(bundle: bundle.assetSource);
    expect(
      registry.resolveKey('assets/grid.png'),
      _treeKey(GeneratedAssetFamily.texture, 'assets/grid', '.fstex'),
    );
  });

  test('FmatMaterialRegistry reads a bundle index from the tree', () async {
    final indexFile = generatedFileName(
      GeneratedAssetFamily.material,
      'materials',
      '.index.json',
    );
    final bundleFile = generatedFileName(
      GeneratedAssetFamily.material,
      'materials',
      '.shaderbundle',
    );
    final sidecarFile = generatedFileName(
      GeneratedAssetFamily.material,
      'materials',
      '.fmat.json',
    );
    final bundle = _TreeBundle({
      _manifestKey: _manifest([
        _entry(GeneratedAssetFamily.material, 'materials', '.index.json'),
        _entry(
          GeneratedAssetFamily.material,
          'materials#shaderbundle',
          '.shaderbundle',
        ),
        _entry(
          GeneratedAssetFamily.material,
          'materials#sidecar',
          '.fmat.json',
        ),
      ]),
      '$generatedAssetsDirectory/$indexFile': jsonEncode({
        'schema': 2,
        'package': 'example_app',
        'bundleName': 'materials',
        'shaderBundleFileName': bundleFile,
        'sidecarFileName': sidecarFile,
        'materials': {
          'Toon': {'entryName': 'Toon', 'source': 'assets/toon.fmat'},
        },
      }),
    });
    addTearDown(() => clearGeneratedAssetIndexCache(bundle.assetSource));
    final registry = await FmatMaterialRegistry.load(
      bundle: bundle.assetSource,
    );
    final resolution = registry.resolve('assets/toon.fmat');
    expect(resolution.entry.entryName, 'Toon');
    expect(
      resolution.index.shaderBundleAssetKey,
      '$generatedAssetsDirectory/$bundleFile',
    );
    expect(
      resolution.index.sidecarAssetKey,
      '$generatedAssetsDirectory/$sidecarFile',
    );
  });

  test('an empty index resolves nothing and reads no manifest', () async {
    final bundle = _TreeBundle(const {});
    addTearDown(() => clearGeneratedAssetIndexCache(bundle.assetSource));
    final index = await loadGeneratedAssetIndex(bundle.assetSource);
    expect(index.isEmpty, isTrue);
    expect(index.resolveKey(GeneratedAssetFamily.scene, 'anything'), isNull);
  });

  test('a source that cannot list its keys yet is asked again', () async {
    final source = _LateListingSource(
      _manifest([
        _entry(GeneratedAssetFamily.scene, 'assets/level', '.fsceneb'),
      ]),
    );
    addTearDown(() => clearGeneratedAssetIndexCache(source));
    expect((await loadGeneratedAssetIndex(source)).isEmpty, isTrue);
    source.ready = true;
    final index = await loadGeneratedAssetIndex(source);
    expect(
      index.resolveKey(GeneratedAssetFamily.scene, 'assets/level'),
      _treeKey(GeneratedAssetFamily.scene, 'assets/level', '.fsceneb'),
    );
  });
}
