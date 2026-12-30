import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;

final class _Limits extends gpu.GpuContext {
  _Limits({
    this.enforcedMaxTextureSize = 64,
    this.maxTextureArrayLayers = 8,
    this.maxTexture3DSize = 4,
  });

  // A fallback, which the size check must not enforce.
  @override
  int get maxTextureSize => 16;
  @override
  final int? enforcedMaxTextureSize;
  @override
  final int? maxTextureArrayLayers;
  @override
  final int? maxTexture3DSize;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a 2D side past the enforced limit throws', () {
    final limits = _Limits();
    limits.validateTextureSize(64, 64, null, 1);
    expect(() => limits.validateTextureSize(65, 64, null, 1), throwsRangeError);
    expect(() => limits.validateTextureSize(64, 65, null, 1), throwsRangeError);
    limits.validateTextureSize(64, 64, .texture2DArray, 8);
    expect(
      () => limits.validateTextureSize(64, 64, .texture2DArray, 9),
      throwsRangeError,
    );
    expect(
      () => limits.validateTextureSize(65, 64, .texture2DArray, 8),
      throwsRangeError,
    );
  });
  test('an unanswered 2D limit leaves an oversize texture to the driver', () {
    final limits = _Limits(enforcedMaxTextureSize: null);
    limits.validateTextureSize(4096, 4096, null, 1);
    limits.validateTextureSize(4096, 4096, .texture2DArray, 8);
    expect(() => limits.validateTextureSize(0, 1, null, 1), throwsRangeError);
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
    ).validateTextureSize(64, 64, .texture2DArray, 256);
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
