// A snapshot of a view that really renders. Needs a GPU device and the
// engine's shaders, so it skips under a plain `flutter test`.

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/dev/flutter_dev_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';
import 'dev_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Checked here, outside any test's fake clock, so the static load it
  // starts finishes in real time.
  final hasGpu = gpuAvailable();
  String? skip = hasGpu
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (!hasGpu) return;
    try {
      await Scene.initializeStaticResources();
      await Scene.preload();
    } catch (error) {
      skip = 'The engine shaders did not load on this device. $error';
    }
  });

  testWidgets('a snapshot of a rendered view is settled, and annotates what '
      'it shows', (tester) async {
    if (skip != null) {
      markTestSkipped(skip!);
      return;
    }
    final host = FlutterSceneDevHost.instance;
    host.debugFrame = () async {};
    addTearDown(() => host.debugFrame = null);

    final scene = Scene();
    addTearDown(scene.dispose);
    final cube = Node(
      name: 'Cube',
      mesh: Mesh(CuboidGeometry(Vector3(1, 1, 1)), UnlitMaterial()),
    );
    scene.add(cube);
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 5),
      target: Vector3.zero(),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 200,
            height: 100,
            child: SceneView(scene, camera: camera),
          ),
        ),
      ),
    );
    // Frames to render the scene, with real time between them for the GPU.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }

    final result = (await tester.runAsync(
      () => dev.call('snapshot', {'annotate': true, 'timeoutMs': 2000}),
    ))!;
    expect(result['pending'], isNull);
    expect(result['settled'], isTrue);

    final image = (await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(
        base64Decode(result['png']! as String),
      );
      return (await codec.getNextFrame()).image;
    }))!;
    addTearDown(image.dispose);
    expect(image.width, result['width']);
    expect(image.height, result['height']);

    final annotation = (result['annotations']! as List).single as Map;
    expect(annotation['id'], dev.ids.of(cube));
    expect(annotation['name'], 'Cube');
    final box = (annotation['box']! as List).cast<double>();
    // The cube sits at the middle of the view.
    expect((box[0] + box[2]) / 2, closeTo(image.width / 2, 2));
    expect((box[1] + box[3]) / 2, closeTo(image.height / 2, 2));

    // The unlit white cube covers the center, and its box holds it.
    final pixels = (await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawStraightRgba),
    ))!;
    int red(int x, int y) => pixels.getUint8((y * image.width + x) * 4);
    final center = red(image.width ~/ 2, image.height ~/ 2);
    final outside = red(box[0].toInt() ~/ 2, image.height ~/ 2);
    expect(center, greaterThan(outside));

    // The same pixel picks the cube.
    final pick = await dev.call('pick', {'x': 100, 'y': 50});
    expect(pick['hit'], isTrue);
    expect((pick['node']! as Map)['id'], dev.ids.of(cube));
    expect((pick['worldPosition']! as List)[2], closeTo(0.5, 1e-3));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
