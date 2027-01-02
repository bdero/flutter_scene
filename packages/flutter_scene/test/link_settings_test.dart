/// The hand-off of an app's hook switches from flutter_scene's link hook to
/// scene_3d's.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks/hooks.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/lighting_features.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/importer/build_cache.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/shader_variants/link_settings.dart';

void main() {
  late Directory work;

  setUp(() => work = Directory.systemTemp.createTempSync('fs_link_settings'));
  tearDown(() => work.deleteSync(recursive: true));

  LinkInput input(
    String package, {
    Map<String, Object>? defines,
    List<EncodedAsset> sent = const [],
  }) {
    final builder = LinkInputBuilder()
      ..setupShared(
        packageRoot: work.uri.resolve('$package/'),
        packageName: package,
        outputDirectoryShared: work.uri.resolve('shared/$package/'),
        outputFile: work.uri.resolve('$package.json'),
        userDefines: defines == null
            ? null
            : PackageUserDefines(
                workspacePubspec: PackageUserDefinesSource(
                  defines: defines,
                  basePath: work.uri.resolve('workspace/'),
                ),
              ),
      )
      ..setupLink(
        assets: const [],
        assetsFromLinking: sent,
        recordedUsesFile: null,
      );
    return builder.build();
  }

  List<EncodedAsset> forwarded(LinkInput sender) {
    final output = LinkOutputBuilder();
    forwardLinkSettings(sender, output);
    return LinkOutput(output.json).assets.encodedAssetsForLink['scene_3d']!;
  }

  test("the receiver reads the sender's switches in place of its own", () {
    final sent = forwarded(
      input(
        'flutter_scene',
        defines: {
          'shader_variants': 'exact',
          'shader_variants_app': 'apps/game/',
          'lighting_features': {'irradiance_field': false},
        },
      ),
    );
    final received = receiveLinkSettings(
      input(
        'scene_3d',
        defines: {'shader_variants': 'generic', 'debug_views': true},
        sent: sent,
      ),
    );

    expect(received.input.packageName, 'scene_3d');
    expect(received.input.userDefines['shader_variants'], 'exact');
    expect(received.input.userDefines['debug_views'], isNull);
    // A path still resolves beside the pubspec that set it.
    expect(
      received.input.userDefines.path('shader_variants_app'),
      work.uri.resolve('workspace/apps/game/'),
    );
    expect(HookOptions.of(received.input).compiledOutLightingFeatures, {
      LightingFeature.irradianceField,
    });
    expect(received.engineTree, work.uri.resolve('flutter_scene/'));
  });

  test("a sender with no switches clears the receiver's own", () {
    final received = receiveLinkSettings(
      input(
        'scene_3d',
        defines: {'shader_variants': 'generic'},
        sent: forwarded(input('flutter_scene')),
      ),
    );
    expect(received.input.userDefines['shader_variants'], isNull);
    expect(received.engineTree, work.uri.resolve('flutter_scene/'));
  });

  test('with nothing sent the input is left alone', () {
    final own = input('scene_3d', defines: {'shader_variants': 'generic'});
    final received = receiveLinkSettings(own);
    expect(received.input, same(own));
    expect(received.engineTree, isNull);
  });
}
