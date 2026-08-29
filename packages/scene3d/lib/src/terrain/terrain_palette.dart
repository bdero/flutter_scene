/// The terrain layer palette, up to 32 PBR layers packed into one atlas.
///
/// The layers pack into a padded atlas whose gutters wrap each tile's
/// content, so repeat sampling stays seamless through the mip levels the
/// padding can absorb.
/// TODO(terrain-layer-array): make each layer a slice of a 2D array texture,
/// which needs no gutters and mips fully.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:vector_math/vector_math.dart';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// Content texels per atlas tile.
const int _kTileSize = 256;

/// Gutter texels around each tile, wrapping its content. Absorbs mip
/// levels 0..4 (the gutter halves per level and must stay >= 1).
const int _kTilePadding = 16;

const int _kCellSize = _kTileSize + 2 * _kTilePadding;
const int _kMipLevels = 5;

/// One terrain layer, a tiling surface painted onto terrain by id.
/// {@category Terrain}
class TerrainLayer {
  /// Creates a layer. Without [albedoPixels] the layer renders [color].
  TerrainLayer({
    this.name = '',
    Vector4? color,
    this.albedoPixels,
    this.albedoSize = 0,
    this.tiling = 0.25,
    this.roughness = 0.95,
    this.metallic = 0.0,
  }) : color = color ?? Vector4(0.5, 0.5, 0.5, 1.0),
       assert(
         albedoPixels == null ||
             albedoPixels.lengthInBytes == albedoSize * albedoSize * 4,
         'albedoPixels must be a square RGBA image of albedoSize',
       );

  /// A display name for tooling.
  final String name;

  /// The flat sRGB color rendered when the layer has no texture.
  final Vector4 color;

  /// Square RGBA albedo texels (sRGB), or null for a flat color.
  final Uint8List? albedoPixels;

  /// The side length of [albedoPixels].
  final int albedoSize;

  /// Texture repeats per world unit.
  final double tiling;

  /// Perceptual roughness.
  final double roughness;

  /// Metalness.
  final double metallic;
}

/// The autoshader's slope rule, what unpainted terrain renders.
/// {@category Terrain}
class TerrainAutoshader {
  /// Creates the rule.
  TerrainAutoshader({
    this.flatLayer = 0,
    this.steepLayer = 1,
    this.slopeStartDegrees = 30.0,
    this.slopeEndDegrees = 55.0,
  });

  /// The layer id flat ground takes.
  int flatLayer;

  /// The layer id steep ground takes.
  int steepLayer;

  /// The slope where the steep layer starts blending in.
  double slopeStartDegrees;

  /// The slope where the steep layer fully wins.
  double slopeEndDegrees;
}

/// A palette of up to 32 [TerrainLayer]s plus the autoshader rule, shared
/// by every region of a terrain (and shareable between terrains).
/// {@category Terrain}
class TerrainPalette {
  /// Creates a palette. An empty [layers] list gets a default pair of
  /// grass and rock so terrain renders before anyone authors layers.
  TerrainPalette({List<TerrainLayer>? layers, TerrainAutoshader? autoshader})
    : layers = layers != null && layers.isNotEmpty
          ? List.of(layers)
          : [
              TerrainLayer(
                name: 'Grass',
                color: Vector4(0.35, 0.48, 0.23, 1.0),
                roughness: 0.95,
              ),
              TerrainLayer(
                name: 'Rock',
                color: Vector4(0.46, 0.44, 0.41, 1.0),
                roughness: 0.9,
              ),
            ],
      autoshader = autoshader ?? TerrainAutoshader() {
    assert(this.layers.length <= 32, 'a palette holds at most 32 layers');
  }

  /// The layers, addressed by index from the control map.
  final List<TerrainLayer> layers;

  /// What unpainted terrain renders.
  final TerrainAutoshader autoshader;

  /// Bump after mutating [layers] or [autoshader] so the atlas rebuilds.
  int revision = 0;

  int _builtRevision = -1;
  gpu.Texture? _atlas;
  Float32List? _uniformScratch;

  /// The packed albedo atlas, building it if the palette changed.
  @internal
  gpu.Texture atlasTexture() {
    _ensureBuilt();
    return _atlas!;
  }

  /// The TerrainLayers uniform block contents (see the terrain fragment
  /// shader), 66 vec4s.
  @internal
  Float32List uniformData(int regionResolution) {
    _ensureBuilt();
    final block = _uniformScratch!;
    block[64 * 4] = _cos(autoshader.slopeStartDegrees);
    block[64 * 4 + 1] = _cos(autoshader.slopeEndDegrees);
    block[64 * 4 + 2] = autoshader.flatLayer
        .clamp(0, layers.length - 1)
        .toDouble();
    block[64 * 4 + 3] = autoshader.steepLayer
        .clamp(0, layers.length - 1)
        .toDouble();
    block[65 * 4] = regionResolution.toDouble();
    block[65 * 4 + 1] = (_kMipLevels - 1).toDouble();
    return block;
  }

  static double _cos(double degrees) => math.cos(degrees * math.pi / 180.0);

  void _ensureBuilt() {
    if (_builtRevision == revision && _atlas != null) return;
    _builtRevision = revision;

    final count = layers.length.clamp(1, 32);
    final columns = count <= 4 ? count : (count <= 16 ? 4 : 8);
    final rows = (count + columns - 1) ~/ columns;
    final width = columns * _kCellSize;
    final height = rows * _kCellSize;

    final texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      height,
      mipLevelCount: _kMipLevels,
    );

    // Each mip level is composed independently, tile content downsampled
    // then wrap-extended into the (halved) gutter, so no level ever bleeds
    // across cells.
    var levelPixels = <Uint8List>[
      for (final layer in layers) _layerContent(layer),
    ];
    for (var level = 0; level < _kMipLevels; level++) {
      final tile = _kTileSize >> level;
      final pad = _kTilePadding >> level;
      final cell = _kCellSize >> level;
      final levelWidth = columns * cell;
      final levelHeight = rows * cell;
      final atlasPixels = Uint8List(levelWidth * levelHeight * 4);
      for (var i = 0; i < count; i++) {
        final cellX = (i % columns) * cell;
        final cellY = (i ~/ columns) * cell;
        final content = levelPixels[i];
        for (var y = 0; y < cell; y++) {
          final srcY = (y - pad) % tile;
          final wrappedY = srcY < 0 ? srcY + tile : srcY;
          for (var x = 0; x < cell; x++) {
            final srcX = (x - pad) % tile;
            final wrappedX = srcX < 0 ? srcX + tile : srcX;
            final src = (wrappedY * tile + wrappedX) * 4;
            final dst = ((cellY + y) * levelWidth + cellX + x) * 4;
            atlasPixels[dst] = content[src];
            atlasPixels[dst + 1] = content[src + 1];
            atlasPixels[dst + 2] = content[src + 2];
            atlasPixels[dst + 3] = content[src + 3];
          }
        }
      }
      texture.overwrite(ByteData.sublistView(atlasPixels), mipLevel: level);
      if (level + 1 < _kMipLevels) {
        levelPixels = [
          for (final pixels in levelPixels) _downsample(pixels, tile),
        ];
      }
    }
    _atlas = texture;

    // The uniform block: 32 atlas rects, 32 parameter vectors, then the
    // autoshader and dimension rows written per bind.
    final block = _uniformScratch ??= Float32List(66 * 4);
    for (var i = 0; i < 32; i++) {
      final slot = i < count ? i : 0;
      final cellX = (slot % columns) * _kCellSize;
      final cellY = (slot ~/ columns) * _kCellSize;
      block[i * 4] = (cellX + _kTilePadding) / width;
      block[i * 4 + 1] = (cellY + _kTilePadding) / height;
      block[i * 4 + 2] = _kTileSize / width;
      block[i * 4 + 3] = _kTileSize / height;
      final layer = layers[i < count ? i : 0];
      block[(32 + i) * 4] = layer.tiling;
      block[(32 + i) * 4 + 1] = layer.roughness;
      block[(32 + i) * 4 + 2] = layer.metallic;
      block[(32 + i) * 4 + 3] = 0.0;
    }
  }

  /// The layer's content texels at the base tile size, resampled from its
  /// source (or filled with its color).
  Uint8List _layerContent(TerrainLayer layer) {
    final out = Uint8List(_kTileSize * _kTileSize * 4);
    final source = layer.albedoPixels;
    if (source == null || layer.albedoSize <= 0) {
      final r = _srgbByte(layer.color.x);
      final g = _srgbByte(layer.color.y);
      final b = _srgbByte(layer.color.z);
      for (var i = 0; i < out.length; i += 4) {
        out[i] = r;
        out[i + 1] = g;
        out[i + 2] = b;
        out[i + 3] = 255;
      }
      return out;
    }
    final size = layer.albedoSize;
    // Nearest resample to the tile size.
    // TODO(terrain-atlas-resample): box-filter when downsampling large
    // sources.
    for (var y = 0; y < _kTileSize; y++) {
      final srcY = y * size ~/ _kTileSize;
      for (var x = 0; x < _kTileSize; x++) {
        final srcX = x * size ~/ _kTileSize;
        final src = (srcY * size + srcX) * 4;
        final dst = (y * _kTileSize + x) * 4;
        out[dst] = source[src];
        out[dst + 1] = source[src + 1];
        out[dst + 2] = source[src + 2];
        out[dst + 3] = source[src + 3];
      }
    }
    return out;
  }

  static Uint8List _downsample(Uint8List pixels, int size) {
    final half = size ~/ 2;
    final out = Uint8List(half * half * 4);
    for (var y = 0; y < half; y++) {
      for (var x = 0; x < half; x++) {
        final a = ((y * 2) * size + x * 2) * 4;
        final b = a + 4;
        final c = a + size * 4;
        final d = c + 4;
        final dst = (y * half + x) * 4;
        for (var channel = 0; channel < 4; channel++) {
          out[dst + channel] =
              (pixels[a + channel] +
                  pixels[b + channel] +
                  pixels[c + channel] +
                  pixels[d + channel] +
                  2) ~/
              4;
        }
      }
    }
    return out;
  }

  static int _srgbByte(double linearish) =>
      (linearish.clamp(0.0, 1.0) * 255.0).round();
}
