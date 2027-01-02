// Which shadow casters share one draw. Casters of one geometry merge across
// materials unless a material shows in its shadow.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/instance_batching.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/shadow_encoder.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

base class _Shader extends gpu.Shader {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Geometry extends Geometry {
  _Geometry() {
    setVertexLayout(const VertexLayoutDescriptor(buffers: []));
  }

  @override
  String? get materialVertexVariant => 'unskinned';

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0,
  }) => throw UnsupportedError('CPU fixture');
}

class _Material extends Material {
  _Material({this.masked = false, this.vertex});

  final bool masked;
  final gpu.Shader? vertex;

  @override
  bool get depthAlphaMasked => masked;

  @override
  gpu.Shader? materialVertexShader(String variant) => vertex;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) => throw UnsupportedError('CPU fixture');
}

/// The sizes of the draws [items] make, in the order the encoder sorts them.
List<int> _draws(List<RenderItem> items, {bool tinted = false}) {
  for (final item in items) {
    item.shadowMergeKey = shadowMergeKeyFor(item, tinted: tinted);
  }
  final records = [...items]
    ..sort((a, b) => a.shadowMergeKey - b.shadowMergeKey);
  final sizes = <int>[];
  for (var start = 0; start < records.length;) {
    final end = depthBatchEnd(records, start, shadow: true);
    sizes.add(end - start);
    start = end;
  }
  return sizes;
}

void main() {
  final geometry = _Geometry();
  RenderItem item(Material material) =>
      RenderItem(geometry: geometry, material: material);

  test('plain opaque casters merge whatever their materials', () {
    expect(_draws([item(_Material()), item(_Material()), item(_Material())]), [
      3,
    ]);
  });

  test('a material that shows in its shadow keeps its own draw', () {
    final masked = _Material(masked: true);
    final displaced = _Material(vertex: _Shader());
    final sizes = _draws([
      item(_Material()),
      item(masked),
      item(displaced),
      item(masked),
      item(_Material()),
      item(displaced),
      item(_Material(masked: true)),
    ])..sort();
    expect(sizes, [1, 2, 2, 2]);
  });

  test('a tinted shadow keeps each material apart', () {
    final red = _Material();
    expect(
      _draws([item(red), item(_Material()), item(red)], tinted: true)..sort(),
      [1, 2],
    );
  });

  test('casters drawn from one level of detail merge', () {
    final low = LodLevel(
      geometry: _Geometry(),
      material: _Material(),
      screenSize: 0,
    );
    RenderItem other() =>
        RenderItem(geometry: _Geometry(), material: _Material());
    expect(
      _draws([
        item(_Material())..shadowLevel = low,
        other()..shadowLevel = low,
      ]),
      [2],
    );
  });

  test('casters of both faces draw apart from casters of one', () {
    final shared = _Material();
    expect(
      _draws([
        item(shared),
        item(shared)..shadowCastingMode = ShadowCastingMode.doubleSided,
        item(_Material()..doubleSided = true),
        item(shared),
      ]),
      [2, 2],
    );
  });

  test(
    'a captured shadow map merges all but the masked casters',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await Scene.initializeStaticResources();
      final previous = Scene.debugAllowRenderGraphCapture;
      Scene.debugAllowRenderGraphCapture = true;
      addTearDown(() => Scene.debugAllowRenderGraphCapture = previous);
      final scene = Scene()..maxGpuFramesInFlight = 0;
      addTearDown(scene.dispose);
      final box = CuboidGeometry(Vector3.all(0.5));
      for (var i = 0; i < 8; i++) {
        final material = PhysicallyBasedMaterial();
        if (i % 4 == 3) material.alphaMode = AlphaMode.mask;
        scene.add(
          Node(
            mesh: Mesh(box, material),
            localTransform: Matrix4.translationValues(i * 0.8 - 2.8, 0.3, 0),
          ),
        );
      }
      scene.add(
        Node(localTransform: Matrix4.rotationX(-0.8))..addComponent(
          DirectionalLightComponent(
            DirectionalLight(castsShadow: true, shadowCascadeCount: 1),
          ),
        ),
      );
      final capture = scene.captureRenderGraph(
        request: const RenderGraphCaptureRequest(captureImages: false),
      );
      final recorder = ui.PictureRecorder();
      scene.render(
        PerspectiveCamera(position: Vector3(0, 4, 8), target: Vector3.zero()),
        ui.Canvas(recorder),
        viewport: const ui.Rect.fromLTWH(0, 0, 128, 128),
        pixelRatio: 1,
      );
      recorder.endRecording().dispose();
      final draws = (await capture).passes
          .singleWhere((pass) => pass.name == 'ShadowPass')
          .draws
          .where((draw) => draw.phase == DrawPhase.shadow);
      expect([for (final draw in draws) draw.instanceCount]..sort(), [1, 1, 6]);
    },
    skip: gpuAvailable()
        ? null
        : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.',
  );
}
