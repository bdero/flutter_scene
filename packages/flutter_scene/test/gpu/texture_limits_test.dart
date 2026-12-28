import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;

final class _Limits extends gpu.GpuContext {
  _Limits({this.maxTextureArrayLayers = 8, this.maxTexture3DSize = 4});

  @override
  int get maxTextureWidth => 64;
  @override
  int get maxTextureHeight => 32;
  @override
  int get maxTextureSize => 16;
  @override
  final int? maxTextureArrayLayers;
  @override
  final int? maxTexture3DSize;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('sampled 2D dimensions can exceed the render target side', () {
    final limits = _Limits();
    limits.validateTextureSize(64, 32, null, 1);
    expect(() => limits.validateTextureSize(65, 32, null, 1), throwsRangeError);
    expect(() => limits.validateTextureSize(64, 33, null, 1), throwsRangeError);
    limits.validateTextureSize(64, 32, .texture2DArray, 8);
    expect(
      () => limits.validateTextureSize(64, 32, .texture2DArray, 9),
      throwsRangeError,
    );
  });
  test('volume limit applies to all axes independently', () {
    final limits = _Limits();
    limits.validateTextureSize(4, 4, .texture3D, 4);
    for (final (x, y, z) in [(5, 4, 4), (4, 5, 4), (4, 4, 5), (4, 4, 0)]) {
      expect(
        () => limits.validateTextureSize(x, y, .texture3D, z),
        throwsRangeError,
      );
    }
  });
  test('unknown array capacity still allows allocation, zero rules it out', () {
    _Limits(
      maxTextureArrayLayers: null,
    ).validateTextureSize(64, 32, .texture2DArray, 256);
    final limits = _Limits(maxTextureArrayLayers: 0, maxTexture3DSize: 0);
    for (final type in [
      gpu.TextureType.texture2DArray,
      gpu.TextureType.texture3D,
    ]) {
      expect(
        () => limits.validateTextureSize(1, 1, type, 1),
        throwsUnsupportedError,
      );
    }
  });
}
