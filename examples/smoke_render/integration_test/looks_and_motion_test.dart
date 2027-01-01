// Motion blur, the spatial upscaler, an effect's history, a held transition
// and the depth pre-pass blend mode, each measured on frames the engine
// drew.
//
// Not part of the smoke matrix. Run in headless Chrome:
//
//   flutter run -d web-server \
//     --target integration_test/looks_and_motion_test.dart
//
// then open the served page, or on macOS:
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/looks_and_motion_test.dart \
//     -d macos --enable-impeller --enable-flutter-gpu

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

const _size = 128;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  UnlitMaterial unlit(vm.Vector4 color) => UnlitMaterial()
    ..baseColorFactor = color
    ..vertexColorWeight = 0.0;

  // A scene that shows colors as they are given, with no environment, a
  // linear tone curve, and no frame ever held for pacing.
  Future<Scene> plainScene() async {
    await Scene.preload();
    return Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear
      ..antiAliasingMode = AntiAliasingMode.none
      ..maxGpuFramesInFlight = 0;
  }

  // A dark wall behind everything.
  Node wall([vm.Vector4? color]) => Node(
    mesh: Mesh(
      CuboidGeometry(vm.Vector3(12, 12, 0.01)),
      unlit(color ?? vm.Vector4(0, 0, 0, 1)),
    ),
  )..position = vm.Vector3(0, 0, -2);

  // A white bar standing at [x].
  Node bar(double x) => Node(
    mesh: Mesh(
      CuboidGeometry(vm.Vector3(0.5, 6, 0.01)),
      unlit(vm.Vector4(1, 1, 1, 1)),
    ),
  )..position = vm.Vector3(x, 0, 0);

  PerspectiveCamera cameraAt(double x) => PerspectiveCamera(
    position: vm.Vector3(x, 0, 3),
    target: vm.Vector3(x, 0, 0),
  );

  Future<ByteData> frame(Scene scene, Camera camera, {int size = _size}) async {
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      ui.Canvas(recorder),
      viewport: ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
      pixelRatio: 1.0,
    );
    final image = await recorder.endRecording().toImage(size, size);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
    return bytes;
  }

  int redAt(ByteData frame, int x, int y, {int size = _size}) =>
      frame.getUint8((y * size + x) * 4);

  // How many pixels of the middle row are neither the wall nor the bar, the
  // width of every soft edge the row crosses.
  int softPixels(ByteData frame, {int size = _size}) {
    var count = 0;
    for (var x = 0; x < size; x++) {
      final red = redAt(frame, x, size ~/ 2, size: size);
      if (red > 24 && red < 231) count++;
    }
    return count;
  }

  group('motion blur', () {
    // Draws a still frame, then one after [move], and returns the second
    // frame's soft pixel count.
    Future<int> softAfterMoving({
      required bool blur,
      bool objectMotion = false,
      required void Function(Node bar, PerspectiveCamera camera) move,
    }) async {
      final scene = await plainScene();
      scene.postProcess.motionBlur
        ..enabled = blur
        ..shutter = 1.0
        ..maxBlur = 0.5
        ..sampleCount = 16
        ..objectMotion = objectMotion;
      final theBar = bar(0);
      scene
        ..add(wall())
        ..add(theBar);
      final camera = cameraAt(0);
      await frame(scene, camera);
      await frame(scene, camera);
      move(theBar, camera);
      final moved = await frame(scene, camera);
      final soft = softPixels(moved);
      // ignore: avoid_print
      print(
        'motion blur probe: blur=$blur objectMotion=$objectMotion '
        'soft=$soft',
      );
      return soft;
    }

    void panCamera(Node bar, PerspectiveCamera camera) {
      camera
        ..position = vm.Vector3(0.35, 0, 3)
        ..target = vm.Vector3(0.35, 0, 0);
    }

    void slideBar(Node bar, PerspectiveCamera camera) {
      bar.position = vm.Vector3(0.35, 0, 0);
    }

    testWidgets('a camera pan smears what it passes', (tester) async {
      final sharp = await softAfterMoving(blur: false, move: panCamera);
      final blurred = await softAfterMoving(blur: true, move: panCamera);
      expect(sharp, lessThanOrEqualTo(4));
      expect(blurred, greaterThan(sharp + 8));
    });

    testWidgets('a moving object smears only with object motion', (
      tester,
    ) async {
      final cameraOnly = await softAfterMoving(blur: true, move: slideBar);
      final withObjects = await softAfterMoving(
        blur: true,
        objectMotion: true,
        move: slideBar,
      );
      expect(cameraOnly, lessThanOrEqualTo(4));
      expect(withObjects, greaterThan(cameraOnly + 8));
    });

    testWidgets('a still view stays sharp', (tester) async {
      final still = await softAfterMoving(blur: true, move: (_, _) {});
      expect(still, lessThanOrEqualTo(4));
    });
  });

  group('spatial upscaling', () {
    // How far the middle row's pixels sit from pure wall or pure bar, summed.
    // A hard edge scores nothing and a ramp scores more the wider it is.
    int softness(ByteData frame) {
      var sum = 0;
      for (var x = 0; x < _size; x++) {
        final red = redAt(frame, x, _size ~/ 2);
        sum += red < 128 ? red : 255 - red;
      }
      return sum;
    }

    // A bar drawn at half resolution and brought up to the view's size.
    Future<int> softnessAtHalfScale(UpscaleFilter filter) async {
      final scene = await plainScene();
      scene
        ..renderScale = 0.5
        ..add(wall())
        ..add(bar(0.013));
      scene.renderQuality
        ..upscaling = filter
        ..upscaleSharpness = 1.0;
      final camera = cameraAt(0);
      await frame(scene, camera);
      final shown = await frame(scene, camera);
      // The bar must be there at all, and white.
      expect(redAt(shown, _size ~/ 2, _size ~/ 2), greaterThan(240));
      final soft = softness(shown);
      final edge = [for (var x = 48; x < 56; x++) redAt(shown, x, _size ~/ 2)];
      // ignore: avoid_print
      print('upscale probe: filter=${filter.name} softness=$soft edge=$edge');
      return soft;
    }

    testWidgets('keeps an edge steeper than the display stretch', (
      tester,
    ) async {
      final stretched = await softnessAtHalfScale(UpscaleFilter.display);
      final upscaled = await softnessAtHalfScale(UpscaleFilter.spatial);
      expect(upscaled, lessThan(stretched * 0.8));
    });
  });

  group('post effect history', () {
    testWidgets('an afterimage keeps a trail where a bright thing was', (
      tester,
    ) async {
      Future<int> oldPlaceAfterMove({required bool afterimage}) async {
        final scene = await plainScene();
        if (afterimage) {
          scene.postProcess.customEffects.add(
            AfterimageEffect(persistence: 0.9),
          );
        }
        final theBar = bar(-0.6);
        scene
          ..add(wall())
          ..add(theBar);
        final camera = cameraAt(0);
        final before = await frame(scene, camera);
        // Where the bar stands now, which it leaves.
        final x = (_size / 2 - 0.6 / (3 * 0.41421356) * _size / 2).round();
        expect(redAt(before, x, _size ~/ 2), greaterThan(240));
        theBar.position = vm.Vector3(0.6, 0, 0);
        final after = await frame(scene, camera);
        final red = redAt(after, x, _size ~/ 2);
        // ignore: avoid_print
        print('afterimage probe: afterimage=$afterimage trail=$red');
        return red;
      }

      expect(await oldPlaceAfterMove(afterimage: false), lessThan(16));
      // One frame on, the trail has lost a tenth and one step.
      expect(
        await oldPlaceAfterMove(afterimage: true),
        closeTo(255 * 0.9 - 1, 4),
      );
    });

    testWidgets('a transition starts from the frame it held', (tester) async {
      final scene = await plainScene();
      final material = unlit(vm.Vector4(1, 0, 0, 1));
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(12, 12, 0.01)), material)),
      );
      final transition = SceneTransitionEffect(progress: 1);
      scene.postProcess.customEffects.add(transition);
      final camera = cameraAt(0);
      expect(redAt(await frame(scene, camera), 64, 64), greaterThan(240));

      var changed = false;
      transition
        ..progress = 0
        ..hold(
          then: () {
            changed = true;
            material.baseColorFactor = vm.Vector4(0, 0, 1, 1);
          },
        );
      // The frame that captures still shows red, and the change follows it.
      expect(redAt(await frame(scene, camera), 64, 64), greaterThan(240));
      expect(changed, isTrue);
      // The scene is blue now, and the held red still shows at the start.
      expect(redAt(await frame(scene, camera), 64, 64), greaterThan(240));
      transition.progress = 0.5;
      expect(redAt(await frame(scene, camera), 64, 64), closeTo(128, 6));
      transition.progress = 1;
      expect(redAt(await frame(scene, camera), 64, 64), lessThan(16));
      transition.release();
      expect(transition.isHolding, isFalse);
    });
  });

  group('depth pre-pass blending', () {
    // One mesh of two quads facing the camera, one behind the other, half
    // transparent red over a white wall. Returns the centre pixel's green,
    // which each red layer over it halves.
    Future<int> greenThrough(MaterialBlending blending) async {
      final scene = await plainScene();
      final positions = <double>[];
      for (final z in [-0.5, 0.0]) {
        positions.addAll([-1, -1, z, 1, -1, z, 1, 1, z, -1, 1, z]);
      }
      final material = UnlitMaterial()
        ..baseColorFactor = vm.Vector4(1, 0, 0, 0.5)
        ..vertexColorWeight = 0.0
        ..alphaMode = AlphaMode.blend
        ..blending = blending;
      scene
        ..add(wall(vm.Vector4(1, 1, 1, 1)))
        ..add(
          Node(
            mesh: Mesh(
              MeshGeometry.fromArrays(
                positions: Float32List.fromList(positions),
                indices: const [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7],
              ),
              material,
            ),
          ),
        );
      final shown = await frame(scene, cameraAt(0));
      final green = shown.getUint8((64 * _size + 64) * 4 + 1);
      // ignore: avoid_print
      print('depth pre-pass probe: ${blending.name} green=$green');
      return green;
    }

    // Linear light, so a half and a quarter of white, display encoded.
    const oneLayer = 188;
    const twoLayers = 137;

    testWidgets('a mesh blends through itself in the normal mode', (
      tester,
    ) async {
      expect(
        await greenThrough(MaterialBlending.normal),
        closeTo(twoLayers, 4),
      );
    });

    testWidgets('only the nearest layer blends with a depth pre-pass', (
      tester,
    ) async {
      expect(
        await greenThrough(MaterialBlending.depthPrepass),
        closeTo(oneLayer, 4),
      );
    });
  });
}
