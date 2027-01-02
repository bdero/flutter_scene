import 'dart:async';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/readback_ring.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/geometry/points_geometry.dart'
    show pointsRepeatLastViewSelection;
import 'package:scene_3d/src/material/material.dart' show ElementIdBytes;
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/object_filter.dart';
import 'package:scene_3d/src/render/render_layers.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/view_sizing.dart';
import 'package:scene_3d/src/render/viewport_camera.dart';
import 'package:scene_3d/src/scene_encoder.dart'
    show currentSceneEncoderViewport;

/// What `Scene.pick` found under a position in a view.
/// {@category Picking and input}
class ScenePickHit {
  /// Creates a hit record.
  ScenePickHit({
    required this.node,
    required this.screenPosition,
    this.elementIndex,
    this.worldPosition,
  });

  /// The node that drew the surface, or null for a draw no node owns.
  final Node? node;

  /// Where the hit pixel is in the view, in logical pixels from the top
  /// left. Within the pick's radius of the position asked for.
  final Vector2 screenPosition;

  /// The index of the point (in its `PointCloud`) or splat (in its
  /// `GaussianSplats`) that was hit. Null when a mesh was.
  final int? elementIndex;

  /// The center of the point or splat that was hit, in world space. Null
  /// when a mesh was; cast a ray with `Scene.raycast` to place a mesh hit.
  final Vector3? worldPosition;
}

/// The most draws one pick tells apart, the slots a red channel holds.
const int kMaxPickSlots = 255;

/// The widest id image a pick draws, in pixels.
const int kMaxPickImageSize = 65;

/// The edge of the id image a pick of [radius] logical pixels draws at
/// [pixelRatio], odd so the position asked for is its center pixel.
@visibleForTesting
int pickImageSize(double radius, double pixelRatio) {
  final reach = (radius * pixelRatio).ceil().clamp(0, kMaxPickImageSize ~/ 2);
  return reach * 2 + 1;
}

/// The transform that maps the [size] by [size] pixels around
/// ([centerX], [centerY]) of a [width] by [height] pixel view onto the whole
/// clip volume. Applied after a view-projection, it turns a view into a view
/// of that window alone.
@visibleForTesting
Matrix4 pickWindowMatrix({
  required double centerX,
  required double centerY,
  required double width,
  required double height,
  required int size,
}) {
  final scaleX = width / size;
  final scaleY = height / size;
  final ndcX = centerX / width * 2 - 1;
  final ndcY = 1 - centerY / height * 2;
  return Matrix4.identity()
    ..setEntry(0, 0, scaleX)
    ..setEntry(1, 1, scaleY)
    ..setEntry(0, 3, -ndcX * scaleX)
    ..setEntry(1, 3, -ndcY * scaleY);
}

/// The pixel of a pick's id images nearest their center that a draw
/// covered, as its slot, its element index and its offset from the center,
/// or null when none did within [reach] pixels.
///
/// [high] and [low] are the RGBA8 bytes of the two id images, [size] pixels
/// on a side.
@visibleForTesting
({int slot, int element, int dx, int dy})? nearestPickedPixel(
  Uint8List high,
  Uint8List low,
  int size, {
  required double reach,
}) {
  final center = size ~/ 2;
  var best = -1;
  var bestDistance = reach * reach + 1e-6;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final o = (y * size + x) * 4;
      if (high[o] == 0) continue;
      final dx = x - center, dy = y - center;
      final distance = (dx * dx + dy * dy).toDouble();
      if (distance <= bestDistance && (best < 0 || distance < bestDistance)) {
        best = o;
        bestDistance = distance;
      }
    }
  }
  if (best < 0) return null;
  final pixel = best ~/ 4;
  return (
    slot: high[best],
    // The low image may disagree at a silhouette a driver rasterizes
    // differently between the two draws. Its slot says so.
    element: low[best] == high[best]
        ? high[best + 1] * 65536 + high[best + 2] * 256 + low[best + 1]
        : high[best + 1] * 65536 + high[best + 2] * 256,
    dx: pixel % size - center,
    dy: pixel ~/ size - center,
  );
}

/// Picks what a scene draws under a position, from id images instead of
/// rays, so it finds geometry with no triangles to intersect (points,
/// splats) and matches what each fragment stage cuts away.
///
/// A pick draws the few pixels around the position twice, each draw in view
/// getting a slot and each point or splat writing its index, and reads both
/// images back without blocking. Meshes draw their slot alone.
// TODO(mesh-pick): give meshes an element id (the instance, then the
// triangle through a per-vertex id stream) and a hit position from the
// depth the id pass already writes.
@internal
class ScenePicker {
  final GpuReadbackRing _ring = GpuReadbackRing(
    byteLength: 4,
    onError: (_, _, _) {},
  );
  Future<ScenePickHit?>? _latest;
  int _serial = 0;

  /// How many picks are waiting on the GPU.
  int get inFlightCount => _ring.inFlightCount;

  /// Draws the id images for [position] (logical pixels from the top left
  /// of a view [viewSize] logical pixels large) and completes with the
  /// nearest covered pixel within [radius] logical pixels, or null.
  ///
  /// [camera] is bound to the view's physical size. With three picks already
  /// waiting on the GPU, this one draws nothing and completes with the
  /// newest of them.
  Future<ScenePickHit?> pick({
    required RenderScene renderScene,
    required ViewportBoundCamera camera,
    required Size2D viewSize,
    required Vector2 position,
    required double radius,
    required TransientWriter transients,
    int layerMask = kRenderLayerAll,
  }) {
    final physical = camera.projection.viewportSize;
    final pixelRatio = viewSize.width > 0
        ? physical.width / viewSize.width
        : 1.0;
    final size = pickImageSize(radius, pixelRatio);
    final window = pickWindowMatrix(
      centerX: position.x * pixelRatio,
      centerY: position.y * pixelRatio,
      width: physical.width,
      height: physical.height,
      size: size,
    );

    // Slots go to draws in the order the window's cull visits them, the same
    // for both images.
    final slots = <RenderItem, int>{};
    final items = <RenderItem>[];
    Vector4 colorOf(RenderItem item) =>
        Vector4((slots[item] ?? 0) / 255.0, 0.0, 0.0, 1.0);
    bool include(RenderItem item) {
      if (item.material.drawsNothing) return false;
      if (slots.containsKey(item)) return true;
      if (items.length >= kMaxPickSlots) return false;
      items.add(item);
      slots[item] = items.length;
      return true;
    }

    gpu.Texture image() => gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      size,
      size,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final depth = gpu.gpuContext.createTexture(
      gpu.StorageMode.deviceTransient,
      size,
      size,
      format: camera.raster.depthStencilFormat,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: false,
    );
    final high = image();
    final low = image();
    final cameraTransform = window * camera.rasterViewTransform();
    final frustum = cullingFrustum(window * camera.getViewTransform(physical));

    // A sprite sized in logical pixels measures them against the id image,
    // which the window maps one to one onto the view's physical pixels.
    final savedViewport = currentSceneEncoderViewport;
    final savedPixelRatio = currentViewSizingPixelRatio;
    currentSceneEncoderViewport = Size2D(size.toDouble(), size.toDouble());
    currentViewSizingPixelRatio = pixelRatio;
    pointsRepeatLastViewSelection = true;
    try {
      for (final (target, bytes) in [
        (high, ElementIdBytes.high),
        (low, ElementIdBytes.low),
      ]) {
        renderObjectMask(
          target: target,
          depth: depth,
          clearColor: Vector4.zero(),
          cameraTransform: cameraTransform,
          cameraPosition: camera.position,
          renderScene: renderScene,
          transientsBuffer: transients,
          layerMask: layerMask,
          filter: const NodeFilter.all(),
          colorOf: colorOf,
          raster: camera.raster,
          frustum: frustum,
          materialCulling: true,
          include: include,
          elementIds: bytes,
        );
      }
    } finally {
      currentSceneEncoderViewport = savedViewport;
      currentViewSizingPixelRatio = savedPixelRatio;
      pointsRepeatLastViewSelection = false;
    }

    // What each slot drew, read now, since the scene moves on while the
    // images are read back.
    final nodes = <Node?>[
      for (final item in items)
        if (item.sourceNode case final Node node) node else null,
    ];
    final elements = <bool>[
      for (final item in items)
        item.material.masksElements && item.material.objectMaskShader != null,
    ];
    final geometries = [for (final item in items) item.geometry];
    final transforms = [
      for (final item in items) Matrix4.copy(item.worldTransform),
    ];

    final completer = Completer<ScenePickHit?>();
    final scheduled = _ring.requestCustom(() async {
      try {
        final highBytes = await gpu.readTextureAsync(high);
        final lowBytes = await gpu.readTextureAsync(low);
        final pixel = nearestPickedPixel(
          highBytes,
          lowBytes,
          size,
          reach: radius * pixelRatio,
        );
        if (pixel == null || pixel.slot > items.length) {
          completer.complete(null);
          return highBytes;
        }
        final slot = pixel.slot - 1;
        final local = elements[slot]
            ? geometries[slot].elementPosition(pixel.element)
            : null;
        completer.complete(
          ScenePickHit(
            node: nodes[slot],
            screenPosition: Vector2(
              position.x + pixel.dx / pixelRatio,
              position.y + pixel.dy / pixelRatio,
            ),
            elementIndex: elements[slot] ? pixel.element : null,
            worldPosition: local == null
                ? null
                : transforms[slot].transformed3(local),
          ),
        );
        return highBytes;
      } catch (error, stack) {
        completer.completeError(error, stack);
        rethrow;
      }
    }, frameIndex: _serial++);
    if (!scheduled) return _latest ?? Future<ScenePickHit?>.value();
    return _latest = completer.future;
  }

  /// Stops delivering results.
  void dispose() => _ring.dispose();
}
