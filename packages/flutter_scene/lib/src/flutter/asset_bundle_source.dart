import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:scene_core/src/base/assets.dart';

final Expando<AssetBundleSource> _sources = Expando<AssetBundleSource>(
  'assetBundleSource',
);

/// A Flutter [AssetBundle] as the engine's [AssetSource].
/// {@category Assets and loading}
final class AssetBundleSource extends AssetSource {
  AssetBundleSource._(this.bundle);

  /// The one source for [bundle]. Loaders cache by source identity, so the
  /// same bundle always maps to the same source.
  factory AssetBundleSource.of(AssetBundle bundle) =>
      _sources[bundle] ??= AssetBundleSource._(bundle);

  /// The bundle this reads.
  final AssetBundle bundle;

  @override
  Future<ByteData> load(String key) async {
    try {
      return await bundle.load(currentAssetKey(key));
    } on FlutterError catch (error) {
      throw AssetNotFoundException(key, error.message);
    }
  }

  @override
  Future<String> loadString(String key) async {
    try {
      return await bundle.loadString(currentAssetKey(key));
    } on FlutterError catch (error) {
      throw AssetNotFoundException(key, error.message);
    }
  }

  @override
  Future<List<String>?> listKeys() async =>
      (await AssetManifest.loadFromAssetBundle(bundle)).listAssets();

  @override
  void evict(String key) => bundle.evict(currentAssetKey(key));
}

/// The engine's view of a Flutter asset bundle.
/// {@category Assets and loading}
extension AssetBundleForScene on AssetBundle {
  /// This bundle as an [AssetSource], for a loader's `bundle` argument.
  AssetSource get assetSource => AssetBundleSource.of(this);
}
