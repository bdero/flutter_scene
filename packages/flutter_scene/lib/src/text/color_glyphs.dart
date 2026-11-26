// Encodes COLR color glyphs as paint programs for the curve lane: the op
// stream shaders/flutter_scene_canvas_color_glyph.frag walks per pixel,
// with each clip outline encoded as a curve lane glyph block under the
// transform it is drawn with. The layout is documented in that shader; the
// design follows the GPU paint renderer credited in THIRD_PARTY_NOTICES.md
// (Color glyph painting).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/src/text/glyph_curves.dart';
import 'package:scene_text/scene_text.dart';

/// The deepest group nesting the shader's stack holds.
const int kPaintGroupDepth = 8;

/// The most clips a layer intersects, after dropping rectangles that cannot
/// cut it.
const int kPaintLayerClips = 4;

/// The most stops a gradient keeps.
const int kPaintMaxStops = 64;

/// The most steps the shader walks, one per op and one per layer clip.
const int kPaintMaxSteps = 16384;

/// A color glyph's paint program: texels whose offsets are relative to the
/// first, and the extents in font units of everything it can paint.
final class ColorGlyphProgram {
  ColorGlyphProgram._(this.texels, this.xMin, this.yMin, this.xMax, this.yMax);

  /// The program of a glyph whose paint draws nothing.
  static final empty = ColorGlyphProgram._(Float32List(0), 0, 0, 0, 0);

  final Float32List texels;
  final double xMin, yMin, xMax, yMax;

  int get texelCount => texels.length ~/ 4;

  /// Whether the glyph draws nothing.
  bool get isEmpty => texels.isEmpty;
}

/// Encodes [glyph] of [face] in [palette] as a paint program.
///
/// Returns null when the curve lane cannot draw it (no color data, an image,
/// groups nested deeper than [kPaintGroupDepth], or more than
/// [kPaintMaxSteps] steps), so the caller can fall back to the outline, and [ColorGlyphProgram.empty] when its paint draws
/// nothing.
ColorGlyphProgram? encodeColorGlyph(
  FontFace face,
  int glyph, {
  int palette = 0,
}) {
  if (!face.isColorGlyph(glyph)) return null;
  final builder = _ProgramBuilder(face, palette);
  face.paintGlyph(glyph, builder, palette: palette);
  return builder.finish();
}

// An affine map x' = xx x + xy y + dx, y' = yx x + yy y + dy.
final class _Affine {
  const _Affine(this.xx, this.yx, this.xy, this.yy, this.dx, this.dy);

  static const identity = _Affine(1, 0, 0, 1, 0, 0);

  final double xx, yx, xy, yy, dx, dy;

  // This map applied after [o].
  _Affine times(_Affine o) => _Affine(
    xx * o.xx + xy * o.yx,
    yx * o.xx + yy * o.yx,
    xx * o.xy + xy * o.yy,
    yx * o.xy + yy * o.yy,
    xx * o.dx + xy * o.dy + dx,
    yx * o.dx + yy * o.dy + dy,
  );

  _Affine? inverse() {
    final det = xx * yy - xy * yx;
    if (det.abs() < 1e-12) return null;
    final ixx = yy / det, ixy = -xy / det, iyx = -yx / det, iyy = xx / det;
    return _Affine(
      ixx,
      iyx,
      ixy,
      iyy,
      -(ixx * dx + ixy * dy),
      -(iyx * dx + iyy * dy),
    );
  }

  String get key => '$xx,$yx,$xy,$yy,$dx,$dy';
}

// A clip on the stack: a glyph outline or a rectangle, under a transform.
final class _Clip {
  _Clip.glyph(this.glyph, this.transform) : rect = null;
  _Clip.rect(this.rect, this.transform) : glyph = -1;

  final int glyph;
  final (double, double, double, double)? rect;
  final _Affine transform;

  String get key => rect == null
      ? 'g$glyph@${transform.key}'
      : 'r${rect!.$1},${rect!.$2},${rect!.$3},${rect!.$4}@${transform.key}';
}

// A data block the ops refer to, placed after the ops.
final class _Block {
  _Block(this.texels, [this.extents, this.box = false]);

  final Float32List texels;
  final (double, double, double, double)? extents;

  /// Whether the block is an axis-aligned rectangle its extents describe
  /// exactly.
  final bool box;
  int offset = 0;
}

final class _ProgramBuilder implements GlyphPainter {
  _ProgramBuilder(this.face, int palette)
    : _palette = palette < face.colorPalettes.length
          ? face.colorPalettes[palette]
          : const [];

  final FontFace face;
  final List<int> _palette;
  final List<_Affine> _transforms = [_Affine.identity];
  final List<_Clip> _clips = [];
  // Ops as texels, with block references patched when the blocks are placed.
  final List<double> _ops = [];
  final List<(int, _Block)> _references = [];
  final List<_Block> _blocks = [];
  final Map<String, _Block?> _clipBlocks = {};
  int _opCount = 0;
  int _clipSteps = 0;
  int _depth = 0;
  bool _failed = false;
  bool _image = false;
  double _xMin = double.infinity, _yMin = double.infinity;
  double _xMax = double.negativeInfinity, _yMax = double.negativeInfinity;

  _Affine get _current => _transforms.last;

  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) => _transforms.add(_current.times(_Affine(xx, yx, xy, yy, dx, dy)));

  @override
  void popTransform() {
    if (_transforms.length > 1) _transforms.removeLast();
  }

  @override
  void pushClipGlyph(int glyph) => _clips.add(_Clip.glyph(glyph, _current));

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) =>
      _clips.add(_Clip.rect((xMin, yMin, xMax, yMax), _current));

  @override
  void popClip() {
    if (_clips.isNotEmpty) _clips.removeLast();
  }

  @override
  void pushGroup() {
    _depth++;
    if (_depth > kPaintGroupDepth) _failed = true;
    _op([2, 0, 0, 0]);
  }

  @override
  void popGroup(CompositeMode mode) {
    _depth--;
    _op([3, mode.index.toDouble(), 0, 0]);
  }

  @override
  void paintImage(GlyphImage image) {
    // TODO(text-color-images): draw images inside COLR paint graphs; COLR
    // has none today, and sbix and CBDT glyphs take the bitmap path.
    _image = true;
  }

  @override
  void paintColor(PaintColor color) {
    final layer = _layerClips();
    if (layer == null) return;
    final (r, g, b, a) = _straight(color);
    _layer(0, layer, color.foreground, null, [r, g, b, a]);
  }

  @override
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    // The axis is P0 to the foot of P1 on the line through P0
    // perpendicular to P0 P2.
    final q2x = x2 - x0, q2y = y2 - y0;
    final s = q2x * q2x + q2y * q2y;
    var ax = x1, ay = y1;
    if (s >= 1e-6) {
      final k = (q2x * (x1 - x0) + q2y * (y1 - y0)) / s;
      ax = x1 - k * q2x;
      ay = y1 - k * q2y;
    }
    final (stops, lo, hi) = _normalized(line);
    _gradient(0, line.extend, stops, [
      x0 + lo * (ax - x0),
      y0 + lo * (ay - y0),
      x0 + hi * (ax - x0),
      y0 + hi * (ay - y0),
      0,
      0,
      0,
      0,
    ]);
  }

  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {
    final (stops, lo, hi) = _normalized(line);
    double at(double t, double a, double b) => a + t * (b - a);
    _gradient(1, line.extend, stops, [
      at(lo, x0, x1),
      at(lo, y0, y1),
      at(lo, r0, r1),
      at(hi, x0, x1),
      at(hi, y0, y1),
      at(hi, r0, r1),
      0,
      0,
    ]);
  }

  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {
    final (stops, lo, hi) = _normalized(line);
    _gradient(2, line.extend, stops, [
      cx,
      cy,
      startAngle + lo * (endAngle - startAngle),
      startAngle + hi * (endAngle - startAngle),
      0,
      0,
      0,
      0,
    ]);
  }

  // Sorted stops with offsets rescaled into [0, 1], and the original range.
  (List<ColorStop>, double, double) _normalized(ColorLine line) {
    final stops = [...line.stops];
    _stableSort(stops, compare: (a, b) => a.offset.compareTo(b.offset));
    if (stops.isEmpty) return (stops, 0, 0);
    final lo = stops.first.offset, hi = stops.last.offset;
    if (lo == hi) return (stops, lo, hi);
    return (
      [
        for (final s in stops)
          ColorStop(offset: (s.offset - lo) / (hi - lo), color: s.color),
      ],
      lo,
      hi,
    );
  }

  void _gradient(
    int kind,
    ExtendMode extend,
    List<ColorStop> stops,
    List<double> geometry,
  ) {
    if (stops.isEmpty) return;
    final layer = _layerClips();
    if (layer == null) return;
    final inverse = _current.inverse();
    if (inverse == null) return;
    final kept = stops.length > kPaintMaxStops
        ? stops.sublist(0, kPaintMaxStops)
        : stops;
    final data = Float32List((5 + 2 * kept.length) * 4);
    data.setAll(0, [
      kind.toDouble(),
      extend.index.toDouble(),
      kept.length.toDouble(),
      0,
    ]);
    data.setAll(4, [inverse.xx, inverse.yx, inverse.xy, inverse.yy]);
    data.setAll(8, [inverse.dx, inverse.dy, 0, 0]);
    data.setAll(12, geometry);
    for (var i = 0; i < kept.length; i++) {
      final (r, g, b, a) = _straight(kept[i].color);
      final o = (5 + 2 * i) * 4;
      data.setAll(o, [kept[i].offset, kept[i].color.foreground ? 1 : 0, 0, 0]);
      data.setAll(o + 4, [r, g, b, a]);
    }
    final block = _Block(data);
    _blocks.add(block);
    _layer(1, layer, false, block, const [0, 0, 0, 0]);
  }

  // The straight RGBA of a paint color: a palette entry with the paint's
  // alpha, or for the foreground only that alpha.
  (double, double, double, double) _straight(PaintColor color) {
    final index = color.paletteIndex;
    if (color.foreground || index == null || index >= _palette.length) {
      final argb = color.argb;
      return color.foreground
          ? (0, 0, 0, color.alpha)
          : (
              ((argb >> 16) & 0xff) / 255,
              ((argb >> 8) & 0xff) / 255,
              (argb & 0xff) / 255,
              ((argb >> 24) & 0xff) / 255,
            );
    }
    final argb = _palette[index];
    return (
      ((argb >> 16) & 0xff) / 255,
      ((argb >> 8) & 0xff) / 255,
      (argb & 0xff) / 255,
      ((argb >> 24) & 0xff) / 255 * color.alpha,
    );
  }

  // The clip blocks of the current clips, innermost last, or null when one
  // of them is empty so the layer paints nothing. A rectangle that contains
  // the other clips cannot cut the layer and is dropped (fonts box every
  // layer by the glyph's clip box), and more clips than the shader takes
  // fail the program.
  List<_Block>? _layerClips() {
    var blocks = <_Block>[];
    for (final clip in _clips) {
      final block = _clipBlocks.putIfAbsent(clip.key, () => _encodeClip(clip));
      if (block == null) return null;
      blocks.add(block);
    }
    // A layer without a clip would fill the plane; COLR always clips.
    if (blocks.isEmpty) return null;
    var (x0, y0, x1, y1) = blocks.first.extents!;
    for (final b in blocks.skip(1)) {
      final e = b.extents!;
      x0 = math.max(x0, e.$1);
      y0 = math.max(y0, e.$2);
      x1 = math.min(x1, e.$3);
      y1 = math.min(y1, e.$4);
    }
    if (x1 <= x0 || y1 <= y0) return null;
    // A box containing the extents of the clips still kept cannot cut their
    // region; checking against the kept ones keeps every drop exact.
    for (var i = 0; i < blocks.length && blocks.length > 1;) {
      final box = blocks[i];
      if (!box.box || _cuts(box, blocks)) {
        i++;
        continue;
      }
      blocks = [...blocks]..removeAt(i);
    }
    if (blocks.length > kPaintLayerClips) {
      _failed = true;
      return null;
    }
    _xMin = math.min(_xMin, x0);
    _yMin = math.min(_yMin, y0);
    _xMax = math.max(_xMax, x1);
    _yMax = math.max(_yMax, y1);
    return blocks;
  }

  // Whether [box] can cut the region of the other [blocks].
  static bool _cuts(_Block box, List<_Block> blocks) {
    var x0 = double.negativeInfinity, y0 = double.negativeInfinity;
    var x1 = double.infinity, y1 = double.infinity;
    for (final b in blocks) {
      if (identical(b, box)) continue;
      final e = b.extents!;
      x0 = math.max(x0, e.$1);
      y0 = math.max(y0, e.$2);
      x1 = math.min(x1, e.$3);
      y1 = math.min(y1, e.$4);
    }
    final e = box.extents!;
    return x0 < e.$1 || y0 < e.$2 || x1 > e.$3 || y1 > e.$4;
  }

  _Block? _encodeClip(_Clip clip) {
    final t = clip.transform;
    final GlyphOutline outline;
    final rect = clip.rect;
    if (rect == null) {
      outline = face
          .outline(clip.glyph)
          .transformed(t.xx, t.yx, t.xy, t.yy, t.dx, t.dy);
    } else {
      final builder = OutlineBuilder()
        ..moveTo(rect.$1, rect.$2)
        ..lineTo(rect.$3, rect.$2)
        ..lineTo(rect.$3, rect.$4)
        ..lineTo(rect.$1, rect.$4)
        ..close();
      outline = builder.build().transformed(t.xx, t.yx, t.xy, t.yy, t.dx, t.dy);
    }
    final encoded = encodeGlyphCurves(outline, unitsPerEm: face.unitsPerEm);
    if (encoded == null) {
      // An outline with more curves than the lane takes fails the program
      // rather than dropping the layer; one with none paints nothing.
      if (exceedsGlyphCurves(outline, unitsPerEm: face.unitsPerEm)) {
        _failed = true;
      }
      return null;
    }
    final block = _Block(encoded.texels, (
      encoded.xMin,
      encoded.yMin,
      encoded.xMax,
      encoded.yMax,
    ), rect != null && t.yx == 0 && t.xy == 0);
    _blocks.add(block);
    return block;
  }

  void _layer(
    int kind,
    List<_Block> clips,
    bool foreground,
    _Block? gradient,
    List<double> color,
  ) {
    final first = _ops.length ~/ 4;
    _op([kind.toDouble(), clips.length.toDouble(), 0, 0]);
    _op([0, 0, foreground ? 1 : 0, 0]);
    _op(color);
    // Clip slots: texel 0 components 2 and 3, texel 1 components 0 and 1.
    const slots = [(0, 2), (0, 3), (1, 0), (1, 1)];
    for (var k = 0; k < clips.length; k++) {
      final (texel, component) = slots[k];
      _references.add(((first + texel) * 4 + component, clips[k]));
    }
    if (gradient != null) _references.add(((first + 1) * 4 + 3, gradient));
    _opCount -= 2;
    _clipSteps += clips.length;
  }

  void _op(List<double> texel) {
    _ops.addAll(texel);
    _opCount++;
  }

  ColorGlyphProgram? finish() {
    if (_failed || _depth != 0) return null;
    if (_opCount + _clipSteps > kPaintMaxSteps) return null;
    if (_xMax <= _xMin) return _image ? null : ColorGlyphProgram.empty;
    const header = 2;
    final opTexels = _ops.length ~/ 4;
    var offset = header + opTexels;
    for (final block in _blocks) {
      block.offset = offset;
      offset += block.texels.length ~/ 4;
    }
    final texels = Float32List(offset * 4);
    texels.setAll(0, [_xMin, _yMin, _xMax, _yMax]);
    texels.setAll(4, [_opCount.toDouble(), header.toDouble(), 0, 0]);
    final ops = Float64List.fromList(_ops);
    for (final (slot, block) in _references) {
      ops[slot] = block.offset.toDouble();
    }
    texels.setAll(header * 4, ops);
    for (final block in _blocks) {
      texels.setAll(block.offset * 4, block.texels);
    }
    return ColorGlyphProgram._(texels, _xMin, _yMin, _xMax, _yMax);
  }
}

// Sorts [list] stably by [compare], so equal offsets keep their order.
void _stableSort<T>(List<T> list, {required int Function(T, T) compare}) {
  if (list.length < 2) return;
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = compare(a.$2, b.$2);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  for (var i = 0; i < list.length; i++) {
    list[i] = indexed[i].$2;
  }
}
