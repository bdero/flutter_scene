/// The terrain layer palette, up to 32 surfaces painted onto the ground.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/terrain/terrain_atlas.dart';
import 'package:scene3d/src/texture/texture2d.dart';

/// The most layers a [TerrainPalette] shades.
const int kMaxTerrainLayers = 32;

/// One terrain layer, a tiling surface painted onto terrain by its index in
/// [TerrainPalette.layers].
///
/// Every field can change at any time and shows on the next frame.
///
/// ```dart
/// final cobbles = TerrainLayer(
///   name: 'Cobbles',
///   albedoTexture: await Texture2D.fromAsset('assets/cobbles.png'),
///   normalTexture: await Texture2D.fromAsset(
///     'assets/cobbles_normal.png',
///     content: TextureContent.normal,
///   ),
///   heightInAlbedoAlpha: true,
///   tiling: 0.5,
/// );
/// ```
/// {@category Terrain}
class TerrainLayer {
  /// Creates a layer. One without textures renders [color].
  TerrainLayer({
    this.name = '',
    Vector4? color,
    this.albedoTexture,
    this.normalTexture,
    this.occlusionRoughnessTexture,
    this.heightInAlbedoAlpha = false,
    this.wallProjection = false,
    this.tiling = 0.25,
    this.roughness = 1.0,
    this.metallic = 0.0,
    this.normalScale = 1.0,
  }) : color = color ?? Vector4(1.0, 1.0, 1.0, 1.0);

  /// A display name for tooling.
  String name;

  /// Linear RGB, multiplied with [albedoTexture].
  Vector4 color;

  /// The sRGB surface color. Its contents are read once, when the texture is
  /// assigned.
  TextureSource? albedoTexture;

  /// A tangent-space normal map, as glTF stores them.
  TextureSource? normalTexture;

  /// Ambient occlusion in red and roughness in green, as glTF packs them.
  TextureSource? occlusionRoughnessTexture;

  /// Whether the alpha of [albedoTexture] is a height, 1 at the top. Where two
  /// layers meet the taller texels win, so stones stand out of the dirt around
  /// them (see [TerrainPalette.heightBlend]).
  bool heightInAlbedoAlpha;

  /// Whether steep ground takes the textures from the side, so they do not
  /// stretch down a cliff. Costs up to three times the texture reads there.
  bool wallProjection;

  /// Texture repeats per unit.
  double tiling;

  /// Perceptual roughness, multiplied with [occlusionRoughnessTexture].
  double roughness;

  /// Metalness.
  double metallic;

  /// The strength of [normalTexture].
  double normalScale;

  /// Whether any texture is assigned.
  @internal
  bool get textured =>
      albedoTexture != null ||
      normalTexture != null ||
      occlusionRoughnessTexture != null;
}

/// The slope rule that picks layers for ground nobody has painted.
/// {@category Terrain}
class TerrainAutoshader {
  /// Creates the rule.
  TerrainAutoshader({
    this.flatLayer = 0,
    this.steepLayer = 1,
    this.slopeStartDegrees = 30.0,
    this.slopeEndDegrees = 55.0,
  });

  /// The layer flat ground takes.
  int flatLayer;

  /// The layer steep ground takes.
  int steepLayer;

  /// The slope where the steep layer starts blending in.
  double slopeStartDegrees;

  /// The slope where the steep layer has taken over.
  double slopeEndDegrees;

  /// How much of the steep layer ground whose normal has [normalY] takes, 0 to
  /// 1. The terrain shader computes the same.
  @internal
  double steepness(double normalY) {
    final (start, end) = cosines;
    final t = ((normalY - end) / (start - end)).clamp(0.0, 1.0);
    return 1.0 - t * t * (3.0 - 2.0 * t);
  }

  /// The slope limits as normal heights, kept apart so the blend between them
  /// is defined.
  @internal
  (double start, double end) get cosines {
    final start = math.cos(slopeStartDegrees * math.pi / 180.0);
    final end = math.cos(slopeEndDegrees * math.pi / 180.0);
    return (start, math.min(end, start - 1e-3));
  }
}

/// The layers a terrain is shaded with, plus the rule for unpainted ground.
/// Terrains can share one.
/// {@category Terrain}
class TerrainPalette {
  /// Creates a palette. An empty [layers] gets grass and rock, so terrain
  /// renders before anyone authors layers.
  TerrainPalette({
    List<TerrainLayer>? layers,
    TerrainAutoshader? autoshader,
    this.tileSize = 512,
    this.heightBlend = 6.0,
  }) : layers = layers != null && layers.isNotEmpty
           ? List.of(layers)
           : [
               TerrainLayer(
                 name: 'Grass',
                 color: Vector4(0.10, 0.20, 0.04, 1.0),
                 roughness: 0.95,
               ),
               TerrainLayer(
                 name: 'Rock',
                 color: Vector4(0.18, 0.16, 0.14, 1.0),
                 roughness: 0.9,
               ),
             ],
       autoshader = autoshader ?? TerrainAutoshader();

  /// The layers, addressed by index from painted ground. Only the first
  /// [kMaxTerrainLayers] can be painted.
  final List<TerrainLayer> layers;

  /// What unpainted ground renders.
  final TerrainAutoshader autoshader;

  /// Texels across each layer's textures once packed, a power of two from 64
  /// to 1024. The packed textures take about
  /// `15 * tileSize * tileSize` bytes a textured layer.
  int tileSize;

  /// How strongly [TerrainLayer.heightInAlbedoAlpha] decides which layer shows
  /// where two meet. 0 cross-fades them.
  double heightBlend;

  final TerrainAtlas _atlas = TerrainAtlas();

  /// The floats of the shader's `TerrainInfo` block.
  @internal
  static const int infoFloatCount = (kMaxTerrainLayers * 3 + 4) * 4;

  /// Where the region's own row starts in [info].
  @internal
  static const int regionInfoOffset = (kMaxTerrainLayers * 3 + 3) * 4;

  /// The shader's `TerrainInfo` block, apart from the region row. Current as
  /// of the last [sync].
  @internal
  final Float32List info = Float32List(infoFloatCount);

  /// The packed layer textures. Current as of the last [sync].
  @internal
  TerrainAtlasTextures get textures => _atlas.textures;

  /// Brings the packed textures and [info] up to date with the fields. Cheap
  /// when no texture changed. Must run outside a render pass.
  @internal
  void sync() {
    final count = math.min(layers.length, kMaxTerrainLayers);
    _atlas.sync(layers, count, tileSize);
    for (var i = 0; i < count; i++) {
      final layer = layers[i];
      final cell = _atlas.cellOf(i);
      var o = i * 4;
      info[o] = cell == null ? 0.0 : cell.$1.toDouble();
      info[o + 1] = cell == null ? 0.0 : cell.$2.toDouble();
      info[o + 2] = layer.tiling;
      info[o + 3] = cell == null ? 0.0 : 1.0;
      o += kMaxTerrainLayers * 4;
      info[o] = layer.color.x;
      info[o + 1] = layer.color.y;
      info[o + 2] = layer.color.z;
      info[o + 3] = layer.wallProjection ? 1.0 : 0.0;
      o += kMaxTerrainLayers * 4;
      info[o] = layer.roughness;
      info[o + 1] = layer.metallic;
      info[o + 2] = layer.normalScale;
    }
    // Ground painted with a layer the palette no longer has takes the first.
    for (var i = count; i < kMaxTerrainLayers; i++) {
      for (var block = 0; block < 3; block++) {
        final o = (block * kMaxTerrainLayers + i) * 4;
        final first = block * kMaxTerrainLayers * 4;
        for (var c = 0; c < 4; c++) {
          info[o + c] = count == 0 ? 0.5 : info[first + c];
        }
      }
    }
    final layout = _atlas.layout;
    var o = kMaxTerrainLayers * 3 * 4;
    info[o] = 1.0 / layout.width;
    info[o + 1] = 1.0 / layout.height;
    info[o + 2] = layout.tile.toDouble();
    info[o + 3] = layout.gutter.toDouble();
    info[o + 4] = layout.levelWidth.toDouble();
    info[o + 5] = layout.height.toDouble();
    info[o + 6] = (layout.levels - 1).toDouble();
    info[o + 7] = heightBlend;
    o += 8;
    final (start, end) = autoshader.cosines;
    final last = math.max(count - 1, 0);
    info[o] = start;
    info[o + 1] = end;
    info[o + 2] = autoshader.flatLayer.clamp(0, last).toDouble();
    info[o + 3] = autoshader.steepLayer.clamp(0, last).toDouble();
  }
}
