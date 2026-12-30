@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as internal;

void main() {
  setUpAll(internal.initializeGpuBackend);
  test('device limits apply to uploaded arrays and volumes', () {
    final limits = gpu.textureLimits;
    expect(limits.maxSize2D, greaterThanOrEqualTo(2048));
    expect(limits.maxArrayLayers, greaterThanOrEqualTo(256));
    expect(limits.maxSize3D, greaterThanOrEqualTo(256));
    expect(
      () => Texture2DArray.empty(
        width: limits.maxSize2D + 1,
        height: 1,
        layerCount: 1,
      ),
      throwsRangeError,
    );
    expect(
      () => Texture2DArray.empty(
        width: 1,
        height: 1,
        layerCount: limits.maxArrayLayers! + 1,
      ),
      throwsRangeError,
    );
    expect(
      () => Texture3D.empty(width: 1, height: 1, depth: limits.maxSize3D! + 1),
      throwsRangeError,
    );
    final volume = Texture3D.fromData(
      Uint8List(18),
      width: 3,
      height: 2,
      depth: 3,
      format: DataTextureFormat.r8,
    );
    expect(volume.depth, 3);
    expect(volume.gpuTexture.sliceCount, 3);
    volume.writeSlice(2, Uint8List(6));
    expect(() => volume.writeSlice(3, Uint8List(6)), throwsRangeError);
  });
}
