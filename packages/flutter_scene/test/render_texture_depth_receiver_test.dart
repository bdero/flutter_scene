// Renders the depth receiver material from doc/materials.md against a
// RenderTexture depth capture: a caster only the capture sees shadows the
// ground where the capture camera's projection says it should. Needs Flutter
// GPU (run with --enable-impeller) and impellerc; skips without them.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_shaders/environment.dart' show findImpellerC;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat_bytes_library.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/runtime_compile.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 64;
const int _casterLayer = 2;

// The fenced block of the docs that declares the receiver material.
String _receiverFromDocs() {
  final docs = File('../../doc/materials.md').readAsStringSync();
  final name = docs.indexOf('name: "DepthReceiver"');
  expect(name, isNonNegative, reason: 'doc/materials.md lost DepthReceiver');
  final start = docs.lastIndexOf('```glsl\n', name) + '```glsl\n'.length;
  return docs.substring(start, docs.indexOf('\n```', name) + 1);
}

Future<Uint8List> _readBack(RenderTexture target) async {
  final image = target.texture!.asImage();
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

void main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  Uri? impellerc;
  try {
    impellerc = await findImpellerC();
  } catch (_) {
    impellerc = null;
  }
  final skip = !gpuAvailable()
      ? 'no GPU context in this environment'
      : impellerc == null
      ? 'impellerc not found in the SDK cache'
      : false;

  setUpAll(() async {
    if (skip == false) await Scene.initializeStaticResources();
  });

  test('the docs receiver shadows where the capture camera says', () async {
    final cacheDir = Directory.systemTemp.createTempSync('depth_receiver_');
    addTearDown(() => cacheDir.deleteSync(recursive: true));
    final compiled = await FmatRuntimeCompiler(
      impellerc: impellerc!,
      includeDirectories: [Directory('shaders').absolute.uri],
      cacheDirectory: cacheDir,
    ).compile(_receiverFromDocs(), fileName: 'depth_receiver.fmat');
    final materials = await FmatBytesLibrary.load(
      compiled.shaderBundle,
      compiled.sidecar,
    );
    final receiver = materials.createMaterial(compiled.entryName);

    final scene = Scene()..antiAliasingMode = AntiAliasingMode.none;
    addTearDown(scene.dispose);
    // The ground covers x and z from 0 to 2, so the frame is not symmetric
    // and a flipped image cannot pass.
    scene.add(
      Node(
        localTransform: Matrix4.translation(Vector3(1, -0.05, 1)),
        mesh: Mesh(CuboidGeometry(Vector3(2, 0.1, 2)), receiver),
      ),
    );
    scene.add(
      Node(
        localTransform: Matrix4.translation(Vector3(1.2, 1, 1.4)),
        mesh: Mesh(CuboidGeometry(Vector3.all(0.2)), UnlitMaterial()),
      )..layers = _casterLayer,
    );

    final light = PerspectiveCamera(
      position: Vector3(3, 5, 2),
      target: Vector3(1, 0, 1),
      fovNear: 0.5,
      fovFar: 12,
    );
    final depthTarget = RenderTexture(
      width: _size,
      height: _size,
      captureDepth: true,
    );
    addTearDown(depthTarget.dispose);
    scene.views.add(RenderView(camera: light, target: depthTarget));

    receiver.parameters
      ..setTextureSource('capture_depth', depthTarget.depthSource)
      ..setMat4(
        'capture_view_projection',
        light.getViewTransform(Size2D(_size + 0.0, _size + 0.0)),
      )
      ..setVec3('capture_position', light.position)
      ..setVec3('capture_forward', light.forward);

    // The viewer does not see the caster, so its shadow is in plain view.
    final viewer = PerspectiveCamera(
      position: Vector3(1, 6, 4),
      target: Vector3(1, 0, 1),
    );
    final image = RenderTexture(width: _size, height: _size);
    addTearDown(image.dispose);
    scene.views.add(
      RenderView(
        camera: viewer,
        target: image,
        layerMask: kRenderLayerDefault,
        order: 1,
      ),
    );

    // Twice, so the viewer samples a published capture whatever the order.
    for (var frame = 0; frame < 2; frame++) {
      final recorder = ui.PictureRecorder();
      scene.render(
        viewer,
        ui.Canvas(recorder),
        viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
        pixelRatio: 1.0,
      );
      recorder.endRecording().dispose();
    }
    final pixels = await _readBack(image);

    final viewProjection = viewer.getViewTransform(
      Size2D(_size + 0.0, _size + 0.0),
    );
    int at(Vector3 world, int channel) {
      final clip = viewProjection.transformed(
        Vector4(world.x, world.y, world.z, 1),
      );
      final x = ((clip.x / clip.w * 0.5 + 0.5) * _size).floor();
      final y = ((0.5 - clip.y / clip.w * 0.5) * _size).floor();
      return pixels[(y * _size + x) * 4 + channel];
    }

    // The readback is laid out as projected: ground here, nothing there.
    expect(at(Vector3(1.6, 0, 1.6), 3), 255);
    expect(at(Vector3(-0.4, 0, 1.6), 3), 0);
    expect(at(Vector3(1.6, 0, -0.4), 3), 0);

    // The ray from the light through the caster meets the ground here.
    final shadow = Vector3(0.7, 0, 1.15);
    expect(at(shadow, 0), lessThan(40));
    // The same spot mirrored across the ground's centre, each way.
    expect(at(Vector3(1.3, 0, 1.15), 0), greaterThan(200));
    expect(at(Vector3(0.7, 0, 0.85), 0), greaterThan(200));
    expect(at(Vector3(1.3, 0, 0.85), 0), greaterThan(200));
  }, skip: skip);
}
