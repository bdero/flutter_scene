/// Where the engine reads named assets from, with no dependency on Flutter.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'host.dart';

/// A set of assets addressed by key.
///
/// A Flutter host reads its asset bundle, a browser host fetches URLs, and a
/// headless host reads files or memory. Engine loaders take one where they
/// used to take a Flutter `AssetBundle`.
/// {@category Assets and loading}
abstract class AssetSource {
  const AssetSource();

  /// The bytes of the asset at [key]. Throws [AssetNotFoundException] when
  /// there is none.
  Future<ByteData> load(String key);

  /// The asset at [key] decoded as UTF-8.
  Future<String> loadString(String key) async {
    final data = await load(key);
    return utf8.decode(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }

  /// Every key this source holds, or null where it cannot list them (a
  /// source that fetches URLs, for instance).
  Future<List<String>?> listKeys() async => null;

  /// Forgets anything cached for [key], so the next load reads it again.
  void evict(String key) {}
}

/// Thrown by [AssetSource.load] when a key has no asset.
/// {@category Assets and loading}
class AssetNotFoundException implements Exception {
  const AssetNotFoundException(this.key, [this.detail]);

  /// The key that was asked for.
  final String key;

  /// What the source reported, if anything.
  final String? detail;

  @override
  String toString() =>
      'Unable to load asset "$key"${detail == null ? '.' : ': $detail'}';
}

/// The host's own assets, which loaders read when given no source.
AssetSource get defaultAssetSource => sceneHost.assets;

const String _oldEngineAssets = 'packages/scene3d/';
const String _engineAssets = 'packages/scene_3d/';

/// [key] with the engine package's old name replaced by its current one.
///
/// `scene_3d` was named `scene3d` through 0.25.3, and an app may still load
/// one of the engine's own assets by that path.
String currentAssetKey(String key) => key.startsWith(_oldEngineAssets)
    ? '$_engineAssets${key.substring(_oldEngineAssets.length)}'
    : key;
