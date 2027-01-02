// Covers EnvironmentPreset against a local server, in sharing one download and
// in recovering from a failed one.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/radiance_layout.dart';
// ignore: implementation_imports
import 'package:scene3d/src/texture/ktx2/ktx2.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gpu_available.dart';

/// A flat grey cube in the format the presets ship in, of one level.
Uint8List _greyCube() {
  const size = kMinRadianceCubeSize;
  final texels = Uint32List(size * size * 6)
    // Half of each channel, as a shared-exponent word.
    ..fillRange(0, size * size * 6, 256 | 256 << 9 | 256 << 18 | 15 << 27);
  return writeKtx2(
    Ktx2Texture(
      vkFormat: 123,
      typeSize: 4,
      pixelWidth: size,
      pixelHeight: size,
      faceCount: 6,
      levels: [Ktx2Level(data: texels.buffer.asUint8List())],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final canLoad = gpuAvailable();
  final shipped = EnvironmentPreset.baseUrl;
  late HttpServer server;
  final requests = <String>[];
  var broken = false;

  setUp(() async {
    // The test binding swaps in a client that answers 400 to everything.
    HttpOverrides.global = null;
    requests.clear();
    broken = false;
    final body = _greyCube();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    EnvironmentPreset.baseUrl =
        'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      requests.add(request.uri.path);
      if (broken) {
        request.response.statusCode = 503;
      } else {
        request.response.add(body);
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    EnvironmentPreset.baseUrl = shipped;
    await server.close(force: true);
  });

  test('every preset has an address of its own', () {
    final urls = {for (final preset in EnvironmentPreset.values) preset.url};
    expect(urls, hasLength(EnvironmentPreset.values.length));
    expect(
      EnvironmentPreset.gallery.url,
      '${EnvironmentPreset.baseUrl}/gallery.ktx2',
    );
  });

  test('a failed download is reported and can be tried again', () async {
    broken = true;
    await expectLater(
      EnvironmentPreset.night.load(),
      throwsA(
        isA<NetworkModelException>().having((e) => e.statusCode, 'status', 503),
      ),
    );
    await expectLater(EnvironmentPreset.night.load(), throwsA(anything));
    expect(requests, ['/night.ktx2', '/night.ktx2']);
  });

  test('loads of one preset share a download and an environment', () async {
    await Scene.initializeStaticResources();
    final both = await Future.wait([
      EnvironmentPreset.gallery.load(),
      EnvironmentPreset.gallery.load(),
    ]);
    expect(both.first, same(both.last));
    expect(await EnvironmentPreset.gallery.load(), same(both.first));
    expect(requests, ['/gallery.ktx2']);
  }, skip: canLoad ? false : 'No Impeller GPU context');
}
