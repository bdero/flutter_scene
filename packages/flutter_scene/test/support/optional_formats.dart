import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;

// A half-intensity red channel in each encoding. Odd-width rows exercise
// unpack alignment, and the sentinel checks the byte offset of the view.
void optionalFormatTests(
  Future<List<int>> Function(Texture2DArray) sample, {
  Object skip = false,
}) {
  for (final (format, pixel, value, channels) in [
    (DataTextureFormat.r16Float, gpu.PixelFormat.r16Float, 0x3800, 1),
    (DataTextureFormat.rg16Float, gpu.PixelFormat.r16g16Float, 0x3800, 2),
    (DataTextureFormat.r16UNorm, gpu.PixelFormat.r16UNormInt, 0x8000, 1),
    (DataTextureFormat.rg16UNorm, gpu.PixelFormat.r16g16UNormInt, 0x8000, 2),
    (
      DataTextureFormat.rgba16UNorm,
      gpu.PixelFormat.r16g16b16a16UNormInt,
      0x8000,
      4,
    ),
    (DataTextureFormat.r16SNorm, gpu.PixelFormat.r16SNormInt, 0x4000, 1),
    (DataTextureFormat.rg16SNorm, gpu.PixelFormat.r16g16SNormInt, 0x4000, 2),
  ]) {
    test('samples ${format.name} or rejects it before allocation', () async {
      expect(format.bytesPerTexel, channels * 2);
      expect(pixel.isSampleOnly, isTrue);
      expect(pixel.isCompressed, isFalse);
      final supported = gpu.supportsTextureFormat(pixel);
      final linear = gpu.supports16BitTextureLinearFiltering(pixel);
      expect(format.isSupported, supported);
      expect(
        () => gpu.gpuContext.createTexture(
          gpu.StorageMode.devicePrivate,
          3,
          3,
          format: pixel,
        ),
        throwsArgumentError,
      );
      expect(
        () => gpu.gpuContext.createTexture(
          gpu.StorageMode.devicePrivate,
          3,
          3,
          format: pixel,
          enableRenderTargetUsage: false,
          enableShaderWriteUsage: true,
        ),
        throwsArgumentError,
      );
      final words = Uint16List(1 + 9 * channels);
      for (var index = 1; index < words.length; index += channels) {
        words[index] = value;
      }
      final data = Uint16List.sublistView(words, 1);
      if (!supported) {
        expect(linear, isFalse);
        expect(
          () => Texture2D.fromData(data, 3, 3, format: format),
          throwsUnsupportedError,
        );
        // The missing format is the cause, whatever sampling was asked for.
        expect(
          () => Texture2D.fromData(
            data,
            3,
            3,
            format: format,
            sampling: TextureSampling.data,
          ),
          throwsA(
            isA<UnsupportedError>().having(
              (error) => error.message,
              'message',
              contains('cannot sample'),
            ),
          ),
        );
        return;
      }
      if (!linear) {
        expect(
          () => Texture2D.fromData(
            data,
            3,
            3,
            format: format,
            sampling: TextureSampling.data,
          ),
          throwsUnsupportedError,
        );
      }
      if (!Texture2DArray.isSupported) {
        markTestSkipped('no 2D-array textures on this engine');
        return;
      }
      final array = Texture2DArray.fromLayers(
        [data],
        width: 3,
        height: 3,
        format: format,
      );
      expect(
        array.sampledSampler.minFilter,
        linear ? gpu.MinMagFilter.linear : gpu.MinMagFilter.nearest,
      );
      final texel = await sample(array);
      expect(texel.first, inInclusiveRange(127, 128));
      expect(texel[1], 0);
    }, skip: skip);
  }
}
