// Covers unskinned FrameInfo and DepthInfo/DepthNormalInfo UBO memoization in
// DepthPrepass and ShadowEncoder: shader-free packing and depthOffsetKey unit
// tests plus GPU-gated Scene.captureRenderGraph behavioral checks.
//
// ignore_for_file: implementation_imports
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/geometry/geometry.dart'
    show emplaceUnskinnedFrameInfo;
import 'package:scene_world_3d/src/render/depth_raster.dart'
    show
        DepthRaster,
        clearCurrentDrawDepthOffset,
        currentDrawDepthOffset,
        currentDrawDepthSlope,
        depthOffsetKey,
        kMaxDepthLayer;
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

final class _FakeDeviceBuffer extends gpu.DeviceBuffer {
  @override
  gpu.StorageMode get storageMode => gpu.StorageMode.hostVisible;

  @override
  int get sizeInBytes => 4096;

  @override
  bool get isValid => true;

  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) =>
      true;

  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) {}
}

class _RecordingWriter implements TransientWriter {
  final _FakeDeviceBuffer _buffer = _FakeDeviceBuffer();
  final List<Float32List> emplaced = [];
  int _offset = 0;

  @override
  gpu.BufferView emplace(ByteData bytes) {
    final copy = Float32List(bytes.lengthInBytes ~/ 4);
    for (var i = 0; i < copy.length; i++) {
      copy[i] = bytes.getFloat32(i * 4, Endian.host);
    }
    emplaced.add(copy);
    final view = gpu.BufferView(
      _buffer,
      offsetInBytes: _offset,
      lengthInBytes: bytes.lengthInBytes,
    );
    _offset += bytes.lengthInBytes;
    return view;
  }
}

Future<RenderGraphCaptureResult> _captureScene(Scene scene) async {
  final future = scene.captureRenderGraph(
    request: const RenderGraphCaptureRequest(captureImages: false),
  );
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(position: Vector3(0, 4, 8), target: Vector3.zero()),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, 128, 128),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  return future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  test(
    'emplaceUnskinnedFrameInfo packs camera, depthBias, and depth offsets',
    () {
      final writer = _RecordingWriter();
      final transform = Matrix4.translationValues(1.0, 2.0, 3.0);
      final cameraPos = Vector3(4.0, 5.0, 6.0);
      currentDrawDepthOffset
        ..[0] = 0.25
        ..[1] = 0.5
        ..[2] = 0.75
        ..[3] = 1.0;
      currentDrawDepthSlope
        ..[0] = -0.125
        ..[1] = -0.25
        ..[2] = -0.375
        ..[3] = 0.0;
      addTearDown(clearCurrentDrawDepthOffset);

      final view = emplaceUnskinnedFrameInfo(
        writer,
        transform,
        cameraPos,
        depthBias: 0.0025,
      );

      expect(view.offsetInBytes, 0);
      expect(view.lengthInBytes, 112);
      expect(writer.emplaced, hasLength(1));
      final floats = writer.emplaced.single;
      for (var i = 0; i < 16; i++) {
        expect(floats[i], closeTo(transform.storage[i], 1e-6));
      }
      expect(floats[16], closeTo(4.0, 1e-6));
      expect(floats[17], closeTo(5.0, 1e-6));
      expect(floats[18], closeTo(6.0, 1e-6));
      expect(floats[19], closeTo(0.0025, 1e-6));
      expect(floats[20], closeTo(0.25, 1e-6));
      expect(floats[21], closeTo(0.5, 1e-6));
      expect(floats[22], closeTo(0.75, 1e-6));
      expect(floats[23], closeTo(1.0, 1e-6));
      expect(floats[24], closeTo(-0.125, 1e-6));
      expect(floats[25], closeTo(-0.25, 1e-6));
      expect(floats[26], closeTo(-0.375, 1e-6));
      expect(floats[27], closeTo(0.0, 1e-6));
    },
  );

  test(
    'depthOffsetKey encodes layer and conditional tie-break rank uniquely',
    () {
      const noTieBreak = DepthRaster(tieBreak: false);
      const withTieBreak = DepthRaster(tieBreak: true);

      // When tieBreak is off, rank is ignored for every layer.
      expect(
        depthOffsetKey(noTieBreak, 0, 0),
        depthOffsetKey(noTieBreak, 0, 2),
      );
      expect(
        depthOffsetKey(noTieBreak, 1, 0),
        isNot(depthOffsetKey(noTieBreak, 0, 0)),
      );

      // When tieBreak is on, rank only distinguishes layer-0 materials.
      expect(
        depthOffsetKey(withTieBreak, 1, 0),
        depthOffsetKey(withTieBreak, 1, 2),
      );
      expect(
        depthOffsetKey(withTieBreak, -1, 0),
        depthOffsetKey(withTieBreak, -1, 2),
      );

      // Every active (layer, effectiveRank) pair across the legal range maps
      // to a distinct key.
      final keys = <int>{};
      var expectedCount = 0;
      for (var layer = -kMaxDepthLayer; layer <= kMaxDepthLayer; layer++) {
        if (layer == 0) {
          for (var rank = 0; rank < 3; rank++) {
            keys.add(depthOffsetKey(withTieBreak, layer, rank));
            expectedCount++;
          }
        } else {
          keys.add(depthOffsetKey(withTieBreak, layer, 0));
          expectedCount++;
        }
      }
      expect(keys, hasLength(expectedCount));
    },
  );

  test(
    'DepthPrepass and ShadowEncoder reuse UBOs across pipeline switches',
    () async {
      await Scene.initializeStaticResources();
      await ShaderReflection.loadBundleInfo(baseShaderLibrary);
      final prevCapture = Scene.debugAllowRenderGraphCapture;
      Scene.debugAllowRenderGraphCapture = true;
      addTearDown(() => Scene.debugAllowRenderGraphCapture = prevCapture);

      final scene = Scene()..maxGpuFramesInFlight = 0;
      scene.ambientOcclusion.enabled = true;
      addTearDown(scene.dispose);

      // Two materials sharing default depth offset with distinct depth/shadow
      // pipelines (opaque vs alpha-masked), forcing a clearBindings() switch.
      final opaqueMat = PhysicallyBasedMaterial();
      final maskedMat = PhysicallyBasedMaterial()
        ..alphaMode = AlphaMode.mask
        ..alphaCutoff = 0.5;

      scene.add(
        Node(
          name: 'opaque_0',
          mesh: Mesh(CuboidGeometry(Vector3(0.6, 0.6, 0.6)), opaqueMat),
          localTransform: Matrix4.translationValues(-2.0, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'opaque_1',
          mesh: Mesh(CuboidGeometry(Vector3(0.7, 0.6, 0.6)), opaqueMat),
          localTransform: Matrix4.translationValues(-0.7, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'masked_0',
          mesh: Mesh(CuboidGeometry(Vector3(0.8, 0.6, 0.6)), maskedMat),
          localTransform: Matrix4.translationValues(0.7, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'masked_1',
          mesh: Mesh(CuboidGeometry(Vector3(0.9, 0.6, 0.6)), maskedMat),
          localTransform: Matrix4.translationValues(2.0, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'sun',
          localTransform: Matrix4.rotationX(-0.8) * Matrix4.rotationY(0.4),
        )..addComponent(
          DirectionalLightComponent(
            DirectionalLight(
              intensity: 3.0,
              castsShadow: true,
              shadowCascadeCount: 1,
            ),
          ),
        ),
      );

      final capture = await _captureScene(scene);

      // DepthInfo (16B), MaskInfo (48B), and FrameInfo (112B) have distinct
      // sizes, so nameFor() resolves each uniquely.
      final depthPass = capture.passes.singleWhere(
        (p) => p.name == 'DepthPrepass',
      );
      expect(depthPass.draws, hasLength(4));
      expect(
        depthPass.draws.map((d) => d.pipelineId).toSet().length,
        greaterThanOrEqualTo(2),
      );
      final depthBlocks = [
        for (final d in depthPass.draws)
          for (final b in d.uniformBlocks) b.nameFor(d),
      ];
      expect(depthBlocks.where((n) => n == 'DepthInfo'), hasLength(1));
      expect(depthBlocks.where((n) => n == 'FrameInfo'), hasLength(1));

      final shadowPass = capture.passes.singleWhere(
        (p) => p.name == 'ShadowPass',
      );
      final shadowDraws = shadowPass.draws
          .where((d) => d.phase == DrawPhase.shadow)
          .toList();
      expect(shadowDraws, hasLength(4));
      expect(
        shadowDraws.map((d) => d.pipelineId).toSet().length,
        greaterThanOrEqualTo(2),
      );
      final shadowFrameInfos = [
        for (final d in shadowDraws)
          for (final b in d.uniformBlocks)
            if (b.nameFor(d) == 'FrameInfo') b,
      ];
      expect(shadowFrameInfos, hasLength(1));
    },
    skip: noGpu,
  );

  test(
    'DepthPrepass re-emplaces FrameInfo when depthBias or depthLayer changes',
    () async {
      await Scene.initializeStaticResources();
      await ShaderReflection.loadBundleInfo(baseShaderLibrary);
      final prevCapture = Scene.debugAllowRenderGraphCapture;
      Scene.debugAllowRenderGraphCapture = true;
      addTearDown(() => Scene.debugAllowRenderGraphCapture = prevCapture);

      final scene = Scene()..maxGpuFramesInFlight = 0;
      scene.ambientOcclusion.enabled = true;
      addTearDown(scene.dispose);

      final defaultMat = PhysicallyBasedMaterial();
      final biasedMat = PhysicallyBasedMaterial()..depthBias = 0.002;
      final layeredMat = PhysicallyBasedMaterial()..depthLayer = 1;

      scene.add(
        Node(
          name: 'def_0',
          mesh: Mesh(CuboidGeometry(Vector3(0.6, 0.6, 0.6)), defaultMat),
          localTransform: Matrix4.translationValues(-2.0, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'def_1',
          mesh: Mesh(CuboidGeometry(Vector3(0.7, 0.6, 0.6)), defaultMat),
          localTransform: Matrix4.translationValues(-0.7, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'biased_box',
          mesh: Mesh(CuboidGeometry(Vector3(0.8, 0.6, 0.6)), biasedMat),
          localTransform: Matrix4.translationValues(0.7, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'layered_box',
          mesh: Mesh(CuboidGeometry(Vector3(0.9, 0.6, 0.6)), layeredMat),
          localTransform: Matrix4.translationValues(2.0, 0.3, 0),
        ),
      );

      final result = await _captureScene(scene);

      final depthPass = result.passes.singleWhere(
        (p) => p.name == 'DepthPrepass',
      );
      expect(depthPass.draws, hasLength(4));

      final depthInfoCount = depthPass.draws.fold<int>(
        0,
        (sum, d) =>
            sum +
            d.uniformBlocks.where((b) => b.nameFor(d) == 'DepthInfo').length,
      );
      expect(depthInfoCount, 1);

      // The second default-material draw reuses FrameInfo and DepthInfo.
      final defaultDraws = depthPass.draws
          .where(
            (d) =>
                (d.nodePath?.endsWith('def_0') ?? false) ||
                (d.nodePath?.endsWith('def_1') ?? false),
          )
          .toList();
      expect(defaultDraws, hasLength(2));
      expect(defaultDraws[1].uniformBlocks, isEmpty);

      // biased_box must emplace FrameInfo with depthBias == 0.002 at float[19].
      final biasedDraw = depthPass.draws.singleWhere(
        (d) => d.nodePath?.endsWith('biased_box') ?? false,
      );
      final biasedFrameInfo = biasedDraw.uniformBlocks.singleWhere(
        (b) => b.nameFor(biasedDraw) == 'FrameInfo',
      );
      expect(
        biasedFrameInfo.bytes.getFloat32(19 * 4, Endian.host),
        closeTo(0.002, 1e-6),
      );

      // layered_box must emplace FrameInfo with a non-zero depth offset in
      // float[20] (reversed float depth) or float[21] (24-bit unorm / standard
      // float depth).
      final layeredDraw = depthPass.draws.singleWhere(
        (d) => d.nodePath?.endsWith('layered_box') ?? false,
      );
      final layeredFrameInfo = layeredDraw.uniformBlocks.singleWhere(
        (b) => b.nameFor(layeredDraw) == 'FrameInfo',
      );
      final offsetZ = layeredFrameInfo.bytes.getFloat32(20 * 4, Endian.host);
      final offsetW = layeredFrameInfo.bytes.getFloat32(21 * 4, Endian.host);
      expect(offsetZ != 0.0 || offsetW != 0.0, isTrue);
    },
    skip: noGpu,
  );

  test(
    'DepthNormalPrepass updates DepthNormalInfo values on SSR material change',
    () async {
      await Scene.initializeStaticResources();
      final prevCapture = Scene.debugAllowRenderGraphCapture;
      Scene.debugAllowRenderGraphCapture = true;
      addTearDown(() => Scene.debugAllowRenderGraphCapture = prevCapture);

      final scene = Scene()..maxGpuFramesInFlight = 0;
      scene.screenSpaceReflections.enabled = true;
      addTearDown(scene.dispose);

      final matA = PhysicallyBasedMaterial()
        ..roughnessFactor = 0.25
        ..metallicFactor = 0.0;
      final matB = PhysicallyBasedMaterial()
        ..roughnessFactor = 0.85
        ..metallicFactor = 1.0;

      scene.add(
        Node(
          name: 'a0',
          mesh: Mesh(CuboidGeometry(Vector3(0.6, 0.6, 0.6)), matA),
          localTransform: Matrix4.translationValues(-1.5, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'a1',
          mesh: Mesh(CuboidGeometry(Vector3(0.7, 0.6, 0.6)), matA),
          localTransform: Matrix4.translationValues(0.0, 0.3, 0),
        ),
      );
      scene.add(
        Node(
          name: 'b0',
          mesh: Mesh(CuboidGeometry(Vector3(0.8, 0.6, 0.6)), matB),
          localTransform: Matrix4.translationValues(1.5, 0.3, 0),
        ),
      );

      final result = await _captureScene(scene);

      final depthPass = result.passes.singleWhere(
        (p) => p.name == 'DepthPrepass',
      );
      expect(depthPass.draws, hasLength(3));

      // Both FrameInfo and DepthNormalInfo are 112 bytes, so nameFor() cannot
      // disambiguate them on a single draw. With coplanarTieBreak off (default),
      // the pass emplaces exactly 3 blocks total (1 FrameInfo + 2
      // DepthNormalInfo), and we verify each material's DepthNormalInfo
      // directly by its packed roughness (float[3]) and metallic (float[7]).
      final allBlocks = [for (final d in depthPass.draws) ...d.uniformBlocks];
      expect(allBlocks, hasLength(3));
      expect(allBlocks.every((b) => b.byteLength == 112), isTrue);

      bool matchesSsr(
        CapturedUniformBlock block, {
        required double roughness,
        required double metallic,
      }) {
        if (block.byteLength != 112) return false;
        final r = block.bytes.getFloat32(3 * 4, Endian.host);
        final m = block.bytes.getFloat32(7 * 4, Endian.host);
        return (r - roughness).abs() < 1e-6 && (m - metallic).abs() < 1e-6;
      }

      // First matA draw uploads roughness=0.25, metallic=0.0; second reuses it.
      final matADraws = depthPass.draws
          .where(
            (d) =>
                (d.nodePath?.endsWith('a0') ?? false) ||
                (d.nodePath?.endsWith('a1') ?? false),
          )
          .toList();
      expect(matADraws, hasLength(2));
      expect(
        matADraws[0].uniformBlocks.any(
          (b) => matchesSsr(b, roughness: 0.25, metallic: 0.0),
        ),
        isTrue,
      );
      expect(matADraws[1].uniformBlocks, isEmpty);

      // matB must upload its own DepthNormalInfo (roughness=0.85, metallic=1.0),
      // catching any regression where B erroneously reuses A's block.
      final matBDraw = depthPass.draws.singleWhere(
        (d) => d.nodePath?.endsWith('b0') ?? false,
      );
      expect(
        matBDraw.uniformBlocks.any(
          (b) => matchesSsr(b, roughness: 0.85, metallic: 1.0),
        ),
        isTrue,
      );
    },
    skip: noGpu,
  );
}
