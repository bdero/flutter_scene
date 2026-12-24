// A `.fmat` vertex hook on a static node renders motion vectors: the
// generated velocity variant evaluates Vertex() at the current and previous
// frame's parameters, so animating a material parameter moves the object in
// the velocity buffer without moving the node. Needs Flutter GPU and
// impellerc; skips otherwise.
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene3d/src/fmat/fmat_bytes_library.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/runtime_compile.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/render_pass_compat.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/frame_transients.dart';
// ignore: implementation_imports
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;

import 'support/gpu_available.dart';

const int _size = 32;

const _source = '''
material {
  name: "VelocityHook",
  shading_model: unlit,
  parameters: [
    { type: float, name: shift, default: 0.0 },
  ],
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.x += material_params.shift;
  }
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0, 0.0, 0.0, 1.0);
    PrepareMaterial(material);
  }
}
''';

// Copies the velocity buffer into an 8-bit target so the test can read the
// motion delta at the image center. The copy clamps negative values to zero;
// the test only animates the material in the positive x direction.
class _VelocityProbe extends CustomRenderPass {
  @override
  final Set<RenderInput> inputs = const {RenderInput.velocity};

  @override
  String get name => 'velocity_probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  gpu.Texture? copy;

  static final gpu.Shader _vertex = baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _fragment = baseShaderLibrary['CopyFragment']!;

  @override
  void execute(RenderPassContext context) {
    final velocity = context.velocityTexture!;
    final target = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      velocity.width,
      velocity.height,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final quad = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertex, _fragment));
    renderPass.setDepthWriteEnable(false);
    renderPass.setDepthCompareOperation(gpu.CompareFunction.always);
    renderPass.setColorBlendEnable(false);
    renderPass.setCullMode(gpu.CullMode.none);
    bindVertexBufferCompat(
      renderPass,
      gpu.BufferView(quad, offsetInBytes: 0, lengthInBytes: 6 * 2 * 4),
      6,
    );
    renderPass.bindTexture(
      _fragment.getUniformSlot('source_texture'),
      velocity,
      sampler: gpu.SamplerOptions(
        minFilter: gpu.MinMagFilter.nearest,
        magFilter: gpu.MinMagFilter.nearest,
      ),
    );
    drawCompat(renderPass, 6);
    rendererSubmissions.submit(commandBuffer);
    copy = target;
  }
}

Future<int> _renderVelocity(
  Scene scene,
  PerspectiveCamera camera,
  _VelocityProbe probe,
) async {
  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  final bytes = (await probe.copy!.asImage().toByteData(
    format: ui.ImageByteFormat.rawRgba,
  ))!;
  final center = ((_size ~/ 2) * _size + _size ~/ 2) * 4;
  return bytes.getUint8(center);
}

void main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  Uri? impellerc;
  try {
    impellerc = await findImpellerC();
  } catch (_) {
    impellerc = null;
  }
  final gpuReady = gpuAvailable();
  final skip = !gpuReady
      ? 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.'
      : impellerc == null
      ? 'impellerc not found in the SDK cache'
      : false;

  setUpAll(() async {
    if (skip == false) await Scene.initializeStaticResources();
  });

  test('a static node with an animated vertex hook writes motion', () async {
    final cacheDir = Directory.systemTemp.createTempSync('velocity_fmat_');
    addTearDown(() => cacheDir.deleteSync(recursive: true));
    final compiler = FmatRuntimeCompiler(
      impellerc: impellerc!,
      includeDirectories: [Directory('shaders').absolute.uri],
      cacheDirectory: cacheDir,
    );
    final compiled = await compiler.compile(_source, fileName: 'hook.fmat');
    final library = await FmatBytesLibrary.load(
      compiled.shaderBundle,
      compiled.sidecar,
    );
    final material = library.createMaterial(compiled.entryName);

    final scene = Scene();
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(Vector3(0.8, 0.8, 0.1)), material)),
    );
    final probe = _VelocityProbe();
    scene.addRenderPass(probe);
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 3),
      target: Vector3.zero(),
    );

    // The first frame has no previous parameter value, so it reports no
    // motion.
    material.parameters.setFloat('shift', 0.0);
    final first = await _renderVelocity(scene, camera, probe);
    // Moving the hook's parameter moves the static mesh to the right: the
    // velocity buffer's red channel carries a positive UV delta.
    material.parameters.setFloat('shift', 0.3);
    final moved = await _renderVelocity(scene, camera, probe);
    // Holding the parameter still reproduces zero motion.
    final still = await _renderVelocity(scene, camera, probe);

    expect(first, lessThan(3));
    expect(moved, greaterThan(10));
    expect(still, lessThan(3));
  }, skip: skip);
}
