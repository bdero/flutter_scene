// A `.fmat` vertex hook on a static node renders motion vectors. The
// generated velocity variant evaluates Vertex() at the current and previous
// frame's parameters, so animating a material parameter moves the object in
// the velocity buffer without moving the node. The node is drawn there only
// on a frame the hook's inputs changed. Needs Flutter GPU and impellerc, and
// skips otherwise.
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
import 'package:scene_3d/src/fmat/fmat_bytes_library.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/runtime_compile.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/render_pass_compat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/frame_transients.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;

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

// Bends toward the camera, so the camera's motion moves the mesh.
const _cameraSource = '''
material {
  name: "VelocityCameraHook",
  shading_model: unlit,
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.x += 0.2 * vertex.camera_position.x;
  }
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0, 0.0, 0.0, 1.0);
    PrepareMaterial(material);
  }
}
''';

// As many custom inputs as the color variant has room for beside the
// engine's own.
const _wideSource = '''
material {
  name: "VelocityWideHook",
  shading_model: unlit,
  parameters: [
    { type: float, name: shift, default: 0.0 },
  ],
  attributes: [
    { type: float, name: a0 },
    { type: float, name: a1 },
    { type: float, name: a2 },
  ],
  instance_attributes: [
    { type: float, name: i0 },
    { type: float, name: i1 },
  ],
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.x +=
        material_params.shift + a0 + a1 + a2 + instance_i0 + instance_i1;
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

// How many draws the velocity pass made in the last frame.
int _velocityDraws(Scene scene) => scene.renderStats.latest!.views.first.passes
    .firstWhere((pass) => pass.name == 'VelocityPass')
    .counters
    .draws;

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

  late Directory cacheDir;
  setUp(() => cacheDir = Directory.systemTemp.createTempSync('velocity_fmat_'));
  tearDown(() => cacheDir.deleteSync(recursive: true));

  Future<FmatMaterial> load(String source) async {
    final compiler = FmatRuntimeCompiler(
      impellerc: impellerc!,
      includeDirectories: [Directory('shaders').absolute.uri],
      cacheDirectory: cacheDir,
    );
    final compiled = await compiler.compile(source, fileName: 'hook.fmat');
    final library = await FmatBytesLibrary.load(
      compiled.shaderBundle,
      compiled.sidecar,
    );
    return library.createMaterial(compiled.entryName);
  }

  (Scene, Node, _VelocityProbe) sceneWith(
    Material material, {
    double width = 0.8,
  }) {
    final scene = Scene();
    final node = Node(
      mesh: Mesh(CuboidGeometry(Vector3(width, 0.8, 0.1)), material),
    );
    scene.add(node);
    final probe = _VelocityProbe();
    scene.addRenderPass(probe);
    return (scene, node, probe);
  }

  PerspectiveCamera cameraAt(double x) =>
      PerspectiveCamera(position: Vector3(x, 0, 3), target: Vector3(x, 0, 0));

  test('a static node with an animated vertex hook writes motion', () async {
    final material = await load(_source);
    final (scene, _, probe) = sceneWith(material);
    final camera = cameraAt(0);

    // The first frame has no previous parameter value, so it reports no
    // motion. It still draws the node, which is new and so counts as moved.
    material.parameters.setFloat('shift', 0.0);
    final first = await _renderVelocity(scene, camera, probe);
    // Moving the hook's parameter moves the static mesh to the right, so the
    // velocity buffer's red channel carries a positive UV delta.
    material.parameters.setFloat('shift', 0.3);
    final moved = await _renderVelocity(scene, camera, probe);
    expect(_velocityDraws(scene), 1);
    // Holding the parameter still reproduces zero motion, without a draw.
    final still = await _renderVelocity(scene, camera, probe);
    expect(_velocityDraws(scene), 0);

    expect(first, lessThan(3));
    expect(moved, greaterThan(10));
    expect(still, lessThan(3));
  }, skip: skip);

  test('a frame the node sat out leaves no stale motion', () async {
    final material = await load(_source);
    final (scene, node, probe) = sceneWith(material);
    final camera = cameraAt(0);

    await _renderVelocity(scene, camera, probe);
    node.visible = false;
    material.parameters.setFloat('shift', 0.3);
    await _renderVelocity(scene, camera, probe);
    // The parameter last changed while the node was hidden, a frame ago.
    node.visible = true;
    final back = await _renderVelocity(scene, camera, probe);
    expect(_velocityDraws(scene), 0);
    expect(back, lessThan(3));
  }, skip: skip);

  test('a hook reading the camera position moves with the camera', () async {
    final material = await load(_cameraSource);
    // Wide enough to stay under the probe as the camera steps aside.
    final (scene, _, probe) = sceneWith(material, width: 3);

    await _renderVelocity(scene, cameraAt(0), probe);
    await _renderVelocity(scene, cameraAt(0), probe);
    expect(_velocityDraws(scene), 0);
    // The camera steps right and the mesh bends right with it, which the
    // camera's own motion does not explain.
    final moved = await _renderVelocity(scene, cameraAt(0.5), probe);
    expect(_velocityDraws(scene), 1);
    expect(moved, greaterThan(3));
    await _renderVelocity(scene, cameraAt(0.5), probe);
    expect(_velocityDraws(scene), 0);
  }, skip: skip);

  test('a camera move alone leaves a parameter hook out of the pass', () async {
    final material = await load(_source);
    final (scene, _, probe) = sceneWith(material);

    await _renderVelocity(scene, cameraAt(0), probe);
    await _renderVelocity(scene, cameraAt(0), probe);
    await _renderVelocity(scene, cameraAt(0.5), probe);
    expect(_velocityDraws(scene), 0);
  }, skip: skip);

  test('a hook with custom vertex and instance inputs writes motion', () async {
    final material = await load(_wideSource);
    final (scene, _, probe) = sceneWith(material);
    final camera = cameraAt(0);

    await _renderVelocity(scene, camera, probe);
    material.parameters.setFloat('shift', 0.3);
    final moved = await _renderVelocity(scene, camera, probe);
    expect(_velocityDraws(scene), 1);
    expect(moved, greaterThan(10));
  }, skip: skip);
}
