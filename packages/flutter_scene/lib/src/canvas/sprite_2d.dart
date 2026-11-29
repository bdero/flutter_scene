import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/canvas/canvas_layer.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/material/material_blending.dart';
import 'package:vector_math/vector_math.dart';

/// Draws a region of a texture as a quad on its node's XY plane, in its
/// canvas layer's order.
///
/// It stands [size] units large, by default the region's pixels over
/// [pixelsPerUnit], with [pivot] (fractions of the size from the bottom
/// left, y up) at the node's origin.
///
/// {@category 2D}
// TODO(sprite2d-atlas): take an atlas frame carrying the region, pivot,
// trim and nine-slice borders.
class Sprite2D extends CanvasDrawable {
  /// Creates a sprite showing [region] of [texture] (in texels, top-left
  /// origin), or all of it.
  Sprite2D(
    this.texture, {
    ui.Rect? region,
    Vector2? pivot,
    this.size,
    this.pixelsPerUnit,
    Vector4? color,
    this.flipX = false,
    this.flipY = false,
    this.filter = CanvasFilter.linear,
    this.straightAlpha = false,
    this.blending = MaterialBlending.normal,
  }) : region =
           region ??
           ui.Rect.fromLTWH(
             0,
             0,
             texture.width.toDouble(),
             texture.height.toDouble(),
           ),
       pivot = pivot ?? Vector2(0.5, 0.5),
       color = color ?? Vector4(1, 1, 1, 1);

  /// The texture drawn from.
  gpu.Texture texture;

  /// The texels shown, top-left origin.
  ui.Rect region;

  /// The point at the node's origin, as fractions of [size] from the bottom
  /// left.
  Vector2 pivot;

  /// The size in units, or null for the region's pixels over
  /// [pixelsPerUnit].
  Vector2? size;

  /// Pixels per unit, or null for [Camera2D.defaultPixelsPerUnit].
  double? pixelsPerUnit;

  /// Straight-alpha RGBA multiplied into the texels.
  Vector4 color;

  /// Mirrors the region horizontally.
  bool flipX;

  /// Mirrors the region vertically.
  bool flipY;

  /// How the texture is sampled.
  CanvasFilter filter;

  /// Whether [texture] holds straight rather than premultiplied alpha.
  bool straightAlpha;

  /// How the sprite combines with what its layer has drawn behind it.
  MaterialBlending blending;

  /// The size in effect, in units.
  Vector2 get effectiveSize {
    final explicit = size;
    if (explicit != null) return explicit;
    final ppu = pixelsPerUnit ?? Camera2D.defaultPixelsPerUnit;
    return Vector2(region.width / ppu, region.height / ppu);
  }

  // The quad's bottom-left corner and size in local units.
  ({double x, double y, double width, double height}) _localQuad() {
    final explicit = size;
    final ppu = pixelsPerUnit ?? Camera2D.defaultPixelsPerUnit;
    final width = explicit?.x ?? region.width / ppu;
    final height = explicit?.y ?? region.height / ppu;
    return (
      x: -pivot.x * width,
      y: -pivot.y * height,
      width: width,
      height: height,
    );
  }

  /// Covers its whole quad, transparent texels included.
  // TODO(canvas-pick-alpha): an option to skip texels below an alpha
  // threshold, from a CPU copy of the region's alpha.
  @override
  bool hitTest(Vector2 localPosition) {
    final quad = _localQuad();
    final u = (localPosition.x - quad.x) / quad.width;
    final v = (localPosition.y - quad.y) / quad.height;
    return u >= 0 && u <= 1 && v >= 0 && v <= 1;
  }

  @override
  @internal
  void writeRecords(QuadRecordList records, Matrix4 toLayer, Vector4 modulate) {
    final (x: x0, y: y0, :width, :height) = _localQuad();
    final m = toLayer.storage;
    final tw = texture.width.toDouble();
    final th = texture.height.toDouble();
    final left = region.left / tw;
    final right = region.right / tw;
    // The bottom-left corner samples the region's bottom row.
    final bottom = region.bottom / th;
    final top = region.top / th;
    // The quad's edges and bottom-left corner in layer space.
    records.add(
      texture: texture,
      filter: filter,
      blendMode: ui.BlendMode.srcOver,
      hasScissor: false,
      axX: m[0] * width,
      axY: m[1] * width,
      ayX: m[4] * height,
      ayY: m[5] * height,
      originX: m[0] * x0 + m[4] * y0 + m[12],
      originY: m[1] * x0 + m[5] * y0 + m[13],
      u0: flipX ? right : left,
      v0: flipY ? top : bottom,
      u1: flipX ? left : right,
      v1: flipY ? bottom : top,
      r: color.x * modulate.x,
      g: color.y * modulate.y,
      b: color.z * modulate.z,
      a: color.w * modulate.w,
      flags: straightAlpha ? kQuadFlagStraightAlpha : 0,
      // Normal blending is source over, so it shares runs with other content.
      blending: blending == MaterialBlending.normal ? null : blending,
    );
  }
}
