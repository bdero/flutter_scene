import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/canvas/canvas_gradient.dart';
import 'package:scene_3d/src/canvas/material_2d.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show kCanvasItemFloats;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/text/curve_glyph_cache.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';

/// Floats in one quad record.
///
/// A record is 64 bytes, four vec4s read per instance by the canvas vertex
/// shader.
///
/// | floats | meaning |
/// | --- | --- |
/// | 0..3 | the quad's x edge (0, 1) and y edge (2, 3) in layer units |
/// | 4..7 | the origin corner (4, 5), flags (6), depth (7) |
/// | 8..11 | the uv at the origin corner (8, 9) and the opposite one (10, 11) |
/// | 12..15 | premultiplied RGBA multiplied into the texel |
///
/// Sprites, glyphs, solid rects, tiles and particles all lower to it, and
/// everything that varies per quad lives here, so tints and flips never split
/// a run.
const int kQuadRecordFloats = 16;

/// Bytes in one quad record.
const int kQuadRecordBytes = kQuadRecordFloats * 4;

/// Record flag for a solid quad, which ignores its run's texture.
const int kQuadFlagSolid = 1;

/// Record flag for a texture holding straight alpha, which the shader
/// premultiplies after sampling.
const int kQuadFlagStraightAlpha = 2;

/// Record flag for sampling the texture's mip chain rather than its base
/// level.
const int kQuadFlagMipmapped = 4;

/// Record flag for a triangle: the axes and origin hold its three vertices
/// as positions rather than an origin and edges. Triangles are solid.
const int kQuadFlagTriangle = 8;

/// Record flag for an edge ramp: a solid quad along an edge from its origin
/// by its first edge, its far side pushed one device pixel out along the
/// normals its uv holds at the two ends, its coverage fading from one at
/// the edge to zero there.
const int kQuadFlagEdgeRamp = 32;

/// With [kQuadFlagEdgeRamp], the ramp's depth pass: it writes its coverage
/// to depth and leaves the color, so the color pass that follows draws only
/// the fragment covering each sample most (see [kOverdrawDepthLevel]).
const int kQuadFlagRampDepthPass = 512;

/// With [kQuadFlagEdgeRamp], a ramp that straddles its edge, half inside
/// and half outside, as wide as a pixel is across along its normal.
const int kQuadFlagCenteredRamp = 1024;

/// With [kQuadFlagEdgeRamp], a ramp with no depth pass, for one that
/// overlaps no other ramp of its draw. It sits at [kOverdrawSinglePassLevel],
/// so a sample takes the first such ramp to reach it and no other.
const int kQuadFlagRampSinglePass = 2048;

/// Record flag for a coverage atlas texture: its red channel holds winding
/// weighted area, filled non-zero, or even-odd with [kQuadFlagEvenOdd].
const int kQuadFlagCoverage = 64;

/// With [kQuadFlagCoverage], fills the coverage even-odd.
const int kQuadFlagEvenOdd = 128;

/// A quad flag: the premultiplied texture is a luminance mask, drawn as
/// alpha from its unpremultiplied luminance with no color.
const int kQuadFlagLuminanceAlpha = 256;

/// Record flag for sampling only inside the record's source rect, its uvs
/// clamped half a texel in, as Flutter's strict source rect constraint does.
const int kQuadFlagStrict = 16;

/// Shape record flag for a line's round caps: its corner radii follow its
/// half thickness after the one-pixel minimum widens it, as Flutter's canvas
/// sizes a thin round-capped line.
const int kShapeFlagCapRadius = 1;

/// Where a [CanvasShapeType.superellipseQuadrant] keeps its quadrant in a
/// shape record's flags, numbered as the shader reads them: bottom right,
/// top right, bottom left, top left.
const int kShapeFlagQuadrantShift = 1;

/// Distinct depths for overdraw-prevented draws in one list, each
/// [kOverdrawDepthStep] apart.
const int kMaxOverdrawDepths = 32767;

/// The smallest depth difference a record holds, 2^-24. The vertex shader
/// places record depths in [0.75, 1), where a 24 bit and a float depth
/// buffer both resolve it.
const double kOverdrawDepthLevel = 1 / 16777216;

/// The depth between consecutive overdraw-prevented draws: 128 levels, which
/// order what one draw's records cover. An edge ramp with a depth pass takes
/// levels 2 to 119 by its coverage, one without sits at
/// [kOverdrawSinglePassLevel], a record that the draw's ramps cover sits at
/// 0, and one that covers them at [kOverdrawTopLevel].
const double kOverdrawDepthStep = 128 * kOverdrawDepthLevel;

/// The level within a draw's depth step of a ramp with no depth pass, clear
/// of the coverage levels under it and [kOverdrawTopLevel] over it by more
/// than interpolation rounds a level.
const int kOverdrawSinglePassLevel = 123;

/// The level within a draw's depth step of a record its ramps never cover.
const int kOverdrawTopLevel = 127;

/// Floats in one shape record, which takes two record slots. See
/// [QuadRecordList.addShape] for the layout.
const int kShapeRecordFloats = 2 * kQuadRecordFloats;

/// What a run's records are, which picks its pipeline.
enum CanvasRecordKind {
  /// Textured or solid quads, one slot each.
  quad,

  /// Analytic shapes, two slots each.
  shape,

  /// Curve-lane glyphs, two slots each, shaded from the glyph data texture.
  glyph,

  /// Atlas-lane glyphs, one quad slot each, shaded from a single-channel
  /// coverage page with text gamma.
  textAtlas,

  /// Curve-lane color glyphs (COLR), laid out like [glyph], shaded by
  /// walking a paint program in the glyph data texture.
  colorGlyph,
}

/// The analytic shapes, numbered as the shape shader reads them.
enum CanvasShapeType {
  circle,
  rect,
  oval,
  roundRect,
  roundSuperellipse,

  /// A circle antialiased the way Flutter's canvas does where it draws no
  /// distance fields: half a pixel measured toward the center, no gamma
  /// correction.
  analyticCircle,

  /// One quadrant of a rounded superellipse whose corners differ, which
  /// shades only the pixels Flutter's canvas assigns that quadrant, so four
  /// of them draw the shape (its ComplexRoundedSuperellipseContents). The
  /// quadrant's index sits in the flags (see [kShapeFlagQuadrantShift]).
  superellipseQuadrant,

  /// A triangle with hard edges colored by a gradient, a piece of a path
  /// filled or stroked with one, which multisampling antialiases as it does
  /// solid path triangles (see [QuadRecordList.addGradientTriangle]).
  gradientTriangle,
}

/// How a stroked shape's corners join, numbered as the shape shader reads
/// them.
enum CanvasStrokeJoin { miter, bevel, round }

/// Whether and how a filled shape grows to at least one device pixel per
/// axis, as Flutter's canvas does for thin rectangles and lines.
enum CanvasPixelMinimum {
  /// No growth.
  none,

  /// Grow, and scale alpha by the area ratio so thin shapes fade instead of
  /// thickening.
  scaleAlpha,

  /// Grow without fading, for hairlines.
  keepAlpha,
}

/// How a run samples its texture. [nearest] and [linear] read only the base
/// level, as Flutter does for `FilterQuality.none` and `low`; [mipmapped]
/// filters across the mip chain, for `medium` and `high`.
///
/// {@category 2D}
enum CanvasFilter { nearest, linear, mipmapped }

/// The render state shared by consecutive records. A record whose state
/// differs from the previous one starts a new run, and each run is one
/// instanced draw.
final class CanvasRun {
  CanvasRun._();

  /// What the run's records are.
  CanvasRecordKind kind = CanvasRecordKind.quad;

  /// The texture sampled by the run's records, or null for solid records
  /// only.
  gpu.Texture? texture;

  /// The glyph data page a glyph run reads, bound at encode time since a
  /// growing page replaces its texture.
  GlyphDataPage? dataPage;

  CanvasFilter filter = CanvasFilter.linear;

  BlendMode2D blendMode = BlendMode2D.srcOver;

  /// A material blending the run draws with in place of [blendMode], or
  /// null for [blendMode].
  MaterialBlending? blending;

  /// The material the run's records draw with, or null for the engine's
  /// shader for their kind.
  Material2D? material;

  /// Whether the run's records each carry their draw's depth and draw only
  /// where it is greater than the target's, so a draw covers each sample
  /// once however its triangles overlap. Needs a depth attachment.
  bool preventOverdraw = false;

  /// The stencil clip level the run draws at (see
  /// [QuadRecordList.clipLevel]).
  int clipLevel = 0;

  /// How the run changes the stencil clip instead of drawing (see
  /// [QuadRecordList.clipWrite]).
  int clipWrite = 0;

  /// Whether [scissorLeft] through [scissorBottom] clip the run, in layer
  /// units.
  bool hasScissor = false;
  double scissorLeft = 0;
  double scissorTop = 0;
  double scissorRight = 0;
  double scissorBottom = 0;

  /// The first slot of the run's records. Quads take one slot each and
  /// shapes two, both [kQuadRecordBytes] long.
  int start = 0;

  /// The number of records in the run.
  int count = 0;

  bool _sameState(
    int clipLevel,
    int clipWrite,
    CanvasRecordKind kind,
    gpu.Texture? texture,
    GlyphDataPage? dataPage,
    CanvasFilter filter,
    BlendMode2D blendMode,
    MaterialBlending? blending,
    Material2D? material,
    bool preventOverdraw,
    bool hasScissor,
    double left,
    double top,
    double right,
    double bottom,
  ) {
    if (kind != this.kind) return false;
    if (!identical(material, this.material)) return false;
    if (clipLevel != this.clipLevel || clipWrite != this.clipWrite) {
      return false;
    }
    if (blending != this.blending) return false;
    if (!identical(dataPage, this.dataPage)) return false;
    if (preventOverdraw != this.preventOverdraw) return false;
    if (!identical(texture, this.texture) && texture != null) {
      // A solid run adopts the first texture that joins it, since its records
      // never sample. A textured run accepts solid records the same way.
      if (this.texture != null) return false;
    }
    if (filter != this.filter && texture != null && this.texture != null) {
      return false;
    }
    if (blendMode != this.blendMode || hasScissor != this.hasScissor) {
      return false;
    }
    if (!hasScissor) return true;
    return left == scissorLeft &&
        top == scissorTop &&
        right == scissorRight &&
        bottom == scissorBottom;
  }
}

/// A growable list of quad and shape records in painter order, split into
/// runs of shared render state.
///
/// Storage is reused across [reset]s, so a list rebuilt every frame
/// allocates only when it grows past its largest size so far.
final class QuadRecordList {
  QuadRecordList({int initialCapacity = 256})
    : _data = Float32List(initialCapacity * kQuadRecordFloats);

  Float32List _data;
  int _length = 0;
  int _slots = 0;
  final List<CanvasRun> _runs = [];
  int _runCount = 0;

  /// The record storage, in slots of [kQuadRecordFloats]. Only the first
  /// [slotCount] slots are meaningful.
  Float32List get data => _data;

  /// The number of slots in use.
  int get slotCount => _slots;

  /// The number of records.
  int get length => _length;

  bool get isEmpty => _length == 0;

  /// The number of runs.
  int get runCount => _runCount;

  /// The stencil clip level records added next draw at: they cover only the
  /// samples where it equals the stencil, which is where the first
  /// [clipLevel] stencil clips all cover once those clips are drawn. Zero,
  /// the cleared stencil, draws everywhere no clip is drawn.
  int clipLevel = 0;

  /// How records added next change the stencil clip instead of drawing
  /// color: 0 draws, 1 raises the stencil by one where they cover samples
  /// at [clipLevel], and -1 lowers it there.
  int clipWrite = 0;

  /// The material records added next draw with, or null for the engine's
  /// shaders.
  Material2D? material;

  /// Whether any run tests or writes the stencil, which needs a stencil
  /// attachment cleared to zero.
  bool get needsStencil => _needsStencil;
  bool _needsStencil = false;

  /// Whether any run prevents overdraw, which needs a depth attachment
  /// cleared to zero.
  bool get needsDepth => _needsDepth;
  bool _needsDepth = false;

  /// The run at [index], valid until the next [reset].
  CanvasRun run(int index) {
    RangeError.checkValidIndex(index, this, 'index', _runCount);
    return _runs[index];
  }

  /// The end (exclusive) of the draw that record [first] of [run] belongs to,
  /// counting records from the run's start.
  ///
  /// The records of an overdraw-prevented draw share a depth no other draw
  /// has. A run that does not prevent overdraw is one draw.
  int drawEnd(CanvasRun run, int first) {
    if (!run.preventOverdraw) return run.count;
    // Only kinds of one slot carry a depth.
    final base = run.start * kQuadRecordFloats + 7;
    final depth = _data[base + first * kQuadRecordFloats];
    var end = first + 1;
    while (end < run.count && _data[base + end * kQuadRecordFloats] == depth) {
      end++;
    }
    return end;
  }

  /// The text gamma's contrast and gamma for glyph records (see
  /// shaders/text_gamma.glsl); 0 and 1 leave coverage unchanged.
  double textContrast = 0;
  double textGamma = 1;

  /// The canvas frame these records were built for, or 0 when they are not
  /// tied to one (see `CanvasRegistry.beginFrame`).
  int builtFrame = 0;

  /// Floats of [motion] per record slot.
  static const int motionFloats = 8;

  /// Where each slot's record stood last frame, in layer space, laid out as
  /// its axes (4) and origin (2) then two unused floats, while motion is
  /// tracked (see `CanvasRegistry.trackMotion`).
  Float32List motion = Float32List(0);

  /// Whether no record moved within the layer since last frame, so
  /// [motion] is not filled and each record stands where it did.
  bool motionStationary = true;

  /// Grows [motion] to hold every slot.
  void reserveMotion() {
    final needed = _slots * motionFloats;
    if (motion.length >= needed) return;
    final next = Float32List(math.max(needed, motion.length * 2));
    next.setRange(0, motion.length, motion);
    motion = next;
  }

  /// The per-item values records added next carry for [material],
  /// [kCanvasItemFloats] long, or null for zeros. Read only when the
  /// material declares `instance_attributes`.
  Float32List? itemValues;

  /// Each slot's per-item values, [kCanvasItemFloats] a slot. Meaningful
  /// only while [hasItems].
  Float32List get items => _items;
  Float32List _items = Float32List(0);

  /// Whether some record so far draws with a material that reads per-item
  /// values, so [items] holds a slot's worth for every slot.
  bool get hasItems => _hasItems;
  bool _hasItems = false;

  // Starts keeping item values, with zeros for the slots so far.
  void _beginItems() {
    _hasItems = true;
    _reserveItems(0);
    _items.fillRange(0, _slots * kCanvasItemFloats, 0);
  }

  void _reserveItems(int slots) {
    final needed = (_slots + slots) * kCanvasItemFloats;
    if (_items.length >= needed) return;
    final next = Float32List(math.max(needed, _items.length * 2));
    next.setRange(0, _items.length, _items);
    _items = next;
  }

  // Records the item values of the record about to take [slots] slots.
  void _noteItems(int slots) {
    final reads = material?.readsInstanceAttributes ?? false;
    if (!_hasItems) {
      if (!reads) return;
      _beginItems();
    }
    _reserveItems(slots);
    final values = reads ? itemValues : null;
    for (var i = 0; i < slots; i++) {
      final o = (_slots + i) * kCanvasItemFloats;
      if (values == null) {
        _items.fillRange(o, o + kCanvasItemFloats, 0);
      } else {
        _items.setRange(o, o + kCanvasItemFloats, values);
      }
    }
  }

  // Carries the item values of [source]'s [slots] slots from [sourceSlot]
  // to the slots about to be taken here.
  void _copyItems(QuadRecordList source, int sourceSlot, int slots) {
    if (!_hasItems) {
      if (!source._hasItems) return;
      _beginItems();
    }
    _reserveItems(slots);
    final o = _slots * kCanvasItemFloats;
    final end = o + slots * kCanvasItemFloats;
    if (source._hasItems) {
      _items.setRange(o, end, source._items, sourceSlot * kCanvasItemFloats);
    } else {
      _items.fillRange(o, end, 0);
    }
  }

  /// Bumped on every change, so a consumer holding an upload can tell
  /// whether it is stale.
  int get version => _version;
  int _version = 0;

  // The gradient each gradient-filled shape record draws, by its first slot.
  final List<CanvasGradient> _gradients = [];
  final List<int> _gradientSlots = [];

  /// Whether [other]'s records could replace this list's from [slot] on in
  /// place: the same slots in runs of the same state (none overdraw
  /// prevented), and no gradient fills on either side.
  bool canOverwrite(int slot, QuadRecordList other) {
    if (other._gradients.isNotEmpty) return false;
    final end = slot + other._slots;
    if (end > _slots) return false;
    for (final s in _gradientSlots) {
      if (s >= slot && s < end) return false;
    }
    var at = slot;
    var r = 0;
    for (var i = 0; i < other._runCount; i++) {
      final from = other._runs[i];
      if (from.count == 0) continue;
      if (from.preventOverdraw) return false;
      final slots =
          from.kind == CanvasRecordKind.quad ||
              from.kind == CanvasRecordKind.textAtlas
          ? 1
          : 2;
      var left = from.count * slots;
      while (left > 0) {
        // The run here holding slot `at`.
        while (r < _runCount && _runs[r].start + _runSlots(_runs[r]) <= at) {
          r++;
        }
        if (r >= _runCount) return false;
        final run = _runs[r];
        if (run.start > at ||
            !run._sameState(
              from.clipLevel,
              from.clipWrite,
              from.kind,
              from.texture,
              from.dataPage,
              from.filter,
              from.blendMode,
              from.blending,
              from.material,
              from.preventOverdraw,
              from.hasScissor,
              from.scissorLeft,
              from.scissorTop,
              from.scissorRight,
              from.scissorBottom,
            )) {
          return false;
        }
        final take = math.min(left, run.start + _runSlots(run) - at);
        at += take;
        left -= take;
      }
    }
    return at == end;
  }

  static int _runSlots(CanvasRun run) =>
      run.count *
      (run.kind == CanvasRecordKind.quad ||
              run.kind == CanvasRecordKind.textAtlas
          ? 1
          : 2);

  /// Replaces this list's records from [slot] on with [other]'s, which
  /// [canOverwrite] must allow.
  void overwrite(int slot, QuadRecordList other) {
    assert(canOverwrite(slot, other));
    _data.setRange(
      slot * kQuadRecordFloats,
      (slot + other._slots) * kQuadRecordFloats,
      other._data,
    );
    if (other._hasItems && !_hasItems) _beginItems();
    if (_hasItems) {
      final from = slot * kCanvasItemFloats;
      final to = (slot + other._slots) * kCanvasItemFloats;
      if (other._hasItems) {
        _items.setRange(from, to, other._items);
      } else {
        _items.fillRange(from, to, 0);
      }
    }
    _version++;
  }

  /// Marks the gradient ramps this list draws as used this frame, re-baking
  /// any whose row went to another gradient while the list held still. Call
  /// each frame the list draws, before [GradientRamps.flush].
  void refreshGradients() {
    if (_gradients.isEmpty) return;
    final ramps = GradientRamps.instance;
    var changed = false;
    for (var i = 0; i < _gradients.length; i++) {
      final o = _gradientSlots[i] * kQuadRecordFloats + 25;
      final row = ramps.rowOf(_gradients[i]).toDouble();
      if (_data[o] != row) {
        _data[o] = row;
        changed = true;
      }
    }
    if (changed) _version++;
  }

  /// Empties the list, keeping its storage.
  void reset() {
    _length = 0;
    _slots = 0;
    for (var i = 0; i < _runCount; i++) {
      _runs[i]
        ..texture = null
        ..material = null;
    }
    _runCount = 0;
    _needsDepth = false;
    _needsStencil = false;
    clipLevel = 0;
    clipWrite = 0;
    material = null;
    itemValues = null;
    _hasItems = false;
    _overdrawDepth = 0;
    _gradients.clear();
    _gradientSlots.clear();
    _version++;
  }

  // The largest overdraw-prevention depth so far, which records appended
  // from another list start above.
  double _overdrawDepth = 0;

  /// Appends [source]'s records mapped by the affine transform taking (x, y)
  /// to (a x + c y + tx, b x + d y + ty), their colors multiplied by
  /// [modulate] (straight-alpha RGBA), keeping their order and run state.
  ///
  /// A scissor becomes the bounds of its transformed rect, which clips more
  /// loosely than the source under rotation. Overdraw-prevented records keep
  /// their order above the ones already here.
  void appendTransformed(
    QuadRecordList source, {
    required double a,
    required double b,
    required double c,
    required double d,
    required double tx,
    required double ty,
    double mr = 1,
    double mg = 1,
    double mb = 1,
    double ma = 1,
  }) {
    if (source.isEmpty) return;
    // Whole steps, since the deepest record may sit levels into its own.
    final depthBase =
        (_overdrawDepth / kOverdrawDepthStep).floorToDouble() *
        kOverdrawDepthStep;
    final src = source._data;
    // The next of source's gradient records, which come in slot order.
    var gradient = 0;
    for (var i = 0; i < source._runCount; i++) {
      final from = source._runs[i];
      if (from.count == 0) continue;
      var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0;
      if (from.hasScissor) {
        left = top = double.infinity;
        right = bottom = double.negativeInfinity;
        for (var corner = 0; corner < 4; corner++) {
          final x = corner.isEven ? from.scissorLeft : from.scissorRight;
          final y = corner < 2 ? from.scissorTop : from.scissorBottom;
          final px = a * x + c * y + tx, py = b * x + d * y + ty;
          if (px < left) left = px;
          if (px > right) right = px;
          if (py < top) top = py;
          if (py > bottom) bottom = py;
        }
      }
      final (level, write, drawnWith) = (clipLevel, clipWrite, material);
      clipLevel = from.clipLevel;
      clipWrite = from.clipWrite;
      material = from.material;
      final run = _runFor(
        from.kind,
        from.texture,
        from.filter,
        from.blendMode,
        from.preventOverdraw,
        from.hasScissor,
        left,
        top,
        right,
        bottom,
        dataPage: from.dataPage,
        blending: from.blending,
      );
      clipLevel = level;
      clipWrite = write;
      material = drawnWith;
      final slots = switch (from.kind) {
        CanvasRecordKind.quad || CanvasRecordKind.textAtlas => 1,
        _ => 2,
      };
      _reserve(from.count * slots);
      for (var r = 0; r < from.count; r++) {
        final o = (from.start + r * slots) * kQuadRecordFloats;
        final w = _slots * kQuadRecordFloats;
        _data.setRange(w, w + slots * kQuadRecordFloats, src, o);
        final dst = _data;
        final ax = src[o], ay = src[o + 1], bx = src[o + 2], by = src[o + 3];
        final ox = src[o + 4], oy = src[o + 5];
        final triangle =
            from.kind == CanvasRecordKind.quad &&
            (src[o + 6].toInt() & kQuadFlagTriangle) != 0;
        // A triangle's axes hold its other two vertices.
        final shift = triangle ? 1.0 : 0.0;
        dst[w] = a * ax + c * ay + tx * shift;
        dst[w + 1] = b * ax + d * ay + ty * shift;
        dst[w + 2] = a * bx + c * by + tx * shift;
        dst[w + 3] = b * bx + d * by + ty * shift;
        dst[w + 4] = a * ox + c * oy + tx;
        dst[w + 5] = b * ox + d * oy + ty;
        switch (from.kind) {
          case CanvasRecordKind.quad || CanvasRecordKind.textAtlas:
            // An edge ramp's normals turn with the edge, keeping their
            // length, which sets the miter.
            if ((src[o + 6].toInt() & kQuadFlagEdgeRamp) != 0) {
              for (var k = 8; k < 12; k += 2) {
                final nx = src[o + k], ny = src[o + k + 1];
                final mx = a * nx + c * ny, my = b * nx + d * ny;
                final ml = math.sqrt(mx * mx + my * my);
                final nl = math.sqrt(nx * nx + ny * ny);
                final f = ml > 0 ? nl / ml : 0.0;
                dst[w + k] = mx * f;
                dst[w + k + 1] = my * f;
              }
            }
            if (from.preventOverdraw) {
              // TODO(canvas-overdraw-depth-range): lists appended past
              // kMaxOverdrawDepths draws in all share the last step, where
              // overlapping draws hide each other. Split such a layer into
              // passes that each clear depth.
              var depth = src[o + 7] + depthBase;
              const last = kMaxOverdrawDepths * kOverdrawDepthStep;
              if (depth >= last + kOverdrawDepthStep) {
                final step = (depth / kOverdrawDepthStep).floorToDouble();
                depth += last - step * kOverdrawDepthStep;
              }
              dst[w + 7] = depth;
              if (dst[w + 7] > _overdrawDepth) _overdrawDepth = dst[w + 7];
            }
            // Premultiplied.
            dst[w + 12] *= mr * ma;
            dst[w + 13] *= mg * ma;
            dst[w + 14] *= mb * ma;
            dst[w + 15] *= ma;
          case CanvasRecordKind.shape:
            final slot = from.start + r * slots;
            while (gradient < source._gradientSlots.length &&
                source._gradientSlots[gradient] < slot) {
              gradient++;
            }
            if (gradient < source._gradientSlots.length &&
                source._gradientSlots[gradient] == slot) {
              _gradients.add(source._gradients[gradient]);
              _gradientSlots.add(_slots);
            }
            // Straight alpha.
            dst[w + 8] *= mr;
            dst[w + 9] *= mg;
            dst[w + 10] *= mb;
            dst[w + 11] *= ma;
          case CanvasRecordKind.glyph || CanvasRecordKind.colorGlyph:
            dst[w + 8] *= mr * ma;
            dst[w + 9] *= mg * ma;
            dst[w + 10] *= mb * ma;
            dst[w + 11] *= ma;
        }
        _copyItems(source, from.start + r * slots, slots);
        _slots += slots;
        _length++;
        run.count++;
      }
      if (from.kind == CanvasRecordKind.glyph ||
          from.kind == CanvasRecordKind.textAtlas) {
        textContrast = source.textContrast;
        textGamma = source.textGamma;
      }
    }
    _version++;
  }

  /// Appends one record. Pass a null [texture] with [kQuadFlagSolid] in
  /// [flags] for a solid quad.
  ///
  /// The quad covers `origin + ax * s + ay * t` for `s` and `t` in [0, 1],
  /// with uv `(u0, v0)` at the origin corner and `(u1, v1)` opposite. The
  /// color is straight-alpha RGBA, premultiplied here. A positive [depth]
  /// joins an overdraw-prevented run (see [CanvasRun.preventOverdraw]). A
  /// [blending] draws the record with that material blending in place of
  /// [blendMode].
  void add({
    required gpu.Texture? texture,
    required CanvasFilter filter,
    required BlendMode2D blendMode,
    required bool hasScissor,
    double scissorLeft = 0,
    double scissorTop = 0,
    double scissorRight = 0,
    double scissorBottom = 0,
    required double axX,
    required double axY,
    required double ayX,
    required double ayY,
    required double originX,
    required double originY,
    required double u0,
    required double v0,
    required double u1,
    required double v1,
    required double r,
    required double g,
    required double b,
    required double a,
    int flags = 0,
    double depth = 0,
    CanvasRecordKind kind = CanvasRecordKind.quad,
    MaterialBlending? blending,
  }) {
    final run = _runFor(
      kind,
      texture,
      filter,
      blendMode,
      depth > 0,
      hasScissor,
      scissorLeft,
      scissorTop,
      scissorRight,
      scissorBottom,
      blending: blending,
    );
    _reserve(1);
    final d = _data;
    final o = _slots * kQuadRecordFloats;
    d[o] = axX;
    d[o + 1] = axY;
    d[o + 2] = ayX;
    d[o + 3] = ayY;
    d[o + 4] = originX;
    d[o + 5] = originY;
    d[o + 6] = flags.toDouble();
    d[o + 7] = depth;
    if (depth > _overdrawDepth) _overdrawDepth = depth;
    d[o + 8] = u0;
    d[o + 9] = v0;
    d[o + 10] = u1;
    d[o + 11] = v1;
    d[o + 12] = r * a;
    d[o + 13] = g * a;
    d[o + 14] = b * a;
    d[o + 15] = a;
    _noteItems(1);
    _length++;
    _slots++;
    run.count++;
    _version++;
  }

  /// Appends one analytic shape, drawn the way Flutter's canvas antialiases
  /// it (Impeller's signed distance shapes).
  ///
  /// The shape's local space maps to layer space by `origin + ax * x + ay *
  /// y`. In local space it is centered at ([centerX], [centerY]) with half
  /// extents [halfWidth] and [halfHeight]. [radii] are the corner radii of a
  /// [CanvasShapeType.roundRect] in the order bottom right, top right, bottom
  /// left, top left (local y grows downward to the bottom). A
  /// [strokeWidth] of null fills; zero strokes a one-pixel hairline. The
  /// color is straight-alpha RGBA.
  ///
  /// | floats | meaning |
  /// | --- | --- |
  /// | 0..3 | the local x axis (0, 1) and y axis (2, 3) in layer units |
  /// | 4..7 | the origin (4, 5), flags (6, see [kShapeFlagCapRadius]), the shape type (7) |
  /// | 8..11 | straight-alpha RGBA |
  /// | 12..15 | the center (12, 13) and half extents (14, 15), local |
  /// | 16..19 | corner radii |
  /// | 20..23 | stroke width, join, stroked (0 or 1), pixel minimum mode |
  /// | 24..27 | gradient kind (0 none, 1 linear, 2 radial, 3 radial with a focal point), ramp row, tile mode index |
  /// | 28..31 | gradient start and end, or center and radius, local |
  ///
  /// A rounded superellipse takes no gradient; its corner circles' radii and
  /// degrees fill 16..19 and their spans and centers 24..29 ([extra], see
  /// superellipseParameters). A superellipse quadrant adds its octants'
  /// axis lengths at 30 and 31, and where each side splits between
  /// quadrants at 20..23 ([splits]) in place of a stroke.
  void addShape({
    required CanvasShapeType type,
    required BlendMode2D blendMode,
    required bool hasScissor,
    double scissorLeft = 0,
    double scissorTop = 0,
    double scissorRight = 0,
    double scissorBottom = 0,
    required double axX,
    required double axY,
    required double ayX,
    required double ayY,
    required double originX,
    required double originY,
    required double centerX,
    required double centerY,
    required double halfWidth,
    required double halfHeight,
    double radiusBottomRight = 0,
    double radiusTopRight = 0,
    double radiusBottomLeft = 0,
    double radiusTopLeft = 0,
    double? strokeWidth,
    CanvasStrokeJoin join = CanvasStrokeJoin.miter,
    CanvasPixelMinimum pixelMinimum = CanvasPixelMinimum.none,
    required double r,
    required double g,
    required double b,
    required double a,
    int flags = 0,
    CanvasGradient? gradient,
    Float64List? extra,
    Float64List? splits,
  }) {
    assert(gradient == null || extra == null);
    assert(splits == null || strokeWidth == null);
    final run = _runFor(
      CanvasRecordKind.shape,
      null,
      CanvasFilter.linear,
      blendMode,
      false,
      hasScissor,
      scissorLeft,
      scissorTop,
      scissorRight,
      scissorBottom,
    );
    _reserve(2);
    final d = _data;
    final o = _slots * kQuadRecordFloats;
    d[o] = axX;
    d[o + 1] = axY;
    d[o + 2] = ayX;
    d[o + 3] = ayY;
    d[o + 4] = originX;
    d[o + 5] = originY;
    d[o + 6] = flags.toDouble();
    d[o + 7] = type.index.toDouble();
    d[o + 8] = r;
    d[o + 9] = g;
    d[o + 10] = b;
    d[o + 11] = a;
    d[o + 12] = centerX;
    d[o + 13] = centerY;
    d[o + 14] = halfWidth;
    d[o + 15] = halfHeight;
    d[o + 16] = radiusBottomRight;
    d[o + 17] = radiusTopRight;
    d[o + 18] = radiusBottomLeft;
    d[o + 19] = radiusTopLeft;
    if (splits != null) {
      d.setRange(o + 20, o + 24, splits);
    } else {
      d[o + 20] = strokeWidth ?? 0;
      d[o + 21] = join.index.toDouble();
      d[o + 22] = strokeWidth == null ? 0 : 1;
      d[o + 23] = pixelMinimum.index.toDouble();
    }
    if (extra != null) {
      d.setRange(o + 24, o + 32, extra);
    } else if (gradient == null) {
      d.fillRange(o + 24, o + 32, 0);
    } else {
      final g = gradient.geometry;
      assert(g.fitsShapes);
      _gradients.add(gradient);
      _gradientSlots.add(_slots);
      d[o + 24] = g.kind.toDouble();
      d[o + 25] = GradientRamps.instance.rowOf(gradient).toDouble();
      d[o + 26] = gradient.tileMode.index.toDouble();
      d[o + 27] = 0;
      d[o + 28] = g.x0;
      d[o + 29] = g.y0;
      d[o + 30] = g.x1;
      d[o + 31] = g.kind == 1 ? g.y1 : 0;
    }
    _noteItems(2);
    _length++;
    _slots += 2;
    run.count++;
    _version++;
  }

  /// Appends one triangle shaded by [gradient], with hard edges, as a
  /// [CanvasShapeType.gradientTriangle] shape record.
  ///
  /// Its corners ([x0], [y0]), ([x1], [y1]) and ([x2], [y2]) are in the
  /// gradient's space, which maps to layer space by `origin + ax * x + ay *
  /// y`; the gradient's points are taken there from its
  /// [CanvasGradient.geometry]. The color is straight-alpha RGBA, whose alpha
  /// scales the gradient's.
  ///
  /// | floats | meaning |
  /// | --- | --- |
  /// | 12..17 | the corners, local |
  /// | 18..19 | a focal gradient's focal point, local |
  /// | 20..23 | zero, no stroke |
  ///
  /// The other floats are as in [addShape].
  void addGradientTriangle({
    required BlendMode2D blendMode,
    required bool hasScissor,
    double scissorLeft = 0,
    double scissorTop = 0,
    double scissorRight = 0,
    double scissorBottom = 0,
    required double axX,
    required double axY,
    required double ayX,
    required double ayY,
    required double originX,
    required double originY,
    required double x0,
    required double y0,
    required double x1,
    required double y1,
    required double x2,
    required double y2,
    required CanvasGradient gradient,
    required double r,
    required double g,
    required double b,
    required double a,
  }) {
    final run = _runFor(
      CanvasRecordKind.shape,
      null,
      CanvasFilter.linear,
      blendMode,
      false,
      hasScissor,
      scissorLeft,
      scissorTop,
      scissorRight,
      scissorBottom,
    );
    _reserve(2);
    final d = _data;
    final o = _slots * kQuadRecordFloats;
    final geometry = gradient.geometry;
    d[o] = axX;
    d[o + 1] = axY;
    d[o + 2] = ayX;
    d[o + 3] = ayY;
    d[o + 4] = originX;
    d[o + 5] = originY;
    d[o + 6] = 0;
    d[o + 7] = CanvasShapeType.gradientTriangle.index.toDouble();
    d[o + 8] = r;
    d[o + 9] = g;
    d[o + 10] = b;
    d[o + 11] = a;
    d[o + 12] = x0;
    d[o + 13] = y0;
    d[o + 14] = x1;
    d[o + 15] = y1;
    d[o + 16] = x2;
    d[o + 17] = y2;
    d[o + 18] = geometry.focalX;
    d[o + 19] = geometry.focalY;
    d.fillRange(o + 20, o + 24, 0);
    _gradients.add(gradient);
    _gradientSlots.add(_slots);
    d[o + 24] = geometry.kind.toDouble();
    d[o + 25] = GradientRamps.instance.rowOf(gradient).toDouble();
    d[o + 26] = gradient.tileMode.index.toDouble();
    d[o + 27] = 0;
    d[o + 28] = geometry.x0;
    d[o + 29] = geometry.y0;
    d[o + 30] = geometry.x1;
    d[o + 31] = geometry.kind == 1 ? geometry.y1 : 0;
    _noteItems(2);
    _length++;
    _slots += 2;
    run.count++;
    _version++;
  }

  /// Appends one curve-lane glyph, its coverage computed per pixel from the
  /// glyph's curves at [location] in the glyph data texture.
  ///
  /// Font units map to layer space by `origin + ax * x + ay * y`, and the
  /// quad covers the curve extents [xMin] through [yMax] in font units. The
  /// color is straight-alpha RGBA, premultiplied here.
  ///
  /// | floats | meaning |
  /// | --- | --- |
  /// | 0..3 | one font unit along x (0, 1) and y (2, 3) in layer units |
  /// | 4..7 | the origin (4, 5), flags (6), depth (7) |
  /// | 8..11 | premultiplied RGBA |
  /// | 12..15 | the curve extents in font units |
  /// | 16..19 | the data location (16), units per em (17) |
  /// | 20..31 | unused |
  void addGlyph({
    required BlendMode2D blendMode,
    required bool hasScissor,
    double scissorLeft = 0,
    double scissorTop = 0,
    double scissorRight = 0,
    double scissorBottom = 0,
    required double axX,
    required double axY,
    required double ayX,
    required double ayY,
    required double originX,
    required double originY,
    required double xMin,
    required double yMin,
    required double xMax,
    required double yMax,
    required GlyphDataPage dataPage,
    required int location,
    required int unitsPerEm,
    required double r,
    required double g,
    required double b,
    required double a,
    bool color = false,
    int foregroundRgb = 0,
    double foregroundAlpha = 0,
  }) {
    final run = _runFor(
      color ? CanvasRecordKind.colorGlyph : CanvasRecordKind.glyph,
      null,
      CanvasFilter.nearest,
      blendMode,
      false,
      hasScissor,
      scissorLeft,
      scissorTop,
      scissorRight,
      scissorBottom,
      dataPage: dataPage,
    );
    _reserve(2);
    final d = _data;
    final o = _slots * kQuadRecordFloats;
    d[o] = axX;
    d[o + 1] = axY;
    d[o + 2] = ayX;
    d[o + 3] = ayY;
    d[o + 4] = originX;
    d[o + 5] = originY;
    d[o + 6] = 0;
    d[o + 7] = 0;
    d[o + 8] = r * a;
    d[o + 9] = g * a;
    d[o + 10] = b * a;
    d[o + 11] = a;
    d[o + 12] = xMin;
    d[o + 13] = yMin;
    d[o + 14] = xMax;
    d[o + 15] = yMax;
    d[o + 16] = location.toDouble();
    d[o + 17] = unitsPerEm.toDouble();
    // A color glyph's foreground, its 24-bit RGB exact in a float.
    d[o + 18] = foregroundRgb.toDouble();
    d[o + 19] = foregroundAlpha;
    d.fillRange(o + 20, o + 32, 0);
    _noteItems(2);
    _length++;
    _slots += 2;
    run.count++;
    _version++;
  }

  /// The layer-space bounds (min x, min y, max x, max y) of the records, or
  /// null when there are none. Shapes count their stroke but not their
  /// antialiasing.
  (double, double, double, double)? layerBounds() {
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    void add(double x, double y) {
      minX = math.min(minX, x);
      minY = math.min(minY, y);
      maxX = math.max(maxX, x);
      maxY = math.max(maxY, y);
    }

    final data = _data;
    for (var r = 0; r < _runCount; r++) {
      final run = _runs[r];
      final kind = run.kind;
      if (kind != CanvasRecordKind.quad && kind != CanvasRecordKind.textAtlas) {
        // Two-slot records: a local box mapped by axes and origin, a shape's
        // center and half extents (padded by its stroke) or a glyph's extents
        // in font units.
        for (var i = 0; i < run.count; i++) {
          final o = (run.start + i * 2) * kQuadRecordFloats;
          final ax = data[o], ay = data[o + 1], bx = data[o + 2];
          final by = data[o + 3], x = data[o + 4], y = data[o + 5];
          double x0, y0, x1, y1;
          if (kind == CanvasRecordKind.shape &&
              data[o + 7] == CanvasShapeType.gradientTriangle.index) {
            // A gradient triangle's corners.
            for (var k = 12; k < 18; k += 2) {
              final lx = data[o + k], ly = data[o + k + 1];
              add(x + ax * lx + bx * ly, y + ay * lx + by * ly);
            }
            continue;
          }
          if (kind == CanvasRecordKind.shape) {
            // A superellipse quadrant holds splits where a stroke would be.
            final pad = data[o + 7] > CanvasShapeType.analyticCircle.index
                ? 0.0
                : data[o + 20] * 0.5;
            x0 = data[o + 12] - data[o + 14] - pad;
            x1 = data[o + 12] + data[o + 14] + pad;
            y0 = data[o + 13] - data[o + 15] - pad;
            y1 = data[o + 13] + data[o + 15] + pad;
          } else {
            x0 = data[o + 12];
            y0 = data[o + 13];
            x1 = data[o + 14];
            y1 = data[o + 15];
          }
          for (final (lx, ly) in [(x0, y0), (x1, y0), (x0, y1), (x1, y1)]) {
            add(x + ax * lx + bx * ly, y + ay * lx + by * ly);
          }
        }
        continue;
      }
      for (var i = run.start; i < run.start + run.count; i++) {
        final o = i * kQuadRecordFloats;
        final ax = data[o],
            ay = data[o + 1],
            bx = data[o + 2],
            by = data[o + 3];
        final x = data[o + 4], y = data[o + 5];
        if ((data[o + 6].toInt() & kQuadFlagTriangle) != 0) {
          // The axes hold the triangle's other two vertices.
          add(x, y);
          add(ax, ay);
          add(bx, by);
        } else {
          add(x, y);
          add(x + ax, y + ay);
          add(x + bx, y + by);
          add(x + ax + bx, y + ay + by);
        }
      }
    }
    return minX <= maxX ? (minX, minY, maxX, maxY) : null;
  }

  void _reserve(int slots) {
    while ((_slots + slots) * kQuadRecordFloats > _data.length) {
      _grow();
    }
  }

  CanvasRun _runFor(
    CanvasRecordKind kind,
    gpu.Texture? texture,
    CanvasFilter filter,
    BlendMode2D blendMode,
    bool preventOverdraw,
    bool hasScissor,
    double left,
    double top,
    double right,
    double bottom, {
    GlyphDataPage? dataPage,
    MaterialBlending? blending,
  }) {
    if (preventOverdraw) _needsDepth = true;
    if (clipLevel != 0 || clipWrite != 0) _needsStencil = true;
    // Never the records that write a clip.
    final material = clipWrite == 0 ? this.material : null;
    // A material's own blending wins over the draw's.
    blending = material?.blending ?? blending;
    if (_runCount > 0) {
      final last = _runs[_runCount - 1];
      if (last._sameState(
        clipLevel,
        clipWrite,
        kind,
        texture,
        dataPage,
        filter,
        blendMode,
        blending,
        material,
        preventOverdraw,
        hasScissor,
        left,
        top,
        right,
        bottom,
      )) {
        if (last.texture == null && texture != null) {
          last
            ..texture = texture
            ..filter = filter;
        }
        return last;
      }
    }
    if (_runCount == _runs.length) _runs.add(CanvasRun._());
    final run = _runs[_runCount++]
      ..kind = kind
      ..texture = texture
      ..dataPage = dataPage
      ..filter = filter
      ..blendMode = blendMode
      ..blending = blending
      ..material = material
      ..preventOverdraw = preventOverdraw
      ..clipLevel = clipLevel
      ..clipWrite = clipWrite
      ..hasScissor = hasScissor
      ..scissorLeft = left
      ..scissorTop = top
      ..scissorRight = right
      ..scissorBottom = bottom
      ..start = _slots
      ..count = 0;
    return run;
  }

  void _grow() {
    final next = Float32List(_data.length * 2);
    next.setRange(0, _data.length, _data);
    _data = next;
  }
}
