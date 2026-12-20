// The texture size limit the backend answers is one the device takes.
//
//   flutter test --enable-impeller --enable-flutter-gpu test/max_texture_size_gpu_test.dart
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
