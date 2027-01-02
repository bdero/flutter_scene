import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:scene_core/src/base/assets.dart';
import 'package:web/web.dart' as web;

/// Assets fetched over HTTP, each key a path under [base].
///
/// A URL cannot be listed, so the keys come from [listing], a JSON array the
/// asset build writes beside the assets.
/// {@category Assets and loading}
final class UrlAssetSource extends AssetSource {
  /// Reads assets under [base], which defaults to the page's own directory.
  UrlAssetSource({Uri? base, this.listing = defaultListing})
    : base = base ?? Uri.base.resolve('.');

  /// The listing the asset build writes at the top of its output.
  static const String defaultListing = 'scene_assets.json';

  /// The directory keys resolve against.
  final Uri base;

  /// The key of the JSON array naming every asset, or null for none.
  final String? listing;

  Future<List<String>?>? _keys;

  /// The URL the asset at [key] is fetched from.
  Uri urlOf(String key) =>
      base.resolve(Uri(path: currentAssetKey(key)).toString());

  @override
  Future<ByteData> load(String key) async {
    final web.Response response;
    try {
      response = await web.window.fetch(urlOf(key).toString().toJS).toDart;
    } catch (error) {
      throw AssetNotFoundException(key, '$error');
    }
    if (!response.ok) {
      throw AssetNotFoundException(key, 'HTTP ${response.status}');
    }
    final buffer = await response.arrayBuffer().toDart;
    return ByteData.view(buffer.toDart);
  }

  @override
  Future<List<String>?> listKeys() => _keys ??= _loadKeys();

  Future<List<String>?> _loadKeys() async {
    final key = listing;
    if (key == null) return null;
    try {
      return (jsonDecode(await loadString(key)) as List).cast<String>();
    } on AssetNotFoundException {
      return null;
    }
  }

  @override
  void evict(String key) {
    if (key == listing) _keys = null;
  }
}
