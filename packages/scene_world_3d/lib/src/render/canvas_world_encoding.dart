import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:scene_core/src/base/foundation.dart' show internal;

import 'package:scene_world_3d/src/camera.dart';
import 'package:scene_world_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_world_3d/src/canvas/canvas_layer.dart' show CanvasSpace;
import 'package:scene_world_3d/src/canvas/canvas_order.dart';
import 'package:scene_world_3d/src/canvas/canvas_shaders.dart'
    show canvasShadersReady;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:scene_world_3d/src/render/projection_params.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:scene_world_3d/src/render/viewport_camera.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

final CanvasEncoder _encoder = CanvasEncoder();
final CanvasWorldDraw _draw = CanvasWorldDraw();
final Matrix4 _transform = Matrix4.zero();
final Matrix4 _layerToWorld = Matrix4.zero();

/// Whether [renderScene] has world canvas layers of one color contract to
/// draw, cut out or blended when [cutout] is given (see
/// [CanvasRegistry.hasWorldContent]).
bool hasCanvasWorld(
  RenderScene renderScene, {
  required bool sceneReferred,
  bool? cutout,
}) =>
    renderScene.canvas.hasWorldContent(
      sceneReferred: sceneReferred,
      cutout: cutout,
    ) &&
    canvasShadersReady();

/// The world canvas layers of one color contract to draw through a camera,
/// cut out ones or blended ones, in draw order, each with its depth along
/// the view, drawn one at a time with [encode] so a caller can place them
/// among other draws by [depthAt].
///
/// Blended layers write no depth, so they order among themselves by draw
/// order alone. A cut out layer draws its records in order without writing
/// depth, then writes its depth in a second draw: its records share its
/// plane, so depth written as they draw would let interpolation noise decide
/// between overlapping ones.
@internal
final class CanvasWorldLayers {
  /// Collects [renderScene]'s world layers of one contract, seen through
  /// [camera] and its [viewProjection] into a target [targetSize] pixels
  /// large.
  CanvasWorldLayers({
    required RenderScene renderScene,
    required Camera camera,
    required Matrix4 viewProjection,
    required Size2D targetSize,
    required TransientWriter uniforms,
    required bool sceneReferred,
    required bool cutout,
  }) : _camera = camera,
       _viewProjection = viewProjection,
       _targetSize = targetSize,
       _uniforms = uniforms,
       _sceneReferred = sceneReferred,
       _cutout = cutout {
    if (!hasCanvasWorld(
      renderScene,
      sceneReferred: sceneReferred,
      cutout: cutout,
    )) {
      return;
    }
    final eye = camera.position;
    final forward = camera.forward.normalized();
    var limit = double.infinity;
    for (final view in renderScene.canvas.worldLayersInDrawOrder(
      sceneReferred: sceneReferred,
      cutout: cutout,
      eye: eye,
      forward: forward,
    )) {
      _views.add(view);
      final m = view.root.globalTransform.storage;
      final depth =
          (m[12] - eye.x) * forward.x +
          (m[13] - eye.y) * forward.y +
          (m[14] - eye.z) * forward.z;
      // Never nearer than a layer drawn after it, so placing layers among
      // other draws by depth keeps their own order.
      limit = math.min(limit, depth);
      _depths.add(limit);
    }
  }

  final Camera _camera;
  final Matrix4 _viewProjection;
  final Size2D _targetSize;
  final TransientWriter _uniforms;
  final bool _sceneReferred;
  final bool _cutout;
  final List<CanvasLayerView> _views = [];
  final List<double> _depths = [];

  /// How many layers there are.
  int get length => _views.length;

  /// Layer [index]'s depth along the view, never nearer than any layer after
  /// it.
  double depthAt(int index) => _depths[index];

  /// The depths of every layer, farthest first.
  List<double> get depths => _depths;

  /// Draws layer [index] into [pass], leaving the canvas's bindings there and
  /// the scissor reset to the target. Returns whether anything drew.
  bool encode(gpu.RenderPass pass, int index) {
    final view = _views[index];
    view.collectRecords();
    if (view.records.isEmpty) return false;
    final camera = _camera;
    final bound = camera is ViewportBoundCamera ? camera : null;
    final viewportSize = bound?.projection.viewportSize ?? _targetSize;
    final pixelGrid = bound?.targetSize ?? _targetSize;
    final width = _targetSize.width.toInt();
    final height = _targetSize.height.toInt();
    canvasWorldTransform(
      _transform,
      view,
      _viewProjection,
      viewportSize: viewportSize,
      targetSize: pixelGrid,
      camera: camera,
    );
    final draw = _draw
      ..sceneReferred = _sceneReferred
      ..linearDepth = false
      ..shadow = false
      ..depthCompare = view.depthTest
          ? depthRasterOf(camera).nearerOrEqual
          : gpu.CompareFunction.always
      ..alphaCutoff = view.alphaCutoff
      ..depthWrite = false
      ..colorWrite = true;
    for (var i = 0; i < (_cutout && view.depthTest ? 2 : 1); i++) {
      if (i == 1) {
        draw
          ..depthWrite = true
          ..colorWrite = false;
      }
      _encoder.encode(
        pass,
        view.records,
        viewTransform: _transform,
        targetWidth: width,
        targetHeight: height,
        uniforms: _uniforms,
        world: draw,
        pixelSnap: bound?.snapsToPixels ?? false,
        pixelGrid: pixelGrid,
      );
    }
    // Runs may leave a scissor behind for the draws that follow.
    pass.setScissor(gpu.Scissor(width: width, height: height));
    return true;
  }
}

/// Draws [renderScene]'s world canvas layers of one color contract into
/// [pass], cut out ones when [cutout] is set and blended ones otherwise (see
/// [CanvasWorldLayers]). Returns whether anything drew, in which case the
/// pass's bindings are the canvas's and its scissor is reset to the target.
bool encodeCanvasWorld(
  gpu.RenderPass pass, {
  required RenderScene renderScene,
  required Camera camera,
  required Matrix4 viewProjection,
  required Size2D targetSize,
  required TransientWriter uniforms,
  required bool sceneReferred,
  required bool cutout,
}) {
  final layers = CanvasWorldLayers(
    renderScene: renderScene,
    camera: camera,
    viewProjection: viewProjection,
    targetSize: targetSize,
    uniforms: uniforms,
    sceneReferred: sceneReferred,
    cutout: cutout,
  );
  var drew = false;
  for (var i = 0; i < layers.length; i++) {
    drew = layers.encode(pass, i) || drew;
  }
  return drew;
}

/// Draws [renderScene]'s shadow-casting cut out world layers into a shadow
/// [pass] through a light's [lightMatrix], writing light-space depth where
/// they are opaque, into the [tile] of an attachment [attachmentWidth] by
/// [attachmentHeight] pixels. Billboards face [camera], the view they are
/// drawn for, so shadows match what it sees. Returns whether anything drew,
/// leaving the canvas's bindings in the pass and the scissor open.
bool encodeCanvasWorldShadow(
  gpu.RenderPass pass, {
  required RenderScene renderScene,
  required Camera camera,
  required Matrix4 lightMatrix,
  required gpu.Viewport tile,
  required int attachmentWidth,
  required int attachmentHeight,
  required TransientWriter uniforms,
}) {
  if (!renderScene.canvas.hasShadowCasters || !canvasShadersReady()) {
    return false;
  }
  final bound = camera is ViewportBoundCamera ? camera : null;
  final viewportSize = bound?.projection.viewportSize ?? Size2D.zero;
  final draw = _draw
    ..depthCompare = gpu.CompareFunction.lessEqual
    ..depthWrite = true
    ..colorWrite = true
    ..sceneReferred = false
    ..linearDepth = false
    ..shadow = true;
  var drew = false;
  for (final view in renderScene.canvas.layersInDrawOrder()) {
    if (!view.castsShadow || view.alphaCutoff == null) continue;
    view.collectRecords();
    if (view.records.isEmpty) continue;
    canvasWorldTransform(
      _transform,
      view,
      lightMatrix,
      viewportSize: viewportSize,
      camera: camera,
    );
    draw.alphaCutoff = view.alphaCutoff;
    _encoder.encode(
      pass,
      view.records,
      viewTransform: _transform,
      targetWidth: tile.width,
      targetHeight: tile.height,
      uniforms: uniforms,
      world: draw,
      viewportX: tile.x,
      viewportY: tile.y,
    );
    drew = true;
  }
  draw.shadow = false;
  // The tile's casters set scissors the rest of the atlas must not keep.
  if (drew) {
    pass.setScissor(
      gpu.Scissor(width: attachmentWidth, height: attachmentHeight),
    );
  }
  return drew;
}

final Matrix4 _previousTransform = Matrix4.zero();
final Matrix4 _stillTransform = Matrix4.zero();

/// Draws motion vectors for [renderScene]'s scene-referred cut out world
/// layers, the ones the depth prepass draws, into a VelocityPass [pass]:
/// the motion of each sample beyond the camera's, from its layer moving
/// and its drawable moving within the layer since last frame.
/// [currentViewProjection] must be the prepass's, so samples land on its
/// depth; [previousViewProjection] and [previousJitter] are last frame's.
/// Each layer then remembers where it stood. Returns whether anything drew.
bool encodeCanvasWorldVelocity(
  gpu.RenderPass pass, {
  required RenderScene renderScene,
  required Camera camera,
  required Matrix4 currentViewProjection,
  required Matrix4 previousViewProjection,
  required Vector2 previousJitter,
  required Size2D targetSize,
  required TransientWriter uniforms,
}) {
  if (!hasCanvasWorld(renderScene, sceneReferred: true, cutout: true)) {
    return false;
  }
  final bound = camera is ViewportBoundCamera ? camera : null;
  final viewportSize = bound?.projection.viewportSize ?? targetSize;
  final pixelGrid = bound?.targetSize ?? targetSize;
  var drew = false;
  for (final view in renderScene.canvas.worldLayersInDrawOrder(
    sceneReferred: true,
    cutout: true,
    eye: camera.position,
    forward: camera.forward.normalized(),
  )) {
    final layer = view.layer;
    if (!view.depthTest || layer == null) continue;
    view.collectRecords();
    if (view.records.isEmpty) continue;
    canvasWorldTransform(
      _transform,
      view,
      currentViewProjection,
      viewportSize: viewportSize,
      targetSize: pixelGrid,
      camera: camera,
    );
    canvasLayerToWorld(
      _layerToWorld,
      view,
      viewportSize: viewportSize,
      targetSize: pixelGrid,
      camera: camera,
    );
    final previous = layer.previousLayerToWorld ??= _layerToWorld.clone();
    _previousTransform
      ..setFrom(previousViewProjection)
      ..multiply(previous);
    _stillTransform
      ..setFrom(previousViewProjection)
      ..multiply(_layerToWorld);
    _encoder.encodeVelocity(
      pass,
      view.records,
      viewTransform: _transform,
      previousTransform: _previousTransform,
      stillTransform: _stillTransform,
      previousJitter: previousJitter,
      alphaCutoff: view.alphaCutoff!,
      targetWidth: targetSize.width.toInt(),
      targetHeight: targetSize.height.toInt(),
      uniforms: uniforms,
      pixelSnap: bound?.snapsToPixels ?? false,
      pixelGrid: pixelGrid,
    );
    previous.setFrom(_layerToWorld);
    drew = true;
  }
  return drew;
}

/// Draws [renderScene]'s scene-referred cut out world layers into the depth
/// prepass's [pass], whose target is [targetSize] pixels large, writing the
/// planar view depth, normal and roughness the prepass shaders write, so
/// depth-reading effects see them as opaque surfaces. Display-referred layers
/// stay out, since they composite after those effects run. Returns whether
/// anything drew, leaving the pass as [encodeCanvasWorld] does.
bool encodeCanvasWorldLinearDepth(
  gpu.RenderPass pass, {
  required RenderScene renderScene,
  required Camera camera,
  required Matrix4 viewProjection,
  required Size2D targetSize,
  required TransientWriter uniforms,
}) {
  if (!hasCanvasWorld(renderScene, sceneReferred: true, cutout: true)) {
    return false;
  }
  final bound = camera is ViewportBoundCamera ? camera : null;
  final viewportSize = bound?.projection.viewportSize ?? targetSize;
  // Snapped to the color pass's grid, so the shapes match it at any prepass
  // resolution.
  final pixelGrid = bound?.targetSize ?? targetSize;
  final pixelSnap = bound?.snapsToPixels ?? false;
  final width = targetSize.width.toInt();
  final height = targetSize.height.toInt();
  final eye = camera.position;
  final forward = camera.forward.normalized();
  final right = forward.cross(camera.up)..normalize();
  final up = right.cross(forward)..normalize();
  final orthographic = ProjectionParams.of(
    camera.projection,
    targetSize,
  ).orthographic;
  final draw = _draw
    ..depthCompare = depthRasterOf(camera).nearerOrEqual
    ..depthWrite = true
    ..colorWrite = true
    ..sceneReferred = true
    ..linearDepth = true
    ..shadow = false;
  var drew = false;
  for (final view in renderScene.canvas.worldLayersInDrawOrder(
    sceneReferred: true,
    cutout: true,
    eye: eye,
    forward: forward,
  )) {
    if (!view.depthTest) continue;
    view.collectRecords();
    if (view.records.isEmpty) continue;
    canvasWorldTransform(
      _transform,
      view,
      viewProjection,
      viewportSize: viewportSize,
      targetSize: pixelGrid,
      camera: camera,
    );
    canvasLayerToWorld(
      _layerToWorld,
      view,
      viewportSize: viewportSize,
      targetSize: pixelGrid,
      camera: camera,
    );
    canvasWorldDepthPlane(
      draw,
      _layerToWorld,
      eye: eye,
      forward: forward,
      right: right,
      up: up,
      orthographic: orthographic,
    );
    draw.alphaCutoff = view.alphaCutoff;
    _encoder.encode(
      pass,
      view.records,
      viewTransform: _transform,
      targetWidth: width,
      targetHeight: height,
      uniforms: uniforms,
      world: draw,
      pixelSnap: pixelSnap,
      pixelGrid: pixelGrid,
    );
    drew = true;
  }
  if (drew) pass.setScissor(gpu.Scissor(width: width, height: height));
  return drew;
}

final Vector3 _normal = Vector3.zero();
final Vector3 _yAxis = Vector3.zero();

/// Sets [draw]'s depth row and normal for a layer placed by [layerToWorld],
/// seen from [eye] with the view basis [forward], [right] and [up]: the row
/// maps a layer point to its planar view depth, and the normal is the
/// layer's plane normal turned toward the eye, in view space and octahedral
/// encoded, with full roughness so screen-space reflections leave it to the
/// environment.
void canvasWorldDepthPlane(
  CanvasWorldDraw draw,
  Matrix4 layerToWorld, {
  required Vector3 eye,
  required Vector3 forward,
  required Vector3 right,
  required Vector3 up,
  required bool orthographic,
}) {
  final m = layerToWorld.storage;
  draw.depthRow.setValues(
    m[0] * forward.x + m[1] * forward.y + m[2] * forward.z,
    m[4] * forward.x + m[5] * forward.y + m[6] * forward.z,
    0.0,
    (m[12] - eye.x) * forward.x +
        (m[13] - eye.y) * forward.y +
        (m[14] - eye.z) * forward.z,
  );
  // The plane's normal from its axes, which holds under any scale.
  _normal.setValues(m[0], m[1], m[2]);
  _yAxis.setValues(m[4], m[5], m[6]);
  _normal.crossInto(_yAxis, _normal);
  if (_normal.length2 == 0) {
    _normal.setFrom(forward);
  }
  // A parallel view sees one side everywhere; a perspective one, the side
  // the eye is on.
  final facing = orthographic
      ? -_normal.dot(forward)
      : (eye.x - m[12]) * _normal.x +
            (eye.y - m[13]) * _normal.y +
            (eye.z - m[14]) * _normal.z;
  if (facing < 0) _normal.negate();
  _normal.normalize();
  final x = _normal.dot(right);
  final y = _normal.dot(up);
  final z = _normal.dot(forward);
  // Octahedral encoding, matching LinearDepthNormalFragment's.
  final sum = x.abs() + y.abs() + z.abs();
  var ex = x / sum;
  var ey = y / sum;
  if (z < 0) {
    final ox = (1 - ey.abs()) * (ex >= 0 ? 1 : -1);
    final oy = (1 - ex.abs()) * (ey >= 0 ? 1 : -1);
    ex = ox;
    ey = oy;
  }
  draw.depthNormal.setValues(ex, ey, 1.0);
}

/// The nearest planar depth along [forward] from [eye] of [renderScene]'s
/// world canvas content seen in a view [viewportSize] large, and the node of
/// the layer holding it, or infinity and null without any. Conservative: each
/// layer's content counts by the corners of its bounds in its plane, in view
/// or not.
({double depth, Node? node}) nearestCanvasWorldDepth(
  RenderScene renderScene, {
  required Vector3 eye,
  required Vector3 forward,
  required Size2D viewportSize,
  Camera? camera,
}) {
  var best = double.infinity;
  Node? nearest;
  final canvas = renderScene.canvas;
  if (canvas.isEmpty) return (depth: best, node: nearest);
  for (final view in canvas.layersInDrawOrder()) {
    if (view.space != CanvasSpace.world) continue;
    view.collectRecords();
    final bounds = view.records.layerBounds();
    if (bounds == null) continue;
    canvasLayerToWorld(
      _layerToWorld,
      view,
      viewportSize: viewportSize,
      camera: camera,
    );
    final m = _layerToWorld.storage;
    for (var corner = 0; corner < 4; corner++) {
      final x = corner.isEven ? bounds.$1 : bounds.$3;
      final y = corner < 2 ? bounds.$2 : bounds.$4;
      final depth =
          (m[0] * x + m[4] * y + m[12] - eye.x) * forward.x +
          (m[1] * x + m[5] * y + m[13] - eye.y) * forward.y +
          (m[2] * x + m[6] * y + m[14] - eye.z) * forward.z;
      if (depth < best) {
        best = depth;
        nearest = view.root;
      }
    }
  }
  return (depth: best, node: nearest);
}
