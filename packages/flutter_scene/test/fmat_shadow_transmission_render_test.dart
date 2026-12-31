// Renders a translucent `.fmat` pane whose `ShadowTransmission()` hook tints
// and brightens the sunlight it lets through, to check that both the floor
// and the fog under it receive what the hook wrote. Needs a GPU context (run
// with --enable-flutter-gpu) plus impellerc; skips otherwise.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/fmat_bytes_library.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/runtime_compile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

// Lets through no red, the green as it is, and half again the blue.
const _pane = '''
material {
  name: "TintingPane",
  shading_model: unlit,
  blending: alpha,
  culling: none,
  parameters: [
    { type: vec3, name: transmission, default: [0.0, 1.0, 1.5] },
  ],
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.5, 0.5, 0.5, 0.25);
  }

  vec3 ShadowTransmission() {
    return material_params.transmission;
  }
}
''';

// Green while the engine's clock runs, red if the hook reads none.
const _clockPane = '''
material {
  name: "ClockPane",
  shading_model: unlit,
  blending: alpha,
  culling: none,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.5, 0.5, 0.5, 0.25);
  }

  vec3 ShadowTransmission() {
    return GetTime() > 0.0 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
  }
}
''';

const int _size = 32;

typedef _Rgb = ({int r, int g, int b});

// The view along -Z at a black wall, with the sun shining down through
// [pane] over the origin onto a white floor. Returns the fog under the pane
// and beside it, or the floor under it and beside it with [godRays] off.
Future<({_Rgb under, _Rgb beside})> _render(
  Material pane, {
  required bool godRays,
}) async {
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..directionalLight = DirectionalLight(
      direction: Vector3(0.02, -1, 0),
      intensity: 1.0,
      castsShadow: true,
      shadowMaxDistance: 20,
    )
    ..add(
      Node(
        localTransform: Matrix4.translationValues(0, 3, 0),
        mesh: Mesh(PlaneGeometry(width: 2, depth: 4), pane),
      ),
    )
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 40, depth: 40),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(1, 1, 1, 1)
            ..roughnessFactor = 1.0
            ..metallicFactor = 0.0,
        ),
      )..shadowCastingMode = ShadowCastingMode.off,
    )
    ..add(
      Node(
        localTransform: Matrix4.translationValues(0, 0, -3),
        mesh: Mesh(
          CuboidGeometry(Vector3(40, 40, 0.1)),
          UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
        ),
      )..shadowCastingMode = ShadowCastingMode.off,
    );
  scene.godRays
    ..enabled = godRays
    ..anisotropy = 0.0
    ..density = 3.14
    ..intensity = 2.0
    ..jitter = 0.0
    ..stepCount = 64
    ..maxDistance = 50;
  // A new pipeline's first frames can be empty.
  late ByteData bytes;
  for (var frame = 0; frame < 6; frame++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      PerspectiveCamera(position: Vector3(0, 1, 5), target: Vector3(0, 1, 0)),
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
      pixelRatio: 1.0,
    );
    final image = await recorder.endRecording().toImage(_size, _size);
    bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  }
  scene.dispose();
  _Rgb at(int column, int row) {
    final i = (row * _size + column) * 4;
    return (
      r: bytes.getUint8(i),
      g: bytes.getUint8(i + 1),
      b: bytes.getUint8(i + 2),
    );
  }

  // Just above the middle the rays end on the wall, and three quarters down
  // they end on the floor, under the pane at the centre and clear of it at
  // the side.
  final row = godRays ? _size * 7 ~/ 16 : _size * 3 ~/ 4;
  return (under: at(_size ~/ 2, row), beside: at(_size * 7 ~/ 8, row));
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
      ? 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.'
      : impellerc == null
      ? 'impellerc not found in the SDK cache'
      : false;

  late Directory cacheDir;
  late Material pane;
  late Material clockPane;

  setUpAll(() async {
    if (skip != false) return;
    await Scene.preload();
    cacheDir = Directory.systemTemp.createTempSync('fmat_transmission_test_');
    final compiler = FmatRuntimeCompiler(
      impellerc: impellerc!,
      includeDirectories: [Directory('shaders').absolute.uri],
      cacheDirectory: cacheDir,
    );
    Future<Material> load(String source, String fileName) async {
      final compiled = await compiler.compile(source, fileName: fileName);
      final library = await FmatBytesLibrary.load(
        compiled.shaderBundle,
        compiled.sidecar,
      );
      return library.createMaterial(compiled.entryName);
    }

    pane = await load(_pane, 'pane.fmat');
    clockPane = await load(_clockPane, 'clock_pane.fmat');
  });

  tearDownAll(() {
    if (skip == false) cacheDir.deleteSync(recursive: true);
  });

  test('the floor takes what the hook lets through', () async {
    final floor = await _render(pane, godRays: false);
    // White sunlight beside the pane.
    expect(floor.beside.r, greaterThan(60));
    expect(floor.beside.g, closeTo(floor.beside.r, 6));
    // No red under it, the green unchanged, and more blue than the open sun.
    expect(floor.under.r, lessThan(floor.beside.r ~/ 4));
    expect(floor.under.g, closeTo(floor.beside.g, 12));
    expect(floor.under.b, greaterThan(floor.beside.b + 10));
  }, skip: skip);

  test('the hook reads the engine clock', () async {
    final floor = await _render(clockPane, godRays: false);
    expect(floor.under.g, greaterThan(floor.under.r + 40));
  }, skip: skip);

  test('the fog takes it too', () async {
    final fog = await _render(pane, godRays: true);
    expect(fog.beside.g, closeTo(fog.beside.r, 6));
    expect(fog.under.r, lessThan(fog.under.g - 15));
    expect(fog.under.b, greaterThan(fog.under.g + 5));
  }, skip: skip);
}
