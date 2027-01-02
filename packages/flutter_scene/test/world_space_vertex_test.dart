// Covers VertexSpace.world drawn through a declared depth-only vertex shader.
// Every world-space node carries a transform that would move its geometry out
// of view if applied, so each check fails if a pass applies it.

@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_3d/src/render/render_pass_compat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/frame_transients.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;

import 'support/gpu_available.dart';

const int _size = 32;

final Matrix4 _ignoredTransform = Matrix4.translation(Vector3(20, 0, 0));

// A world-space box of [size] at [center] that draws depth through the
// engine's position-only shader, declared as a custom depth vertex.
UnskinnedGeometry _worldBox(Vector3 size, Vector3 center) {
  final h = size * 0.5;
  final positions = Float32List(8 * 3);
  for (var corner = 0; corner < 8; corner++) {
    positions
      ..[corner * 3] = center.x + (corner & 1 == 0 ? -h.x : h.x)
      ..[corner * 3 + 1] = center.y + (corner & 2 == 0 ? -h.y : h.y)
      ..[corner * 3 + 2] = center.z + (corner & 4 == 0 ? -h.z : h.z);
  }
  // Counter-clockwise seen from outside.
  const indices = [
    0, 2, 3, 0, 3, 1, // -z
    4, 5, 7, 4, 7, 6, // +z
    0, 4, 6, 0, 6, 2, // -x
    1, 3, 7, 1, 7, 5, // +x
    0, 1, 5, 0, 5, 4, // -y
    2, 6, 7, 2, 7, 3, // +y
  ];
  final geometry = MeshGeometry.fromArrays(
    positions: positions,
    indices: indices,
  );
  final builtIn = geometry.depthOnlyVertex!;
  return geometry
    ..vertexSpace = VertexSpace.world
    ..setDepthOnlyVertex(
      baseShaderLibrary['UnskinnedDepthVertex']!,
      positionStream: builtIn.layout.buffers.first,
    );
}

// Copies the linear depth prepass target into an 8-bit texture.
class _DepthProbe extends CustomRenderPass {
  @override
  Set<RenderInput> get inputs => const {RenderInput.depth};

  @override
  String get name => 'world_space_depth_probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  gpu.Texture? copy;

  static final gpu.Shader _vertex = baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _copyFragment = baseShaderLibrary['CopyFragment']!;

  @override
  void execute(RenderPassContext context) {
    final depth = context.sceneDepthLinear!;
    final target = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      depth.width,
      depth.height,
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
    renderPass.bindPipeline(resolvePipeline(_vertex, _copyFragment));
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
      _copyFragment.getUniformSlot('source_texture'),
      depth,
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

// The prepass depth at the view's centre, 255 at the far clear.
Future<int> _centreDepth(Node node) async {
  final scene = Scene()..add(node);
  final probe = _DepthProbe();
  scene.addRenderPass(probe);
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(position: Vector3(0, 0, -0.5), fovNear: 0.01),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  final bytes = (await probe.copy!.asImage().toByteData(
    format: ui.ImageByteFormat.rawRgba,
  ))!;
  scene.dispose();
  return bytes.getUint8(((_size ~/ 2) * _size + _size ~/ 2) * 4);
}

// The red channel at the centre and a corner of a top-down view of a lit
// ground plane, with [occluder] added to the scene.
Future<({int centre, int corner})> _groundShade(Node occluder) async {
  final scene = Scene()
    // Only the sun lights the ground, so its shadow is black.
    ..environment = EnvironmentMap.empty()
    ..directionalLight = DirectionalLight(
      direction: Vector3(0, -1, 0),
      intensity: 4,
      castsShadow: true,
    )
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 8, depth: 8),
          PhysicallyBasedMaterial()
            ..metallicFactor = 0
            ..roughnessFactor = 1,
        ),
      ),
    )
    ..add(occluder);
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(
      position: Vector3(0, 6, 0),
      target: Vector3.zero(),
      up: Vector3(0, 0, -1),
    ),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  final image = await recorder.endRecording().toImage(_size, _size);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  scene.dispose();
  int red(int x, int y) => bytes.getUint8((y * _size + x) * 4);
  return (centre: red(_size ~/ 2, _size ~/ 2), corner: red(2, 2));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  group('VertexSpace', () {
    test('defaults to model, and a change bumps the bounds version', () {
      final geometry = CuboidGeometry(Vector3.all(1));
      expect(geometry.vertexSpace, VertexSpace.model);
      final version = geometry.localBoundsVersion;
      geometry.vertexSpace = VertexSpace.world;
      expect(geometry.localBoundsVersion, greaterThan(version));
      expect(
        () => SkinnedGeometry().vertexSpace = VertexSpace.world,
        throwsUnsupportedError,
      );
    }, skip: noGpu);

    test('a raycast hits world-space geometry where it draws', () {
      final scene = Scene();
      scene.add(
        Node(
          mesh: Mesh(
            _worldBox(Vector3.all(1), Vector3(0, 0, -3)),
            UnlitMaterial(),
          ),
        )..localTransform = _ignoredTransform,
      );
      final hit = scene.raycast(
        Ray.originDirection(Vector3.zero(), Vector3(0, 0, -1)),
      );
      expect(hit, isNotNull);
      expect(hit!.worldPoint.z, closeTo(-2.5, 1e-4));
      scene.dispose();
    }, skip: noGpu);
  });

  group('world-space depth-only vertex', () {
    // A thin card whose near face sits half a world unit in front of the eye.
    final cardSize = Vector3(0.1, 0.1, 0.002);
    final cardCenter = Vector3(0, 0, 0.001);

    test('the depth prepass draws a node at its world position', () async {
      final depth = await _centreDepth(
        Node(mesh: Mesh(_worldBox(cardSize, cardCenter), UnlitMaterial()))
          ..localTransform = _ignoredTransform,
      );
      expect(depth, closeTo(128, 2));
    }, skip: noGpu);

    test('the depth prepass places instances in world space', () async {
      final instanced =
          InstancedMesh(
              geometry: _worldBox(cardSize, Vector3.zero()),
              material: UnlitMaterial(),
            )
            ..addInstance(Matrix4.translation(Vector3(0.6, 0, 0)))
            ..addInstance(Matrix4.translation(cardCenter));
      final depth = await _centreDepth(
        Node()
          ..localTransform = _ignoredTransform
          ..addComponent(InstancedMeshComponent(instanced)),
      );
      expect(depth, closeTo(128, 2));
    }, skip: noGpu);

    test('a shadow-only node casts at its world position', () async {
      final lit = await _groundShade(Node());
      final shadowed = await _groundShade(
        Node(
            mesh: Mesh(
              _worldBox(Vector3(1, 0.2, 1), Vector3(0, 1, 0)),
              UnlitMaterial(),
            ),
          )
          ..localTransform = _ignoredTransform
          ..shadowCastingMode = ShadowCastingMode.shadowsOnly,
      );
      expect(shadowed.centre, lessThan(lit.centre * 0.7));
      expect(shadowed.corner, closeTo(lit.corner, 3));
    }, skip: noGpu);

    test('shadow-only instances cast at their world positions', () async {
      final lit = await _groundShade(Node());
      final instanced =
          InstancedMesh(
              geometry: _worldBox(Vector3(1, 0.2, 1), Vector3.zero()),
              material: UnlitMaterial(),
            )
            ..addInstance(Matrix4.translation(Vector3(0, 1, 0)))
            ..addInstance(Matrix4.translation(Vector3(2.5, 1, 2.5)));
      final shadowed = await _groundShade(
        Node()
          ..localTransform = _ignoredTransform
          ..shadowCastingMode = ShadowCastingMode.shadowsOnly
          ..addComponent(InstancedMeshComponent(instanced)),
      );
      expect(shadowed.centre, lessThan(lit.centre * 0.7));
      expect(shadowed.corner, closeTo(lit.corner, 3));
    }, skip: noGpu);
  });
}
