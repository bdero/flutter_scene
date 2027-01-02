import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal, protected;
import 'package:scene_core/src/base/host.dart';
import 'package:scene_3d/src/canvas/canvas_layer.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/material_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show kCanvasItemFloats;
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

/// Draws an immediate [DrawList2D] at its node's place in its canvas layer's
/// order, so immediate and retained content interleave by the same key.
///
/// The list draws in the node's local space in pixels with y down, as a
/// `dart:ui` canvas does, at [pixelsPerUnit] pixels a unit, so (0, 0) is the
/// node's origin and (100, 50) lies one unit right of it and half a unit
/// below at the default 100. The node's transform and modulate apply on top.
///
/// The engine fills the list each frame by calling [draw], which calls
/// [onDraw]; override either. With [retained] set, it records once and
/// replays until [invalidate], so a list that rarely changes costs no
/// drawing code per frame.
///
/// Text draws from glyph curves, crisp at any camera zoom. Curves flatten
/// and layers render for the display's pixel ratio, which sets the list's
/// [DrawList2D.curveScale] and [DrawList2D.layerPixelRatio] before each
/// recording.
///
/// {@category 2D}
class DrawList2DComponent extends CanvasDrawable {
  /// Creates a drawable filled by [onDraw].
  DrawList2DComponent({this.onDraw, this.pixelsPerUnit, bool retained = false})
    : _retained = retained;

  /// Fills the list, unless [draw] is overridden.
  void Function(DrawList2D list)? onDraw;

  /// Pixels per unit of the list's space, or null for
  /// [Camera2D.defaultPixelsPerUnit].
  double? pixelsPerUnit;

  /// Whether the list records once and replays until [invalidate].
  bool get retained => _retained;
  bool _retained;
  set retained(bool value) {
    _retained = value;
    _stale = true;
  }

  /// The material the list's draws start with, or null for none. A draw
  /// callback that sets [DrawList2D.material] itself overrides it from
  /// there on. See [Material2D].
  Material2D? get material => _material;
  Material2D? _material;
  set material(Material2D? value) {
    if (identical(value, _material)) return;
    _material = value;
    _itemValues = null;
    _stale = true;
  }

  // The per-item values the list's draws start with for [material].
  Float32List? _itemValues;

  /// Sets the value the list's draws start with for [name], one of the
  /// per-item values [material]'s `.fmat` declares under
  /// `instance_attributes`. See [DrawList2D.setInstanceAttribute], which a
  /// draw callback overrides it with.
  void setInstanceAttribute(String name, Object value) {
    final material = _material;
    if (material == null) {
      throw StateError('Set a material before its instance attributes.');
    }
    material.writeInstanceAttribute(
      _itemValues ??= Float32List(kCanvasItemFloats),
      name,
      value,
    );
    _stale = true;
  }

  final DrawList2D _list = DrawList2D()..atlasText = false;
  bool _stale = true;

  /// Records the list again on the next frame, for a [retained] list whose
  /// content changed.
  void invalidate() => _stale = true;

  /// Draws this component's content into [list], which starts empty with an
  /// identity transform.
  @protected
  void draw(DrawList2D list) => onDraw?.call(list);

  double get _ppu => pixelsPerUnit ?? Camera2D.defaultPixelsPerUnit;

  @internal
  @override
  bool get recordsChanged => _needsRecording || _ppu != _writtenPixelsPerUnit;

  bool get _needsRecording =>
      _stale ||
      !_retained ||
      _list.hasLostLayers ||
      _pixelRatio != _recordedPixelRatio;

  // Device pixels a logical pixel covers, or null with no host to say.
  double? get _pixelRatio =>
      isSceneHostInstalled ? sceneHost.devicePixelRatio : null;

  // What the list was last recorded for, so a display change records again.
  double? _recordedPixelRatio;

  double _writtenPixelsPerUnit = double.nan;

  @internal
  @override
  void recordsWritten() => _writtenPixelsPerUnit = _ppu;

  @internal
  @override
  void writeRecords(QuadRecordList records, Matrix4 toLayer, Vector4 modulate) {
    if (_needsRecording) {
      final ratio = _pixelRatio;
      _list
        ..reset()
        ..layerPixelRatio = ratio
        ..curveScale = ratio ?? 1
        ..material = _material
        ..copyInstanceAttributes(_itemValues);
      draw(_list);
      _recordedPixelRatio = ratio;
      // A layer drawn before the 2D shaders loaded records again.
      _stale = _list.provisional;
    }
    final k = 1 / _ppu;
    final m = toLayer.storage;
    records.appendTransformed(
      _list.records,
      a: m[0] * k,
      b: m[1] * k,
      c: -m[4] * k,
      d: -m[5] * k,
      tx: m[12],
      ty: m[13],
      mr: modulate.x,
      mg: modulate.y,
      mb: modulate.z,
      ma: modulate.w,
    );
  }
}

/// Draws a [TextLayout] in its canvas layer, its glyphs from their curves so
/// they stay crisp at any zoom or rotation.
///
/// The layout's units are pixels at [pixelsPerUnit]. The point of the
/// layout's box at ([anchorX], [anchorY]), fractions from its top left, sits
/// at the node's origin.
///
/// {@category 2D}
class Text2D extends DrawList2DComponent {
  /// Creates a drawable showing [layout], in each run's style color unless
  /// [color] is given.
  Text2D(
    TextLayout layout, {
    Rgba? color,
    double anchorX = 0.5,
    double anchorY = 0.5,
    super.pixelsPerUnit,
  }) : _layout = layout,
       _color = color,
       _anchorX = anchorX,
       _anchorY = anchorY,
       super(retained: true);

  /// The text shown.
  TextLayout get layout => _layout;
  TextLayout _layout;
  set layout(TextLayout value) {
    _layout = value;
    invalidate();
  }

  /// The color every run draws in, or null for each run's style color.
  Rgba? get color => _color;
  Rgba? _color;
  set color(Rgba? value) {
    _color = value;
    invalidate();
  }

  /// The horizontal anchor, from the box's left (0) to its right (1).
  double get anchorX => _anchorX;
  double _anchorX;
  set anchorX(double value) {
    _anchorX = value;
    invalidate();
  }

  /// The vertical anchor, from the box's top (0) to its bottom (1).
  double get anchorY => _anchorY;
  double _anchorY;
  set anchorY(double value) {
    _anchorY = value;
    invalidate();
  }

  @override
  void draw(DrawList2D list) => list.drawText(
    _layout,
    x: -_anchorX * _layout.width,
    y: -_anchorY * _layout.height,
    color: _color,
  );

  @override
  bool hitTest(Vector2 localPosition) {
    final k = pixelsPerUnit ?? Camera2D.defaultPixelsPerUnit;
    final x = localPosition.x * k + _anchorX * _layout.width;
    final y = -localPosition.y * k + _anchorY * _layout.height;
    return x >= 0 && y >= 0 && x <= _layout.width && y <= _layout.height;
  }
}
