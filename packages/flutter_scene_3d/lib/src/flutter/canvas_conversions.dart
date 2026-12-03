import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:scene_world_3d/canvas.dart';

/// The engine's blend mode from a Flutter one.
/// {@category 2D}
extension BlendModeToBlendMode2D on ui.BlendMode {
  /// This blend mode as the engine's [BlendMode2D].
  BlendMode2D toBlendMode2D() => BlendMode2D.values[index];
}

/// The engine's stroke cap from a Flutter one.
/// {@category 2D}
extension StrokeCapToStrokeCap2D on ui.StrokeCap {
  /// This cap as the engine's [StrokeCap2D].
  StrokeCap2D toStrokeCap2D() => StrokeCap2D.values[index];
}

/// The engine's stroke join from a Flutter one.
/// {@category 2D}
extension StrokeJoinToStrokeJoin2D on ui.StrokeJoin {
  /// This join as the engine's [StrokeJoin2D].
  StrokeJoin2D toStrokeJoin2D() => StrokeJoin2D.values[index];
}

/// The engine's fill rule from a Flutter one.
/// {@category 2D}
extension PathFillTypeToPathFillType2D on ui.PathFillType {
  /// This fill rule as the engine's [PathFillType2D].
  PathFillType2D toPathFillType2D() => PathFillType2D.values[index];
}

/// The engine's tile mode from a Flutter one.
/// {@category 2D}
extension TileModeToTileMode2D on ui.TileMode {
  /// This tile mode as the engine's [TileMode2D].
  TileMode2D toTileMode2D() => TileMode2D.values[index];
}

/// The engine's insets from Flutter ones.
/// {@category 2D}
extension EdgeInsetsToEdgeInsets2D on EdgeInsets {
  /// These insets as the engine's [EdgeInsets2D].
  EdgeInsets2D toEdgeInsets2D() =>
      EdgeInsets2D.fromLTRB(left, top, right, bottom);
}

/// The engine's rounded rectangle from a Flutter one.
/// {@category 2D}
extension RRectToRRect2D on ui.RRect {
  /// This rounded rectangle as the engine's [RRect2D].
  RRect2D toRRect2D() => RRect2D.fromLTRBAndCorners(
    left,
    top,
    right,
    bottom,
    tlRadiusX: tlRadiusX,
    tlRadiusY: tlRadiusY,
    trRadiusX: trRadiusX,
    trRadiusY: trRadiusY,
    brRadiusX: brRadiusX,
    brRadiusY: brRadiusY,
    blRadiusX: blRadiusX,
    blRadiusY: blRadiusY,
  );
}

/// The engine's rounded rectangle from a Flutter rounded superellipse, for
/// the draws that read its corners as a superellipse's.
/// {@category 2D}
extension RSuperellipseToRRect2D on ui.RSuperellipse {
  /// This shape's bounds and radii as the engine's [RRect2D].
  RRect2D toRRect2D() => RRect2D.fromLTRBAndCorners(
    left,
    top,
    right,
    bottom,
    tlRadiusX: tlRadiusX,
    tlRadiusY: tlRadiusY,
    trRadiusX: trRadiusX,
    trRadiusY: trRadiusY,
    brRadiusX: brRadiusX,
    brRadiusY: brRadiusY,
    blRadiusX: blRadiusX,
    blRadiusY: blRadiusY,
  );
}
