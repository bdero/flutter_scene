// Covers 4x MSAA on drawLitScene and filtered and Karis-weighted mipmap
// generation (MipmapFilter).

@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'support/gpu_available.dart';

gpu.Texture _uploadFloatTexture(int width, int height, Float32List pixels) {
  final tex = gpu.gpuContext.createTexture(
    gpu.StorageMode.hostVisible,
    width,
    height,
    format: gpu.PixelFormat.r32g32b32a32Float,
    enableShaderReadUsage: true,
  );
  tex.overwrite(ByteData.sublistView(pixels));
  return tex;
}

class _MipFilterProbePass extends CustomRenderPass {
  _MipFilterProbePass({required this.source, required this.filter});

  final gpu.Texture source;
  final MipmapFilter filter;

  gpu.Texture? mip1Readback;

  @override
  String get name => 'mip_filter_probe_${filter.name}';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  void execute(RenderPassContext context) {
    final copyShader = baseShaderLibrary['CopyFragment']!;
    final pyramid = context.createTransientTarget(
      'pyramid_${filter.name}',
      format: RenderTargetFormat.rgba16Float,
      mipLevelCount: 3,
    );
    context.applyShader(
      copyShader,
      target: pyramid,
      textures: {'source_texture': source},
      samplers: {
        'source_texture': gpu.SamplerOptions(
          minFilter: gpu.MinMagFilter.nearest,
          magFilter: gpu.MinMagFilter.nearest,
        ),
      },
    );
    context.generateMipmaps(pyramid, filter: filter);

    // Drawing the full pyramid into a half-size RGBA8 target with nearest mip
    // filtering samples exact mip level 1 (derivative = 2 texels per pixel).
    final halfW = pyramid.width ~/ 2;
    final halfH = pyramid.height ~/ 2;
    final readback = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      halfW,
      halfH,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    context.applyShader(
      copyShader,
      target: readback,
      textures: {'source_texture': pyramid},
      samplers: {
        'source_texture': gpu.SamplerOptions(
          minFilter: gpu.MinMagFilter.nearest,
          magFilter: gpu.MinMagFilter.nearest,
          mipFilter: gpu.MipFilter.nearest,
        ),
      },
    );
    mip1Readback = readback;
  }
}

class _SubSceneMsaaProbePass extends CustomRenderPass {
  gpu.Texture? hdrOut;
  gpu.Texture? rgba8Out;

  @override
  String get name => 'sub_scene_msaa_probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  Set<RenderInput> get inputs => const {RenderInput.depth};

  @override
  void execute(RenderPassContext context) {
    final hdrTarget = context.createTransientTarget(
      'hdr_msaa',
      format: RenderTargetFormat.rgba16Float,
      mipLevelCount: 3,
    );
    // Prepass depth is single-sampled, so loadSceneDepth under MSAA clears.
    hdrOut = context.drawLitScene(
      target: hdrTarget,
      enableMsaa: true,
      depthMode: SubSceneDepthMode.loadSceneDepth,
      clearColor: Vector4(0, 0, 0, 1),
    );
    context.generateMipmaps(hdrOut!, filter: MipmapFilter.tent13Karis);

    // Non-HDR custom target format must match the MSAA color attachment format.
    final rgba8 = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      context.dimensions.width.toInt(),
      context.dimensions.height.toInt(),
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    rgba8Out = context.drawLitScene(
      target: rgba8,
      enableMsaa: true,
      clearColor: Vector4(0, 0, 0, 1),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  group('MipmapFilter GPU readback', () {
    Future<ByteData> runMipProbe(
      Float32List pixels,
      MipmapFilter filter,
    ) async {
      final source = _uploadFloatTexture(16, 16, pixels);
      final scene = Scene();
      final probe = _MipFilterProbePass(source: source, filter: filter);
      scene.addRenderPass(probe);
      final recorder = ui.PictureRecorder();
      scene.render(
        PerspectiveCamera(position: Vector3(0, 0, 5)),
        ui.Canvas(recorder),
        viewport: const ui.Rect.fromLTWH(0, 0, 16, 16),
        pixelRatio: 1.0,
      );
      recorder.endRecording().dispose();
      return (await probe.mip1Readback!.asImage().toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
    }

    test('tent13Karis suppresses a single-pixel HDR spike in mip 1', () async {
      final pixels = Float32List(16 * 16 * 4);
      final spikeIdx = (8 * 16 + 8) * 4;
      pixels[spikeIdx] = 100.0;
      pixels[spikeIdx + 1] = 100.0;
      pixels[spikeIdx + 2] = 100.0;
      pixels[spikeIdx + 3] = 1.0;

      final boxBytes = await runMipProbe(pixels, MipmapFilter.box);
      final tentBytes = await runMipProbe(pixels, MipmapFilter.tent13);
      final karisBytes = await runMipProbe(pixels, MipmapFilter.tent13Karis);

      int maxRed(ByteData bytes) {
        var best = 0;
        for (var i = 0; i < bytes.lengthInBytes; i += 4) {
          final r = bytes.getUint8(i);
          if (r > best) best = r;
        }
        return best;
      }

      final boxPeak = maxRed(boxBytes);
      final tentPeak = maxRed(tentBytes);
      final karisPeak = maxRed(karisBytes);

      // Unweighted filters saturate to 255 from a 100.0 HDR spike, while
      // Karis weighting suppresses the isolated outlier below saturation.
      expect(boxPeak, 255);
      expect(tentPeak, 255);
      expect(karisPeak, greaterThan(0));
      expect(karisPeak, lessThan(200));
    }, skip: noGpu);

    test('tent13Karis preserves uniform color and alpha in mip 1', () async {
      final pixels = Float32List(16 * 16 * 4);
      for (var i = 0; i < pixels.length; i += 4) {
        pixels[i] = 0.5;
        pixels[i + 1] = 0.5;
        pixels[i + 2] = 0.5;
        pixels[i + 3] = 0.25;
      }

      final karisBytes = await runMipProbe(pixels, MipmapFilter.tent13Karis);
      final centerOffset = (4 * 8 + 4) * 4;
      expect(karisBytes.getUint8(centerOffset), closeTo(128, 3));
      expect(karisBytes.getUint8(centerOffset + 1), closeTo(128, 3));
      expect(karisBytes.getUint8(centerOffset + 2), closeTo(128, 3));
      expect(karisBytes.getUint8(centerOffset + 3), closeTo(64, 3));
    }, skip: noGpu);
  });

  group('drawLitScene enableMsaa', () {
    test('renders HDR mipmapped and RGBA8 targets with 4x MSAA', () async {
      final scene = Scene();
      final mat = UnlitMaterial()..baseColorFactor = Vector4(0.8, 0.2, 0.1, 1);
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(Vector3.all(2.0)), mat))
          ..rotation = Quaternion.euler(0.4, 0.5, 0.2),
      );
      final probe = _SubSceneMsaaProbePass();
      scene.addRenderPass(probe);
      final recorder = ui.PictureRecorder();
      scene.render(
        PerspectiveCamera(position: Vector3(0, 0, 4)),
        ui.Canvas(recorder),
        viewport: const ui.Rect.fromLTWH(0, 0, 32, 32),
        pixelRatio: 1.0,
      );
      recorder.endRecording().dispose();

      expect(probe.hdrOut, isNotNull);
      expect(probe.rgba8Out, isNotNull);
      final bytes = (await probe.rgba8Out!.asImage().toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final center = (16 * 32 + 16) * 4;
      expect(bytes.getUint8(center), greaterThan(120));
      expect(bytes.getUint8(center + 1), lessThan(100));
      expect(bytes.getUint8(center + 3), 255);
    }, skip: noGpu);
  });
}
