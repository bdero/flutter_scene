/// Per-region GPU textures derived from a [TerrainRegion], the height map
/// the vertex stage fetches and the control and normal maps the fragment
/// stage samples.
///
/// The CPU store stays authoritative; these follow the edits it reports.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/terrain/terrain_control.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';

/// The control flag byte's bits, shared with the terrain fragment shader.
const int _kGpuHoleBit = 1;
const int _kGpuAutoshaderBit = 2;

/// GPU-side textures for one terrain region.
class TerrainRegionGpu {
  /// Creates the textures for a region of [resolution] samples per side.
  TerrainRegionGpu(int resolution)
    : _resolution = resolution,
      heightTexture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        resolution,
        resolution,
        format: gpu.PixelFormat.r32Float,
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

  /// Heights, one texel per sample, fetched (never filtered) by the vertex
  /// stage.
  final gpu.Texture heightTexture;

  /// Packed control bytes, r base layer, g overlay layer, b blend, a flags.
  final gpu.Texture controlTexture;

  /// Terrain-local surface normals, 0..1 encoded.
  final gpu.Texture normalTexture;

  late final Uint8List _control = Uint8List(_resolution * _resolution * 4);
  late final Uint8List _normals = Uint8List(_resolution * _resolution * 4);

  /// Brings every map up to date with an edit to [region] inside [rect].
  ///
  /// TODO(terrain-subrect-upload): upload only the dirty rect once the GPU
  /// API can write a texture region. Only the packing is limited to it today.
  void update(TerrainData data, TerrainRegion region, TerrainRect rect) {
    assert(region.resolution == _resolution);
    heightTexture.overwrite(ByteData.sublistView(region.heights));
    for (var r = rect.minZ; r <= rect.maxZ; r++) {
      for (var c = rect.minX; c <= rect.maxX; c++) {
        final sample = r * _resolution + c;
        final value = region.control[sample];
        final i = sample * 4;
        _control[i] = controlBase(value);
        _control[i + 1] = controlOverlay(value);
        _control[i + 2] = controlBlend(value);
        _control[i + 3] =
            (controlHole(value) ? _kGpuHoleBit : 0) |
            (controlAutoshader(value) ? _kGpuAutoshaderBit : 0);
      }
    }
    controlTexture.overwrite(ByteData.sublistView(_control));
    updateNormals(data, region, rect.inflate(1));
  }

  /// Recomputes the normals inside [rect] from the heights around them,
  /// reaching into neighboring regions so shading matches across a seam.
  void updateNormals(TerrainData data, TerrainRegion region, TerrainRect rect) {
    final last = _resolution - 1;
    final area = rect.intersect(TerrainRect(0, 0, last, last));
    if (area.isEmpty) return;
    final heights = region.heights;
    final originX = region.coord.x * last;
    final originZ = region.coord.z * last;
    double heightAt(int c, int r) {
      if (c >= 0 && r >= 0 && c <= last && r <= last) {
        return heights[r * _resolution + c];
      }
      // Past the end of the terrain the ground carries on level.
      return data.heightAtSample(originX + c, originZ + r) ??
          heights[r.clamp(0, last) * _resolution + c.clamp(0, last)];
    }

    final perUnit = 1.0 / (2.0 * data.sampleSpacing);
    for (var r = area.minZ; r <= area.maxZ; r++) {
      for (var c = area.minX; c <= area.maxX; c++) {
        final dx = (heightAt(c + 1, r) - heightAt(c - 1, r)) * perUnit;
        final dz = (heightAt(c, r + 1) - heightAt(c, r - 1)) * perUnit;
        // The unnormalized normal is (-dx, 1, -dz).
        final scale = 1.0 / math.sqrt(dx * dx + 1.0 + dz * dz);
        final i = (r * _resolution + c) * 4;
        _normals[i] = _encodeUnorm(-dx * scale);
        _normals[i + 1] = _encodeUnorm(scale);
        _normals[i + 2] = _encodeUnorm(-dz * scale);
        _normals[i + 3] = 255;
      }
    }
    normalTexture.overwrite(ByteData.sublistView(_normals));
  }

  static int _encodeUnorm(double v) =>
      ((v * 0.5 + 0.5) * 255.0).round().clamp(0, 255);
}
