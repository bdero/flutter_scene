/// Packs a terrain palette's textures into two atlases.
///
/// Tiles sit in cells whose gutters wrap their content, so a repeating read
/// never bleeds into its neighbor. The level chain is laid out beside level 0
/// in the same single-level texture, since not every backend can render into a
/// mip level and some devices ignore the ones it has.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/raster_sync.dart'
    show gpuReadyForWorkOutsideFrame;
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/terrain/terrain_palette.dart' show TerrainLayer;
import 'package:scene_3d/src/texture/texture2d.dart';

/// The two packed textures.
typedef TerrainAtlasTextures = ({gpu.Texture albedo, gpu.Texture detail});

/// Where tiles sit in an atlas.
@immutable
class TerrainAtlasLayout {
  /// The layout for [count] tiles of [tile] texels, shrunk to fit a device
  /// that takes textures up to [maxSize].
  factory TerrainAtlasLayout.fit(int count, int tile, int maxSize) {
    if (count <= 0) return const TerrainAtlasLayout._(1, 1, 1, 0, 1);
    final columns = math.sqrt(count).ceil();
    final rows = (count + columns - 1) ~/ columns;
    var size = 64;
    while (size < tile && size < 1024) {
      size *= 2;
    }
    while (true) {
      final layout = TerrainAtlasLayout._(
        columns,
        rows,
        size,
        size ~/ 16,
        (size ~/ 16).bitLength,
      );
      if (size <= 64 || math.max(layout.width, layout.height) <= maxSize) {
        return layout;
      }
      size ~/= 2;
    }
  }

  const TerrainAtlasLayout._(
    this.columns,
    this.rows,
    this.tile,
    this.gutter,
    this.levels,
  );

  /// Cells across and down.
  final int columns, rows;

  /// Texels across a tile, without its gutters.
  final int tile;

  /// Gutter texels on each side of a tile.
  final int gutter;

  /// Levels in the chain. The gutter is one texel in the last.
  final int levels;

  /// Texels across a cell.
  int get cell => tile + 2 * gutter;

  /// Texels across level 0. The other levels stack to its right.
  int get levelWidth => columns * cell;

  /// Texels across the whole texture.
  int get width => levels > 1 ? levelWidth + levelWidth ~/ 2 : levelWidth;

  /// Texels down the whole texture, which is also level 0's.
  int get height => rows * cell;

  /// Where [level] starts in the texture.
  (int x, int y) levelOrigin(int level) =>
      level == 0 ? (0, 0) : (levelWidth, height - (height >> (level - 1)));

  @override
  bool operator ==(Object other) =>
      other is TerrainAtlasLayout &&
      other.columns == columns &&
      other.rows == rows &&
      other.tile == tile &&
      other.gutter == gutter;

  @override
  int get hashCode => Object.hash(columns, rows, tile, gutter);
}

// Bumped when a lost graphics context comes back, whose render targets are
// blank.
int _contextGeneration = 0;
bool _watchingContext = false;

/// Packs the textures of a palette's layers, again only when they change.
class TerrainAtlas {
  /// The current layout.
  TerrainAtlasLayout layout = TerrainAtlasLayout.fit(0, 0, 0);

  TerrainAtlasTextures? _textures;

  /// The packed textures, placeholders while no layer has any.
  TerrainAtlasTextures get textures =>
      _textures ??
      (
        albedo: Material.getWhitePlaceholderTexture(),
        detail: Material.getNormalPlaceholderTexture(),
      );

  List<Object?> _key = const [];
  final Map<int, (int, int)> _cells = {};

  /// The cell of layer [index], or null when it has no textures.
  (int column, int row)? cellOf(int index) => _cells[index];

  /// Packs the first [count] of [layers] into tiles of [tileSize].
  void sync(List<TerrainLayer> layers, int count, int tileSize) {
    // A texture still loading (a render target before its first frame) counts
    // as absent until it lands.
    final slots = <(int, gpu.Texture?, gpu.Texture?, gpu.Texture?, bool)>[];
    final key = <Object?>[tileSize, _contextGeneration];
    for (var i = 0; i < count; i++) {
      final layer = layers[i];
      if (!layer.textured) continue;
      final albedo = layer.albedoTexture?.sampledTexture;
      final normal = layer.normalTexture?.sampledTexture;
      final surface = layer.occlusionRoughnessTexture?.sampledTexture;
      if (albedo == null && normal == null && surface == null) continue;
      slots.add((i, albedo, normal, surface, layer.heightInAlbedoAlpha));
      key
        ..add(i)
        ..add(albedo)
        ..add(normal)
        ..add(surface)
        ..add(layer.heightInAlbedoAlpha);
    }
    if (_sameKey(key)) return;
    // Too early to draw, so the layers show flat until a later sync.
    if (slots.isNotEmpty &&
        (loadedBaseShaderLibrary == null || !gpuReadyForWorkOutsideFrame)) {
      return;
    }
    _key = key;
    _cells.clear();
    layout = TerrainAtlasLayout.fit(
      slots.length,
      tileSize,
      slots.isEmpty ? 0 : gpu.gpuContext.maxTextureSize,
    );
    if (slots.isEmpty) {
      _textures = null;
      return;
    }
    if (!_watchingContext) {
      _watchingContext = true;
      gpu.contextRestoredHooks.add(() => _contextGeneration++);
    }
    for (var slot = 0; slot < slots.length; slot++) {
      _cells[slots[slot].$1] = (slot % layout.columns, slot ~/ layout.columns);
    }
    _textures = (
      albedo: _pack(
        halve: _halveColor,
        draw: (pass) {
          for (var slot = 0; slot < slots.length; slot++) {
            final (_, albedo, _, _, height) = slots[slot];
            _drawTile(
              pass,
              slot,
              mode: _albedo,
              a: Material.whitePlaceholder(albedo),
              keepHeight: height && albedo != null,
            );
          }
        },
      ),
      detail: _pack(
        halve: _halveData,
        draw: (pass) {
          for (var slot = 0; slot < slots.length; slot++) {
            final (_, _, normal, surface, _) = slots[slot];
            _drawTile(
              pass,
              slot,
              mode: _detail,
              a: Material.normalPlaceholder(normal),
              b: Material.whitePlaceholder(surface),
            );
          }
        },
      ),
    );
  }

  bool _sameKey(List<Object?> key) {
    if (key.length != _key.length) return false;
    for (var i = 0; i < key.length; i++) {
      final a = key[i], b = _key[i];
      if (a is gpu.Texture ? !identical(a, b) : a != b) return false;
    }
    return true;
  }

  // Draws level 0, halves it down the chain, then lays the levels out in one
  // texture. A gutter is a whole number of texels at every level, so halving
  // the packed level gives what packing the halved tiles would.
  gpu.Texture _pack({
    required double halve,
    required void Function(gpu.RenderPass pass) draw,
  }) {
    final levels = <gpu.Texture>[];
    for (var level = 0; level < layout.levels; level++) {
      final target = _createTarget(
        layout.levelWidth >> level,
        layout.height >> level,
      );
      _render(target, (pass) {
        if (level == 0) {
          draw(pass);
          return;
        }
        _drawQuad(pass, mode: halve, a: levels.last, repeat: false);
      });
      levels.add(target);
    }
    final atlas = _createTarget(layout.width, layout.height);
    _render(atlas, (pass) {
      for (var level = 0; level < levels.length; level++) {
        final (x, y) = layout.levelOrigin(level);
        final source = levels[level];
        _setRegion(pass, x, y, source.width, source.height);
        _drawQuad(pass, mode: _copy, a: source, repeat: false);
      }
    });
    return atlas;
  }

  void _drawTile(
    gpu.RenderPass pass,
    int slot, {
    required double mode,
    required gpu.Texture a,
    gpu.Texture? b,
    bool keepHeight = false,
  }) {
    final cell = layout.cell;
    _setRegion(
      pass,
      (slot % layout.columns) * cell,
      (slot ~/ layout.columns) * cell,
      cell,
      cell,
    );
    // Runs past 0..1 into the gutters, where the sampler wraps.
    _drawQuad(
      pass,
      mode: mode,
      a: a,
      b: b,
      keepHeight: keepHeight,
      repeat: true,
      scale: cell / layout.tile,
      offset: -layout.gutter / layout.tile,
    );
  }

  static const double _albedo = 0.0;
  static const double _detail = 1.0;
  static const double _halveColor = 2.0;
  static const double _halveData = 3.0;
  static const double _copy = 4.0;

  static gpu.Texture _createTarget(int width, int height) =>
      gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        width,
        height,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      );

  static void _render(
    gpu.Texture target,
    void Function(gpu.RenderPass pass) body,
  ) {
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(
          texture: target,
          loadAction: gpu.LoadAction.clear,
          storeAction: gpu.StoreAction.store,
        ),
      ),
    );
    pass.bindPipeline(resolvePipeline(_vertexShader, _fragmentShader));
    pass.setColorBlendEnable(false);
    pass.setCullMode(gpu.CullMode.none);
    pass.setPrimitiveType(gpu.PrimitiveType.triangle);
    body(pass);
    rendererSubmissions.submit(commandBuffer);
  }

  static void _setRegion(gpu.RenderPass pass, int x, int y, int w, int h) {
    pass.setViewport(gpu.Viewport(x: x, y: y, width: w, height: h));
    pass.setScissor(gpu.Scissor(x: x, y: y, width: w, height: h));
  }

  static void _drawQuad(
    gpu.RenderPass pass, {
    required double mode,
    required gpu.Texture a,
    required bool repeat,
    gpu.Texture? b,
    bool keepHeight = false,
    double scale = 1.0,
    double offset = 0.0,
  }) {
    bindVertexBufferCompat(pass, _quad, 6);
    final info = Float32List(8)
      ..[0] = mode
      ..[1] = keepHeight ? 1.0 : 0.0
      ..[2] = a.width.toDouble()
      ..[3] = a.height.toDouble()
      ..[4] = scale
      ..[5] = scale
      ..[6] = offset
      ..[7] = offset;
    pass.bindUniform(
      _fragmentShader.cachedUniformSlot('TerrainAtlasInfo'),
      uniformTransients.emplace(ByteData.sublistView(info)),
    );
    final sampler = repeat ? _repeat : placeholderSampler;
    pass.bindTexture(
      _fragmentShader.cachedUniformSlot('source_a'),
      a,
      sampler: sampler,
    );
    pass.bindTexture(
      _fragmentShader.cachedUniformSlot('source_b'),
      b ?? Material.getWhitePlaceholderTexture(),
      sampler: b == null ? placeholderSampler : sampler,
    );
    drawCompat(pass, 6);
  }

  static final gpu.SamplerOptions _repeat = const TextureSampling()
      .toSamplerOptions();

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['TerrainAtlasFragment']!;

  static final gpu.BufferView _quad = gpu.BufferView(
    gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    ),
    offsetInBytes: 0,
    lengthInBytes: 6 * 2 * 4,
  );
}
