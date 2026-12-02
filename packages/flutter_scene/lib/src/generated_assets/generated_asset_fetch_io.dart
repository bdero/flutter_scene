import 'dart:typed_data';
import 'package:flutter_scene/src/base/assets.dart';

/// Loads the generated asset at [key] from [bundle] (default [defaultAssetSource]).
Future<ByteData> loadGeneratedAsset(String key, {AssetSource? bundle}) =>
    (bundle ?? defaultAssetSource).load(key);

/// Loads the generated asset at [key] from [bundle] as UTF-8 text.
Future<String> loadGeneratedAssetString(String key, {AssetSource? bundle}) =>
    (bundle ?? defaultAssetSource).loadString(key);
