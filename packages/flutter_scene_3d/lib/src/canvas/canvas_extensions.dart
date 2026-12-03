import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene_3d/src/canvas/path_recovery.dart';
import 'package:flutter_scene_core/src/flutter/geometry_conversions.dart';
import 'package:scene_world_3d/canvas.dart';
import 'package:scene_world_3d/src/canvas/path_contours.dart' show PathVerb;
import 'package:vector_math/vector_math.dart' show Matrix4;

/// Draws and clips by `dart:ui` paths.
/// {@category 2D}
extension DrawList2DPaths on DrawList2D {
  /// Draws [path] as [DrawList2D.drawCanvasPath] draws a [CanvasPath],
  /// under its fill type.
  ///
  /// `dart:ui` exposes no path geometry, so it is read back from the path's
  /// metrics once and kept by identity: draw a new [ui.Path] after changing
  /// one, or draw a [CanvasPath], which needs no reading back. Returns false
  /// and draws nothing when its geometry cannot be read back.
  bool drawPath(
    ui.Path path,
    Rgba color, {
    double? strokeWidth,
    StrokeJoin2D join = StrokeJoin2D.miter,
    StrokeCap2D cap = StrokeCap2D.butt,
    double miterLimit = 4,
    bool raster = false,
    bool smoothEdges = false,
    CanvasGradient? gradient,
  }) => drawHostPath(
    path,
    path.fillType == ui.PathFillType.evenOdd,
    () {
      final contours = contoursOfPath(path);
      return (contours: contours, hidesContours: hidesContours(path, contours));
    },
    color,
    strokeWidth: strokeWidth,
    join: join,
    cap: cap,
    miterLimit: miterLimit,
    raster: raster,
    smoothEdges: smoothEdges,
    gradient: gradient,
  );

  /// Clips to [path]'s fill as [DrawList2D.clipCanvasPath] clips to a
  /// [CanvasPath]. Returns false and leaves the clip unchanged when its
  /// geometry cannot be read back (see [drawPath]).
  bool clipPath(ui.Path path) => clipHostPath(
    path,
    path.fillType == ui.PathFillType.evenOdd,
    () => contoursOfPath(path),
  );
}

/// A `dart:ui` path from the engine's.
/// {@category 2D}
extension CanvasPathToPath on CanvasPath {
  /// The same path as a `dart:ui` [ui.Path].
  ui.Path toPath() {
    final path = ui.Path()..fillType = ui.PathFillType.values[fillType.index];
    for (final c in contours) {
      final p = c.points;
      path.moveTo(p[0], p[1]);
      var i = 2;
      var w = 0;
      for (final verb in c.verbs) {
        switch (verb) {
          case PathVerb.line:
            path.lineTo(p[i], p[i + 1]);
            i += 2;
          case PathVerb.quad:
            path.quadraticBezierTo(p[i], p[i + 1], p[i + 2], p[i + 3]);
            i += 4;
          case PathVerb.conic:
            path.conicTo(p[i], p[i + 1], p[i + 2], p[i + 3], c.weights[w++]);
            i += 4;
          case PathVerb.cubic:
            path.cubicTo(
              p[i],
              p[i + 1],
              p[i + 2],
              p[i + 3],
              p[i + 4],
              p[i + 5],
            );
            i += 6;
        }
      }
      if (c.closed) path.close();
    }
    return path;
  }
}

/// Draws a renderer's image onto a Flutter canvas.
/// {@category 2D}
extension CanvasRendererRendering on CanvasRenderer {
  /// Draws [list] into [canvas] over [area], as [CanvasRenderer.renderList]
  /// renders it, sampled with [filterQuality].
  void render(
    DrawList2D list,
    ui.Canvas canvas,
    ui.Rect area, {
    double? pixelRatio,
    Rgba clearColor = const Rgba.fromArgb32(0x00000000),
    SamplingQuality filterQuality = SamplingQuality.low,
    Matrix4? transform,
  }) {
    final rendered = renderList(
      list,
      area.toRect2D(),
      pixelRatio: pixelRatio,
      clearColor: clearColor,
      transform: transform,
    );
    if (rendered == null) return;
    canvas.drawImageRect(
      rendered.image as ui.Image,
      rendered.source.toRect(),
      rendered.destination.toRect(),
      ui.Paint()..filterQuality = filterQuality.toFilterQuality(),
    );
  }
}

/// A pick mask from a Flutter image.
/// {@category 2D}
extension ImageToAlphaMask on ui.Image {
  /// Reads this image's alpha.
  Future<AlphaMask> toAlphaMask() async {
    final rgba = (await toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return AlphaMask.fromRgba(width, height, Uint8List.sublistView(rgba));
  }
}
