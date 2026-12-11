// ignore_for_file: implementation_imports
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/raster_sync.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';

import '../support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the first pass reads its staged vertices across a buffer split',
    () async {
      await Scene.initializeStaticResources();
      final context = gpu.gpuContext;
      final source = Material.getWhitePlaceholderTexture();
      final first = context.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
      final second = context.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
      final fragment = baseShaderLibrary['CopyFragment']!;
      final pipeline = context.createRenderPipeline(
        baseShaderLibrary['FullscreenVertex']!,
        fragment,
      );
      final commands = context.createCommandBuffer();
      final vertices = Float32List.fromList([-1, -1, 3, -1, -1, 3]);
      void copy(gpu.Texture from, gpu.Texture to) {
        final pass = commands.createRenderPass(
          gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: to)),
        );
        pass.bindPipeline(pipeline);
        pass.setCullMode(gpu.CullMode.none);
        pass.setColorBlendEnable(false);
        pass.bindVertexBuffer(instanceTransients.emplaceTyped(vertices));
        pass.bindTexture(fragment.getUniformSlot('source_texture'), from);
        pass.draw(3);
      }

      final before = rendererSubmissions.latestSubmission;
      copy(source, first);
      copy(first, second);
      // On older engines the second pass has already submitted the first.
      // Let it consume its vertices before the logical submit can upload them.
      await awaitRasterThread();
      expect(rendererSubmissions.latestSubmission, before);
      rendererSubmissions.submit(commands);
      final image = second.asImage();
      try {
        final pixels = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        expect(pixels.getUint32(0), 0xffffffff);
      } finally {
        image.dispose();
      }
    },
    skip: gpuAvailable()
        ? false
        : 'needs --enable-impeller --enable-flutter-gpu',
  );
}
