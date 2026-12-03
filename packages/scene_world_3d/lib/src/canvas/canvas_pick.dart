import 'dart:ui' as ui;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_world_3d/src/camera.dart';
import 'package:scene_world_3d/src/canvas/canvas_layer.dart';
import 'package:scene_world_3d/src/canvas/canvas_order.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:scene_world_3d/src/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

/// A 2D drawable under a picked point (see [ScenePick2D.pick2D]).
///
/// {@category 2D}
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
///
/// {@category 2D}
extension ScenePick2D on Scene {
  /// The topmost 2D drawable showing under [position], or null.
  ///
  /// [position] is in logical pixels from the top left of a view
  /// [viewSize] large, as a pointer event's local position gives it. A world
  /// layer hidden there by other content, 3D included, does not count. See
  /// [pick2DAll].
  CanvasHit? pick2D(
    Vector2 position,
    Size2D viewSize, {
    Camera? camera,
    bool Function(Node node)? where,
  }) {
    final hits = pickCanvas(
      renderScene,
      position,
      viewSize,
      camera: camera,
      where: where,
      limit: 1,
      occlusionDepth: _occlusionDepth(position, viewSize, camera),
      shownOnly: true,
    );
    return hits.isEmpty ? null : hits.first;
  }

  // The depth along the view of the nearest opaque 3D surface under
  // [position], or infinity.
  double _occlusionDepth(Vector2 position, Size2D viewSize, Camera? camera) {
    final viewCamera = camera ?? renderScene.primaryCamera;
    if (viewCamera == null || viewSize.isEmpty) return double.infinity;
    final ray = viewCamera.screenPointToRay(position, viewSize);
    for (final hit in raycastAll(ray)) {
      final mesh = hit.node.mesh;
      if (mesh == null || hit.primitiveIndex >= mesh.primitives.length) {
        continue;
      }
      if (!mesh.primitives[hit.primitiveIndex].material.drawsOpaque) continue;
      final forward = viewCamera.forward.normalized();
      return (hit.worldPoint - viewCamera.position).dot(forward);
    }
    return double.infinity;
  }

  /// Every 2D drawable under [position], topmost first.
  ///
  /// Layers are tested in reverse draw order and each layer's content in
  /// reverse sort order, through the transforms they draw with, so the
  /// first hit is what shows on top. Overlay layers come first, then world
  /// layers seen through [camera] (the scene's camera when null), in the
  /// order they show at that pixel, depth tested against each other where
  /// they are cut out (see [CanvasLayer.alphaMode]) and against the opaque
  /// 3D content, and then the ones hidden there. A cut out drawable's
  /// transparent pixels still pick. Hidden
  /// subtrees, nodes with [Node.raycastable] off, and nodes [where] rejects
  /// are skipped. 3D content in front of a world layer does not stop a
  /// pick.
  List<CanvasHit> pick2DAll(
    Vector2 position,
    Size2D viewSize, {
    Camera? camera,
    bool Function(Node node)? where,
  }) => pickCanvas(
    renderScene,
    position,
    viewSize,
    camera: camera,
    where: where,
    occlusionDepth: _occlusionDepth(position, viewSize, camera),
  );
}

final Matrix4 _view = Matrix4.zero();
final Matrix4 _layerInverse = Matrix4.zero();
final Matrix4 _toLayer = Matrix4.zero();

/// The 2D drawables of [renderScene] under [position], topmost first, at
/// most [limit] of them (see [ScenePick2D.pick2DAll]). Opaque 3D content
/// [occlusionDepth] along the view hides depth-tested world layers behind
/// it, and [shownOnly] leaves out what is hidden.
@internal
List<CanvasHit> pickCanvas(
  RenderScene renderScene,
  Vector2 position,
  Size2D viewSize, {
  Camera? camera,
  bool Function(Node node)? where,
  int? limit,
  double occlusionDepth = double.infinity,
  bool shownOnly = false,
}) {
  final hits = <CanvasHit>[];
  if (renderScene.canvas.isEmpty || viewSize.isEmpty) return hits;
  // The point in clip space, y up.
  final clipX = 2 * position.x / viewSize.width - 1;
  final clipY = 1 - 2 * position.y / viewSize.height;
  final canvas = renderScene.canvas;
  final views = canvas.layersInDrawOrder();
  for (var v = views.length - 1; v >= 0; v--) {
    final view = views[v];
    if (view.space != CanvasSpace.overlay || view.debug) continue;
    canvasViewTransform(_view, view, viewSize);
    if (_pickLayer(view, clipX, clipY, where, limit, hits)) return hits;
  }
  final viewCamera = camera ?? renderScene.primaryCamera;
  if (viewCamera == null) return hits;
  final viewProjection = viewCamera.getViewTransform(viewSize);
  final eye = viewCamera.position;
  final forward = viewCamera.forward.normalized();
  // World layers draw before every overlay. To find which shows on top, the
  // layers hit replay their draws at the picked pixel in the order the
  // passes run them (scene-referred before display-referred, cut out before
  // blended), each landing over what it passes the depth test against. A
  // cut out layer covers what is under it and writes its depth.
  final shown = <(List<CanvasHit>, double)>[];
  final covered = <(List<CanvasHit>, double)>[];
  // Opaque 3D content in front hides depth-tested layers behind it.
  var nearest = occlusionDepth;
  for (final sceneReferred in const [true, false]) {
    for (final cutout in const [true, false]) {
      for (final view in canvas.worldLayersInDrawOrder(
        sceneReferred: sceneReferred,
        cutout: cutout,
        eye: eye,
        forward: forward,
        from: views,
      )) {
        canvasWorldTransform(
          _view,
          view,
          viewProjection,
          viewportSize: viewSize,
          camera: viewCamera,
        );
        final layerHits = <CanvasHit>[];
        _pickLayer(view, clipX, clipY, where, null, layerHits);
        if (layerHits.isEmpty) continue;
        final depth = _rayDepth(
          view,
          viewSize,
          viewCamera,
          forward,
          layerHits.first,
        );
        if (view.depthTest && depth > nearest) {
          covered.add((layerHits, depth));
          continue;
        }
        if (cutout) {
          covered.addAll(shown);
          shown.clear();
          if (view.depthTest) nearest = depth;
        }
        shown.add((layerHits, depth));
      }
    }
  }
  // Nearest first, keeping draw order among equal depths.
  for (var i = 1; i < covered.length; i++) {
    final entry = covered[i];
    var j = i - 1;
    while (j >= 0 && covered[j].$2 > entry.$2) {
      covered[j + 1] = covered[j];
      j--;
    }
    covered[j + 1] = entry;
  }
  for (final (layerHits, _) in [
    ...shown.reversed,
    if (!shownOnly) ...covered,
  ]) {
    for (final hit in layerHits) {
      hits.add(hit);
      if (limit != null && hits.length >= limit) return hits;
    }
  }
  return hits;
}

final Matrix4 _toWorld = Matrix4.zero();

// The depth along [forward] from [camera]'s eye of [hit], in world [view]
// seen in a view [viewSize] large.
double _rayDepth(
  CanvasLayerView view,
  Size2D viewSize,
  Camera camera,
  Vector3 forward,
  CanvasHit hit,
) {
  final eye = camera.position;
  canvasLayerToWorld(_toWorld, view, viewportSize: viewSize, camera: camera);
  final m = _toWorld.storage;
  final p = hit.layerPosition;
  final x = m[0] * p.x + m[4] * p.y + m[12];
  final y = m[1] * p.x + m[5] * p.y + m[13];
  final z = m[2] * p.x + m[6] * p.y + m[14];
  return (x - eye.x) * forward.x +
      (y - eye.y) * forward.y +
      (z - eye.z) * forward.z;
}

// Adds [view]'s drawables under clip point ([clipX], [clipY]) through
// [_view] to [hits], topmost first. True once [limit] is reached.
bool _pickLayer(
  CanvasLayerView view,
  double clipX,
  double clipY,
  bool Function(Node node)? where,
  int? limit,
  List<CanvasHit> hits,
) {
  final layerPoint = _invertPlane(_view, clipX, clipY);
  if (layerPoint == null) return false;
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
    if (limit != null && hits.length >= limit) return true;
  }
  return false;
}

// The point on the z = 0 plane of the space [m] maps to clip space that
// lands at clip (x, y), or null when that plane is seen edge on or the
// point is behind the eye.
Vector2? _invertPlane(Matrix4 m, double x, double y) {
  final s = m.storage;
  // Rows x, y and w of m restricted to the plane's (x, y, 1).
  final a = s[0] - x * s[3], b = s[4] - x * s[7], c = x * s[15] - s[12];
  final d = s[1] - y * s[3], e = s[5] - y * s[7], f = y * s[15] - s[13];
  final det = a * e - b * d;
  if (det == 0) return null;
  final px = (c * e - b * f) / det;
  final py = (a * f - c * d) / det;
  final w = s[3] * px + s[7] * py + s[15];
  return w > 0 ? Vector2(px, py) : null;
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
