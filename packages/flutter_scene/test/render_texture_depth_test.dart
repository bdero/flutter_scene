// Covers RenderTexture depth capture: the depth attachment is retained and
// published beside the color image, can be sampled as a regular 2D texture,
// follows the view's depth convention, and survives a view with MSAA (which
// falls back to single-sampled rendering so the depth attachment is readable).
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

class _DepthSampleProbe extends CustomRenderPass {
  _DepthSampleProbe(this.source);

  final TextureSource source;
  gpu.Texture? copy;

  static final gpu.Shader _fragment = baseShaderLibrary['CopyFragment']!;

  @override
  String get name => 'render_texture_depth_probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  void execute(RenderPassContext context) {
    final texture = source.sampledTexture!;
    final target = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      texture.width,
      texture.height,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    context.applyShader(
      _fragment,
      target: target,
      textures: {'source_texture': texture},
      samplers: {'source_texture': source.sampledSampler},
    );
    copy = target;
  }
}

Future<Uint8List> _readBack(gpu.Texture texture) async {
  final image = texture.asImage();
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

Future<RenderTexture> _renderTarget({
  bool reversedDepth = true,
  bool requestMsaa = false,
  bool linearColor = false,
  bool generateMipmaps = false,
}) async {
  final scene = Scene()
    ..reversedDepth = reversedDepth
    ..antiAliasingMode = AntiAliasingMode.none;
  addTearDown(scene.dispose);
  // Put the cube's front face 0.4 world units from the eye, and the far
  // plane at 1.0, so the r32Float depth values fit an 8-bit probe readback.
  scene.add(
    Node(
      mesh: Mesh(
        CuboidGeometry(Vector3.all(0.2)),
        UnlitMaterial()..baseColorFactor = Vector4(1, 0, 0, 1),
      ),
    ),
  );
  final target = RenderTexture(
    width: _size,
    height: _size,
    captureDepth: true,
    linearColor: linearColor,
    generateMipmaps: generateMipmaps,
  );
  addTearDown(target.dispose);
  final camera = PerspectiveCamera(
    position: Vector3(0, 0, 0.5),
    target: Vector3.zero(),
    fovNear: 0.01,
    fovFar: 1.0,
  );
  scene.views.add(
    RenderView(
      camera: camera,
      target: target,
      antiAliasingMode: requestMsaa
          ? AntiAliasingMode.msaa
          : AntiAliasingMode.none,
    ),
  );

  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  expect(target.texture, isNotNull);
  expect(target.depthTexture, isNotNull);
  return target;
}

Future<Uint8List> _sampleDepth(TextureSource source) async {
  final scene = Scene();
  addTearDown(scene.dispose);
  final probe = _DepthSampleProbe(source);
  scene.addRenderPass(probe);
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(position: Vector3(0, 0, 5), target: Vector3.zero()),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  expect(probe.copy, isNotNull);
  final bytes = await _readBack(probe.copy!);
  gpu.gpuHost.releaseTexture(probe.copy!);
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test('captureDepth defaults off and depthSource stays empty', () {
    final target = RenderTexture(width: 8, height: 8);
    expect(target.captureDepth, isFalse);
    expect(target.depthTexture, isNull);
    expect(target.depthSource.sampledTexture, isNull);
  });

  test('captureDepth exposes a depth texture source property', () {
    final target = RenderTexture(width: 8, height: 8, captureDepth: true);
    expect(target.captureDepth, isTrue);
    expect(target.depthTexture, isNull);
    expect(target.depthSource.sampledTexture, isNull);
    expect(
      target.depthSource.sampledSampler.minFilter,
      gpu.MinMagFilter.nearest,
    );
    expect(
      target.depthSource.sampledSampler.widthAddressMode,
      gpu.SamplerAddressMode.clampToEdge,
    );
  });

  test('a depth-capturing target publishes its scene depth', () async {
    final target = await _renderTarget();
    final depth = target.depthTexture!;
    expect(depth.width, _size);
    expect(depth.height, _size);
    expect(depth.format, gpu.PixelFormat.r32Float);
    expect(target.depthSource.sampledTexture, same(depth));
    final material = UnlitMaterial()..baseColorTexture = target.depthSource;
    expect(material.baseColorTexture, same(target.depthSource));
    expect(material.baseColorTexture!.sampledTexture, same(depth));
  }, skip: noGpu);

  test('captured depth is sampleable as a regular sampler2D', () async {
    final target = await _renderTarget();
    final bytes = await _sampleDepth(target.depthSource);
    int red(int x, int y) => bytes[(y * _size + x) * 4];
    // Background is the far plane (1.0); the cube's visible face sits about
    // 0.4 world units in front of the camera.
    expect(red(0, 0), greaterThan(247));
    expect(red(_size ~/ 2, _size ~/ 2), inInclusiveRange(75, 130));
  }, skip: noGpu);

  test(
    'captured linear depth is independent of reversed raster depth',
    () async {
      final standard = await _renderTarget(reversedDepth: false);
      final bytes = await _sampleDepth(standard.depthSource);
      int red(int x, int y) => bytes[(y * _size + x) * 4];
      expect(red(0, 0), greaterThan(247));
      expect(red(_size ~/ 2, _size ~/ 2), inInclusiveRange(75, 130));
    },
    skip: noGpu,
  );

  test('depth capture composes with a multisampled view', () async {
    final target = await _renderTarget(requestMsaa: true);
    final depth = target.depthTexture!;
    expect(depth.format, gpu.PixelFormat.r32Float);
    final color = await _readBack(target.texture!);
    final centre = ((_size ~/ 2) * _size + _size ~/ 2) * 4;
    expect(color[centre], greaterThan(150));
    expect(color[centre + 3], 255);
  }, skip: noGpu);

  for (final (:linearColor, :generateMipmaps) in const [
    (linearColor: true, generateMipmaps: false),
    (linearColor: false, generateMipmaps: true),
    (linearColor: true, generateMipmaps: true),
  ]) {
    test(
      'depth capture composes with linearColor=$linearColor '
      'generateMipmaps=$generateMipmaps',
      () async {
        final target = await _renderTarget(
          linearColor: linearColor,
          generateMipmaps: generateMipmaps,
        );
        expect(target.depthTexture, isNotNull);
        final bytes = await _sampleDepth(target.depthSource);
        int red(int x, int y) => bytes[(y * _size + x) * 4];
        expect(red(0, 0), greaterThan(247));
        expect(red(_size ~/ 2, _size ~/ 2), inInclusiveRange(75, 130));
      },
      skip: noGpu,
    );
  }
}
