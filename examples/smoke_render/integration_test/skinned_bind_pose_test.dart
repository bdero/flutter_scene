// Unskinned bind-pose rendering of SkinnedGeometry, coexistence with a
// skinned clone sharing the same geometry, and detaching Node.skin at runtime.
//
// Not part of the smoke matrix. Run on macOS:
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/skinned_bind_pose_test.dart \
//     -d macos --enable-impeller --enable-flutter-gpu

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

const _size = 64;

SkinnedGeometry _skinnedTriangle() {
  const positions = [
    [-0.6, -0.6, 0.0],
    [0.6, -0.6, 0.0],
    [0.0, 0.8, 0.0],
  ];
  final floats = Float32List(positions.length * 26);
  for (var v = 0; v < positions.length; v++) {
    final base = v * 26;
    floats[base] = positions[v][0];
    floats[base + 1] = positions[v][1];
    floats[base + 2] = positions[v][2];
    floats[base + 5] = 1.0; // normal.z
    floats[base + 10] = 1.0; // color.r
    floats[base + 11] = 1.0; // color.g
    floats[base + 12] = 1.0; // color.b
    floats[base + 13] = 1.0; // color.a
    floats[base + 14] = 1.0; // tangent.x
    floats[base + 17] = 1.0; // tangent.w
    floats[base + 22] = 1.0; // weights.x (joint 0)
  }
  return SkinnedGeometry()
    ..uploadVertexData(floats, 3, Uint16List.fromList([0, 1, 2]));
}

Future<Uint8List> _renderPixels(Scene scene, Camera camera) async {
  final recorder = ui.PictureRecorder();
  scene.renderViews(
    [RenderView(camera: camera)],
    ui.Canvas(recorder),
    region: ui.Rect.fromLTWH(0, 0, _size.toDouble(), _size.toDouble()),
    pixelRatio: 1.0,
  );
  final image = await recorder.endRecording().toImage(_size, _size);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

(int r, int g, int b, int a) _pixelAt(Uint8List rgba, int x, int y) {
  final i = (y * _size + x) * 4;
  return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'SkinnedGeometry draws bind pose when unskinned, coexists with a skinned '
    'clone, and detaches when Node.skin is cleared',
    (tester) async {
      await Scene.initializeStaticResources();
      final scene = Scene()
        ..antiAliasingMode = AntiAliasingMode.none
        ..maxGpuFramesInFlight = 0;
      final camera = PerspectiveCamera(
        position: vm.Vector3(0, 0, 4),
        target: vm.Vector3.zero(),
        fovNear: 0.1,
        fovFar: 20,
      );

      // Match an imported glTF skinned mesh whose node sits at +50 X while its
      // skeleton sits at +1.2 X: localBounds is baked in that node's space
      // ([-49.4..-48.2]), which would cull any unskinned or detached draw if
      // cullBounds did not switch to bind-pose vertex bounds.
      final sharedGeometry = _skinnedTriangle()
        ..setLocalBounds(
          vm.Aabb3.minMax(
            vm.Vector3(-49.4, -0.6, -0.1),
            vm.Vector3(-48.2, 0.8, 0.1),
          ),
          vm.Sphere.centerRadius(vm.Vector3(-48.8, 0.1, 0.0), 2.0),
        );

      // Unskinned node placed on the left (-X) by its own localTransform.
      final unskinnedNode = Node(
        localTransform: vm.Matrix4.translationValues(-1.2, 0.0, 0.0),
        mesh: Mesh(
          sharedGeometry,
          UnlitMaterial()..baseColorFactor = vm.Vector4(1, 0, 0, 1),
        ),
      );

      // Skinned node sharing the same SkinnedGeometry: its mesh node transform
      // (+50 on X) is ignored while skinned, and its joint places it on the
      // right (+X).
      final joint = Node(
        name: 'joint',
        localTransform: vm.Matrix4.translationValues(1.2, 0.0, 0.0),
      );
      final skinnedNode =
          Node(
              localTransform: vm.Matrix4.translationValues(50.0, 0.0, 0.0),
              mesh: Mesh(
                sharedGeometry,
                UnlitMaterial()..baseColorFactor = vm.Vector4(0, 1, 0, 1),
              ),
            )
            ..skin = (Skin()
              ..joints.add(joint)
              ..inverseBindMatrices.add(vm.Matrix4.identity()));

      scene.add(unskinnedNode);
      scene.add(joint);
      scene.add(skinnedNode);

      final both = await _renderPixels(scene, camera);
      final left = _pixelAt(both, 12, 32);
      final right = _pixelAt(both, 51, 32);
      expect(left.$1, greaterThan(180), reason: 'unskinned red on left: $left');
      expect(left.$2, lessThan(40), reason: 'unskinned not green: $left');
      expect(
        right.$2,
        greaterThan(180),
        reason: 'skinned green on right: $right',
      );
      expect(right.$1, lessThan(40), reason: 'skinned not red: $right');

      // Detaching skin moves skinnedNode from its joint (+1.2) to its own
      // node transform; place that at the center and render under TAA so the
      // 104-byte unskinned velocity path also runs.
      unskinnedNode.visible = false;
      skinnedNode
        ..skin = null
        ..localTransform = vm.Matrix4.identity();
      scene.antiAliasingMode = AntiAliasingMode.taa;

      final detached = await _renderPixels(scene, camera);
      final center = _pixelAt(detached, 32, 32);
      final formerRight = _pixelAt(detached, 56, 32);
      expect(
        center.$2,
        greaterThan(180),
        reason: 'detached node renders at its own transform: $center',
      );
      expect(
        formerRight.$2,
        lessThan(40),
        reason: 'former joint position is empty after detach: $formerRight',
      );
      scene.dispose();
    },
  );
}
