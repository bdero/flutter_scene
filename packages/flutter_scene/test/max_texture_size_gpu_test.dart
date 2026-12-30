// The texture size limit the backend answers is one the device takes.
//
//   flutter test --enable-impeller --enable-flutter-gpu test/max_texture_size_gpu_test.dart
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native volumes use depth slices only on a supporting device', () {
    Texture3D create() => Texture3D.fromData(
      Uint8List(24),
      width: 2,
      height: 3,
      depth: 4,
      format: DataTextureFormat.r8,
    );
    if (!Texture3D.isSupported) {
      expect(gpu.textureLimits.maxSize3D, 0);
      expect(create, throwsUnsupportedError);
      return;
    }
    final volume = create();
    expect(volume.depth, 4);
    expect(volume.gpuTexture.sliceCount, 4);
    expect(volume.byteSize, 24);
    volume.writeSlice(3, Uint8List(6));
    expect(() => volume.writeSlice(4, Uint8List(6)), throwsRangeError);
    expect(
      () => Texture3D.storage(width: 1, height: 1, depth: 1),
      throwsUnsupportedError,
    );
  }, skip: !gpuAvailable());
  test('texture limits leave out a kind the device lacks', () {
    final limits = gpu.textureLimits;
    expect(limits.maxSize2D, gpu.gpuContext.maxTextureSize);
    expect(
      limits.maxArrayLayers,
      gpu.supportsTextureArrays ? anyOf(isNull, greaterThan(0)) : 0,
    );
    expect(
      limits.maxSize3D,
      Texture3D.isSupported ? anyOf(isNull, greaterThan(0)) : 0,
    );
  }, skip: !gpuAvailable());
  test(
    'a texture of the reported size can be made',
    () {
      final size = gpu.gpuContext.maxTextureSize;
      expect(size, greaterThanOrEqualTo(2048));
      final texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        size,
        1,
      );
      expect(texture.width, size);
    },
    skip: gpuAvailable()
        ? null
        : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.',
  );
}
