// The spatial upscaler's settings and what it packs for its shader. Drawing
// it needs a GPU context and is covered by the example app.

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/upscale_pass.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/shader_chunks.dart';

void main() {
  test('a view is stretched by the display unless asked otherwise', () {
    final quality = RenderQualitySettings();
    expect(quality.upscaling, UpscaleFilter.display);
    expect(quality.upscaler, isNull);
    expect(quality.upscaleSharpness, 0.5);
  });

  test(
    'the spatial filter makes its upscaler and the display one drops it',
    () {
      final quality = RenderQualitySettings()
        ..upscaling = UpscaleFilter.spatial;
      expect(quality.upscaling, UpscaleFilter.spatial);
      final upscaler = quality.upscaler;
      expect(upscaler, isNotNull);
      // Asking again keeps the same one, and its targets.
      quality.upscaling = UpscaleFilter.spatial;
      expect(quality.upscaler, same(upscaler));
      quality.upscaling = UpscaleFilter.display;
      expect(quality.upscaler, isNull);
    },
  );

  test('packs the source size, its texel and the sharpening', () {
    final info = packUpscaleInfo(const Size2D(640, 360), 0.5);
    expect(info[0], 640);
    expect(info[1], 360);
    expect(info[2], closeTo(1 / 640, 1e-9));
    expect(info[3], closeTo(1 / 360, 1e-9));
    expect(info[4], 1.0);
  });

  test('clamps the sharpening to its range', () {
    expect(packUpscaleInfo(const Size2D(8, 8), -1)[4], 0);
    expect(packUpscaleInfo(const Size2D(8, 8), 4)[4], 2);
    expect(packUpscaleInfo(Size2D.zero, 0)[2], 0);
  });

  test('its shader is a chunk a page fetches on use', () {
    expect(engineShaderChunkOf('base', 'UpscaleFragment'), ShaderChunk.upscale);
    expect(ShaderChunk.effects, contains(ShaderChunk.upscale));
  });
}
