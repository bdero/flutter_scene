// What a custom pass can rely on from its declared inputs and applyShader.
//
//   flutter test --enable-impeller --enable-flutter-gpu test/custom_pass_inputs_gpu_test.dart
@TestOn('vm')
library;

import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'support/gpu_available.dart';

const double _size = 32;

class _Probe extends CustomRenderPass {
  _Probe(this.inputs, this.run);

  @override
  final Set<RenderInput> inputs;

  final void Function(RenderPassContext context) run;

  @override
  String get name => 'probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  Object? error;
  bool ran = false;

  @override
  void execute(RenderPassContext context) {
    ran = true;
    try {
      run(context);
    } catch (e) {
      error = e;
    }
  }
}

void _renderOnce(Scene scene) {
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(position: Vector3(0, 0, -3)),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size, _size),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
}

Scene _stillScene() =>
    Scene()
      ..add(Node(mesh: Mesh(CuboidGeometry(Vector3.all(1)), UnlitMaterial())));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test('a declared velocity input is there when nothing moves', () {
    final scene = _stillScene();
    gpu.Texture? velocity;
    final probe = _Probe(const {RenderInput.velocity}, (context) {
      velocity = context.velocityTexture;
    });
    scene.addRenderPass(probe);
    // Twice, so the second frame has a previous one and nothing has moved.
    _renderOnce(scene);
    _renderOnce(scene);

    expect(probe.ran, isTrue);
    expect(probe.error, isNull);
    expect(velocity, isNotNull);
    expect(velocity!.width, _size.toInt());
  }, skip: noGpu);

  test('a chain pass may use a shader that reads no input_color', () {
    final scene = _stillScene();
    final copy = baseShaderLibrary['CopyFragment']!;
    final probe = _Probe(const {RenderInput.depth}, (context) {
      // Depth is 32-bit float, bound here with the default sampler.
      context.applyShader(
        copy,
        textures: {'source_texture': context.sceneDepthLinear!},
      );
    });
    scene.addRenderPass(probe);
    _renderOnce(scene);

    expect(probe.ran, isTrue);
    expect(probe.error, isNull);
  }, skip: noGpu);

  test('asking for input_color outright still needs the shader to read it', () {
    final scene = _stillScene();
    final copy = baseShaderLibrary['CopyFragment']!;
    final probe = _Probe(const {RenderInput.depth}, (context) {
      context.applyShader(
        copy,
        textures: {'source_texture': context.sceneDepthLinear!},
        bindInputColor: true,
      );
    });
    scene.addRenderPass(probe);
    _renderOnce(scene);

    expect(probe.error, isNotNull);
  }, skip: noGpu);
}
