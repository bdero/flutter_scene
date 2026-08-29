/// Per-region GPU textures derived from a [TerrainRegion], the height map
/// the vertex stage fetches and the control and normal maps the fragment
/// stage samples.
///
/// The CPU store stays authoritative; these re-pack and re-upload when the
/// store reports dirt.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/terrain/terrain_control.dart';
import 'package:scene3d/src/terrain/terrain_data.dart';

/// The control flag byte's bits, shared with the terrain fragment shader.
const int _kGpuHoleBit = 1;
const int _kGpuAutoshaderBit = 2;

/// GPU-side textures for one terrain region.
class TerrainRegionGpu {
  /// Creates the textures for a region of [resolution] samples per side.
  TerrainRegionGpu(int resolution)
    : _resolution = resolution,
      // Heights ride the red channel of an rgba32 texture, fetched (never
      // filtered) by the vertex stage.
      // TODO(terrain-height-format): use r32Float; this is 4x the needed
      // bytes.
      heightTexture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        resolution,
        resolution,
        format: gpu.PixelFormat.r32g32b32a32Float,
      ),
      controlTexture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        resolution,
        resolution,
      ),
      normalTexture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        resolution,
        resolution,
      );

  final int _resolution;

  /// Heights in the red channel, one texel per sample.
  final gpu.Texture heightTexture;

  /// Packed control bytes, r base layer, g overlay layer, b blend, a flags.
  final gpu.Texture controlTexture;

  /// Terrain-local surface normals, 0..1 encoded.
  final gpu.Texture normalTexture;

  Float32List? _heightScratch;
  Uint8List? _controlScratch;
  Uint8List? _normalScratch;

  /// Re-packs and re-uploads every map from [region].
  ///
  /// Whole-region uploads keep the path simple; a stroke re-uploads its
  /// region rather than its rect.
  /// TODO(terrain-subrect-upload): upload only the dirty rect once the GPU
  /// API can write a texture region.
  void update(TerrainData data, TerrainRegion region) {
    assert(region.resolution == _resolution);
    _uploadHeights(region);
    _uploadControl(region);
    _uploadNormals(data, region);
  }

  void _uploadHeights(TerrainRegion region) {
    final count = _resolution * _resolution;
    final packed = _heightScratch ??= Float32List(count * 4);
    final heights = region.heights;
    for (var i = 0; i < count; i++) {
      packed[i * 4] = heights[i];
    }
    heightTexture.overwrite(ByteData.sublistView(packed));
  }

  void _uploadControl(TerrainRegion region) {
    final count = _resolution * _resolution;
    final packed = _controlScratch ??= Uint8List(count * 4);
    final control = region.control;
    for (var i = 0; i < count; i++) {
      final value = control[i];
      packed[i * 4] = controlBase(value);
      packed[i * 4 + 1] = controlOverlay(value);
      packed[i * 4 + 2] = controlBlend(value);
      packed[i * 4 + 3] =
          (controlHole(value) ? _kGpuHoleBit : 0) |
          (controlAutoshader(value) ? _kGpuAutoshaderBit : 0);
    }
    controlTexture.overwrite(ByteData.sublistView(packed));
  }

  void _uploadNormals(TerrainData data, TerrainRegion region) {
    final res = _resolution;
    final count = res * res;
    final packed = _normalScratch ??= Uint8List(count * 4);
    final spacing = data.sampleSpacing;
    final span = res - 1;
    final originX = region.coord.x * span;
    final originZ = region.coord.z * span;

    // Heights with a one-sample border ring, so edge normals difference the
    // neighbouring region's samples and shading matches across the seam.
    // The interior copies straight out of the region; only the ring walks
    // the store.
    final padded = Float32List((res + 2) * (res + 2));
    final paddedWidth = res + 2;
    for (var r = 0; r < res; r++) {
      padded.setRange(
        (r + 1) * paddedWidth + 1,
        (r + 1) * paddedWidth + 1 + res,
        region.heights,
        r * res,
      );
    }
    for (var i = -1; i <= res; i++) {
      padded[0 * paddedWidth + (i + 1)] =
          data.heightAtSample(originX + i, originZ - 1) ??
          padded[1 * paddedWidth + (i + 1).clamp(1, res)];
      padded[(res + 1) * paddedWidth + (i + 1)] =
          data.heightAtSample(originX + i, originZ + res) ??
          padded[res * paddedWidth + (i + 1).clamp(1, res)];
    }
    for (var r = 0; r < res; r++) {
      padded[(r + 1) * paddedWidth] =
          data.heightAtSample(originX - 1, originZ + r) ??
          padded[(r + 1) * paddedWidth + 1];
      padded[(r + 1) * paddedWidth + res + 1] =
          data.heightAtSample(originX + res, originZ + r) ??
          padded[(r + 1) * paddedWidth + res];
    }

    final inverseDouble = 1.0 / (2.0 * spacing);
    for (var r = 0; r < res; r++) {
      final row = (r + 1) * paddedWidth;
      for (var c = 0; c < res; c++) {
        final center = row + c + 1;
        final dx = (padded[center + 1] - padded[center - 1]) * inverseDouble;
        final dz =
            (padded[center + paddedWidth] - padded[center - paddedWidth]) *
            inverseDouble;
        // The unnormalized normal is (-dx, 1, -dz).
        final inverseLength = 1.0 / math.sqrt(dx * dx + 1.0 + dz * dz);
        final i = (r * res + c) * 4;
        packed[i] = _encodeUnorm(-dx * inverseLength);
        packed[i + 1] = _encodeUnorm(inverseLength);
        packed[i + 2] = _encodeUnorm(-dz * inverseLength);
        packed[i + 3] = 255;
      }
    }
    normalTexture.overwrite(ByteData.sublistView(packed));
  }

  static int _encodeUnorm(double v) =>
      ((v * 0.5 + 0.5) * 255.0).round().clamp(0, 255);
}
