import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/camera.dart';
import 'package:scene_world_3d/src/render/depth_raster.dart';

/// A [CameraProjection] resolved against one view's logical size, whatever
/// size a render pass later asks for.
///
/// Passes size their targets in physical, render-scaled pixels, while picking
/// measures the view in logical pixels. Binding the projection to the logical
/// size keeps a size-dependent projection (an orthographic pixels-per-unit
/// size) rendering the same volume picking hits.
class ViewportBoundProjection extends CameraProjection {
  ViewportBoundProjection(this.inner, this.viewportSize);

  /// The projection being resolved.
  final CameraProjection inner;

  /// The view's logical size.
  final Size2D viewportSize;

  @override
  Matrix4 getProjectionMatrix(double aspectRatio, {Vector2? jitter}) =>
      inner.getProjectionMatrixForViewport(viewportSize, jitter: jitter);

  @override
  Matrix4 getProjectionMatrixForViewport(
    Size2D viewportSize, {
    Vector2? jitter,
  }) => inner.getProjectionMatrixForViewport(this.viewportSize, jitter: jitter);
}

/// [camera] with its projection bound to [viewportSize] logical pixels (see
/// [ViewportBoundProjection]), plus the [raster] its passes draw with.
///
/// Given the view's [targetSize] in pixels, a [PixelSnappedCamera] that snaps
/// has its eye snapped here, so every pass draws the same snapped view.
///
/// [getViewTransform] stays the standard mapping, which CPU culling, picking,
/// and temporal reprojection read. Passes that rasterize into the view's depth
/// buffers draw with [rasterViewTransform] instead.
class ViewportBoundCamera extends Camera {
  ViewportBoundCamera(
    this.inner,
    Size2D viewportSize, {
    this.raster = DepthRaster.standard,
    this.targetSize,
  }) : projection = ViewportBoundProjection(inner.projection, viewportSize);

  /// The camera being rendered.
  final Camera inner;

  /// How this view's camera passes rasterize depth.
  final DepthRaster raster;

  /// The size in pixels of the target the view renders into, or null when
  /// unknown (then nothing snaps).
  final Size2D? targetSize;

  @override
  final ViewportBoundProjection projection;

  /// Whether the eye is snapped to [targetSize]'s pixel grid.
  bool get snapsToPixels {
    final snapped = inner;
    return targetSize != null &&
        snapped is PixelSnappedCamera &&
        (snapped as PixelSnappedCamera).snapsToPixels;
  }

  @override
  Vector3 get position => snapsToPixels
      ? (inner as PixelSnappedCamera).snappedPosition(
          projection.viewportSize,
          targetSize!,
        )
      : inner.position;

  @override
  Vector3 get forward => inner.forward;

  @override
  Vector3 get up => inner.up;

  @override
  Matrix4 getViewMatrix() {
    if (!snapsToPixels) return inner.getViewMatrix();
    final eye = position;
    return lookAtViewMatrix(eye, eye + inner.forward, inner.up);
  }

  /// The view-projection the view's camera passes rasterize with, under
  /// [raster].
  Matrix4 rasterViewTransform({Vector2? jitter}) =>
      rasterProjectionMatrix(
        projection.inner,
        projection.viewportSize,
        raster,
        jitter: jitter,
      ) *
      getViewMatrix();
}

/// How passes drawing for [camera] rasterize depth (the standard mapping for
/// a camera that is not a view's [ViewportBoundCamera]).
DepthRaster depthRasterOf(Camera camera) =>
    camera is ViewportBoundCamera ? camera.raster : DepthRaster.standard;

// The projection passes drawing for [camera] into a [dimensions] target
// rasterize with.
Matrix4 _rasterProjectionOf(Camera camera, Size2D dimensions) =>
    camera is ViewportBoundCamera
    ? rasterProjectionMatrix(
        camera.projection.inner,
        camera.projection.viewportSize,
        camera.raster,
      )
    : camera.projection.getProjectionMatrixForViewport(dimensions);

/// The [pixelDepthSlope] of passes drawing for [camera] into a [dimensions]
/// target.
double pixelDepthSlopeOf(Camera camera, Size2D dimensions) =>
    pixelDepthSlope(_rasterProjectionOf(camera, dimensions), dimensions.height);

/// The [pixelWorldScale] of passes drawing for [camera] into a [dimensions]
/// target.
double pixelWorldScaleOf(Camera camera, Size2D dimensions) =>
    pixelWorldScale(_rasterProjectionOf(camera, dimensions), dimensions.height);

/// The view-projection a pass drawing for [camera] into a [dimensions] target
/// rasterizes with.
Matrix4 rasterViewTransformOf(
  Camera camera,
  Size2D dimensions, {
  Vector2? jitter,
}) => camera is ViewportBoundCamera
    ? camera.rasterViewTransform(jitter: jitter)
    : camera.getViewTransform(dimensions, jitter: jitter);

/// [camera]'s standard view-projection with an infinite far plane pulled in
/// to [far], for volumes that must stay bounded (shadow receiver culling).
Matrix4 finiteViewTransformOf(Camera camera, Size2D dimensions, double far) {
  final projection = camera.projection;
  final inner = projection is ViewportBoundProjection
      ? projection.inner
      : projection;
  if (inner.runtimeType == PerspectiveProjection) {
    final perspective = inner as PerspectiveProjection;
    if (!perspective.far.isFinite) {
      final viewport = projection is ViewportBoundProjection
          ? projection.viewportSize
          : dimensions;
      final finite = PerspectiveProjection(
        fovRadiansY: perspective.fovRadiansY,
        near: perspective.near,
        far: far > perspective.near * 2 ? far : perspective.near * 2,
      );
      return finite.getProjectionMatrixForViewport(viewport) *
          camera.getViewMatrix();
    }
  }
  if (inner.runtimeType == OffAxisProjection) {
    var offAxis = inner as OffAxisProjection;
    if (!offAxis.far.isFinite) {
      final viewport = projection is ViewportBoundProjection
          ? projection.viewportSize
          : dimensions;
      offAxis = offAxis.fittedTo(viewport.width / viewport.height);
      final finite = OffAxisProjection(
        tanLeft: offAxis.tanLeft,
        tanRight: offAxis.tanRight,
        tanDown: offAxis.tanDown,
        tanUp: offAxis.tanUp,
        near: offAxis.near,
        far: far > offAxis.near * 2 ? far : offAxis.near * 2,
      );
      return finite.getProjectionMatrix(1.0) * camera.getViewMatrix();
    }
  }
  return camera.getViewTransform(dimensions);
}

/// The frustum CPU culling tests against for [camera], from the standard
/// view-projection (a reversed or infinite projection loses its far plane in
/// Gribb-Hartmann extraction).
Frustum cullingFrustumOf(Camera camera, Size2D dimensions) =>
    cullingFrustum(camera.getViewTransform(dimensions));

/// The six clip planes of [viewProjection], with a far plane that an infinite
/// projection leaves degenerate replaced by one that culls nothing.
Frustum cullingFrustum(Matrix4 viewProjection) {
  final frustum = Frustum.matrix(viewProjection);
  for (final plane in [
    frustum.plane0,
    frustum.plane1,
    frustum.plane2,
    frustum.plane3,
    frustum.plane4,
    frustum.plane5,
  ]) {
    final n = plane.normal;
    if (!(n.x.isFinite && n.y.isFinite && n.z.isFinite) ||
        !plane.constant.isFinite) {
      plane.setFromComponents(0.0, 0.0, 0.0, 1.0);
    }
  }
  return frustum;
}
