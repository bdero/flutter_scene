import 'dart:math' as math;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/render_pass_compat.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/render_graph.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';
import 'package:flutter_scene/src/scene_encoder.dart' show resolvePipeline;
import 'package:flutter_scene/src/shaders.dart';
import 'package:vector_math/vector_math.dart';

import 'dart:typed_data';

/// Atlas UV rectangle `(originX, originY, extentX, extentY)` for a light
/// cookie or cloud-shadow mask packed into [LightCookieAtlas].
@internal
class LightCookieTile {
  const LightCookieTile({required this.x, required this.y, required this.size});

  final int x;
  final int y;
  final int size;

  Vector4 uvRect(int atlasWidth, int atlasHeight) => Vector4(
    x / atlasWidth,
    y / atlasHeight,
    size / atlasWidth,
    size / atlasHeight,
  );
}

/// Grid layout for packing active spot light cookie textures and an optional
/// directional cloud shadow mask into one shared `RGBA8` atlas.
@internal
class LightCookieAtlasLayout {
  const LightCookieAtlasLayout({
    required this.width,
    required this.height,
    required this.tileSize,
    required this.tiles,
  });

  final int width;
  final int height;
  final int tileSize;
  final List<LightCookieTile> tiles;

  /// Plans a square-tile grid packing [tileCount] textures at [tileSize]
  /// pixels each (clamped so the atlas never exceeds [maxAtlasDimension]).
  static LightCookieAtlasLayout? plan(
    int tileCount, {
    int tileSize = 256,
    int maxAtlasDimension = 2048,
  }) {
    if (tileCount <= 0) return null;
    final cols = math.sqrt(tileCount).ceil();
    final rows = (tileCount + cols - 1) ~/ cols;
    var size = tileSize;
    while (size > 32 &&
        (cols * size > maxAtlasDimension || rows * size > maxAtlasDimension)) {
      size >>= 1;
    }
    final tiles = <LightCookieTile>[
      for (var i = 0; i < tileCount; i++)
        LightCookieTile(
          x: (i % cols) * size,
          y: (i ~/ cols) * size,
          size: size,
        ),
    ];
    return LightCookieAtlasLayout(
      width: cols * size,
      height: rows * size,
      tileSize: size,
      tiles: tiles,
    );
  }
}

gpu.BufferView? _cookieQuadView;
gpu.BufferView _cookieQuad() {
  return _cookieQuadView ??= () {
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
    return gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: 6 * 2 * 4);
  }();
}

final gpu.SamplerOptions _cookieLinearClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// Packs [sources] (spot cookies and optional directional cloud mask) into one
/// pooled `RGBA8` atlas texture via viewport blits. Returns null when
/// [sources] is empty (zero overhead when no light cookies are bound).
@internal
({gpu.Texture texture, LightCookieAtlasLayout layout})? buildLightCookieAtlas({
  required List<gpu.Texture> sources,
  required TransientTexturePool pool,
  required TransientWriter transientsBuffer,
  int tileSize = 256,
}) {
  final layout = LightCookieAtlasLayout.plan(
    sources.length,
    tileSize: tileSize,
  );
  if (layout == null) return null;

  final atlas = pool.acquire(
    TransientTextureDescriptor.color(
      width: layout.width,
      height: layout.height,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      debugName: 'light_cookie_atlas',
    ),
  );
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final copyShader = baseShaderLibrary['CopyFragment']!;
  final pipeline = resolvePipeline(vertexShader, copyShader);

  final cmd = gpu.gpuContext.createCommandBuffer();
  final pass = cmd.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: atlas, clearValue: Vector4(1, 1, 1, 1)),
    ),
  );
  pass.bindPipeline(pipeline);
  pass.setColorBlendEnable(false);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _cookieQuad(), 6);

  for (var i = 0; i < sources.length; i++) {
    final tile = layout.tiles[i];
    pass.setViewport(
      gpu.Viewport(x: tile.x, y: tile.y, width: tile.size, height: tile.size),
    );
    pass.bindTexture(
      copyShader.cachedUniformSlot('source_texture'),
      sources[i],
      sampler: _cookieLinearClamp,
    );
    drawCompat(pass, 6);
  }
  rendererSubmissions.submit(cmd);
  return (texture: atlas, layout: layout);
}
