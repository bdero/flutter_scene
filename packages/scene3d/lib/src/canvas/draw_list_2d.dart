import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart'
    show internal, visibleForTesting;

import 'package:scene3d/src/canvas/canvas_encoder.dart';
import 'package:scene3d/src/canvas/canvas_gradient.dart';
import 'package:scene3d/src/canvas/canvas_layers.dart';
import 'package:scene3d/src/canvas/canvas_path.dart';
import 'package:scene3d/src/canvas/canvas_shaders.dart' show canvasShadersReady;
import 'package:scene3d/src/canvas/coverage_atlas.dart';
import 'package:scene3d/src/canvas/material_2d.dart';
import 'package:scene3d/src/canvas/polygons.dart';
import 'package:scene3d/src/canvas/polygon_fill.dart';
import 'package:scene3d/src/canvas/path_atlas.dart';
import 'package:scene3d/src/canvas/path_contours.dart';
import 'package:scene3d/src/canvas/quad_records.dart';
import 'package:scene3d/src/canvas/stroke_paths.dart';
import 'package:scene3d/src/canvas/superellipse.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/text/bitmap_glyphs.dart';
import 'package:scene3d/src/text/color_glyph_cache.dart';
import 'package:scene3d/src/text/curve_glyph_cache.dart';
import 'package:scene3d/src/text/glyph_atlas.dart';
import 'package:scene_text/scene_text.dart';
import 'package:scene3d/src/canvas/canvas_types.dart';
import 'package:scene3d/src/fmat/fmat_ast.dart' show kCanvasItemFloats;
import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

/// An immediate-mode 2D draw list: textured and solid quads with a transform
/// stack, a tint, a blend mode and rectangular clips.
///
/// Every call appends one 64-byte record, and consecutive records that share
/// a texture, filter, blend mode and clip draw as one instanced call. So the
/// cost of a list is visible in its shape, and [runCount] says how many draws
/// it will take. Paths, layers and filters are not part of this API.
///
/// Coordinates are in whatever space the renderer maps the list through, for
/// example logical pixels with y down for a list drawn over a widget.
/// Transforms compose like `dart:ui`'s `Canvas`, so `translate` then `rotate`
/// rotates about the translated origin.
/// [DrawList2D.textContrast]'s default. With [kDefaultTextGamma], fitted so
/// Roboto at 11 to 16 px, white on black and black on white, carries within
/// 6.4% of the ink Flutter's own text does on macOS (examples/text_lab,
/// TEXT_LAB_GAMMA).
// TODO(text-gamma-tuning): fit per platform (Android, Windows, Linux, web),
// whose native text weights differ, and consider emboldening for the part of
// macOS's weight that is dilation rather than gamma.
const double kDefaultTextContrast = 1.5;

/// [DrawList2D.textGamma]'s default.
const double kDefaultTextGamma = 2.6;

/// How [DrawList2D.drawText] draws glyphs.
///
/// {@category 2D}
enum TextLane {
  /// The atlas for small text under a stable, screen-aligned scale, curves
  /// otherwise.
  auto,

  /// Glyphs rasterized on the CPU at exact pixel sizes, snapped to the pixel
  /// grid with quarter-pixel horizontal positions. Needs a uniform,
  /// unrotated scale; other transforms draw with [curves].
  atlas,

  /// Coverage computed per pixel from the glyph outlines, exact at any
  /// scale, rotation or perspective.
  curves,
}

/// The routing state [DrawList2D.drawText] keeps per layout, so each run
/// keeps its lane across small changes and leaves the atlas while the
/// layout's scale animates.
final class _TextRoute {
  _TextRoute(int runs) : atlas = List.filled(runs, false);

  double? scale;
  int stableDraws = 0;

  /// Per run, whether it is on the atlas.
  final List<bool> atlas;
}

/// An immediate list of 2D draws: quads, sprites, shapes, polygons and
/// text under a transform stack, tint, blend mode and rect clips, each
/// call writing GPU records in painter order.
///
/// A list is drawn by a `DrawList2DComponent` in a canvas layer, by
/// [CanvasRenderer] into an image, or by a Flutter host's `SceneCanvas`.
///
/// {@category 2D}
final class DrawList2D {
  DrawList2D({int initialCapacity = 256})
    : records = QuadRecordList(initialCapacity: initialCapacity) {
    reset();
  }

  /// The records this list writes, in painter order.
  @internal
  final QuadRecordList records;

  // The current transform (a, b, c, d, tx, ty), mapping (x, y) to
  // (a x + c y + tx, b x + d y + ty), then the saved stack after it.
  Float64List _stack = Float64List(_kStateFloats * 8);
  int _depth = 0;

  // Per state: the transform (6), the clip in layer units (4, left > right
  // when absent), the tint (4).
  static const int _kStateFloats = 14;

  BlendMode2D _blendMode = BlendMode2D.srcOver;
  final List<BlendMode2D> _savedBlendModes = [];

  final List<Material2D?> _savedMaterials = [];

  // The per-item values draws carry for the current material, or null for
  // zeros, and the ones saved with each state.
  Float32List? _itemValues;
  final List<Float32List?> _savedItemValues = [];

  /// Whether [mode] draws exactly with fixed-function blending, and so is
  /// accepted by [blendMode].
  static bool supportsBlendMode(BlendMode2D mode) =>
      canvasBlendEquation(mode) != null;

  /// The number of records.
  int get length => records.length;

  /// The number of instanced draws the list will take.
  int get runCount => records.runCount;

  /// The current save depth.
  int get saveCount => _depth + 1;

  /// Empties the list and resets its state, keeping its storage.
  void reset() {
    records.reset();
    _depth = 0;
    _setIdentity(0);
    _stack[6] = 1;
    _stack[7] = 1;
    _stack[8] = 0;
    _stack[9] = 0;
    _stack[10] = 1;
    _stack[11] = 1;
    _stack[12] = 1;
    _stack[13] = 1;
    _blendMode = BlendMode2D.srcOver;
    _savedBlendModes.clear();
    _material = null;
    _savedMaterials.clear();
    _itemValues = null;
    _savedItemValues.clear();
    _overdrawDepths = 0;
    _clips.clear();
    for (final layer in _layers) {
      _spareLists.add(layer.records);
    }
    _layers.clear();
    // Layers rendered before the last reset that this recording did not
    // reuse are done with; those rendered since may be reused next.
    for (final layer in _previousLayers) {
      LayerTextures.instance.release(layer.target);
    }
    _previousLayers
      ..clear()
      ..addAll(_renderedLayers);
    _renderedLayers.clear();
    _provisional = false;
  }

  // Clips raised into the stencil and layers opened, innermost last.
  final List<_Clip> _clips = [];
  final List<_Layer> _layers = [];
  final List<QuadRecordList> _spareLists = [];

  // Layers this recording rendered or reused, and those from before the
  // last reset, which a layer with the same records reuses.
  final List<_RenderedLayer> _renderedLayers = [];

  /// Whether a layer drawn here needs recording again, since a lost graphics
  /// context took its pixels.
  @internal
  bool get hasLostLayers => _renderedLayers.any((layer) => layer.target.lost);
  final List<_RenderedLayer> _previousLayers = [];

  // Draws go to the innermost layer's records, with the current material.
  QuadRecordList get _target =>
      (_clipList ?? (_layers.isEmpty ? records : _layers.last.records))
        ..material = _material
        ..itemValues = _itemValues;

  /// Whether a layer drew without its own pixels because the 2D shaders
  /// had not loaded yet, so a retained recording should be made again.
  @internal
  bool get provisional => _provisional;
  bool _provisional = false;

  // Overdraw-prevented draws so far, each drawn at its own depth.
  int _overdrawDepths = 0;

  /// Whether another draw can prevent overdraw before the list is reset.
  /// Each takes a distinct depth, and there are [kMaxOverdrawDepths].
  bool get canPreventOverdraw => _overdrawDepths < kMaxOverdrawDepths;

  void _setIdentity(int o) {
    final s = _stack;
    s[o] = 1;
    s[o + 1] = 0;
    s[o + 2] = 0;
    s[o + 3] = 1;
    s[o + 4] = 0;
    s[o + 5] = 0;
  }

  int get _o => _depth * _kStateFloats;

  /// Pushes the transform, clip, tint and blend mode.
  void save() {
    final o = _o;
    if (o + 2 * _kStateFloats > _stack.length) {
      final next = Float64List(_stack.length * 2)..setAll(0, _stack);
      _stack = next;
    }
    _stack.setRange(o + _kStateFloats, o + 2 * _kStateFloats, _stack, o);
    _depth++;
    _savedBlendModes.add(_blendMode);
    _savedMaterials.add(_material);
    // A copy, since a later set writes in place.
    final values = _itemValues;
    _savedItemValues.add(values == null ? null : Float32List.fromList(values));
  }

  /// Pops the state pushed by the matching [save] or [saveLayer], lifting
  /// the path clips made since and compositing the layer it opened. Does
  /// nothing at depth 0.
  void restore() {
    if (_depth == 0) return;
    while (_clips.isNotEmpty && _clips.last.depth == _depth) {
      _lowerClip(_clips.removeLast());
    }
    final layer = _layers.isNotEmpty && _layers.last.depth == _depth
        ? _layers.removeLast()
        : null;
    _depth--;
    _blendMode = _savedBlendModes.removeLast();
    final saved = _savedMaterials.removeLast();
    // A layer's pixels composite as they are.
    _material = null;
    if (layer != null) _compositeLayer(layer);
    _material = saved;
    _itemValues = _savedItemValues.removeLast();
  }

  /// Restores until [saveCount] equals [count].
  void restoreToCount(int count) {
    while (saveCount > math.max(count, 1)) {
      restore();
    }
  }

  /// Clips what follows, until the [restore] matching the current save, to
  /// [path]'s fill in the current space, under its fill type. Returns false
  /// and leaves the clip unchanged when the fill has more vertices than its
  /// overlaps can be resolved for.
  ///
  /// A path clip draws the fill into the stencil, so its edges antialias
  /// per sample on a multisampled target, as Flutter's canvas clips. It
  /// clips in [CanvasRenderer] and screen layers; a world layer draws what
  /// it clips unclipped.
  // TODO(canvas-world-clips): clip in world layers, whose stencil holds
  // overdraw marks and coverage cutouts.
  bool clipCanvasPath(CanvasPath path) {
    var drawn = _drawnCanvasPaths[path];
    if (drawn == null || drawn.version != path.version) {
      drawn = _drawnCanvasPaths[path] = _DrawnPath(path.contours, path.version);
    }
    return _clipContours(drawn, path.fillType == PathFillType2D.evenOdd);
  }

  /// Clips to a host's own path as [clipCanvasPath] clips to a [CanvasPath].
  /// [path] keys the cache, and [read] recovers its contours the first time
  /// it is seen, null when they cannot be read back, which returns false.
  @internal
  bool clipHostPath(
    Object path,
    bool evenOdd,
    List<PathContour>? Function() read,
  ) {
    final drawn = _drawnPaths[path] ??= _DrawnPath(read(), 0);
    if (drawn.contours == null) return false;
    return _clipContours(drawn, evenOdd);
  }

  bool _clipContours(_DrawnPath drawn, bool evenOdd) {
    final contours = drawn.contours!;
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final basis =
        math.sqrt(math.max(ta * ta + tb * tb, tc * tc + td * td)) * curveScale;
    final bucket = basis == 0
        ? 1.0
        : math.pow(2, (math.log(basis) / math.ln2).ceilToDouble()).toDouble();
    if (drawn.fillScale != bucket || drawn.fillEvenOdd != evenOdd) {
      drawn
        ..fillScale = bucket
        ..fillEvenOdd = evenOdd
        ..fill = fillTriangles([
          for (final c in contours) flattenContour(c, bucket),
        ], evenOdd: evenOdd);
    }
    final fill = drawn.fill;
    if (fill == null) return false;
    final clip = _Clip(
      _depth,
      _target,
      fill.vertices,
      fill.triangles,
      Float64List.fromList(Float64List.sublistView(s, o, o + _kStateFloats)),
    );
    final target = clip.target;
    final level = target.clipLevel;
    target.clipWrite = 1;
    _drawClip(clip);
    target
      ..clipLevel = level + 1
      ..clipWrite = 0;
    _clips.add(clip);
    return true;
  }

  // Lowers the stencil [clip] raised, under the state it was raised in.
  void _lowerClip(_Clip clip) {
    final target = clip.target;
    final level = target.clipLevel;
    target.clipWrite = -1;
    _drawClip(clip);
    target
      ..clipLevel = level - 1
      ..clipWrite = 0;
  }

  // Draws [clip]'s fill under the state it was made in, into its list.
  void _drawClip(_Clip clip) {
    final o = _o;
    final current = Float64List.fromList(
      Float64List.sublistView(_stack, o, o + _kStateFloats),
    );
    _stack.setRange(o, o + _kStateFloats, clip.state);
    final layers = _layers.length;
    final mode = _blendMode;
    _blendMode = BlendMode2D.srcOver;
    final drawnWith = _material;
    _material = null;
    // A clip writes into the list it was made in, which an inner layer
    // still open does not change.
    final saved = _clipList;
    _clipList = clip.target;
    for (var i = 0; i < clip.vertices.length; i++) {
      drawTrianglesComponents(clip.vertices[i], clip.triangles[i], 1, 1, 1, 1);
    }
    _clipList = saved;
    assert(_layers.length == layers);
    _blendMode = mode;
    _material = drawnWith;
    _stack.setRange(o, o + _kStateFloats, current);
  }

  QuadRecordList? _clipList;

  /// Draws what follows, until the matching [restore], into an offscreen
  /// layer, then composites the layer with [opacity] and [blendMode], as
  /// Flutter's canvas composites a save layer. The layer covers what was
  /// drawn into it, within the clip and [bounds] (in the current space)
  /// when given. Draws into it start with no blend mode of their own.
  ///
  /// With [alphaFromLuminance], the layer composites as a mask whose alpha
  /// is its unpremultiplied luminance, with no color, as the luminance to
  /// alpha color matrix filter makes it; a [blendMode] of
  /// [BlendMode2D.dstIn] then masks what is under it.
  ///
  /// The layer renders when restored, at [layerPixelRatio] pixels per
  /// layer unit, and one whose records and textures match a layer from
  /// before the last [reset] reuses its pixels. Throws for a [blendMode]
  /// [supportsBlendMode] rejects.
  // TODO(canvas-layer-resolution): render a layer at the scale it is drawn
  // at, which a zooming camera or a world layer changes after recording.
  void saveLayer({
    Rect2D? bounds,
    double opacity = 1,
    BlendMode2D blendMode = BlendMode2D.srcOver,
    bool alphaFromLuminance = false,
  }) {
    if (!supportsBlendMode(blendMode)) {
      throw ArgumentError.value(
        blendMode,
        'blendMode',
        'is not expressible with fixed-function blending',
      );
    }
    Rect2D? layerBounds;
    if (bounds != null) {
      final s = _stack;
      final o = _o;
      final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
      final tx = s[o + 4], ty = s[o + 5];
      var left = double.infinity, top = double.infinity;
      var right = double.negativeInfinity, bottom = double.negativeInfinity;
      for (final (x, y) in [
        (bounds.left, bounds.top),
        (bounds.right, bounds.top),
        (bounds.left, bounds.bottom),
        (bounds.right, bounds.bottom),
      ]) {
        final lx = ta * x + tc * y + tx, ly = tb * x + td * y + ty;
        left = math.min(left, lx);
        right = math.max(right, lx);
        top = math.min(top, ly);
        bottom = math.max(bottom, ly);
      }
      layerBounds = Rect2D.fromLTRB(left, top, right, bottom);
    }
    save();
    final list = _spareLists.isEmpty
        ? QuadRecordList(initialCapacity: 64)
        : (_spareLists.removeLast()..reset());
    _layers.add(
      _Layer(_depth, list, layerBounds, opacity, blendMode, alphaFromLuminance),
    );
    _blendMode = BlendMode2D.srcOver;
    material = null;
  }

  /// Pixels per layer unit that [saveLayer] layers render at, or null for
  /// [devicePixelRatio].
  double? layerPixelRatio;

  // Layers larger than this many pixels a side render at a lower scale.
  static const int _maxLayerPixels = 4096;

  // Renders [layer] (or reuses its pixels) and draws it into the list now
  // current.
  void _compositeLayer(_Layer layer) {
    final list = layer.records;
    final box = list.layerBounds();
    if (box == null) {
      _spareLists.add(list);
      return;
    }
    final ratio = layerPixelRatio ?? devicePixelRatio;
    var scale = ratio > 0 ? ratio : 1.0;
    // Two pixels past the records' bounds for their antialiased edges.
    final margin = 2 / scale;
    var (left, top, right, bottom) = (
      box.$1 - margin,
      box.$2 - margin,
      box.$3 + margin,
      box.$4 + margin,
    );
    final s = _stack;
    final o = _o;
    final limits = [
      if (layer.bounds != null) layer.bounds!,
      if (s[o + 6] <= s[o + 8])
        Rect2D.fromLTRB(s[o + 6], s[o + 7], s[o + 8], s[o + 9]),
    ];
    for (final r in limits) {
      left = math.max(left, r.left);
      top = math.max(top, r.top);
      right = math.min(right, r.right);
      bottom = math.min(bottom, r.bottom);
    }
    if (right <= left || bottom <= top) {
      _spareLists.add(list);
      return;
    }
    final extent = math.max(right - left, bottom - top) * scale;
    if (extent > _maxLayerPixels) scale *= _maxLayerPixels / extent;
    // Whole pixels, on the grid the layer space has at the scale.
    final x0 = (left * scale).floor(), y0 = (top * scale).floor();
    final width = (right * scale).ceil() - x0;
    final height = (bottom * scale).ceil() - y0;
    final originX = x0 / scale, originY = y0 / scale;
    var target = _reuseLayer(list, originX, originY, width, height, scale);
    if (target == null) {
      if (!canvasShadersReady()) {
        // Drawn into the list as it is until the shaders load. A mask has
        // nothing to stand in for it.
        if (!layer.alphaFromLuminance) {
          _target.appendTransformed(
            list,
            a: 1,
            b: 0,
            c: 0,
            d: 1,
            tx: 0,
            ty: 0,
            ma: layer.opacity,
          );
        }
        _provisional = true;
        _spareLists.add(list);
        return;
      }
      target = LayerTextures.instance.tryRender(
        list,
        originX,
        originY,
        width,
        height,
        scale,
      );
      if (target == null) {
        // No texture to be had, so the content draws without the layer.
        if (!layer.alphaFromLuminance) {
          _target.appendTransformed(
            list,
            a: 1,
            b: 0,
            c: 0,
            d: 1,
            tx: 0,
            ty: 0,
            ma: layer.opacity,
          );
        }
        _spareLists.add(list);
        return;
      }
      _renderedLayers.add(
        _RenderedLayer(target, originX, originY, scale, _snapshot(list)),
      );
    }
    _spareLists.add(list);
    // The layer's rect, or for a mode that changes what a clear source
    // covers (a mask's dstIn), everything drawn under it so far, as
    // Flutter's canvas composites an unbounded layer over the whole clip.
    // Outside the layer the sampler reads its clear margin, or the clear
    // texels past it in a texture larger than the layer.
    final w = width / scale, h = height / scale;
    final tw = target.textureWidth / scale, th = target.textureHeight / scale;
    var (qx0, qy0, qx1, qy1) = (originX, originY, originX + w, originY + h);
    final under = _zeroSensitive(layer.blendMode)
        ? _target.layerBounds()
        : null;
    if (under != null) {
      qx0 = math.min(qx0, under.$1);
      qy0 = math.min(qy0, under.$2);
      qx1 = math.max(qx1, under.$3);
      qy1 = math.max(qy1, under.$4);
    }
    _target.add(
      texture: target.texture,
      filter: CanvasFilter.linear,
      blendMode: layer.blendMode,
      hasScissor: s[o + 6] <= s[o + 8],
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: qx1 - qx0,
      axY: 0,
      ayX: 0,
      ayY: qy1 - qy0,
      originX: qx0,
      originY: qy0,
      u0: (qx0 - originX) / tw,
      v0: (qy0 - originY) / th,
      u1: (qx1 - originX) / tw,
      v1: (qy1 - originY) / th,
      r: 1,
      g: 1,
      b: 1,
      a: layer.opacity,
      flags: layer.alphaFromLuminance ? kQuadFlagLuminanceAlpha : 0,
    );
  }

  // Whether [mode] changes the destination under a clear source.
  static bool _zeroSensitive(BlendMode2D mode) => switch (mode) {
    BlendMode2D.clear ||
    BlendMode2D.src ||
    BlendMode2D.srcIn ||
    BlendMode2D.dstIn ||
    BlendMode2D.srcOut ||
    BlendMode2D.dstATop ||
    BlendMode2D.modulate => true,
    _ => false,
  };

  // A rendered layer from before the last reset matching [list] at the
  // place and scale, claimed for this recording.
  LayerTarget? _reuseLayer(
    QuadRecordList list,
    double originX,
    double originY,
    int width,
    int height,
    double scale,
  ) {
    for (var i = 0; i < _previousLayers.length; i++) {
      final layer = _previousLayers[i];
      final target = layer.target;
      if (target.lost ||
          target.width != width ||
          target.height != height ||
          layer.originX != originX ||
          layer.originY != originY ||
          layer.scale != scale ||
          !layer.snapshot.matches(list)) {
        continue;
      }
      _previousLayers.removeAt(i);
      _renderedLayers.add(layer);
      return target;
    }
    return null;
  }

  static _LayerSnapshot _snapshot(QuadRecordList list) => _LayerSnapshot(
    Float32List.fromList(
      Float32List.sublistView(list.data, 0, list.slotCount * kQuadRecordFloats),
    ),
    [for (var r = 0; r < list.runCount; r++) _RunState.of(list.run(r))],
    list.hasItems
        ? Float32List.fromList(
            Float32List.sublistView(
              list.items,
              0,
              list.slotCount * kCanvasItemFloats,
            ),
          )
        : null,
  );

  /// The material subsequent draws are drawn with, or null for none. Saved
  /// and restored with the rest of the state. See [Material2D].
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

  /// Sets the value subsequent draws carry for [name], one of the per-item
  /// values the current [material]'s `.fmat` declares under
  /// `instance_attributes`. [value] is a `num` for a `float`, or the
  /// matching `Vector2`, `Vector3` or `Vector4`.
  ///
  /// Draws with different values still batch into one draw call, where
  /// different [Material2D.parameters] would need a material each. Saved
  /// and restored with the rest of the state. A value never set is zero.
  ///
  /// Throws a [StateError] with no material set, and an [ArgumentError]
  /// when the material declares no such value or [value] is not of its
  /// type.
  void setInstanceAttribute(String name, Object value) {
    final material = _material;
    if (material == null) {
      throw StateError(
        'Set DrawList2D.material before the instance attributes its draws '
        'carry.',
      );
    }
    material.writeInstanceAttribute(
      _itemValues ??= Float32List(kCanvasItemFloats),
      name,
      value,
    );
  }

  /// Starts the current material's per-item values from [values], an item's
  /// [kCanvasItemFloats] floats, or from zeros for null.
  @internal
  void copyInstanceAttributes(Float32List? values) {
    _itemValues = values == null ? null : Float32List.fromList(values);
  }

  /// The blend mode for subsequent draws. Throws for a mode
  /// [supportsBlendMode] rejects.
  BlendMode2D get blendMode => _blendMode;
  set blendMode(BlendMode2D mode) {
    if (!supportsBlendMode(mode)) {
      throw ArgumentError.value(
        mode,
        'mode',
        'is not expressible with fixed-function blending',
      );
    }
    _blendMode = mode;
  }

  /// Multiplies subsequent draws by [color] (straight alpha), on top of the
  /// tint already in effect.
  void tint(Rgba color) {
    final s = _stack;
    final o = _o + 10;
    s[o] *= color.r;
    s[o + 1] *= color.g;
    s[o + 2] *= color.b;
    s[o + 3] *= color.a;
  }

  /// Multiplies subsequent draws' alpha by [opacity].
  void opacity(double opacity) => _stack[_o + 13] *= opacity;

  /// Prepends a translation to the current transform.
  void translate(double dx, double dy) {
    final s = _stack;
    final o = _o;
    s[o + 4] += s[o] * dx + s[o + 2] * dy;
    s[o + 5] += s[o + 1] * dx + s[o + 3] * dy;
  }

  /// Prepends a scale to the current transform.
  void scale(double sx, [double? sy]) {
    final y = sy ?? sx;
    final s = _stack;
    final o = _o;
    s[o] *= sx;
    s[o + 1] *= sx;
    s[o + 2] *= y;
    s[o + 3] *= y;
  }

  /// Prepends a rotation by [radians] to the current transform, clockwise on
  /// screen in a y-down space.
  void rotate(double radians) {
    final c = math.cos(radians);
    final sn = math.sin(radians);
    transform(c, sn, -sn, c, 0, 0);
  }

  /// Prepends the affine transform mapping (x, y) to
  /// (a x + c y + tx, b x + d y + ty).
  void transform(double a, double b, double c, double d, double tx, double ty) {
    final s = _stack;
    final o = _o;
    final a0 = s[o], b0 = s[o + 1], c0 = s[o + 2], d0 = s[o + 3];
    s[o] = a0 * a + c0 * b;
    s[o + 1] = b0 * a + d0 * b;
    s[o + 2] = a0 * c + c0 * d;
    s[o + 3] = b0 * c + d0 * d;
    s[o + 4] += a0 * tx + c0 * ty;
    s[o + 5] += b0 * tx + d0 * ty;
  }

  /// Replaces the current transform.
  void setTransform(
    double a,
    double b,
    double c,
    double d,
    double tx,
    double ty,
  ) {
    final s = _stack;
    final o = _o;
    s[o] = a;
    s[o + 1] = b;
    s[o + 2] = c;
    s[o + 3] = d;
    s[o + 4] = tx;
    s[o + 5] = ty;
  }

  /// The current transform as (a, b, c, d, tx, ty).
  List<double> get currentTransform {
    final o = _o;
    return List<double>.unmodifiable(_stack.sublist(o, o + 6));
  }

  /// Whether the current transform keeps rectangles axis-aligned, which a
  /// clip needs.
  bool get isAxisAligned {
    final o = _o;
    final s = _stack;
    return (s[o + 1] == 0 && s[o + 2] == 0) || (s[o] == 0 && s[o + 3] == 0);
  }

  /// Intersects the clip with [rect] in the current space, by the scissor,
  /// or under a rotation or skew through the stencil as [clipCanvasPath]
  /// clips. Returns false and leaves the clip unchanged only when it would
  /// take the stencil and the rect has no area.
  bool clipRect(Rect2D rect) {
    if (!isAxisAligned) {
      return clipCanvasPath(
        CanvasPath()
          ..moveTo(rect.left, rect.top)
          ..lineTo(rect.right, rect.top)
          ..lineTo(rect.right, rect.bottom)
          ..lineTo(rect.left, rect.bottom)
          ..close(),
      );
    }
    final s = _stack;
    final o = _o;
    final x0 = s[o] * rect.left + s[o + 2] * rect.top + s[o + 4];
    final y0 = s[o + 1] * rect.left + s[o + 3] * rect.top + s[o + 5];
    final x1 = s[o] * rect.right + s[o + 2] * rect.bottom + s[o + 4];
    final y1 = s[o + 1] * rect.right + s[o + 3] * rect.bottom + s[o + 5];
    var left = math.min(x0, x1);
    var top = math.min(y0, y1);
    var right = math.max(x0, x1);
    var bottom = math.max(y0, y1);
    if (s[o + 6] <= s[o + 8]) {
      left = math.max(left, s[o + 6]);
      top = math.max(top, s[o + 7]);
      right = math.min(right, s[o + 8]);
      bottom = math.min(bottom, s[o + 9]);
      if (right < left) right = left;
      if (bottom < top) bottom = top;
    }
    s[o + 6] = left;
    s[o + 7] = top;
    s[o + 8] = right;
    s[o + 9] = bottom;
    return true;
  }

  /// Fills [rect] with [color], or strokes it when [strokeWidth] is given (0
  /// strokes a one-pixel hairline).
  ///
  /// By default a fill is one quad with hard edges, the cheapest way to draw
  /// a rect and exact when its edges land on pixel boundaries. With
  /// [antiAlias], or when stroking, it is an analytic shape with
  /// antialiased edges and the same coverage Flutter's canvas gives it,
  /// [join] shaping the stroke's corners ([miterLimit] below the square root
  /// of two turns a miter into a bevel, as on the canvas). A [gradient]
  /// fills it in place of [color], whose alpha it keeps as its opacity, and
  /// makes it an analytic shape.
  void drawRect(
    Rect2D rect,
    Rgba color, {
    bool antiAlias = false,
    double? strokeWidth,
    CanvasStrokeJoin join = CanvasStrokeJoin.miter,
    double miterLimit = 4,
    CanvasGradient? gradient,
  }) {
    if (antiAlias || strokeWidth != null || gradient != null) {
      _shape(
        type: CanvasShapeType.rect,
        centerX: rect.center.x,
        centerY: rect.center.y,
        halfWidth: rect.width / 2,
        halfHeight: rect.height / 2,
        strokeWidth: strokeWidth,
        join: join == CanvasStrokeJoin.miter && miterLimit < math.sqrt2
            ? CanvasStrokeJoin.bevel
            : join,
        pixelMinimum: strokeWidth == null
            ? CanvasPixelMinimum.scaleAlpha
            : CanvasPixelMinimum.none,
        color: color,
        gradient: gradient,
      );
      return;
    }
    _quad(
      texture: null,
      filter: CanvasFilter.linear,
      x: rect.left,
      y: rect.top,
      w: rect.width,
      h: rect.height,
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: color.r,
      g: color.g,
      b: color.b,
      a: color.a,
      flags: kQuadFlagSolid,
    );
  }

  /// Fills a circle, or strokes it when [strokeWidth] is given, with
  /// antialiased edges matching Flutter's canvas, in [gradient] when given
  /// (see [drawRect]).
  void drawCircle(
    Vector2 center,
    double radius,
    Rgba color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) => drawCircleComponents(
    center.x,
    center.y,
    radius,
    color,
    strokeWidth: strokeWidth,
    gradient: gradient,
  );

  /// [drawCircle] with its center as coordinates, for a caller holding them
  /// in double precision.
  @internal
  void drawCircleComponents(
    double centerX,
    double centerY,
    double radius,
    Rgba color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) {
    _shape(
      type: CanvasShapeType.circle,
      centerX: centerX,
      centerY: centerY,
      halfWidth: radius,
      halfHeight: radius,
      strokeWidth: strokeWidth,
      color: color,
      gradient: gradient,
    );
  }

  /// Fills a circle, or strokes it when [strokeWidth] is given, antialiased
  /// the way Flutter's canvas does where it draws no distance fields (see
  /// [CanvasShapeType.analyticCircle]).
  @internal
  void drawAnalyticCircle(
    double centerX,
    double centerY,
    double radius,
    Rgba color, {
    double? strokeWidth,
  }) {
    _shape(
      type: CanvasShapeType.analyticCircle,
      centerX: centerX,
      centerY: centerY,
      halfWidth: radius,
      halfHeight: radius,
      strokeWidth: strokeWidth,
      color: color,
    );
  }

  /// Fills the oval inscribed in [rect], or strokes it when [strokeWidth] is
  /// given, with antialiased edges matching Flutter's canvas, in [gradient]
  /// when given (see [drawRect]).
  void drawOval(
    Rect2D rect,
    Rgba color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) {
    // A circle when it can be, as on the canvas.
    if (isSquareAsFloats(rect) &&
        (strokeWidth == null || strokeWidth < rect.width)) {
      drawCircleComponents(
        rect.left + rect.width / 2,
        rect.top + rect.height / 2,
        rect.width / 2,
        color,
        strokeWidth: strokeWidth,
        gradient: gradient,
      );
      return;
    }
    _shape(
      type: CanvasShapeType.oval,
      centerX: rect.center.x,
      centerY: rect.center.y,
      halfWidth: rect.width / 2,
      halfHeight: rect.height / 2,
      strokeWidth: strokeWidth,
      color: color,
      gradient: gradient,
    );
  }

  /// Whether [rse] has one circular radius at every corner, which
  /// [drawRSuperellipse] draws as one shape; others take one per quadrant,
  /// and their strokes follow their path.
  static bool supportsRSuperellipse(RRect2D rse) {
    bool near(double a, double b) => (a - b).abs() <= 1e-3;
    final r = rse.tlRadiusX;
    return r > 1e-3 &&
        near(rse.tlRadiusY, r) &&
        near(rse.trRadiusX, r) &&
        near(rse.trRadiusY, r) &&
        near(rse.blRadiusX, r) &&
        near(rse.blRadiusY, r) &&
        near(rse.brRadiusX, r) &&
        near(rse.brRadiusY, r);
  }

  /// Fills [rse], or strokes it when [strokeWidth] is given, with
  /// antialiased edges matching Flutter's canvas.
  void drawRSuperellipse(RRect2D rse, Rgba color, {double? strokeWidth}) {
    if (!supportsRSuperellipse(rse)) {
      _unevenRSuperellipse(rse, color, strokeWidth);
      return;
    }
    final rect = rse.outerRect;
    final w = rect.width.abs(), h = rect.height.abs();
    // Radii scale down together until adjacent ones fit the side between
    // them (RoundingRadii::Scaled).
    var radius = rse.tlRadiusX;
    if (2 * radius > w) radius = math.min(radius, w / 2);
    if (2 * radius > h) radius = math.min(radius, h / 2);
    final params = superellipseParameters(w / 2, h / 2, radius);
    final radii = params.radii;
    _shape(
      type: CanvasShapeType.roundSuperellipse,
      centerX: rse.centerX,
      centerY: rse.centerY,
      halfWidth: w / 2,
      halfHeight: h / 2,
      radiusBottomRight: radii[0],
      radiusTopRight: radii[1],
      radiusBottomLeft: radii[2],
      radiusTopLeft: radii[3],
      strokeWidth: strokeWidth,
      color: color,
      extra: params.rest,
    );
  }

  // A superellipse whose corners differ: filled a quadrant a shape, each
  // shading the pixels Flutter's canvas assigns it, and stroked along its
  // path as Flutter's canvas strokes one.
  void _unevenRSuperellipse(RRect2D rse, Rgba color, double? strokeWidth) {
    final rect = rse.outerRect;
    final w = rect.width.abs(), h = rect.height.abs();
    if (strokeWidth != null) {
      final s = _stack;
      final o = _o;
      final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
      final basis =
          math.sqrt(math.max(ta * ta + tb * tb, tc * tc + td * td)) *
          curveScale;
      if (basis == 0) return;
      final alpha = color.a * strokeAlphaCoverage(strokeWidth, basis);
      drawTriangleStripComponents(
        strokeContours(
          [superellipseContourOf(rse)],
          width: math.max(strokeWidth, kMinStrokePixels / basis),
          join: StrokeJoin2D.miter,
          cap: StrokeCap2D.butt,
          miterLimit: 4,
          scale: basis,
        ),
        color.r,
        color.g,
        color.b,
        alpha,
        preventOverdraw: alpha < 1 && canPreventOverdraw,
      );
      return;
    }
    if (w == 0 || h == 0) return;
    final quadrants = superellipseQuadrantParameters(rse);
    for (var i = 0; i < quadrants.length; i++) {
      final (:radii, :rest, :splits) = quadrants[i];
      _shape(
        type: CanvasShapeType.superellipseQuadrant,
        centerX: rse.centerX,
        centerY: rse.centerY,
        halfWidth: w / 2,
        halfHeight: h / 2,
        radiusBottomRight: radii[0],
        radiusTopRight: radii[1],
        radiusBottomLeft: radii[2],
        radiusTopLeft: radii[3],
        color: color,
        flags: i << kShapeFlagQuadrantShift,
        extra: rest,
        splits: splits,
      );
    }
  }

  /// Whether [rrect] has circular corners, which [drawRRect] requires.
  static bool supportsRRect(RRect2D rrect) {
    bool near(double a, double b) => (a - b).abs() <= 1e-3;
    final r = rrect.scaleRadii();
    return near(r.tlRadiusX, r.tlRadiusY) &&
        near(r.trRadiusX, r.trRadiusY) &&
        near(r.blRadiusX, r.blRadiusY) &&
        near(r.brRadiusX, r.brRadiusY);
  }

  /// Fills [rrect], or strokes it when [strokeWidth] is given, with
  /// antialiased edges matching Flutter's canvas, in [gradient] when given
  /// (see [drawRect]). Its corners must be circular (see [supportsRRect]).
  void drawRRect(
    RRect2D rrect,
    Rgba color, {
    double? strokeWidth,
    CanvasGradient? gradient,
  }) {
    assert(supportsRRect(rrect), 'elliptical corners are not supported');
    // Flutter scales radii that overlap down to fit.
    final r = rrect.scaleRadii();
    _shape(
      type: CanvasShapeType.roundRect,
      centerX: r.centerX,
      centerY: r.centerY,
      halfWidth: r.width / 2,
      halfHeight: r.height / 2,
      radiusBottomRight: r.brRadiusX,
      radiusTopRight: r.trRadiusX,
      radiusBottomLeft: r.blRadiusX,
      radiusTopLeft: r.tlRadiusX,
      strokeWidth: strokeWidth,
      pixelMinimum: strokeWidth == null
          ? CanvasPixelMinimum.scaleAlpha
          : CanvasPixelMinimum.none,
      color: color,
      gradient: gradient,
    );
  }

  /// Draws a line from [p0] to [p1] [width] wide (0 draws a one-pixel
  /// hairline) with antialiased edges matching Flutter's canvas.
  void drawLine(
    Vector2 p0,
    Vector2 p1,
    Rgba color, {
    double width = 0,
    StrokeCap2D cap = StrokeCap2D.butt,
  }) =>
      drawLineComponents(p0.x, p0.y, p1.x, p1.y, color, width: width, cap: cap);

  /// [drawLine] with its ends as coordinates, for a caller holding them in
  /// double precision.
  @internal
  void drawLineComponents(
    double x0,
    double y0,
    double x1,
    double y1,
    Rgba color, {
    double width = 0,
    StrokeCap2D cap = StrokeCap2D.butt,
  }) {
    final dx = x1 - x0, dy = y1 - y0;
    final length = math.sqrt(dx * dx + dy * dy);
    // A zero-length line with butt caps covers nothing.
    if (length == 0 && cap == StrokeCap2D.butt) return;
    final halfWidth = width / 2;
    final halfLength = cap == StrokeCap2D.butt
        ? length / 2
        : length / 2 + halfWidth;
    // The line is a rect along the segment, centered on its midpoint.
    final ux = length > 0 ? dx / length : 1.0;
    final uy = length > 0 ? dy / length : 0.0;
    final round = cap == StrokeCap2D.round;
    final radius = halfWidth;
    _shape(
      type: round ? CanvasShapeType.roundRect : CanvasShapeType.rect,
      centerX: 0,
      centerY: 0,
      halfWidth: halfLength,
      halfHeight: halfWidth,
      radiusBottomRight: round ? radius : 0,
      radiusTopRight: round ? radius : 0,
      radiusBottomLeft: round ? radius : 0,
      radiusTopLeft: round ? radius : 0,
      // A hairline stays one pixel at any scale, so it does not fade.
      pixelMinimum: width == 0
          ? CanvasPixelMinimum.keepAlpha
          : CanvasPixelMinimum.scaleAlpha,
      color: color,
      // Unit x along the line and y to its right, at the midpoint.
      shapeA: ux,
      shapeB: uy,
      shapeC: -uy,
      shapeD: ux,
      shapeX: (x0 + x1) / 2,
      shapeY: (y0 + y1) / 2,
      flags: round ? kShapeFlagCapRadius : 0,
    );
  }

  /// Whether [drawCanvasPath]'s raster lane accumulates coverage on the GPU, into
  /// half-float atlas pages, rather than on the CPU.
  static bool rasterizeOnGpu = true;

  /// Device pixels one list unit covers before the list's transform, which
  /// sets how finely [drawCanvasPath] flattens curves: the target's pixel ratio
  /// for a list in logical pixels, or a world layer's pixels per unit.
  double curveScale = 1;

  static final Expando<_DrawnPath> _drawnPaths = Expando('DrawList2D paths');

  /// Fills [path] with straight-alpha [color] under its fill type, or strokes
  /// it when [strokeWidth] is given with [join], [cap] and [miterLimit],
  /// tessellated as Flutter's canvas tessellates a path, so multisampled
  /// targets (the overlay, [CanvasRenderer]) antialias it as Flutter does.
  /// A [gradient] colors it in place of [color], whose alpha it keeps as its
  /// opacity. A change to the path shows the next time it is drawn. Returns
  /// false and draws nothing when a fill has more vertices than its overlaps
  /// can be resolved for.
  ///
  /// Curves flatten for the current transform's scale times [curveScale],
  /// rounded up to a power of two, so a path redrawn under a slowly changing
  /// zoom tessellates again only when that doubles or halves. A stroke
  /// thinner than a device pixel draws a pixel wide and fades, and a
  /// translucent one blends each sample once.
  ///
  /// With [raster], the path is instead rasterized once per scale with
  /// exact area coverage into a shared atlas and drawn as one textured quad,
  /// antialiased exactly on any target, for complex art redrawn often. It
  /// resamples between the scales it was rasterized at, and a path too large
  /// for an atlas page, or drawn with a gradient, tessellates instead.
  ///
  /// [smoothEdges] antialiases the path's edges without multisampling, for
  /// a target that has none: a ramp a device pixel wide straddles each edge
  /// of a fill, and a stroke narrows by a pixel and ramps out from both
  /// sides, so edges sit where the path's do. A sample blends once however
  /// many ramps reach it. It needs the source-over blend mode, no material,
  /// and one of the list's overdraw-prevented draws (see
  /// [canPreventOverdraw]); otherwise a fill falls back to ramps outside its
  /// edges, about half a pixel out, and a stroke draws unsmoothed.
  // TODO(draw-list-path-aa): smooth a gradient's edges too, whose shape
  // records take no overdraw depth yet, and fade a fill thinner than a
  // pixel as a thin stroke fades.
  bool drawCanvasPath(
    CanvasPath path,
    Rgba color, {
    double? strokeWidth,
    StrokeJoin2D join = StrokeJoin2D.miter,
    StrokeCap2D cap = StrokeCap2D.butt,
    double miterLimit = 4,
    bool raster = false,
    bool smoothEdges = false,
    CanvasGradient? gradient,
  }) {
    var drawn = _drawnCanvasPaths[path];
    if (drawn == null || drawn.version != path.version) {
      drawn = _drawnCanvasPaths[path] = _DrawnPath(path.contours, path.version);
    }
    return _drawContours(
      path,
      drawn,
      path.fillType == PathFillType2D.evenOdd,
      color,
      strokeWidth,
      join,
      cap,
      miterLimit,
      raster,
      smoothEdges,
      gradient,
    );
  }

  /// Draws a host's own path as [drawCanvasPath] draws a [CanvasPath].
  /// [path] keys the cache, and [read] recovers its contours the first time
  /// it is seen (null when they cannot be read back, which returns false)
  /// and says whether it holds contours they miss.
  @internal
  bool drawHostPath(
    Object path,
    bool evenOdd,
    ({List<PathContour>? contours, bool hidesContours}) Function() read,
    Rgba color, {
    double? strokeWidth,
    StrokeJoin2D join = StrokeJoin2D.miter,
    StrokeCap2D cap = StrokeCap2D.butt,
    double miterLimit = 4,
    bool raster = false,
    bool smoothEdges = false,
    CanvasGradient? gradient,
  }) {
    var drawn = _drawnPaths[path];
    if (drawn == null) {
      final recovered = read();
      drawn = _drawnPaths[path] = _DrawnPath(recovered.contours, 0)
        ..hidesContours = recovered.hidesContours;
    }
    if (drawn.contours == null) return false;
    return _drawContours(
      path,
      drawn,
      evenOdd,
      color,
      strokeWidth,
      join,
      cap,
      miterLimit,
      raster,
      smoothEdges,
      gradient,
    );
  }

  static final Expando<_DrawnPath> _drawnCanvasPaths = Expando(
    'DrawList2D canvas paths',
  );

  // Draws [drawn]'s contours, cached against [path] (a host path or a
  // CanvasPath) in the atlases.
  bool _drawContours(
    Object path,
    _DrawnPath drawn,
    bool evenOdd,
    Rgba color,
    double? strokeWidth,
    StrokeJoin2D join,
    StrokeCap2D cap,
    double miterLimit,
    bool raster,
    bool smoothEdges,
    CanvasGradient? gradient,
  ) {
    final contours = drawn.contours!;
    // Flutter's display list draws a filled rect path (or a stroked and
    // closed one) as a rect and a two-point path as a line, whatever the
    // paint (DisplayListBuilder::DrawPath).
    if (gradient == null && !raster && !drawn.hidesContours) {
      final (rect, closed, line) = drawn.simpleShape;
      if (rect != null && (strokeWidth == null || closed)) {
        drawRect(
          rect,
          color,
          antiAlias: true,
          strokeWidth: strokeWidth,
          join: switch (join) {
            StrokeJoin2D.miter => CanvasStrokeJoin.miter,
            StrokeJoin2D.bevel => CanvasStrokeJoin.bevel,
            StrokeJoin2D.round => CanvasStrokeJoin.round,
          },
          miterLimit: miterLimit,
        );
        return true;
      }
      if (line != null) {
        drawLineComponents(
          line.$1,
          line.$2,
          line.$3,
          line.$4,
          color,
          width: strokeWidth ?? 0,
          cap: cap,
        );
        return true;
      }
    }
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final basis =
        math.sqrt(math.max(ta * ta + tb * tb, tc * tc + td * td)) * curveScale;
    if (basis == 0) return true;
    // Source-over leaves the target as it is under a clear color, and a
    // transform that flattens the plane leaves a fill no area.
    if (_blendMode == BlendMode2D.srcOver &&
        _material == null &&
        gradient == null &&
        (color.a * s[o + 13] == 0 ||
            (strokeWidth == null && ta * td - tb * tc == 0))) {
      return true;
    }
    // The scale rounded up to a power of two.
    final bucket = math
        .pow(2, (math.log(basis) / math.ln2).ceilToDouble())
        .toDouble();
    final resolveEdges =
        smoothEdges &&
        gradient == null &&
        _blendMode == BlendMode2D.srcOver &&
        _material == null &&
        canPreventOverdraw;
    if (raster &&
        gradient == null &&
        _drawRasterPath(
          path,
          drawn,
          evenOdd,
          color,
          bucket,
          basis,
          strokeWidth,
          join,
          cap,
          miterLimit,
        )) {
      return true;
    }
    if (strokeWidth == null) {
      if (drawn.fillScale != bucket || drawn.fillEvenOdd != evenOdd) {
        drawn
          ..fillScale = bucket
          ..fillEvenOdd = evenOdd
          ..fillRamps = null
          ..fill = fillTriangles([
            for (final c in contours) flattenContour(c, bucket),
          ], evenOdd: evenOdd);
      }
      final fill = drawn.fill;
      if (fill == null) return false;
      // Ramps first, at the levels of their coverage, then the interior
      // beneath them all, so it draws only where no ramp did.
      var depth = 0.0;
      if (resolveEdges) {
        depth = ++_overdrawDepths * kOverdrawDepthStep;
        if (!_loadPathRamps(drawn.fillRamps)) {
          final even = _rampTransformIsEven;
          _rampCount = 0;
          for (var i = 0; i < fill.vertices.length; i++) {
            _ringRamps(
              fill.vertices[i],
              fill.rings[i],
              fill.resolved,
              inPathSpace: even,
            );
          }
          if (even) _loadPathRamps(drawn.fillRamps = _copyRamps());
        }
        _addSmoothRamps(color, kQuadFlagCenteredRamp, depth);
      }
      for (var i = 0; i < fill.vertices.length; i++) {
        if (gradient != null) {
          _gradientTriangles(
            fill.vertices[i],
            fill.triangles[i],
            null,
            gradient,
            color.r,
            color.g,
            color.b,
            color.a,
          );
          continue;
        }
        drawTrianglesComponents(
          fill.vertices[i],
          fill.triangles[i],
          color.r,
          color.g,
          color.b,
          color.a,
          depth: depth,
        );
        if (smoothEdges && !resolveEdges) {
          _rampCount = 0;
          _ringRamps(fill.vertices[i], fill.rings[i], fill.resolved);
          _addRamps(color, 0, 0, null);
        }
      }
      return true;
    }
    // A smoothed stroke is a pixel narrower, and its ramps restore the
    // width. One thinner than a pixel keeps a sliver for them to leave. The
    // pixel is the target's, which a list in logical pixels knows by its
    // pixel ratio where [curveScale] was left alone.
    final pixels =
        basis * math.max(1, (layerPixelRatio ?? devicePixelRatio) / curveScale);
    final width = resolveEdges
        ? math.max(
            math.max(strokeWidth, kMinStrokePixels / basis) - 1 / pixels,
            _kSmoothedStrokeSliver / pixels,
          )
        : math.max(strokeWidth, kMinStrokePixels / basis);
    final key = (width, join, cap, miterLimit, bucket);
    if (drawn.strokeKey != key) {
      drawn
        ..strokeKey = key
        ..strokeRamps = null
        ..stroke = strokeContours(
          contours,
          width: width,
          join: join,
          cap: cap,
          miterLimit: miterLimit,
          scale: bucket,
        );
    }
    final alpha = color.a * strokeAlphaCoverage(strokeWidth, basis);
    if (gradient != null) {
      // TODO(draw-list-path-gradient): blend a translucent gradient stroke
      // once per sample where it overlaps itself, as solid ones do; shape
      // records take no overdraw depth yet.
      _gradientTriangles(
        drawn.stroke!,
        null,
        drawn.stroke!.length ~/ 2,
        gradient,
        color.r,
        color.g,
        color.b,
        alpha,
      );
      return true;
    }
    if (resolveEdges) {
      // The stroke first, above every level a ramp takes, so ramps along
      // edges inside it never show.
      final depth = ++_overdrawDepths * kOverdrawDepthStep;
      final stroke = Rgba(color.r, color.g, color.b, alpha);
      _addTriangleStrip(
        drawn.stroke!,
        color.r,
        color.g,
        color.b,
        alpha,
        depth + kOverdrawTopLevel * kOverdrawDepthLevel,
      );
      if (!_loadPathRamps(drawn.strokeRamps)) {
        final even = _rampTransformIsEven;
        _rampCount = 0;
        _stripRamps(drawn.stroke!, inPathSpace: even);
        if (even) _loadPathRamps(drawn.strokeRamps = _copyRamps());
      }
      _addSmoothRamps(stroke, 0, depth);
      return true;
    }
    final preventOverdraw = alpha < 1 && canPreventOverdraw;
    drawTriangleStripComponents(
      drawn.stroke!,
      color.r,
      color.g,
      color.b,
      alpha,
      preventOverdraw: preventOverdraw,
    );
    return true;
  }

  // The width in device pixels a smoothed stroke keeps when its own is a
  // pixel or less.
  static const double _kSmoothedStrokeSliver = 1 / 16;

  // Writes gradient triangle records for the (x, y) pairs [xy] in list
  // coordinates: the index triples [triangles], or a triangle strip of
  // [stripCount] points when they are null (skipping triangles without
  // area). A gradient that keeps its own frame has the corners mapped into
  // it and the frame folded into the record's.
  void _gradientTriangles(
    Float64List xy,
    Int32List? triangles,
    int? stripCount,
    CanvasGradient gradient,
    double r,
    double g,
    double b,
    double a,
  ) {
    final s = _stack;
    final o = _o;
    var ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    var tx = s[o + 4], ty = s[o + 5];
    final frame = gradient.geometry.frame;
    // The map from list coordinates into the gradient's space.
    var ia = 1.0, ib = 0.0, ic = 0.0, id = 1.0, ix = 0.0, iy = 0.0;
    if (frame != null) {
      final fa = frame[0], fb = frame[1], fc = frame[2], fd = frame[3];
      final fx = frame[4], fy = frame[5];
      final det = fa * fd - fb * fc;
      if (det == 0) return;
      ia = fd / det;
      ib = -fb / det;
      ic = -fc / det;
      id = fa / det;
      ix = -(ia * fx + ic * fy);
      iy = -(ib * fx + id * fy);
      // The record maps gradient space to layer space through the frame.
      final na = ta * fa + tc * fb, nb = tb * fa + td * fb;
      final nc = ta * fc + tc * fd, nd = tb * fc + td * fd;
      final nx = ta * fx + tc * fy + tx, ny = tb * fx + td * fy + ty;
      (ta, tb, tc, td, tx, ty) = (na, nb, nc, nd, nx, ny);
    }
    final hasScissor = s[o + 6] <= s[o + 8];
    final cr = r * s[o + 10], cg = g * s[o + 11];
    final cb = b * s[o + 12], ca = a * s[o + 13];
    void add(int p0, int p1, int p2) {
      final x0 = xy[p0], y0 = xy[p0 + 1];
      final x1 = xy[p1], y1 = xy[p1 + 1];
      final x2 = xy[p2], y2 = xy[p2 + 1];
      _target.addGradientTriangle(
        blendMode: _blendMode,
        hasScissor: hasScissor,
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: ta,
        axY: tb,
        ayX: tc,
        ayY: td,
        originX: tx,
        originY: ty,
        x0: ia * x0 + ic * y0 + ix,
        y0: ib * x0 + id * y0 + iy,
        x1: ia * x1 + ic * y1 + ix,
        y1: ib * x1 + id * y1 + iy,
        x2: ia * x2 + ic * y2 + ix,
        y2: ib * x2 + id * y2 + iy,
        gradient: gradient,
        r: cr,
        g: cg,
        b: cb,
        a: ca,
      );
    }

    if (triangles != null) {
      for (var i = 0; i + 2 < triangles.length; i += 3) {
        add(triangles[i] * 2, triangles[i + 1] * 2, triangles[i + 2] * 2);
      }
      return;
    }
    for (var i = 0; i + 2 < stripCount!; i++) {
      final p0 = i * 2, p1 = p0 + 2, p2 = p0 + 4;
      final area =
          (xy[p1] - xy[p0]) * (xy[p2 + 1] - xy[p0 + 1]) -
          (xy[p1 + 1] - xy[p0 + 1]) * (xy[p2] - xy[p0]);
      if (area != 0) add(p0, p1, p2);
    }
  }

  // Ramps collected for a draw, nine doubles each in layer space: the
  // edge's start, its vector, the normals at its two ends, and 1 where it
  // may overlap another of the draw's ramps.
  static const int _rampFloats = 9;
  Float64List _ramps = Float64List(64 * _rampFloats);
  int _rampCount = 0;

  void _ramp(
    double x,
    double y,
    double ex,
    double ey,
    double n0x,
    double n0y,
    double n1x,
    double n1y, {
    bool overlaps = false,
  }) {
    if ((_rampCount + 1) * _rampFloats > _ramps.length) {
      _ramps = Float64List(_ramps.length * 2)..setAll(0, _ramps);
    }
    final w = _rampCount++ * _rampFloats;
    _ramps[w + 8] = overlaps ? 1 : 0;
    _ramps[w] = x;
    _ramps[w + 1] = y;
    _ramps[w + 2] = ex;
    _ramps[w + 3] = ey;
    _ramps[w + 4] = n0x;
    _ramps[w + 5] = n0y;
    _ramps[w + 6] = n1x;
    _ramps[w + 7] = n1y;
  }

  /// Whether a path keeps its ramps in its own space between draws. Off,
  /// every draw works them out again in layer space.
  @visibleForTesting
  static bool cachePathRamps = true;

  // Whether the transform turns, mirrors and scales evenly, so a ramp's
  // normals keep their angles and lengths through it.
  bool get _rampTransformIsEven {
    if (!cachePathRamps) return false;
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final xx = ta * ta + tb * tb, yy = tc * tc + td * td;
    final limit = 1e-9 * (xx + yy);
    return (xx - yy).abs() <= limit && (ta * tc + tb * td).abs() <= limit;
  }

  // The collected ramps, to keep.
  Float64List _copyRamps() => Float64List.fromList(
    Float64List.sublistView(_ramps, 0, _rampCount * _rampFloats),
  );

  // Collects [pathRamps], a path's ramps in its own space, moved into layer
  // space. Returns false, with nothing collected, when there are none or
  // the transform is not even.
  bool _loadPathRamps(Float64List? pathRamps) {
    if (pathRamps == null || !_rampTransformIsEven) return false;
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    if (_ramps.length < pathRamps.length) {
      _ramps = Float64List(pathRamps.length);
    }
    final r = _ramps;
    // Normals turn with the transform and keep their lengths.
    final scale = math.sqrt(ta * ta + tb * tb);
    final na = ta / scale, nb = tb / scale, nc = tc / scale, nd = td / scale;
    for (var w = 0; w < pathRamps.length; w += _rampFloats) {
      final x = pathRamps[w], y = pathRamps[w + 1];
      r[w] = ta * x + tc * y + tx;
      r[w + 1] = tb * x + td * y + ty;
      final ex = pathRamps[w + 2], ey = pathRamps[w + 3];
      r[w + 2] = ta * ex + tc * ey;
      r[w + 3] = tb * ex + td * ey;
      final n0x = pathRamps[w + 4], n0y = pathRamps[w + 5];
      r[w + 4] = na * n0x + nc * n0y;
      r[w + 5] = nb * n0x + nd * n0y;
      final n1x = pathRamps[w + 6], n1y = pathRamps[w + 7];
      r[w + 6] = na * n1x + nc * n1y;
      r[w + 7] = nb * n1x + nd * n1y;
      r[w + 8] = pathRamps[w + 8];
    }
    _rampCount = pathRamps.length ~/ _rampFloats;
    return true;
  }

  // Writes the collected ramps so each sample blends once. A ramp that may
  // overlap another takes a depth pass, so of those the one covering a
  // sample most draws it. The rest draw once each, ahead of them, and the
  // first to reach a sample keeps it.
  void _addSmoothRamps(Rgba color, int flags, double depth) {
    _addRamps(color, flags | kQuadFlagRampDepthPass, depth, true);
    _addRamps(color, flags | kQuadFlagRampSinglePass, depth, false);
    _addRamps(color, flags, depth, true);
  }

  // Writes the collected ramps as edge ramp records with [flags] at
  // [depth]: those that may overlap another ramp, those that do not, or
  // all of them for null.
  void _addRamps(Rgba color, int flags, double depth, bool? overlapping) {
    final s = _stack;
    final o = _o;
    final hasScissor = s[o + 6] <= s[o + 8];
    final r = color.r * s[o + 10], g = color.g * s[o + 11];
    final b = color.b * s[o + 12], a = color.a * s[o + 13];
    for (var i = 0; i < _rampCount; i++) {
      final w = i * _rampFloats;
      if (overlapping != null && (_ramps[w + 8] != 0) != overlapping) continue;
      _target.add(
        texture: null,
        filter: CanvasFilter.linear,
        blendMode: _blendMode,
        hasScissor: hasScissor,
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: _ramps[w + 2],
        axY: _ramps[w + 3],
        ayX: 0,
        ayY: 0,
        originX: _ramps[w],
        originY: _ramps[w + 1],
        u0: _ramps[w + 4],
        v0: _ramps[w + 5],
        u1: _ramps[w + 6],
        v1: _ramps[w + 7],
        r: r,
        g: g,
        b: b,
        a: a,
        flags: kQuadFlagSolid | kQuadFlagEdgeRamp | flags,
        depth: depth,
      );
    }
  }

  // Collects a ramp along each edge of the rings of [xy] starting at
  // [starts], normals pointing out of the fill. Resolved rings have the
  // fill on their left (y up); other rings fill their inside. In layer
  // space, or with [inPathSpace] in the path's own.
  void _ringRamps(
    Float64List xy,
    List<int> starts,
    bool resolved, {
    bool inPathSpace = false,
  }) {
    final s = _stack;
    final o = _o;
    var ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    var tx = s[o + 4], ty = s[o + 5];
    if (inPathSpace) (ta, tb, tc, td, tx, ty) = (1, 0, 0, 1, 0, 0);
    final flips = ta * td - tb * tc < 0;
    final count = xy.length ~/ 2;
    for (var k = 0; k < starts.length; k++) {
      final start = starts[k];
      final end = k + 1 < starts.length ? starts[k + 1] : count;
      // The ring in layer space, repeated points dropped.
      final ring = <double>[];
      for (var i = start; i < end; i++) {
        final x = xy[i * 2], y = xy[i * 2 + 1];
        final lx = ta * x + tc * y + tx, ly = tb * x + td * y + ty;
        final n = ring.length;
        if (n >= 2 && ring[n - 2] == lx && ring[n - 1] == ly) continue;
        ring
          ..add(lx)
          ..add(ly);
      }
      while (ring.length >= 4 &&
          ring[0] == ring[ring.length - 2] &&
          ring[1] == ring[ring.length - 1]) {
        ring.length -= 2;
      }
      final points = ring.length ~/ 2;
      if (points < 3) continue;
      var area = 0.0;
      for (var i = 0; i < points; i++) {
        final j = (i + 1) % points;
        area += ring[i * 2] * ring[j * 2 + 1] - ring[j * 2] * ring[i * 2 + 1];
      }
      // Outward is right of travel (y up) when the fill is on the left.
      final right = resolved ? !flips : area > 0;
      final normals = Float64List(points * 2);
      for (var i = 0; i < points; i++) {
        final j = (i + 1) % points;
        var dx = ring[j * 2] - ring[i * 2],
            dy = ring[j * 2 + 1] - ring[i * 2 + 1];
        final length = math.sqrt(dx * dx + dy * dy);
        dx /= length;
        dy /= length;
        normals[i * 2] = right ? dy : -dy;
        normals[i * 2 + 1] = right ? -dx : dx;
      }
      // Mitered normals at each point, at most four times as long.
      final miters = Float64List(points * 2);
      for (var i = 0; i < points; i++) {
        final p = (i + points - 1) % points;
        final ax = normals[p * 2], ay = normals[p * 2 + 1];
        final bx = normals[i * 2], by = normals[i * 2 + 1];
        var mx = ax + bx, my = ay + by;
        final ml = math.sqrt(mx * mx + my * my);
        if (ml < 1e-6) {
          (mx, my) = (bx, by);
        } else {
          mx /= ml;
          my /= ml;
          final scale = 1 / math.max(mx * bx + my * by, 0.25);
          mx *= scale;
          my *= scale;
        }
        miters[i * 2] = mx;
        miters[i * 2 + 1] = my;
      }
      for (var i = 0; i < points; i++) {
        final j = (i + 1) % points;
        _ramp(
          ring[i * 2],
          ring[i * 2 + 1],
          ring[j * 2] - ring[i * 2],
          ring[j * 2 + 1] - ring[i * 2 + 1],
          miters[i * 2],
          miters[i * 2 + 1],
          miters[j * 2],
          miters[j * 2 + 1],
        );
      }
    }
  }

  // Collects a ramp along each edge of the triangle strip [xy] that may lie
  // on its outline, normals pointing out of the strip: an edge only one
  // triangle has, and an edge two triangles share from the same side, where
  // the strip folds over itself (a miter's point). Ramps miter where two
  // such edges meet turning outward, so a corner keeps its point, and
  // overlap where they turn inward. An edge inside the strip can get a ramp
  // too, which the strip drawn above it hides. In layer space, or with
  // [inPathSpace] in the path's own.
  // TODO(draw-list-stroke-outline): edges inside the strip cost a ramp each,
  // and a depth pass on every outline ramp they meet, about half of a round
  // joined stroke's. Take the ramps from the stroke's outline instead, which
  // the stroker knows as it lays each side down.
  void _stripRamps(Float64List xy, {bool inPathSpace = false}) {
    final s = _stack;
    final o = _o;
    var ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    var tx = s[o + 4], ty = s[o + 5];
    if (inPathSpace) (ta, tb, tc, td, tx, ty) = (1, 0, 0, 1, 0, 0);
    final count = xy.length ~/ 2;
    if (count < 3) return;
    if (_transformed.length < count * 2) {
      _transformed = Float64List(count * 2);
    }
    final t = _transformed;
    for (var i = 0; i < count; i++) {
      final x = xy[i * 2], y = xy[i * 2 + 1];
      t[i * 2] = ta * x + tc * y + tx;
      t[i * 2 + 1] = tb * x + td * y + ty;
    }
    // Vertices at one point share an id, so edges meet across the points a
    // stroke repeats at its joins.
    if (_stripIds.length < count) {
      _stripIds = Int32List(count * 2);
      _stripHeads = Int32List(count * 2);
    }
    final ids = _stripIds;
    var idCount = 0;
    for (var i = 0; i < count; i++) {
      var id = -1;
      for (var j = i - 1; j >= 0 && j >= i - 6; j--) {
        if (t[j * 2] == t[i * 2] && t[j * 2 + 1] == t[i * 2 + 1]) {
          id = ids[j];
          break;
        }
      }
      ids[i] = id < 0 ? idCount++ : id;
    }
    // The unit normal out of the edge from vertex [a] to [b], away from
    // vertex [c], or NaN when the three enclose no area.
    (double, double) outOf(int a, int b, int c) {
      final ex = t[b * 2] - t[a * 2], ey = t[b * 2 + 1] - t[a * 2 + 1];
      final cross =
          ex * (t[c * 2 + 1] - t[a * 2 + 1]) - ey * (t[c * 2] - t[a * 2]);
      final length = math.sqrt(ex * ex + ey * ey);
      if (cross == 0 || length == 0) return (double.nan, 0);
      // The third vertex is left of the edge when the cross is positive.
      final sign = cross > 0 ? 1.0 : -1.0;
      return (sign * ey / length, -sign * ex / length);
    }

    final triangles = count - 2;
    bool hasArea(int i) =>
        i >= 0 && i < triangles && !outOf(i, i + 1, i + 2).$1.isNaN;
    // Outline edges, four values each: its two vertices and its normal.
    final edges = _stripEdges..clear();
    void edge(int a, int b, double nx, double ny) => edges
      ..add(a.toDouble())
      ..add(b.toDouble())
      ..add(nx)
      ..add(ny);
    for (var i = 0; i < triangles; i++) {
      if (!hasArea(i)) continue;
      final (nx, ny) = outOf(i, i + 2, i + 1);
      edge(i, i + 2, nx, ny);
      if (!hasArea(i - 1)) {
        final (cx, cy) = outOf(i, i + 1, i + 2);
        edge(i, i + 1, cx, cy);
      }
      final (cx, cy) = outOf(i + 1, i + 2, i);
      if (!hasArea(i + 1)) {
        edge(i + 1, i + 2, cx, cy);
        continue;
      }
      // Shared with the next triangle, which lies across it unless the
      // strip folds there.
      final (fx, fy) = outOf(i + 1, i + 2, i + 3);
      if (cx * fx + cy * fy > 0) edge(i + 1, i + 2, cx, cy);
    }
    // Each point's edge ends, chained through [_stripNext].
    final edgeCount = edges.length ~/ 4;
    if (_stripNext.length < edgeCount * 2) {
      _stripNext = Int32List(edgeCount * 4);
    }
    final heads = _stripHeads..fillRange(0, idCount, -1);
    final next = _stripNext;
    for (var e = 0; e < edgeCount; e++) {
      for (var end = 0; end < 2; end++) {
        final id = ids[edges[e * 4 + end].toInt()];
        next[e * 2 + end] = heads[id];
        heads[id] = e * 2 + end;
      }
    }
    // The normal edge [e]'s ramp takes at its [end]: its miter with an
    // edge it meets there turning outward, at most four times as long, or
    // its own. Of several such edges the gentlest turn is the outline's,
    // the others crossing the strip. Also whether the ramp may overlap
    // another there. It does not where it meets no edge, or one alone that
    // it miters with or runs straight on into. Where more meet, one of
    // them lies inside the strip, and its ramp can reach out past a thin
    // stroke over this one's.
    (double, double, bool) normalAt(int e, int end) {
      final v = edges[e * 4 + end].toInt();
      final w = edges[e * 4 + 1 - end].toInt();
      final nx = edges[e * 4 + 2], ny = edges[e * 4 + 3];
      final dx = t[w * 2] - t[v * 2], dy = t[w * 2 + 1] - t[v * 2 + 1];
      var best = 0.0, bx = nx, by = ny;
      var overlaps = false;
      var met = 0;
      for (var k = heads[ids[v]]; k >= 0; k = next[k]) {
        final f = k >> 1;
        if (f == e) continue;
        met++;
        final u = edges[f * 4 + 1 - (k & 1)].toInt();
        final mx = edges[f * 4 + 2], my = edges[f * 4 + 3];
        final fx = t[u * 2] - t[v * 2], fy = t[u * 2 + 1] - t[v * 2 + 1];
        final d = 1 + nx * mx + ny * my;
        // Each edge heads away from the other's outside.
        final across = nx * fx + ny * fy, back = mx * dx + my * dy;
        if (across >= 0 || back >= 0) {
          // Straight on with the same outside, the two ramps share an end.
          if (d < 1.999 ||
              across > 1e-6 * (fx.abs() + fy.abs()) ||
              back > 1e-6 * (dx.abs() + dy.abs())) {
            overlaps = true;
          }
          continue;
        }
        if (d < 1e-6) {
          overlaps = true;
          continue;
        }
        if (d <= best) continue;
        best = d;
        final scale = 1 / math.max(d, 0.125);
        bx = (nx + mx) * scale;
        by = (ny + my) * scale;
      }
      return (bx, by, overlaps || met > 1);
    }

    // Edges that cross another away from any point they share, as the
    // sides of two segments do inside the corner between them, at enough
    // of an angle that their ramps cover a sample differently. A corner's
    // edges sit near each other in the strip, so only those are tried.
    if (_stripCrosses.length < edgeCount) {
      _stripCrosses = Uint8List(edgeCount * 2);
    }
    final crosses = _stripCrosses..fillRange(0, edgeCount, 0);
    for (var e = 0; e < edgeCount; e++) {
      final a = edges[e * 4].toInt(), b = edges[e * 4 + 1].toInt();
      final ax = t[a * 2], ay = t[a * 2 + 1];
      final ux = t[b * 2] - ax, uy = t[b * 2 + 1] - ay;
      final last = math.min(edgeCount, e + 1 + _kCrossingWindow);
      for (var f = e + 1; f < last; f++) {
        final c = edges[f * 4].toInt(), d = edges[f * 4 + 1].toInt();
        final cx = t[c * 2] - ax, cy = t[c * 2 + 1] - ay;
        final dx = t[d * 2] - ax, dy = t[d * 2 + 1] - ay;
        // The other edge's ends on either side of this one, and this
        // one's on either side of it.
        if ((ux * cy - uy * cx) * (ux * dy - uy * dx) >= 0) continue;
        final vx = dx - cx, vy = dy - cy;
        if ((vy * cx - vx * cy) * (vx * (uy - cy) - vy * (ux - cx)) >= 0) {
          continue;
        }
        final turn = ux * vy - uy * vx;
        if (turn * turn <=
            _kCrossingTurn * (ux * ux + uy * uy) * (vx * vx + vy * vy)) {
          continue;
        }
        crosses[e] = crosses[f] = 1;
      }
    }
    for (var e = 0; e < edgeCount; e++) {
      final a = edges[e * 4].toInt(), b = edges[e * 4 + 1].toInt();
      final (n0x, n0y, o0) = normalAt(e, 0);
      final (n1x, n1y, o1) = normalAt(e, 1);
      _ramp(
        t[a * 2],
        t[a * 2 + 1],
        t[b * 2] - t[a * 2],
        t[b * 2 + 1] - t[a * 2 + 1],
        n0x,
        n0y,
        n1x,
        n1y,
        overlaps: o0 || o1 || crosses[e] != 0,
      );
    }
  }

  Int32List _stripIds = Int32List(64);
  Int32List _stripHeads = Int32List(64);
  Int32List _stripNext = Int32List(64);
  Uint8List _stripCrosses = Uint8List(64);

  // How many edges on in a strip an edge is tried against for a crossing.
  static const int _kCrossingWindow = 64;

  // The squared sine of the angle two crossing edges must exceed, about 18
  // degrees, for their ramps to take a depth pass. Under it the two cover
  // a sample nearly alike, and either may draw it.
  static const double _kCrossingTurn = 0.1;
  final List<double> _stripEdges = [];

  // Draws [drawn]'s path from the raster atlas at [bucket], filled or
  // stroked. Returns false when it does not fit a page.
  bool _drawRasterPath(
    Object path,
    _DrawnPath drawn,
    bool evenOddFill,
    Rgba color,
    double bucket,
    double basis,
    double? strokeWidth,
    StrokeJoin2D join,
    StrokeCap2D cap,
    double miterLimit,
  ) {
    final contours = drawn.contours!;
    final evenOdd = strokeWidth == null && evenOddFill;
    final width = strokeWidth == null
        ? 0.0
        : math.max(strokeWidth, kMinStrokePixels / basis);
    final key = (
      drawn.version,
      strokeWidth == null ? 'fill' : (width, join, cap, miterLimit),
    );
    List<Float64List> outline() => strokeWidth == null
        ? [for (final c in contours) flattenContour(c, bucket)]
        : _stripTriangles(
            strokeContours(
              contours,
              width: width,
              join: join,
              cap: cap,
              miterLimit: miterLimit,
              scale: bucket,
            ),
          );
    final alpha = strokeWidth == null
        ? color.a
        : color.a * strokeAlphaCoverage(strokeWidth, basis);
    final gpuEntry = rasterizeOnGpu && canvasShadersReady()
        ? CoverageAtlas.instance.lookup(
            path,
            key,
            bucket,
            outline,
            evenOdd: evenOdd,
          )
        : null;
    final gpu.Texture texture;
    final int x, y, w, h;
    final Rect2D b;
    var flags = 0;
    if (gpuEntry != null) {
      texture = gpuEntry.page.texture;
      (x, y, w, h) = (gpuEntry.x, gpuEntry.y, gpuEntry.width, gpuEntry.height);
      b = gpuEntry.bounds;
      flags = kQuadFlagCoverage | (evenOdd ? kQuadFlagEvenOdd : 0);
    } else {
      final entry = PathAtlas.instance.lookup(
        path,
        key,
        bucket,
        outline,
        evenOdd: evenOdd,
      );
      if (entry == null) return false;
      texture = entry.page.texture;
      (x, y, w, h) = (entry.x, entry.y, entry.width, entry.height);
      b = entry.bounds;
    }
    drawTextureRectComponents(
      texture,
      x.toDouble(),
      y.toDouble(),
      (x + w).toDouble(),
      (y + h).toDouble(),
      b.left,
      b.top,
      b.right,
      b.bottom,
      r: color.r,
      g: color.g,
      b: color.b,
      a: alpha,
      premultiplied: true,
      extraFlags: flags,
    );
    return true;
  }

  /// Fills the simple polygon through [points] (closed implicitly) with
  /// [color], as solid triangles with hard edges, which multisampled targets
  /// antialias the way Flutter's canvas does a path fill. Returns false and
  /// draws nothing when the polygon's edges cross or touch, or it has more
  /// than [kMaxPolygonVertices] vertices.
  bool drawPolygon(List<Vector2> points, Rgba color) {
    final xy = Float64List(points.length * 2);
    for (var i = 0; i < points.length; i++) {
      xy[i * 2] = points[i].x;
      xy[i * 2 + 1] = points[i].y;
    }
    final triangles = triangulateSimplePolygon(xy);
    if (triangles == null) return false;
    drawTrianglesComponents(xy, triangles, color.r, color.g, color.b, color.a);
    return true;
  }

  /// Fills the [triangles] (index triples into the (x, y) pairs [xy]) with a
  /// straight-alpha color. Each vertex is transformed once, so triangles
  /// sharing it meet without cracks or overlap.
  @internal
  void drawTrianglesComponents(
    Float64List xy,
    Int32List triangles,
    double r,
    double g,
    double b,
    double a, {
    double depth = 0,
  }) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final count = xy.length ~/ 2;
    if (_transformed.length < count * 2) {
      _transformed = Float64List(count * 2);
    }
    final t = _transformed;
    for (var i = 0; i < count; i++) {
      final x = xy[i * 2], y = xy[i * 2 + 1];
      t[i * 2] = ta * x + tc * y + tx;
      t[i * 2 + 1] = tb * x + td * y + ty;
    }
    final hasScissor = s[o + 6] <= s[o + 8];
    for (var i = 0; i + 2 < triangles.length; i += 3) {
      final p0 = triangles[i] * 2;
      final p1 = triangles[i + 1] * 2;
      final p2 = triangles[i + 2] * 2;
      _target.add(
        texture: null,
        filter: CanvasFilter.linear,
        blendMode: _blendMode,
        hasScissor: hasScissor,
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: t[p1],
        axY: t[p1 + 1],
        ayX: t[p2],
        ayY: t[p2 + 1],
        originX: t[p0],
        originY: t[p0 + 1],
        u0: 0,
        v0: 0,
        u1: 0,
        v1: 0,
        r: r * s[o + 10],
        g: g * s[o + 11],
        b: b * s[o + 12],
        a: a * s[o + 13],
        flags: kQuadFlagSolid | kQuadFlagTriangle,
        depth: depth,
      );
    }
  }

  Float64List _transformed = Float64List(64);

  /// Fills the triangle strip through the (x, y) pairs [xy] (each vertex
  /// with the two before it) with a straight-alpha color. Triangles without
  /// area are skipped. With [preventOverdraw], each covered sample blends
  /// once however the strip overlaps itself, as a translucent stroke needs;
  /// see [canPreventOverdraw]. Returns the number of records written.
  @internal
  int drawTriangleStripComponents(
    Float64List xy,
    double r,
    double g,
    double b,
    double a, {
    bool preventOverdraw = false,
  }) {
    if (xy.length < 6) return 0;
    var depth = 0.0;
    if (preventOverdraw) {
      assert(canPreventOverdraw);
      depth = ++_overdrawDepths * kOverdrawDepthStep;
    }
    return _addTriangleStrip(xy, r, g, b, a, depth);
  }

  // Writes the strip's triangles at [depth], zero for no depth test.
  int _addTriangleStrip(
    Float64List xy,
    double r,
    double g,
    double b,
    double a,
    double depth,
  ) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final count = xy.length ~/ 2;
    if (count < 3) return 0;
    if (_transformed.length < count * 2) {
      _transformed = Float64List(count * 2);
    }
    final t = _transformed;
    for (var i = 0; i < count; i++) {
      final x = xy[i * 2], y = xy[i * 2 + 1];
      t[i * 2] = ta * x + tc * y + tx;
      t[i * 2 + 1] = tb * x + td * y + ty;
    }
    final hasScissor = s[o + 6] <= s[o + 8];
    var written = 0;
    for (var i = 0; i + 2 < count; i++) {
      final p0 = i * 2, p1 = p0 + 2, p2 = p0 + 4;
      final area =
          (xy[p1] - xy[p0]) * (xy[p2 + 1] - xy[p0 + 1]) -
          (xy[p1 + 1] - xy[p0 + 1]) * (xy[p2] - xy[p0]);
      if (area == 0) continue;
      written++;
      _target.add(
        texture: null,
        filter: CanvasFilter.linear,
        blendMode: _blendMode,
        hasScissor: hasScissor,
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: t[p1],
        axY: t[p1 + 1],
        ayX: t[p2],
        ayY: t[p2 + 1],
        originX: t[p0],
        originY: t[p0 + 1],
        u0: 0,
        v0: 0,
        u1: 0,
        v1: 0,
        r: r * s[o + 10],
        g: g * s[o + 11],
        b: b * s[o + 12],
        a: a * s[o + 13],
        flags: kQuadFlagSolid | kQuadFlagTriangle,
        depth: depth,
      );
    }
    return written;
  }

  /// Draws the [src] texel rectangle of [texture] into [dst], multiplied by
  /// [color].
  ///
  /// Set [premultiplied] when the texture stores premultiplied alpha, as a
  /// texture wrapping a `dart:ui` image does. Engine textures loaded from
  /// image bytes store straight alpha.
  /// Device pixels per layer unit. The text lanes size atlas glyphs and
  /// snap them to the pixel grid by it, so set it to the pixel ratio the list
  /// renders at.
  double devicePixelRatio = 1;

  /// The contrast and gamma that text coverage is corrected with for
  /// blending in display-encoded color (see shaders/text_gamma.glsl).
  /// Contrast 0 and gamma 1 leave coverage as exact area.
  double textContrast = kDefaultTextContrast;
  double textGamma = kDefaultTextGamma;

  /// Whether [TextLane.auto] may draw small screen-aligned text from the
  /// glyph atlas. Lists whose records are mapped again after recording, so
  /// their units are not device pixels, turn it off and draw text from
  /// curves at any scale.
  bool atlasText = true;

  /// On-screen pixels per em at or below which [TextLane.auto] uses the
  /// atlas. A layout already on the atlas stays until [atlasLeavePpem].
  static const double atlasEnterPpem = 28;

  /// On-screen pixels per em above which a layout leaves the atlas.
  static const double atlasLeavePpem = 36;

  /// Draws a scale must hold before [TextLane.auto] returns a layout to the
  /// atlas, so an animating scale stays on the curve lane instead of
  /// rasterizing every frame.
  static const int atlasSettleDraws = 8;

  static final Expando<_TextRoute> _routes = Expando('DrawList2D text route');

  /// The lane [TextLane.auto] last chose for run [run] of [layout], or null
  /// before it has drawn there.
  TextLane? routedLane(TextLayout layout, [int run = 0]) {
    final route = _routes[layout];
    if (route == null || run >= route.atlas.length) return null;
    return route.atlas[run] ? TextLane.atlas : TextLane.curves;
  }

  /// Draws [layout] with its top left at ([x], [y]) under the current
  /// transform, tint, blend mode and clip, each run in its style's color
  /// unless [color] is given. [lane] picks how glyphs draw.
  void drawText(
    TextLayout layout, {
    double x = 0,
    double y = 0,
    Rgba? color,
    TextLane lane = TextLane.auto,
  }) {
    records
      ..textContrast = textContrast
      ..textGamma = textGamma;
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    final screenAligned =
        tb == 0 && tc == 0 && ta > 0 && (ta - td).abs() <= 1e-9 * ta;
    // Per run, whether it draws from the atlas.
    var route = _routes[layout];
    if (screenAligned && lane == TextLane.auto && atlasText) {
      route ??= _routes[layout] = _TextRoute(layout.runs.length);
      final last = route.scale;
      if (last == null || (ta - last).abs() <= 1e-9 * ta) {
        route.stableDraws++;
      } else {
        route.stableDraws = 0;
      }
      route.scale = ta;
      final settled = last == null || route.stableDraws >= atlasSettleDraws;
      for (var r = 0; r < layout.runs.length; r++) {
        final ppem = layout.runs[r].style.size * ta * devicePixelRatio;
        final limit = route.atlas[r] ? atlasLeavePpem : atlasEnterPpem;
        route.atlas[r] = settled && ppem <= limit;
      }
    } else if (lane == TextLane.auto && route != null) {
      route.atlas.fillRange(0, route.atlas.length, false);
    }
    bool atlasFor(int run) => switch (lane) {
      TextLane.atlas => screenAligned,
      TextLane.curves => false,
      TextLane.auto => atlasText && screenAligned && route!.atlas[run],
    };

    final hasScissor = s[o + 6] <= s[o + 8];
    for (var runIndex = 0; runIndex < layout.runs.length; runIndex++) {
      final run = layout.runs[runIndex];
      final useAtlas = atlasFor(runIndex);
      final argb = run.style.color;
      final r = (color?.r ?? ((argb >> 16) & 0xff) / 255) * s[o + 10];
      final g = (color?.g ?? ((argb >> 8) & 0xff) / 255) * s[o + 11];
      final b = (color?.b ?? (argb & 0xff) / 255) * s[o + 12];
      final a = (color?.a ?? ((argb >> 24) & 0xff) / 255) * s[o + 13];
      final face = run.face;
      final scale = run.scale;
      final colorFace = face.hasColorGlyphs;
      for (var i = 0; i < run.length; i++) {
        final gx = x + run.positions[i * 2], gy = y + run.positions[i * 2 + 1];
        final ox = ta * gx + tc * gy + s[o + 4];
        final oy = tb * gx + td * gy + s[o + 5];
        if (colorFace && face.isColorGlyph(run.glyphs[i])) {
          final drawn = _colorGlyph(
            run,
            i,
            ox,
            oy,
            ta,
            tb,
            tc,
            td,
            argb,
            color,
            hasScissor,
          );
          if (drawn ||
              _bitmapGlyph(run, i, ox, oy, ta, tb, tc, td, hasScissor) ||
              face.outline(run.glyphs[i]).isEmpty) {
            continue;
          }
        }
        if (useAtlas) {
          _atlasGlyph(run, i, ox, oy, ta, r, g, b, a, hasScissor);
          continue;
        }
        final glyph = CurveGlyphCache.instance.glyph(face, run.glyphs[i]);
        if (glyph == null) continue;
        _target.addGlyph(
          blendMode: _blendMode,
          hasScissor: hasScissor,
          scissorLeft: s[o + 6],
          scissorTop: s[o + 7],
          scissorRight: s[o + 8],
          scissorBottom: s[o + 9],
          // Font units are y up and layer units y down.
          axX: ta * scale,
          axY: tb * scale,
          ayX: -tc * scale,
          ayY: -td * scale,
          originX: ox,
          originY: oy,
          xMin: glyph.xMin,
          yMin: glyph.yMin,
          xMax: glyph.xMax,
          yMax: glyph.yMax,
          dataPage: glyph.page,
          location: glyph.location,
          unitsPerEm: face.unitsPerEm,
          r: r,
          g: g,
          b: b,
          a: a,
        );
      }
      final style = run.style;
      if (style.underline || style.strikethrough || style.overline) {
        // A line's thickness runs along the layout's y axis, so its minimum
        // follows that axis's length on screen, whatever the rotation.
        final yScale = math.sqrt(tc * tc + td * td);
        _decorations(run, x, y, color ?? Rgba.fromArgb32(argb), yScale);
      }
    }
  }

  // Draws glyph [i] of [run] as a color glyph (COLR) from its paint program
  // in the curve lane, its origin at layer ([ox], [oy]) under the linear
  // part (ta, tb, tc, td) of the current transform. Layers that take the
  // foreground use the run's color or [color]; the tint multiplies all.
  // Returns false when the glyph has no paint program, and true without
  // drawing when its paint draws nothing.
  bool _colorGlyph(
    GlyphRun run,
    int i,
    double ox,
    double oy,
    double ta,
    double tb,
    double tc,
    double td,
    int argb,
    Rgba? color,
    bool hasScissor,
  ) {
    final glyph = ColorGlyphCache.instance.glyph(run.face, run.glyphs[i]);
    if (glyph == null) return false;
    if (glyph.isEmpty) return true;
    final s = _stack;
    final o = _o;
    final scale = run.scale;
    int channel(double? v, int shift) =>
        v == null ? (argb >> shift) & 0xff : (v * 255).round().clamp(0, 255);
    final fr = channel(color?.r, 16);
    final fg = channel(color?.g, 8);
    final fb = channel(color?.b, 0);
    final fa = color?.a ?? ((argb >> 24) & 0xff) / 255;
    _target.addGlyph(
      blendMode: _blendMode,
      hasScissor: hasScissor,
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      // Font units are y up and layer units y down.
      axX: ta * scale,
      axY: tb * scale,
      ayX: -tc * scale,
      ayY: -td * scale,
      originX: ox,
      originY: oy,
      xMin: glyph.xMin,
      yMin: glyph.yMin,
      xMax: glyph.xMax,
      yMax: glyph.yMax,
      dataPage: glyph.page!,
      location: glyph.location,
      unitsPerEm: run.face.unitsPerEm,
      r: s[o + 10],
      g: s[o + 11],
      b: s[o + 12],
      a: s[o + 13],
      color: true,
      foregroundRgb: fr * 65536 + fg * 256 + fb,
      foregroundAlpha: fa,
    );
    return true;
  }

  // Draws glyph [i] of [run] as a bitmap color glyph (sbix, CBDT): its
  // image, from the strike and level of detail for its size on screen,
  // stretched over the image's font-unit box under the linear part (ta, tb,
  // tc, td) of the current transform, origin at layer ([ox], [oy]). The tint
  // multiplies it; the text color does not, as for color glyphs' own
  // colors. Returns false when the glyph has no bitmap.
  bool _bitmapGlyph(
    GlyphRun run,
    int i,
    double ox,
    double oy,
    double ta,
    double tb,
    double tc,
    double td,
    bool hasScissor,
  ) {
    final scale = run.scale;
    // The longer of the em's two axes on screen, in device pixels.
    final ppem =
        run.style.size *
        math.max(math.sqrt(ta * ta + tb * tb), math.sqrt(tc * tc + td * td)) *
        devicePixelRatio;
    final glyph = BitmapGlyphCache.instance.glyph(
      run.face,
      run.glyphs[i],
      ppem,
    );
    if (glyph == null) return false;
    final box = glyph.box;
    // Font units are y up and layer units y down.
    final axX = ta * scale, axY = tb * scale;
    final ayX = -tc * scale, ayY = -td * scale;
    final s = _stack;
    final o = _o;
    const page = kBitmapPageSize;
    _target.add(
      texture: glyph.page.texture,
      filter: CanvasFilter.linear,
      blendMode: _blendMode,
      hasScissor: hasScissor,
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: axX * box.width,
      axY: axY * box.width,
      ayX: ayX * box.height,
      ayY: ayY * box.height,
      originX: ox + axX * box.xBearing + ayX * box.yBearing,
      originY: oy + axY * box.xBearing + ayY * box.yBearing,
      u0: glyph.x / page,
      v0: glyph.y / page,
      u1: (glyph.x + glyph.width) / page,
      v1: (glyph.y + glyph.height) / page,
      r: s[o + 10],
      g: s[o + 11],
      b: s[o + 12],
      a: s[o + 13],
    );
    return true;
  }

  // Draws [run]'s underline, strikethrough and overline from its font's
  // metrics, each at least a device pixel thick, under the current
  // transform, which stretches layout y by [yScale].
  void _decorations(
    GlyphRun run,
    double x,
    double y,
    Rgba color,
    double yScale,
  ) {
    final m = run.face.metrics;
    final s = run.scale;
    final minimum = 1 / (math.max(yScale, 1e-9) * devicePixelRatio);
    // [top] is the line's top above the baseline in font units.
    void line(double top, double thickness) {
      final t = math.max(thickness * s, minimum);
      final y0 = y + run.baseline - top * s;
      drawRect(
        Rect2D.fromLTRB(x + run.left, y0, x + run.right, y0 + t),
        color,
        antiAlias: true,
      );
    }

    final style = run.style;
    if (style.underline) line(m.underlinePosition, m.underlineThickness);
    if (style.strikethrough) line(m.strikeoutPosition, m.strikeoutThickness);
    if (style.overline) {
      line(m.ascender + m.underlineThickness, m.underlineThickness);
    }
  }

  // Draws glyph [i] of [run] from the atlas, its origin at layer ([ox],
  // [oy]) under a uniform scale [scale].
  void _atlasGlyph(
    GlyphRun run,
    int i,
    double ox,
    double oy,
    double scale,
    double r,
    double g,
    double b,
    double a,
    bool hasScissor,
  ) {
    final dpr = devicePixelRatio;
    final ppem = run.style.size * scale * dpr;
    // The origin snaps to a pixel row and to a quarter pixel along the row.
    final dx = ox * dpr, dy = oy * dpr;
    var ix = dx.floor();
    var phase = ((dx - ix) * kAtlasPhases).floor();
    if (phase >= kAtlasPhases) {
      ix++;
      phase = 0;
    }
    final iy = dy.round();
    final glyph = GlyphAtlas.instance.glyph(
      run.face,
      run.glyphs[i],
      ppem,
      phase,
    );
    if (glyph == null) return;
    final s = _stack;
    final o = _o;
    const page = kAtlasPageSize;
    _target.add(
      texture: glyph.page.texture,
      filter: CanvasFilter.nearest,
      blendMode: _blendMode,
      hasScissor: hasScissor,
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: glyph.width / dpr,
      axY: 0,
      ayX: 0,
      ayY: glyph.height / dpr,
      originX: (ix + glyph.left) / dpr,
      originY: (iy + glyph.top) / dpr,
      u0: glyph.x / page,
      v0: glyph.y / page,
      u1: (glyph.x + glyph.width) / page,
      v1: (glyph.y + glyph.height) / page,
      r: r,
      g: g,
      b: b,
      a: a,
      kind: CanvasRecordKind.textAtlas,
    );
  }

  void drawTextureRect(
    gpu.Texture texture,
    Rect2D src,
    Rect2D dst, {
    Rgba color = const Rgba.fromArgb32(0xFFFFFFFF),
    bool premultiplied = false,
    CanvasFilter filter = CanvasFilter.linear,
  }) {
    final iw = 1.0 / texture.width;
    final ih = 1.0 / texture.height;
    _quad(
      texture: texture,
      filter: filter,
      x: dst.left,
      y: dst.top,
      w: dst.width,
      h: dst.height,
      u0: src.left * iw,
      v0: src.top * ih,
      u1: src.right * iw,
      v1: src.bottom * ih,
      r: color.r,
      g: color.g,
      b: color.b,
      a: color.a,
      flags: _textureFlags(premultiplied, filter),
    );
  }

  /// Draws sprites from [texture] the way `Canvas.drawRawAtlas` does. Each
  /// sprite `i` takes the texel rectangle `rects[4i..4i+3]` (left, top,
  /// right, bottom) and places it with the rotation-scale transform
  /// `transforms[4i..4i+3]` (scos, ssin, tx, ty). [colors], when given,
  /// tints each sprite (ARGB ints, multiplied into the texel).
  void drawAtlas(
    gpu.Texture texture,
    Float32List transforms,
    Float32List rects, {
    Int32List? colors,
    bool premultiplied = false,
    CanvasFilter filter = CanvasFilter.linear,
  }) {
    final count = rects.length ~/ 4;
    assert(transforms.length >= count * 4);
    assert(colors == null || colors.length >= count);
    final iw = 1.0 / texture.width;
    final ih = 1.0 / texture.height;
    final s = _stack;
    final o = _o;
    final a = s[o], b = s[o + 1], c = s[o + 2], d = s[o + 3];
    final tx = s[o + 4], ty = s[o + 5];
    final flags = _textureFlags(premultiplied, filter);
    for (var i = 0; i < count; i++) {
      final r = i * 4;
      final left = rects[r], top = rects[r + 1];
      final w = rects[r + 2] - left, h = rects[r + 3] - top;
      final scos = transforms[r], ssin = transforms[r + 1];
      // The sprite's local edges, then through the current transform.
      final lxX = scos * w, lxY = ssin * w;
      final lyX = -ssin * h, lyY = scos * h;
      final ox = transforms[r + 2], oy = transforms[r + 3];
      var cr = s[o + 10], cg = s[o + 11], cb = s[o + 12], ca = s[o + 13];
      if (colors != null) {
        final argb = colors[i];
        ca *= ((argb >> 24) & 0xFF) / 255.0;
        cr *= ((argb >> 16) & 0xFF) / 255.0;
        cg *= ((argb >> 8) & 0xFF) / 255.0;
        cb *= (argb & 0xFF) / 255.0;
      }
      _target.add(
        texture: texture,
        filter: filter,
        blendMode: _blendMode,
        hasScissor: s[o + 6] <= s[o + 8],
        scissorLeft: s[o + 6],
        scissorTop: s[o + 7],
        scissorRight: s[o + 8],
        scissorBottom: s[o + 9],
        axX: a * lxX + c * lxY,
        axY: b * lxX + d * lxY,
        ayX: a * lyX + c * lyY,
        ayY: b * lyX + d * lyY,
        originX: a * ox + c * oy + tx,
        originY: b * ox + d * oy + ty,
        u0: left * iw,
        v0: top * ih,
        u1: rects[r + 2] * iw,
        v1: rects[r + 3] * ih,
        r: cr,
        g: cg,
        b: cb,
        a: ca,
        flags: flags,
      );
    }
  }

  /// Replaces the clip with the layer-space rectangle [left], [top],
  /// [right], [bottom], ignoring the transform, or removes it when [left] is
  /// greater than [right].
  @internal
  void setLayerClip(double left, double top, double right, double bottom) {
    final s = _stack;
    final o = _o;
    s[o + 6] = left;
    s[o + 7] = top;
    s[o + 8] = right;
    s[o + 9] = bottom;
  }

  /// [drawRect] with the color as straight-alpha components, which allocates
  /// nothing.
  @internal
  void drawRectComponents(
    double left,
    double top,
    double right,
    double bottom,
    double r,
    double g,
    double b,
    double a,
  ) {
    _quad(
      texture: null,
      filter: CanvasFilter.linear,
      x: left,
      y: top,
      w: right - left,
      h: bottom - top,
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: r,
      g: g,
      b: b,
      a: a,
      flags: kQuadFlagSolid,
    );
  }

  /// [drawTextureRect] with the rectangles and color as components, which
  /// allocates nothing. [strict] samples only inside the source rect (see
  /// [kQuadFlagStrict]).
  @internal
  void drawTextureRectComponents(
    gpu.Texture texture,
    double srcLeft,
    double srcTop,
    double srcRight,
    double srcBottom,
    double dstLeft,
    double dstTop,
    double dstRight,
    double dstBottom, {
    double r = 1,
    double g = 1,
    double b = 1,
    double a = 1,
    bool premultiplied = false,
    CanvasFilter filter = CanvasFilter.linear,
    bool strict = false,
    int extraFlags = 0,
  }) {
    final iw = 1.0 / texture.width;
    final ih = 1.0 / texture.height;
    _quad(
      texture: texture,
      filter: filter,
      x: dstLeft,
      y: dstTop,
      w: dstRight - dstLeft,
      h: dstBottom - dstTop,
      u0: srcLeft * iw,
      v0: srcTop * ih,
      u1: srcRight * iw,
      v1: srcBottom * ih,
      r: r,
      g: g,
      b: b,
      a: a,
      flags:
          _textureFlags(premultiplied, filter) |
          (strict ? kQuadFlagStrict : 0) |
          extraFlags,
    );
  }

  // Appends an analytic shape under the current transform, composed with an
  // optional shape transform (lines are rects rotated along the segment).
  void _shape({
    required CanvasShapeType type,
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
    required Rgba color,
    double shapeA = 1,
    double shapeB = 0,
    double shapeC = 0,
    double shapeD = 1,
    double shapeX = 0,
    double shapeY = 0,
    int flags = 0,
    CanvasGradient? gradient,
    Float64List? extra,
    Float64List? splits,
  }) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    // Gradients come in the list's coordinates, which are the shape's local
    // ones for the shapes that take them.
    assert(
      gradient == null ||
          (shapeA == 1 && shapeB == 0 && shapeC == 0 && shapeD == 1),
    );
    _target.addShape(
      flags: flags,
      gradient: gradient,
      extra: extra,
      splits: splits,
      type: type,
      blendMode: _blendMode,
      hasScissor: s[o + 6] <= s[o + 8],
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: ta * shapeA + tc * shapeB,
      axY: tb * shapeA + td * shapeB,
      ayX: ta * shapeC + tc * shapeD,
      ayY: tb * shapeC + td * shapeD,
      originX: ta * shapeX + tc * shapeY + s[o + 4],
      originY: tb * shapeX + td * shapeY + s[o + 5],
      centerX: centerX,
      centerY: centerY,
      halfWidth: halfWidth,
      halfHeight: halfHeight,
      radiusBottomRight: radiusBottomRight,
      radiusTopRight: radiusTopRight,
      radiusBottomLeft: radiusBottomLeft,
      radiusTopLeft: radiusTopLeft,
      strokeWidth: strokeWidth,
      join: join,
      pixelMinimum: pixelMinimum,
      r: color.r * s[o + 10],
      g: color.g * s[o + 11],
      b: color.b * s[o + 12],
      a: color.a * s[o + 13],
    );
  }

  static int _textureFlags(bool premultiplied, CanvasFilter filter) =>
      (premultiplied ? 0 : kQuadFlagStraightAlpha) |
      (filter == CanvasFilter.mipmapped ? kQuadFlagMipmapped : 0);

  void _quad({
    required gpu.Texture? texture,
    required CanvasFilter filter,
    required double x,
    required double y,
    required double w,
    required double h,
    required double u0,
    required double v0,
    required double u1,
    required double v1,
    required double r,
    required double g,
    required double b,
    required double a,
    required int flags,
  }) {
    final s = _stack;
    final o = _o;
    final ta = s[o], tb = s[o + 1], tc = s[o + 2], td = s[o + 3];
    _target.add(
      texture: texture,
      filter: filter,
      blendMode: _blendMode,
      hasScissor: s[o + 6] <= s[o + 8],
      scissorLeft: s[o + 6],
      scissorTop: s[o + 7],
      scissorRight: s[o + 8],
      scissorBottom: s[o + 9],
      axX: ta * w,
      axY: tb * w,
      ayX: tc * h,
      ayY: td * h,
      originX: ta * x + tc * y + s[o + 4],
      originY: tb * x + td * y + s[o + 5],
      u0: u0,
      v0: v0,
      u1: u1,
      v1: v1,
      r: r * s[o + 10],
      g: g * s[o + 11],
      b: b * s[o + 12],
      a: a * s[o + 13],
      flags: flags,
    );
  }
}

// Positively wound triangles of [strip], a triangle strip, as polygons whose
// windings add up to the strip's union.
List<Float64List> _stripTriangles(Float64List strip) {
  final out = <Float64List>[];
  for (var i = 4; i + 1 < strip.length; i += 2) {
    final ax = strip[i - 4], ay = strip[i - 3];
    final bx = strip[i - 2], by = strip[i - 1];
    final cx = strip[i], cy = strip[i + 1];
    final area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
    if (area == 0) continue;
    out.add(
      area > 0
          ? Float64List.fromList([ax, ay, bx, by, cx, cy])
          : Float64List.fromList([ax, ay, cx, cy, bx, by]),
    );
  }
  return out;
}

// A path's recovered geometry and its last tessellations, kept by identity.
final class _DrawnPath {
  _DrawnPath(this.contours, this.version);

  final List<PathContour>? contours;

  // The CanvasPath version the contours are of, 0 for a host path.
  final int version;

  // Whether a host path holds contours its metrics skip, so it is none of
  // the simple shapes.
  bool hidesContours = false;

  // The rect the contours trace and whether it closes, or the line.
  late final (Rect2D?, bool, (double, double, double, double)?) simpleShape =
      () {
        final c = contours;
        if (c == null || c.length != 1 || !c.single.isPolygon) {
          return (null, false, null);
        }
        final contour = c.single;
        var points = contour.points;
        // A closed contour ending on its start traces the same polygon.
        final n = points.length;
        if (contour.closed &&
            n >= 4 &&
            points[n - 2] == points[0] &&
            points[n - 1] == points[1]) {
          points = Float64List.sublistView(points, 0, n - 2);
        }
        final polygons = [points];
        return (
          rectOfPolygons(polygons),
          contour.closed,
          contour.closed ? null : lineOfPolygons(polygons),
        );
      }();
  double fillScale = double.nan;
  bool fillEvenOdd = false;
  ({
    List<Float64List> vertices,
    List<Int32List> triangles,
    List<List<int>> rings,
    bool resolved,
  })?
  fill;
  Object? strokeKey;
  Float64List? stroke;

  // The ramps of [fill] and of [stroke] in the path's own space, laid out
  // as [DrawList2D._ramps], once a smoothed draw has needed them.
  Float64List? fillRamps;
  Float64List? strokeRamps;
}

// A path clip raised in [target]'s stencil at save [depth], with the fill
// and the state (transform, scissor, tint) it was raised under.
final class _Clip {
  _Clip(this.depth, this.target, this.vertices, this.triangles, this.state);

  final int depth;
  final QuadRecordList target;
  final List<Float64List> vertices;
  final List<Int32List> triangles;
  final Float64List state;
}

// A layer opened at save [depth], drawing into [records].
final class _Layer {
  _Layer(
    this.depth,
    this.records,
    this.bounds,
    this.opacity,
    this.blendMode,
    this.alphaFromLuminance,
  );

  final int depth;
  final QuadRecordList records;
  final Rect2D? bounds;
  final double opacity;
  final BlendMode2D blendMode;
  final bool alphaFromLuminance;
}

// A layer's rendered pixels, where and at what scale, and the records it
// was rendered from.
final class _RenderedLayer {
  _RenderedLayer(
    this.target,
    this.originX,
    this.originY,
    this.scale,
    this.snapshot,
  );

  final LayerTarget target;
  final double originX;
  final double originY;
  final double scale;
  final _LayerSnapshot snapshot;
}

// A copy of a layer's records and run state, to tell whether a later
// layer draws the same.
final class _LayerSnapshot {
  _LayerSnapshot(this.data, this.runs, this.items);

  final Float32List data;
  final List<_RunState> runs;

  // The records' per-item values, or null when no material read any.
  final Float32List? items;

  bool matches(QuadRecordList list) {
    if (list.slotCount * kQuadRecordFloats != data.length ||
        list.runCount != runs.length ||
        list.hasItems != (this.items != null)) {
      return false;
    }
    final d = list.data;
    for (var i = 0; i < data.length; i++) {
      if (d[i] != data[i]) return false;
    }
    final items = this.items;
    if (items != null) {
      final values = list.items;
      for (var i = 0; i < items.length; i++) {
        if (values[i] != items[i]) return false;
      }
    }
    for (var r = 0; r < runs.length; r++) {
      if (!runs[r].matches(list.run(r))) return false;
    }
    return true;
  }
}

final class _RunState {
  _RunState.of(CanvasRun run)
    : kind = run.kind,
      texture = run.texture,
      dataPage = run.dataPage,
      filter = run.filter,
      blendMode = run.blendMode,
      preventOverdraw = run.preventOverdraw,
      clipLevel = run.clipLevel,
      clipWrite = run.clipWrite,
      scissor = run.hasScissor
          ? (
              run.scissorLeft,
              run.scissorTop,
              run.scissorRight,
              run.scissorBottom,
            )
          : null,
      start = run.start,
      count = run.count;

  final CanvasRecordKind kind;
  final gpu.Texture? texture;
  final Object? dataPage;
  final CanvasFilter filter;
  final BlendMode2D blendMode;
  final bool preventOverdraw;
  final int clipLevel;
  final int clipWrite;
  final (double, double, double, double)? scissor;
  final int start;
  final int count;

  bool matches(CanvasRun run) =>
      run.kind == kind &&
      identical(run.texture, texture) &&
      identical(run.dataPage, dataPage) &&
      run.filter == filter &&
      run.blendMode == blendMode &&
      run.preventOverdraw == preventOverdraw &&
      run.clipLevel == clipLevel &&
      run.clipWrite == clipWrite &&
      run.start == start &&
      run.count == count &&
      (run.hasScissor
          ? scissor ==
                (
                  run.scissorLeft,
                  run.scissorTop,
                  run.scissorRight,
                  run.scissorBottom,
                )
          : scissor == null);
}
