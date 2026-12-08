// Verifies LiveTexture and Texture2D.fromImage direct browser-bitmap upload
// on both WebGL2 and WebGPU, under both BrowserHostImages and FlutterWebImages:
//
//   flutter test --platform chrome test/gpu/live_texture_browser_test.dart
//   flutter test --platform chrome --dart-define=flutter_scene.webgpu=true \
//     test/gpu/live_texture_browser_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_core/src/flutter/web_interop_web.dart'
    show installFlutterWebInterop;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/generated_assets/generated_asset_fetch_web.dart'
    show generatedAssetUrlResolver;
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_core/src/gpu/web/host_images.dart'
    show BrowserHostImages, WebHostImages, webHostImages;
import 'package:web/web.dart' as web;

Future<web.ImageBitmap> _solidBitmap(
  int width,
  int height,
  int r,
  int g,
  int b,
  int a, {
  String premultiplyAlpha = 'none',
}) async {
  final canvas = web.OffscreenCanvas(width, height);
  final ctx = canvas.getContext('2d')! as web.OffscreenCanvasRenderingContext2D;
  final data = ctx.createImageData(width.toJS, height);
  final buf = data.data.toDart;
  for (var i = 0; i < buf.length; i += 4) {
    buf[i] = r;
    buf[i + 1] = g;
    buf[i + 2] = b;
    buf[i + 3] = a;
  }
  ctx.putImageData(data, 0, 0);
  return web.window
      .createImageBitmap(
        canvas,
        web.ImageBitmapOptions(
          premultiplyAlpha: premultiplyAlpha,
          colorSpaceConversion: 'none',
        ),
      )
      .toDart;
}

Future<ui.Image> _solidUiImage(
  int width,
  int height,
  int r,
  int g,
  int b,
  int a,
) {
  final bytes = Uint8List(width * height * 4);
  for (var i = 0; i < bytes.length; i += 4) {
    bytes[i] = r;
    bytes[i + 1] = g;
    bytes[i + 2] = b;
    bytes[i + 3] = a;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    bytes,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

void _registerDirectUploadTests() {
  test(
    'LiveTexture uploads browser ImageBitmap directly with straight alpha and eager release',
    () async {
      // Translucent color: straight alpha (200, 100, 50, 128).
      // Premultiplied would be roughly (100, 50, 25, 128).
      final bitmap1 = await _solidBitmap(4, 4, 200, 100, 50, 128);
      addTearDown(() => bitmap1.close());

      expect(webHostImages.externalSourceOf(bitmap1), equals(bitmap1));

      final live = LiveTexture();
      addTearDown(live.dispose);

      var notifications = 0;
      live.addListener(() => notifications++);

      await live.update(bitmap1);
      final tex1 = live.sampledTexture;
      expect(tex1, isNotNull);
      expect(tex1!.isValid, isTrue);
      expect(live.width, 4);
      expect(live.height, 4);
      expect(live.updateCount, 1);
      expect(notifications, 1);

      final pixels1 = await gpu.readTextureAsync(tex1);
      expect(pixels1.length, 4 * 4 * 4);
      // Straight alpha check (allow +-2 for browser color/rounding tolerance).
      expect(pixels1[0], closeTo(200, 2));
      expect(pixels1[1], closeTo(100, 2));
      expect(pixels1[2], closeTo(50, 2));
      expect(pixels1[3], closeTo(128, 2));

      // Push a second frame with a new size and verify the first texture is
      // released eagerly while caller's bitmap1 remains open.
      final bitmap2 = await _solidBitmap(8, 8, 40, 220, 80, 255);
      addTearDown(() => bitmap2.close());

      await live.update(bitmap2);
      final tex2 = live.sampledTexture;
      expect(tex2, isNotNull);
      expect(identical(tex1, tex2), isFalse);
      expect(tex1.isValid, isFalse);
      expect(tex2!.isValid, isTrue);
      expect(live.width, 8);
      expect(live.height, 8);
      expect(live.updateCount, 2);
      expect(notifications, 2);
      expect(bitmap1.width, 4);

      final pixels2 = await gpu.readTextureAsync(tex2);
      expect(pixels2[0], closeTo(40, 2));
      expect(pixels2[1], closeTo(220, 2));
      expect(pixels2[2], closeTo(80, 2));
      expect(pixels2[3], 255);

      live.dispose();
      expect(tex2.isValid, isFalse);
      expect(live.sampledTexture, isNull);
    },
  );

  test(
    'Texture2D.fromImage uploads browser ImageBitmap directly with mips',
    () async {
      final bitmap = await _solidBitmap(8, 8, 200, 80, 40, 128);
      addTearDown(() => bitmap.close());

      expect(webHostImages.externalSourceOf(bitmap), equals(bitmap));

      final texture = await Texture2D.fromImage(
        bitmap,
        sampling: const TextureSampling(mipmaps: true),
      );
      final gpuTex = texture.gpuTexture;
      addTearDown(() => gpu.gpuHost.releaseTexture(gpuTex));
      expect(gpuTex.width, 8);
      expect(gpuTex.height, 8);
      expect(gpuTex.mipLevelCount, greaterThan(1));

      final pixels = await gpu.readTextureAsync(gpuTex);
      expect(pixels[0], closeTo(200, 2));
      expect(pixels[1], closeTo(80, 2));
      expect(pixels[2], closeTo(40, 2));
      expect(pixels[3], closeTo(128, 2));
    },
  );

  // A bitmap made with 'default' or 'premultiply' alpha still uploads straight,
  // and the caller's bitmap stays open.
  for (final mode in const ['default', 'premultiply']) {
    test(
      'LiveTexture uploads a $mode-alpha ImageBitmap as straight alpha',
      () async {
        final bitmap = await _solidBitmap(
          4,
          4,
          200,
          100,
          50,
          128,
          premultiplyAlpha: mode,
        );
        addTearDown(() => bitmap.close());

        final live = LiveTexture();
        addTearDown(live.dispose);
        await live.update(bitmap);

        final pixels = await gpu.readTextureAsync(live.sampledTexture!);
        expect(pixels[0], closeTo(200, 2));
        expect(pixels[1], closeTo(100, 2));
        expect(pixels[2], closeTo(50, 2));
        expect(pixels[3], 128);
        expect(bitmap.width, 4);
      },
    );

    test(
      'Texture2D.fromImage uploads a $mode-alpha ImageBitmap as straight alpha',
      () async {
        final bitmap = await _solidBitmap(
          8,
          8,
          200,
          80,
          40,
          128,
          premultiplyAlpha: mode,
        );
        addTearDown(() => bitmap.close());

        final texture = await Texture2D.fromImage(bitmap);
        final gpuTex = texture.gpuTexture;
        addTearDown(() => gpu.gpuHost.releaseTexture(gpuTex));

        final pixels = await gpu.readTextureAsync(gpuTex);
        expect(pixels[0], closeTo(200, 2));
        expect(pixels[1], closeTo(80, 2));
        expect(pixels[2], closeTo(40, 2));
        expect(pixels[3], 128);
        expect(bitmap.width, 8);
      },
    );
  }
}

void main() {
  setUpAll(() async {
    await gpu.initializeGpuBackend();
  });

  group('BrowserHostImages (plain web)', () {
    late WebHostImages previousHostImages;

    setUp(() {
      previousHostImages = webHostImages;
      webHostImages = const BrowserHostImages();
    });

    tearDown(() {
      webHostImages = previousHostImages;
    });

    _registerDirectUploadTests();
  });

  group('FlutterWebImages (CanvasKit / Skwasm)', () {
    late WebHostImages previousHostImages;
    late String Function(String) previousUrlResolver;

    setUp(() {
      previousHostImages = webHostImages;
      previousUrlResolver = generatedAssetUrlResolver;
      installFlutterWebInterop();
    });

    tearDown(() {
      webHostImages = previousHostImages;
      generatedAssetUrlResolver = previousUrlResolver;
    });

    _registerDirectUploadTests();

    test(
      'LiveTexture still uploads dart:ui Image via readback under FlutterWebImages',
      () async {
        final uiImage = await _solidUiImage(4, 4, 60, 140, 220, 255);
        addTearDown(uiImage.dispose);

        expect(webHostImages.externalSourceOf(uiImage), isNull);

        final live = LiveTexture();
        addTearDown(live.dispose);

        await live.update(uiImage);
        final tex = live.sampledTexture;
        expect(tex, isNotNull);
        expect(live.width, 4);
        expect(live.height, 4);

        final pixels = await gpu.readTextureAsync(tex!);
        expect(pixels[0], closeTo(60, 2));
        expect(pixels[1], closeTo(140, 2));
        expect(pixels[2], closeTo(220, 2));
        expect(pixels[3], 255);
      },
    );
  });
}
