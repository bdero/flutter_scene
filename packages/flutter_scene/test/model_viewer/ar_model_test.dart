// Covers handing a model to a phone's augmented reality viewer, the addresses
// and the widget's side of it.

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

final _model = ArModel(
  glb: Uri.parse('https://example.com/a chair.glb?v=1&w=2'),
  usdz: Uri.parse('https://example.com/chair.usdz'),
  title: 'Chair & stool',
);

void main() {
  test('Scene Viewer gets the glb as an https address', () {
    final address = _model.addressFor(ArViewer.sceneViewer)!;
    expect(address.scheme, 'https');
    expect(address.host, 'arvr.google.com');
    expect(address.queryParameters, {
      'file': 'https://example.com/a%20chair.glb?v=1&w=2',
      'mode': 'ar_preferred',
      'title': 'Chair & stool',
    });
  });

  test('a page gets an intent, with where to go without the viewer', () {
    final address = _model.addressFor(
      ArViewer.sceneViewer,
      inBrowser: true,
      fallback: Uri.parse('https://example.com/shop?id=3'),
    )!;
    final text = '$address';
    expect(text, startsWith('intent://arvr.google.com/scene-viewer/1.1?file='));
    expect(
      text,
      endsWith(
        '#Intent;scheme=https;package=com.google.android.googlequicksearchbox;'
        'action=android.intent.action.VIEW;'
        'S.browser_fallback_url=https%3A%2F%2Fexample.com%2Fshop%3Fid%3D3;'
        'end;',
      ),
    );
  });

  test('Quick Look gets the usdz, and a fixed size as a fragment', () {
    expect(
      '${_model.addressFor(ArViewer.quickLook)}',
      'https://example.com/chair.usdz',
    );
    final fixed = ArModel(
      usdz: Uri.parse('chair.usdz#callToAction=Buy'),
      resizable: false,
    );
    expect(
      '${fixed.addressFor(ArViewer.quickLook)}',
      'chair.usdz#callToAction=Buy&allowsContentScaling=0',
    );
  });

  test('a viewer with no file it can reach is not offered', () {
    final local = ArModel(glb: Uri.parse('http://localhost/chair.glb'));
    expect(local.supports(ArViewer.sceneViewer), isFalse);
    expect(local.supports(ArViewer.quickLook), isFalse);
    expect(local.addressFor(ArViewer.sceneViewer), isNull);
  });

  group('the widget', () {
    useHeadlessViewer();

    Future<ModelViewerController> pump(
      WidgetTester tester, {
      ArLauncher? launcher,
    }) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          ar: _model,
          onOpenAr: launcher,
        ),
      );
      return controller;
    }

    testWidgets('opens the address for the platform', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final opened = <Uri>[];
      final controller = await pump(
        tester,
        launcher: (address) async {
          opened.add(address);
          return true;
        },
      );
      expect(controller.canOpenAr, isTrue);
      expect(await controller.openAr(), isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await controller.openAr(), isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(controller.canOpenAr, isFalse);
      expect(await controller.openAr(), isFalse);
      debugDefaultTargetPlatformOverride = null;
      expect(opened.map((uri) => uri.host), ['example.com', 'arvr.google.com']);
    }, skip: kIsWeb);

    testWidgets('is not offered without a launcher', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final controller = await pump(tester);
      expect(controller.canOpenAr, isFalse);
      debugDefaultTargetPlatformOverride = null;
    }, skip: kIsWeb);
  });
}
