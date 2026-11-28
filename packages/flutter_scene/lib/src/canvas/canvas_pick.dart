import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/canvas/canvas_layer.dart';
import 'package:flutter_scene/src/canvas/canvas_order.dart';
import 'package:flutter_scene/src/node.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
import 'package:flutter_scene/src/scene.dart';
import 'package:vector_math/vector_math.dart';

/// A 2D drawable under a picked point (see [ScenePick2D.pick2D]).
// TODO(canvas-barrel): export with the rest of the retained canvas.
final class CanvasHit {
  CanvasHit({
    required this.drawable,
    required this.layer,
    required this.localPosition,
    required this.layerPosition,
  });

  /// The drawable hit.
  final CanvasDrawable drawable;

  /// The node [drawable] is attached to.
  Node get node => drawable.node;

  /// The layer it draws in, or null for the implicit layer.
  final CanvasLayer? layer;

  /// The point in [node]'s local space.
  final Vector2 localPosition;

  /// The point in its layer's space, before the layer's own transform.
  final Vector2 layerPosition;
}

/// 2D picks against a scene's canvas layers.
extension ScenePick2D on Scene {
  /// The topmost 2D drawable under [position], or null.
  ///
  /// [position] is in logical pixels from the top left of a view
  /// [viewSize] large, as a pointer event's local position gives it. See
  /// [pick2DAll].
  CanvasHit? pick2D(
    ui.Offset position,
    ui.Size viewSize, {
    bool Function(Node node)? where,
  }) {
    final hits = pickCanvas(
      renderScene,
      position,
      viewSize,
      where: where,
      limit: 1,
    );
    return hits.isEmpty ? null : hits.first;
  }

  /// Every 2D drawable under [position], topmost first.
  ///
  /// Layers are tested in reverse draw order and each layer's content in
  /// reverse sort order, through the transforms they draw with, so the
  /// first hit is what shows on top. Hidden subtrees, nodes with
  /// [Node.raycastable] off, and nodes [where] rejects are skipped.
  List<CanvasHit> pick2DAll(
    ui.Offset position,
    ui.Size viewSize, {
    bool Function(Node node)? where,
  }) => pickCanvas(renderScene, position, viewSize, where: where);
}

final Matrix4 _view = Matrix4.zero();
final Matrix4 _layerInverse = Matrix4.zero();
final Matrix4 _toLayer = Matrix4.zero();

/// The 2D drawables of [renderScene] under [position], topmost first, at
/// most [limit] of them (see [ScenePick2D.pick2DAll]).
@internal
List<CanvasHit> pickCanvas(
  RenderScene renderScene,
  ui.Offset position,
  ui.Size viewSize, {
  bool Function(Node node)? where,
  int? limit,
}) {
  final hits = <CanvasHit>[];
  if (renderScene.canvas.isEmpty || viewSize.isEmpty) return hits;
  // The point in clip space, y up.
  final clipX = 2 * position.dx / viewSize.width - 1;
  final clipY = 1 - 2 * position.dy / viewSize.height;
  final views = renderScene.canvas.layersInDrawOrder();
  for (var v = views.length - 1; v >= 0; v--) {
    final view = views[v];
    canvasViewTransform(_view, view, viewSize);
    final layerPoint = _invertAffine(_view, clipX, clipY);
    if (layerPoint == null) continue;
    final layerRoot = view.layerRoot;
    if (layerRoot == null) {
      _layerInverse.setIdentity();
    } else {
      _layerInverse.copyInverse(layerRoot.globalTransform);
    }
    final sorted = (view.order..collect(view.root)).sorted;
    for (var i = sorted.length - 1; i >= 0; i--) {
      final drawable = sorted[i].drawable;
      final node = drawable.node;
      if (!node.raycastable || (where != null && !where(node))) continue;
      _toLayer
        ..setFrom(_layerInverse)
        ..multiply(node.globalTransform);
      final local = _invertAffine(_toLayer, layerPoint.x, layerPoint.y);
      if (local == null || !drawable.hitTest(local)) continue;
      hits.add(
        CanvasHit(
          drawable: drawable,
          layer: view.layer,
          localPosition: local,
          layerPosition: layerPoint,
        ),
      );
      if (limit != null && hits.length >= limit) return hits;
    }
  }
  return hits;
}

// The point [m]'s XY affine part maps to (x, y), or null when it is
// singular. Only the XY part, since 2D content draws from it alone.
Vector2? _invertAffine(Matrix4 m, double x, double y) {
  final s = m.storage;
  final a = s[0], b = s[1], c = s[4], d = s[5];
  final det = a * d - b * c;
  if (det == 0) return null;
  final dx = x - s[12];
  final dy = y - s[13];
  return Vector2((d * dx - c * dy) / det, (a * dy - b * dx) / det);
}
