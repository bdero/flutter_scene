// ignore_for_file: implementation_imports
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:scene_core/src/base/geometry.dart' show Size2D;
import 'package:scene_world_3d/src/canvas/sprite_2d.dart';
import 'package:scene_world_3d/src/canvas/sprite_atlas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart' show Rect2D;

typedef _Quad = (
  double,
  double,
  double,
  double,
  double,
  double,
  double,
  double,
);

// The quads a sprite lays out, rounded to 1e-6.
List<_Quad> _layout({
  required Rect2D region,
  Size2D? sourceSize,
  ui.Offset offset = ui.Offset.zero,
  bool rotated = false,
  EdgeInsets border = EdgeInsets.zero,
  SpriteDrawMode drawMode = SpriteDrawMode.simple,
  required Vector2 size,
  bool flipX = false,
  bool flipY = false,
}) {
  double r(double v) => (v * 1e6).roundToDouble() / 1e6;
  final quads = <_Quad>[];
  layoutSpriteQuads(
    region: region,
    sourceSize:
        sourceSize ??
        (rotated
            ? Size2D(region.height, region.width)
            : Size2D(region.width, region.height)),
    offset: offset,
    rotated: rotated,
    border: border,
    drawMode: drawMode,
    pivot: Vector2(0.5, 0.5),
    size: size,
    pixelsPerUnit: 100,
    flipX: flipX,
    flipY: flipY,
    emit: (x, y, w, h, ua, va, ub, vb) =>
        quads.add((r(x), r(y), r(w), r(h), r(ua), r(va), r(ub), r(vb))),
  );
  return quads;
}

void main() {
  const region = Rect2D.fromLTWH(10, 20, 30, 40);

  test('a whole region spans the quad, texel rows bottom up', () {
    expect(_layout(region: region, size: Vector2(0.3, 0.4)), [
      (-0.15, -0.2, 0.3, 0.4, 10, 60, 40, 20),
    ]);
  });

  test('a trimmed region sits where it was cut from, mirrored by flips', () {
    const source = Size2D(50, 60);
    const offset = ui.Offset(5, 8);
    // 5 pixels from the left and 60 - 8 - 40 = 12 from the bottom.
    expect(
      _layout(
        region: region,
        sourceSize: source,
        offset: offset,
        size: Vector2(0.5, 0.6),
      ),
      [(-0.2, -0.18, 0.3, 0.4, 10, 60, 40, 20)],
    );
    // Mirrored, the margin on the right (15 pixels) moves to the left and
    // the texels run right to left.
    expect(
      _layout(
        region: region,
        sourceSize: source,
        offset: offset,
        size: Vector2(0.5, 0.6),
        flipX: true,
      ),
      [(-0.1, -0.18, 0.3, 0.4, 40, 60, 10, 20)],
    );
  });

  test('a rotated region walks texel x up the sprite', () {
    // A 30 by 40 sprite stored turned as 40 by 30 texels.
    expect(
      _layout(
        region: const Rect2D.fromLTWH(0, 0, 40, 30),
        rotated: true,
        size: Vector2(0.3, 0.4),
      ),
      [(-0.15, -0.2, 0.3, 0.4, 0, 0, 40, 30)],
    );
  });

  group('slicing', () {
    const square = Rect2D.fromLTWH(0, 0, 30, 30);
    const border = EdgeInsets.all(10);

    test('keeps the border at its pixel size', () {
      final quads = _layout(
        region: square,
        border: border,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.5),
      );
      expect(quads, hasLength(9));
      // The middle stretches between borders 0.1 units wide.
      expect(quads[4], (-0.4, -0.15, 0.8, 0.3, 10, 20, 20, 10));
      expect(quads[0], (-0.5, -0.25, 0.1, 0.1, 0, 30, 10, 20));
    });

    test('shrinks the border when the sprite is smaller than it', () {
      final quads = _layout(
        region: square,
        border: border,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(0.1, 0.1),
      );
      // Only the corners remain, each half their pixel size.
      expect(quads, hasLength(4));
      expect(quads.every((q) => q.$3 == 0.05 && q.$4 == 0.05), isTrue);
    });

    test('tiles the middle, cutting the last tile short', () {
      final quads = _layout(
        region: square,
        border: border,
        drawMode: SpriteDrawMode.tiled,
        size: Vector2(0.75, 0.3),
      );
      final middle = quads.where((q) => q.$2 == -0.05 && q.$4 == 0.1).toList();
      // The left border, 0.55 of middle in tiles of 0.1, then the right
      // border.
      expect(middle.map((q) => q.$3), [
        for (var i = 0; i < 6; i++) 0.1,
        0.05,
        0.1,
      ]);
      expect(middle[6].$5, 10);
      expect(middle[6].$7, 15);
    });

    test('slices a trimmed frame as the untrimmed one, cut to the trim', () {
      // The left 5 pixels were trimmed away, the rest left in place.
      final whole = _layout(
        region: square,
        border: border,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.5),
      );
      final trimmed = _layout(
        region: const Rect2D.fromLTWH(5, 0, 25, 30),
        sourceSize: const Size2D(30, 30),
        offset: const ui.Offset(5, 0),
        border: border,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.5),
      );
      expect(trimmed, hasLength(9));
      for (var i = 0; i < 9; i++) {
        if (i % 3 == 0) {
          // The left column loses its outer half, 5 of its 10 pixels.
          final q = whole[i];
          expect(trimmed[i], (-0.45, q.$2, 0.05, q.$4, 5, q.$6, q.$7, q.$8));
        } else {
          expect(trimmed[i], whole[i]);
        }
      }
    });

    test('slices a rotated frame where the unrotated one goes', () {
      final upright = _layout(
        region: square,
        border: border,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.5),
      );
      final turned = _layout(
        region: square,
        rotated: true,
        border: border,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.5),
      );
      expect(
        turned.map((q) => (q.$1, q.$2, q.$3, q.$4)),
        upright.map((q) => (q.$1, q.$2, q.$3, q.$4)),
      );
      // The bottom-left corner's texels, walking x up the sprite: the
      // turned texture holds the sprite's bottom row in its left column.
      expect(turned[0], (-0.5, -0.25, 0.1, 0.1, 0, 0, 10, 10));
    });

    test('mirrors an uneven border with the sprite', () {
      const uneven = EdgeInsets.fromLTRB(10, 0, 5, 0);
      final plain = _layout(
        region: square,
        border: uneven,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.3),
      );
      final flipped = _layout(
        region: square,
        border: uneven,
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1.0, 0.3),
        flipX: true,
      );
      expect(flipped, [
        for (final q in plain)
          (
            ((-q.$1 - q.$3) * 1e6).roundToDouble() / 1e6,
            q.$2,
            q.$3,
            q.$4,
            q.$7,
            q.$6,
            q.$5,
            q.$8,
          ),
      ]);
    });
  });

  test('reads frames as TexturePacker and Aseprite write them', () {
    final trimmed = readSpriteFrameJson({
      'frame': {'x': 2, 'y': 4, 'w': 30, 'h': 40},
      'rotated': true,
      'trimmed': true,
      'spriteSourceSize': {'x': 5, 'y': 8, 'w': 30, 'h': 40},
      'sourceSize': {'w': 50, 'h': 60},
      'pivot': {'x': 0.25, 'y': 0.75},
    });
    // Stored turned, so the region swaps the frame's size.
    expect(trimmed.region, const Rect2D.fromLTWH(2, 4, 40, 30));
    expect(trimmed.rotated, isTrue);
    expect(trimmed.sourceSize, const Size2D(50, 60));
    expect(trimmed.offset, const ui.Offset(5, 8));
    // The pivot's y is flipped up.
    expect(trimmed.pivot, Vector2(0.25, 0.25));

    final sliced = readSpriteFrameJson({
      'frame': {'x': 0, 'y': 0, 'w': 30, 'h': 30},
      'scale9Borders': {'x': 10, 'y': 8, 'w': 12, 'h': 16},
    });
    expect(sliced.border, const EdgeInsets.fromLTRB(10, 8, 8, 6));
    expect(sliced.pivot, isNull);
  });

  group('texel under a point', () {
    ui.Offset? texel(
      Vector2 point, {
      required Rect2D region,
      Size2D? sourceSize,
      ui.Offset offset = ui.Offset.zero,
      bool rotated = false,
      EdgeInsets border = EdgeInsets.zero,
      SpriteDrawMode drawMode = SpriteDrawMode.simple,
      required Vector2 size,
      bool flipX = false,
    }) => spriteTexelAt(
      point,
      region: region,
      sourceSize:
          sourceSize ??
          (rotated
              ? Size2D(region.height, region.width)
              : Size2D(region.width, region.height)),
      offset: offset,
      rotated: rotated,
      border: border,
      drawMode: drawMode,
      pivot: Vector2(0.5, 0.5),
      size: size,
      pixelsPerUnit: 100,
      flipX: flipX,
      flipY: false,
    );

    test('maps through the region, flips and trims', () {
      // The top-left quarter of a 30 by 40 region at (10, 20).
      expect(
        texel(Vector2(-0.075, 0.1), region: region, size: Vector2(0.3, 0.4)),
        const ui.Offset(17.5, 30),
      );
      expect(
        texel(
          Vector2(-0.075, 0.1),
          region: region,
          size: Vector2(0.3, 0.4),
          flipX: true,
        ),
        const ui.Offset(32.5, 30),
      );
      // A trimmed margin shows nothing.
      expect(
        texel(
          Vector2(-0.24, 0.29),
          region: region,
          sourceSize: const Size2D(50, 60),
          offset: const ui.Offset(5, 8),
          size: Vector2(0.5, 0.6),
        ),
        isNull,
      );
    });

    test('follows a rotated frame', () {
      // The sprite's top-left texel of a 30 by 40 sprite stored turned as 40
      // by 30: source (0, 0) is stored at (39, 0).
      final t = texel(
        Vector2(-0.149, 0.199),
        region: const Rect2D.fromLTWH(0, 0, 40, 30),
        rotated: true,
        size: Vector2(0.3, 0.4),
      )!;
      expect(t.dx.floor(), 39);
      expect(t.dy.floor(), 0);
    });

    test('keeps a sliced border at its texels', () {
      // A point 0.05 units in from a 1 by 0.5 sprite's left edge lies in a
      // 10 pixel border, halfway across it.
      final t = texel(
        Vector2(-0.45, 0),
        region: const Rect2D.fromLTWH(0, 0, 30, 30),
        border: const EdgeInsets.all(10),
        drawMode: SpriteDrawMode.sliced,
        size: Vector2(1, 0.5),
      )!;
      expect(t.dx, closeTo(5, 1e-4));
      expect(t.dy, closeTo(15, 1e-4));
    });
  });

  test('an alpha mask reads its texels and clamps to its edges', () {
    final mask = AlphaMask(2, 2, Uint8List.fromList([0, 255, 128, 64]));
    expect(mask.alphaAt(1, 0), 1);
    expect(mask.alphaAt(0, 1), closeTo(0.502, 1e-3));
    expect(mask.alphaAt(5, 5), closeTo(0.251, 1e-3));
    expect(mask.alphaAt(-1, -1), 0);
  });
}
