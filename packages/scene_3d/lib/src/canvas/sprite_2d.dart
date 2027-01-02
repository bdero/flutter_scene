import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_3d/src/canvas/canvas_layer.dart';
import 'package:scene_3d/src/canvas/material_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show kCanvasItemFloats;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

/// One sprite's place in a texture atlas: the texels it occupies, the size it
/// had before its transparent margins were trimmed away, and how it is
/// stored, pivoted and sliced.
///
/// {@category 2D}
final class SpriteFrame {
  /// Creates a frame of [region] in [texture] (texels, top-left origin, as
  /// stored).
  ///
  /// [sourceSize] is the untrimmed size in pixels, by default the region's
  /// own (swapped when [rotated]). [offset] is where the trimmed region's top
  /// left sits inside it, y down. [rotated] means the region holds the sprite
  /// turned a quarter clockwise, as atlas packers store it to fit. [pivot] is
  /// the point at the node's origin, as fractions of [sourceSize] from the
  /// bottom left. [border] marks the edges [SpriteDrawMode.sliced] and
  /// [SpriteDrawMode.tiled] keep from stretching, in pixels.
  SpriteFrame(
    this.texture, {
    required this.region,
    Size2D? sourceSize,
    Vector2? offset,
    this.rotated = false,
    Vector2? pivot,
    this.border = EdgeInsets2D.zero,
    this.name,
  }) : sourceSize =
           sourceSize ??
           (rotated
               ? Size2D(region.height, region.width)
               : Size2D(region.width, region.height)),
       offset = offset?.clone() ?? Vector2.zero(),
       pivot = pivot ?? Vector2(0.5, 0.5);

  /// The atlas texture.
  final gpu.Texture texture;

  /// The texels the sprite occupies as stored, top-left origin.
  final Rect2D region;

  /// The sprite's untrimmed size in pixels.
  final Size2D sourceSize;

  /// The trimmed region's top left inside [sourceSize], y down.
  final Vector2 offset;

  /// Whether [region] holds the sprite turned a quarter clockwise.
  final bool rotated;

  /// The point at the node's origin, as fractions of [sourceSize] from the
  /// bottom left.
  final Vector2 pivot;

  /// The edges kept from stretching by [SpriteDrawMode.sliced] and
  /// [SpriteDrawMode.tiled], in pixels of the untrimmed source.
  final EdgeInsets2D border;

  /// The frame's name in its atlas, if any.
  final String? name;

  /// The trimmed region's size, unrotated.
  Size2D get trimmedSize => rotated
      ? Size2D(region.height, region.width)
      : Size2D(region.width, region.height);

  /// Whether trimming removed any margin.
  bool get trimmed =>
      offset.x != 0 || offset.y != 0 || trimmedSize != sourceSize;
}

/// How [Sprite2D] fills its [Sprite2D.size].
///
/// {@category 2D}
enum SpriteDrawMode {
  /// Stretches the whole frame.
  simple,

  /// Keeps the frame's border at its pixel size and stretches the middle,
  /// for panels and buttons (nine-slice).
  sliced,

  /// Keeps the border and repeats the middle and edges at their pixel size,
  /// cutting the last repetition short.
  tiled,
}

/// Draws a region of a texture as a quad on its node's XY plane, in its
/// canvas layer's order.
///
/// It stands [size] units large, by default the frame's pixels over
/// [pixelsPerUnit], with [pivot] (fractions of the size from the bottom
/// left, y up) at the node's origin. A [frame] from an atlas brings its
/// trim, rotation, pivot and border, and [drawMode] slices or tiles it.
///
/// {@category 2D}
class Sprite2D extends CanvasDrawable {
  /// Creates a sprite showing [region] of [texture] (in texels, top-left
  /// origin), or all of it.
  Sprite2D(
    this.texture, {
    Rect2D? region,
    Vector2? pivot,
    this.size,
    this.pixelsPerUnit,
    Vector4? color,
    this.flipX = false,
    this.flipY = false,
    this.filter = CanvasFilter.linear,
    this.straightAlpha = false,
    this.blending = MaterialBlending.normal,
    this.drawMode = SpriteDrawMode.simple,
    EdgeInsets2D border = EdgeInsets2D.zero,
  }) : region =
           region ??
           Rect2D.fromLTWH(
             0,
             0,
             texture.width.toDouble(),
             texture.height.toDouble(),
           ),
       pivot = pivot ?? Vector2(0.5, 0.5),
       color = color ?? Vector4(1, 1, 1, 1),
       _border = border;

  /// Creates a sprite showing [frame], with its pivot unless [pivot] is
  /// given.
  Sprite2D.frame(
    SpriteFrame frame, {
    Vector2? pivot,
    this.size,
    this.pixelsPerUnit,
    Vector4? color,
    this.flipX = false,
    this.flipY = false,
    this.filter = CanvasFilter.linear,
    this.straightAlpha = false,
    this.blending = MaterialBlending.normal,
    this.drawMode = SpriteDrawMode.simple,
  }) : texture = frame.texture,
       region = frame.region,
       pivot = pivot ?? frame.pivot.clone(),
       color = color ?? Vector4(1, 1, 1, 1),
       _frame = frame;

  /// The texture drawn from.
  gpu.Texture texture;

  /// The texels shown, top-left origin.
  Rect2D region;

  /// The atlas frame shown, or null for [region] of [texture] as is.
  ///
  /// Setting one takes its texture, region and pivot.
  SpriteFrame? get frame => _frame;
  SpriteFrame? _frame;
  set frame(SpriteFrame? value) {
    _frame = value;
    if (value == null) return;
    texture = value.texture;
    region = value.region;
    pivot = value.pivot.clone();
  }

  /// The point at the node's origin, as fractions of [size] from the bottom
  /// left.
  Vector2 pivot;

  /// The size in units, or null for the frame's pixels over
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

  /// The material the sprite draws with, or null for none. See [Material2D].
  ///
  /// Setting another material starts its per-item values at zero (see
  /// [setInstanceAttribute]).
  Material2D? get material => _material;
  Material2D? _material;
  set material(Material2D? value) {
    if (identical(value, _material)) return;
    _material = value;
    _itemValues = null;
  }

  // The per-item values the sprite's quads carry for [material], or null
  // for zeros.
  Float32List? _itemValues;

  /// Sets this sprite's value for [name], one of the per-item values
  /// [material]'s `.fmat` declares under `instance_attributes`. [value] is a
  /// `num` for a `float`, or the matching [Vector2], `Vector3` or [Vector4].
  ///
  /// Sprites that share a material and differ only in these values still
  /// draw in one batch. A value never set is zero.
  ///
  /// Throws a [StateError] with no material set, and an [ArgumentError]
  /// when the material declares no such value or [value] is not of its
  /// type.
  void setInstanceAttribute(String name, Object value) {
    final material = _material;
    if (material == null) {
      throw StateError('Set Sprite2D.material before its instance attributes.');
    }
    material.writeInstanceAttribute(
      _itemValues ??= Float32List(kCanvasItemFloats),
      name,
      value,
    );
  }

  /// How the sprite fills [size].
  SpriteDrawMode drawMode;

  /// The edges [drawMode] keeps from stretching, in pixels: the frame's
  /// border when there is a frame.
  EdgeInsets2D get border => _frame?.border ?? _border;
  EdgeInsets2D _border = EdgeInsets2D.zero;
  set border(EdgeInsets2D value) => _border = value;

  Size2D get _sourceSize =>
      _frame?.sourceSize ?? Size2D(region.width, region.height);

  double get _ppu => pixelsPerUnit ?? Camera2D.defaultPixelsPerUnit;

  /// The size in effect, in units.
  Vector2 get effectiveSize {
    final explicit = size;
    if (explicit != null) return explicit;
    final source = _sourceSize;
    return Vector2(source.width / _ppu, source.height / _ppu);
  }

  // The untrimmed quad's bottom-left corner and size in local units.
  ({double x, double y, double width, double height}) _localQuad() {
    final size = effectiveSize;
    return (
      x: -pivot.x * size.x,
      y: -pivot.y * size.y,
      width: size.x,
      height: size.y,
    );
  }

  /// The alpha of [texture]'s texels, which picks test against so they
  /// pass through transparent pixels, or null to pick the whole quad.
  AlphaMask? hitMask;

  /// The alpha at or above which a texel picks, with a [hitMask].
  double hitAlphaThreshold = 0.5;

  /// Covers its untrimmed quad, or with a [hitMask], only the texels at
  /// least [hitAlphaThreshold] opaque.
  @override
  bool hitTest(Vector2 localPosition) {
    final quad = _localQuad();
    final u = (localPosition.x - quad.x) / quad.width;
    final v = (localPosition.y - quad.y) / quad.height;
    if (u < 0 || u > 1 || v < 0 || v > 1) return false;
    final mask = hitMask;
    if (mask == null) return true;
    final texel = spriteTexelAt(
      localPosition,
      region: region,
      sourceSize: _sourceSize,
      offset: _frame?.offset ?? Vector2.zero(),
      rotated: _frame?.rotated ?? false,
      border: border,
      drawMode: drawMode,
      pivot: pivot,
      size: effectiveSize,
      pixelsPerUnit: _ppu,
      flipX: flipX,
      flipY: flipY,
    );
    return texel != null &&
        mask.alphaAt(texel.x.floor(), texel.y.floor()) >= hitAlphaThreshold;
  }

  // What the records were last written from, compared field by field since
  // the vectors can change in place.
  final List<Object?> _writtenRefs = List.filled(8, null);
  final Float64List _writtenValues = Float64List(13 + kCanvasItemFloats);
  final List<Object?> _currentRefs = List.filled(8, null);
  final Float64List _currentValues = Float64List(13 + kCanvasItemFloats);
  bool _written = false;

  void _snapshot(List<Object?> refs, Float64List values) {
    refs
      ..[0] = texture
      ..[1] = _frame
      ..[2] = region
      ..[3] = filter
      ..[4] = blending
      ..[5] = drawMode
      ..[6] = border
      ..[7] = material;
    final size = this.size;
    values
      ..[0] = pivot.x
      ..[1] = pivot.y
      ..[2] = size?.x ?? -1
      ..[3] = size?.y ?? -1
      ..[4] = _ppu
      ..[5] = color.x
      ..[6] = color.y
      ..[7] = color.z
      ..[8] = color.w
      ..[9] = straightAlpha ? 1 : 0
      ..[10] = flipX ? 1 : 0
      ..[11] = flipY ? 1 : 0
      ..[12] = size == null ? 0 : 1;
    final items = _itemValues;
    for (var i = 0; i < kCanvasItemFloats; i++) {
      values[13 + i] = items == null ? 0 : items[i];
    }
  }

  @override
  @internal
  bool get recordsChanged {
    if (!_written) return true;
    _snapshot(_currentRefs, _currentValues);
    // The texture and frame by identity, the rest by value.
    if (!identical(_currentRefs[0], _writtenRefs[0]) ||
        !identical(_currentRefs[1], _writtenRefs[1])) {
      return true;
    }
    for (var i = 2; i < _currentRefs.length; i++) {
      if (_currentRefs[i] != _writtenRefs[i]) return true;
    }
    for (var i = 0; i < _currentValues.length; i++) {
      if (_currentValues[i] != _writtenValues[i]) return true;
    }
    return false;
  }

  @override
  @internal
  void recordsWritten() {
    _snapshot(_writtenRefs, _writtenValues);
    _written = true;
  }

  @override
  @internal
  void writeRecords(QuadRecordList records, Matrix4 toLayer, Vector4 modulate) {
    final frame = _frame;
    final m = toLayer.storage;
    final tw = texture.width.toDouble();
    final th = texture.height.toDouble();
    final rotated = frame?.rotated ?? false;
    final r = color.x * modulate.x;
    final g = color.y * modulate.y;
    final b = color.z * modulate.z;
    final a = color.w * modulate.w;
    final flags = straightAlpha ? kQuadFlagStraightAlpha : 0;
    // Normal blending is source over, so it shares runs with other content.
    // A material's own blending wins over the sprite's.
    final runBlending =
        material?.blending ??
        (blending == MaterialBlending.normal ? null : blending);
    final drawnWith = records.material;
    final drawnValues = records.itemValues;
    records
      ..material = material
      ..itemValues = _itemValues;
    layoutSpriteQuads(
      region: region,
      sourceSize: _sourceSize,
      offset: frame?.offset ?? Vector2.zero(),
      rotated: rotated,
      border: border,
      drawMode: drawMode,
      pivot: pivot,
      size: effectiveSize,
      pixelsPerUnit: _ppu,
      flipX: flipX,
      flipY: flipY,
      emit: (x, y, width, height, ua, va, ub, vb) {
        // The local edges and bottom-left corner in layer space.
        var axX = m[0] * width, axY = m[1] * width;
        var ayX = m[4] * height, ayY = m[5] * height;
        // A rotated frame's first texel axis walks the sprite's height.
        if (rotated) (axX, axY, ayX, ayY) = (ayX, ayY, axX, axY);
        records.add(
          texture: texture,
          filter: filter,
          blendMode: BlendMode2D.srcOver,
          hasScissor: false,
          axX: axX,
          axY: axY,
          ayX: ayX,
          ayY: ayY,
          originX: m[0] * x + m[4] * y + m[12],
          originY: m[1] * x + m[5] * y + m[13],
          u0: ua / tw,
          v0: va / th,
          u1: ub / tw,
          v1: vb / th,
          r: r,
          g: g,
          b: b,
          a: a,
          flags: flags,
          blending: runBlending,
        );
      },
    );
    records
      ..material = drawnWith
      ..itemValues = drawnValues;
  }
}

/// Lays out the quads a sprite draws, calling [emit] for each with its
/// bottom-left corner and size in local units and the texels (in pixels of
/// the texture, top-left origin) at its record's origin corner (ua, va) and
/// opposite corner (ub, vb).
///
/// For a [rotated] frame the record's first edge runs up the quad and its
/// second along it, since the texture holds the sprite turned a quarter
/// clockwise; the texels follow that order.
@internal
void layoutSpriteQuads({
  required Rect2D region,
  required Size2D sourceSize,
  required Vector2 offset,
  required bool rotated,
  required EdgeInsets2D border,
  required SpriteDrawMode drawMode,
  required Vector2 pivot,
  required Vector2 size,
  required double pixelsPerUnit,
  required bool flipX,
  required bool flipY,
  required void Function(
    double x,
    double y,
    double width,
    double height,
    double ua,
    double va,
    double ub,
    double vb,
  )
  emit,
}) {
  final quadX = -pivot.x * size.x;
  final quadY = -pivot.y * size.y;
  // Writes the local quad from (x, y), showing the part of the trimmed
  // region from (u0, v0) to (u1, v1) as fractions from its bottom left, y
  // up.
  void quad(
    double x,
    double y,
    double width,
    double height,
    double u0,
    double v0,
    double u1,
    double v1,
  ) {
    if (rotated) {
      // Texel x grows up the sprite and texel y along it.
      emit(
        x,
        y,
        width,
        height,
        region.left + v0 * region.width,
        region.top + u0 * region.height,
        region.left + v1 * region.width,
        region.top + u1 * region.height,
      );
    } else {
      // Texel y grows down from the region's bottom row.
      emit(
        x,
        y,
        width,
        height,
        region.left + u0 * region.width,
        region.bottom - v0 * region.height,
        region.left + u1 * region.width,
        region.bottom - v1 * region.height,
      );
    }
  }

  // The trimmed region inside the untrimmed source, as fractions from its
  // bottom left, y up.
  final sw = sourceSize.width, sh = sourceSize.height;
  final trimmed = rotated
      ? Size2D(region.height, region.width)
      : Size2D(region.width, region.height);
  final tu0 = offset.x / sw, tu1 = (offset.x + trimmed.width) / sw;
  final tv0 = (sh - offset.y - trimmed.height) / sh;
  final tv1 = (sh - offset.y) / sh;
  // Shows the part of the untrimmed source from (u0, v0) to (u1, v1), as
  // fractions from its bottom left, y up, on the local rect from (x, y)
  // relative to the quad's corner: clipped to the trimmed region, then
  // mirrored by the flips.
  void piece(
    double x,
    double y,
    double width,
    double height,
    double u0,
    double v0,
    double u1,
    double v1,
  ) {
    final cu0 = math.max(u0, tu0), cu1 = math.min(u1, tu1);
    final cv0 = math.max(v0, tv0), cv1 = math.min(v1, tv1);
    if (cu1 - cu0 <= 1e-9 || cv1 - cv0 <= 1e-9) return;
    final sx = width / (u1 - u0), sy = height / (v1 - v0);
    var px = x + (cu0 - u0) * sx, py = y + (cv0 - v0) * sy;
    final pw = (cu1 - cu0) * sx, ph = (cv1 - cv0) * sy;
    var a0 = (cu0 - tu0) / (tu1 - tu0), a1 = (cu1 - tu0) / (tu1 - tu0);
    var b0 = (cv0 - tv0) / (tv1 - tv0), b1 = (cv1 - tv0) / (tv1 - tv0);
    if (flipX) {
      px = size.x - px - pw;
      (a0, a1) = (a1, a0);
    }
    if (flipY) {
      py = size.y - py - ph;
      (b0, b1) = (b1, b0);
    }
    quad(quadX + px, quadY + py, pw, ph, a0, b0, a1, b1);
  }

  final slicing =
      drawMode != SpriteDrawMode.simple && border != EdgeInsets2D.zero;
  if (!slicing) {
    piece(0, 0, size.x, size.y, 0, 0, 1, 1);
    return;
  }
  final b = border;
  final ppu = pixelsPerUnit;
  // Borders keep their pixel size, shrinking together when the sprite is
  // smaller than they are.
  final fit = math.min(
    1.0,
    math.min(
      size.x / math.max((b.left + b.right) / ppu, 1e-9),
      size.y / math.max((b.top + b.bottom) / ppu, 1e-9),
    ),
  );
  // Column edges left to right and row edges bottom to top, in local units
  // and as source fractions.
  final xs = [0.0, b.left / ppu * fit, size.x - b.right / ppu * fit, size.x];
  final ys = [0.0, b.bottom / ppu * fit, size.y - b.top / ppu * fit, size.y];
  final us = [
    0.0,
    b.left / sourceSize.width,
    1 - b.right / sourceSize.width,
    1.0,
  ];
  final vs = [
    0.0,
    b.bottom / sourceSize.height,
    1 - b.top / sourceSize.height,
    1.0,
  ];
  for (var row = 0; row < 3; row++) {
    for (var column = 0; column < 3; column++) {
      final width = xs[column + 1] - xs[column];
      final height = ys[row + 1] - ys[row];
      if (width <= 1e-9 || height <= 1e-9) continue;
      // The source cell's size in units, which a tiled middle repeats.
      final cellWidth = (us[column + 1] - us[column]) * sourceSize.width / ppu;
      final cellHeight = (vs[row + 1] - vs[row]) * sourceSize.height / ppu;
      final repeatX =
          drawMode == SpriteDrawMode.tiled && column == 1 && cellWidth > 0;
      final repeatY =
          drawMode == SpriteDrawMode.tiled && row == 1 && cellHeight > 0;
      final stepX = repeatX ? cellWidth : width;
      final stepY = repeatY ? cellHeight : height;
      for (var y = 0.0; y < height - 1e-9; y += stepY) {
        final h = math.min(stepY, height - y);
        for (var x = 0.0; x < width - 1e-9; x += stepX) {
          final w = math.min(stepX, width - x);
          final u0 = us[column], v0 = vs[row];
          piece(
            xs[column] + x,
            ys[row] + y,
            w,
            h,
            u0,
            v0,
            repeatX ? u0 + (us[column + 1] - u0) * w / stepX : us[column + 1],
            repeatY ? v0 + (vs[row + 1] - v0) * h / stepY : vs[row + 1],
          );
        }
      }
    }
  }
}

/// The texel (in pixels of the texture, top-left origin) a sprite laid out
/// as [layoutSpriteQuads] lays it out shows at [localPosition], or null
/// where it draws nothing, as in a trimmed margin.
@internal
Vector2? spriteTexelAt(
  Vector2 localPosition, {
  required Rect2D region,
  required Size2D sourceSize,
  required Vector2 offset,
  required bool rotated,
  required EdgeInsets2D border,
  required SpriteDrawMode drawMode,
  required Vector2 pivot,
  required Vector2 size,
  required double pixelsPerUnit,
  required bool flipX,
  required bool flipY,
}) {
  Vector2? found;
  layoutSpriteQuads(
    region: region,
    sourceSize: sourceSize,
    offset: offset,
    rotated: rotated,
    border: border,
    drawMode: drawMode,
    pivot: pivot,
    size: size,
    pixelsPerUnit: pixelsPerUnit,
    flipX: flipX,
    flipY: flipY,
    emit: (x, y, width, height, ua, va, ub, vb) {
      if (found != null) return;
      final fx = (localPosition.x - x) / width;
      final fy = (localPosition.y - y) / height;
      if (fx < 0 || fx > 1 || fy < 0 || fy > 1) return;
      // A rotated frame's texel x runs up the quad, its texel y along it.
      found = rotated
          ? Vector2(ua + (ub - ua) * fy, va + (vb - va) * fx)
          : Vector2(ua + (ub - ua) * fx, va + (vb - va) * fy);
    },
  );
  return found;
}

/// The alpha of a texture's texels, kept on the CPU for picks.
///
/// {@category 2D}
final class AlphaMask {
  /// Creates a mask [width] by [height] texels holding one alpha byte each,
  /// row by row from the top.
  AlphaMask(this.width, this.height, this.alpha)
    : assert(alpha.length == width * height);

  /// Reads the alpha of [rgba], four bytes a texel with alpha last, row by
  /// row from the top.
  factory AlphaMask.fromRgba(int width, int height, Uint8List rgba) {
    assert(rgba.length == width * height * 4);
    final alpha = Uint8List(width * height);
    for (var i = 0; i < alpha.length; i++) {
      alpha[i] = rgba[i * 4 + 3];
    }
    return AlphaMask(width, height, alpha);
  }

  /// The mask's size in texels.
  final int width, height;

  /// One alpha byte a texel, row by row from the top.
  final Uint8List alpha;

  /// The alpha at texel ([x], [y]), from 0 to 1, clamped to the edges.
  double alphaAt(int x, int y) =>
      alpha[y.clamp(0, height - 1) * width + x.clamp(0, width - 1)] / 255;
}
