import 'package:scene_core/src/base/geometry.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/view/view_placement.dart';
import 'package:vector_math/vector_math.dart' show Matrix4, Ray, Vector3;

/// Where content pinned to [node] sits in a view of [viewSize].
///
/// The point is [offset] in the node's space. The content fades as the
/// surface facing [normal], in the same space, turns from the eye, and
/// between [fadeStart] and [fadeEnd] world units of distance. Every front
/// end places its anchors with this.
ViewPlacement placeAnchor({
  required Camera camera,
  required Size2D viewSize,
  required Node node,
  Vector3? offset,
  Vector3? normal,
  double? fadeStart,
  double? fadeEnd,
}) {
  final transform = node.globalTransform;
  final world = _pointOf(transform, offset);
  final placed = ViewPlacement.project(
    camera: camera,
    viewSize: viewSize,
    worldPosition: world,
    worldNormal: normal == null ? null : transform.rotated3(normal),
  );
  final end = fadeEnd;
  final position = placed.position;
  if (end == null || position == null) return placed;
  final distance = world.distanceTo(camera.position);
  if (distance >= end) return ViewPlacement.hidden;
  final start = fadeStart ?? end;
  if (distance <= start) return placed;
  return ViewPlacement(
    position,
    placed.opacity * (end - distance) / (end - start),
  );
}

/// Whether something in [scene] hides that point from [camera].
///
/// Casts a ray, so it sees what `Scene.raycast` does. Skinned meshes count as
/// at rest.
bool isAnchorOccluded({
  required Scene scene,
  required Camera camera,
  required Node node,
  Vector3? offset,
}) {
  final eye = camera.position;
  final toPoint = _pointOf(node.globalTransform, offset) - eye;
  final distance = toPoint.length;
  if (distance < 1e-6) return false;
  // Short of the point, which usually lies on a surface.
  return scene.raycast(
        Ray.originDirection(eye, toPoint..scale(1 / distance)),
        maxDistance: distance * 0.99,
      ) !=
      null;
}

Vector3 _pointOf(Matrix4 transform, Vector3? offset) => offset == null
    ? transform.getTranslation()
    : transform.transformed3(offset);
