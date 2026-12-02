import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:scene_core/src/base/assets.dart';
import 'package:web/web.dart' as web;

/// The URL the asset at [key] is served from. A plain page serves assets
/// beside itself, under their keys. A host that serves them elsewhere
/// installs its own.
String Function(String key) generatedAssetUrlResolver = _relativeUrl;

String _relativeUrl(String key) => Uri(path: key).toString();

/// Loads the generated asset at [key], revalidating against the server.
///
/// A fetch from [defaultAssetSource] uses the browser's heuristic HTTP cache, which can
/// keep an old bundle fresh for hours after a rebuild because the asset keeps
/// its original modification time. `no-cache` always asks the server, so an
/// unchanged asset costs a 304. A custom [bundle] is read as is.
Future<ByteData> loadGeneratedAsset(String key, {AssetSource? bundle}) async {
  if (bundle != null && !identical(bundle, defaultAssetSource)) {
    return bundle.load(key);
  }
  // Encoded the way the framework encodes a key before the engine encodes it
  // again into a URL.
  final url = generatedAssetUrlResolver(key);
  final response = await web.window
      .fetch(url.toJS, web.RequestInit(cache: 'no-cache'))
      .toDart;
  if (!response.ok) {
    throw AssetNotFoundException(key, 'HTTP ${response.status}');
  }
  final buffer = await response.arrayBuffer().toDart;
  return ByteData.view(buffer.toDart);
}

/// Loads the generated asset at [key] as UTF-8 text, revalidating like
/// [loadGeneratedAsset].
Future<String> loadGeneratedAssetString(
  String key, {
  AssetSource? bundle,
}) async {
  if (bundle != null && !identical(bundle, defaultAssetSource)) {
    return bundle.loadString(key);
  }
  final data = await loadGeneratedAsset(key);
  return utf8.decode(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
}
