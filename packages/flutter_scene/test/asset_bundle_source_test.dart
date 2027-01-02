import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_scene/src/flutter/asset_bundle_source.dart';
import 'package:flutter_test/flutter_test.dart';

class _KeyBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(utf8.encode(key));
}

void main() {
  test(
    'an engine asset loads by the package name it had through 0.25.3',
    () async {
      final source = AssetBundleSource.of(_KeyBundle());
      expect(
        await source.loadString('packages/scene3d/assets/a.png'),
        'packages/scene_3d/assets/a.png',
      );
      expect(
        await source.loadString('packages/app/a.png'),
        'packages/app/a.png',
      );
    },
  );
}
