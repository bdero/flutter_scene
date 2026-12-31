import 'dart:math' as math;

import 'package:scene3d/src/node.dart';
import 'package:vector_math/vector_math.dart' show Aabb3, Vector3;

import 'package:flutter_scene/src/camera_controllers/orbit_camera_controller.dart';

/// How a `ModelViewer` frames a model, derived once from its bounds.
///
/// The model's bounding sphere is fit inside the frustum, so the frame holds
/// at every orbit angle, and the zoom limits and clip planes come from the
/// same sphere.
class ModelFraming {
  const ModelFraming({
    required this.center,
    required this.radius,
    required this.distance,
    required this.minDistance,
    required this.maxDistance,
    required this.near,
    required this.far,
  });

  /// The padding around the fitted sphere, as a multiple of the distance.
  static const double margin = 1.05;

  /// The closest zoom, in sphere radii from the center. Just outside the
  /// sphere, so the eye never enters the model.
  static const double minDistanceRadii = 1.1;

  /// The farthest zoom, as a multiple of the framed distance.
  static const double maxDistanceScale = 2.0;

  /// How far past the sphere the far plane reaches, in radii, which keeps a
  /// ground shadow around the model inside the frustum.
  static const double farReachRadii = 5.0;

  /// The framing used when a model has no bounds.
  static final Aabb3 fallbackBounds = Aabb3.minMax(
    Vector3.all(-0.5),
    Vector3.all(0.5),
  );

  /// The world bounds of every mesh under [root], or null when none has any.
  ///
  /// Nodes that draw nothing (joints, lights, empties) are skipped. A skinned
  /// mesh contributes the box that covers all of its animations.
  // TODO(model-viewer): Use Node.combinedWorldBounds once a node with no mesh
  // stops making its whole subtree unbounded there. Today it returns null for
  // any model with a joint, a light or an empty node, which is most of them.
  static Aabb3? boundsOf(Node root) {
    Aabb3? bounds;
    for (final node in root.meshNodes) {
      final local = node.mesh?.localBounds;
      if (local == null) continue;
      final world = Aabb3.copy(local)..transform(node.globalTransform);
      if (bounds == null) {
        bounds = world;
      } else {
        bounds.hull(world);
      }
    }
    return bounds;
  }

  /// Fits [bounds] to a view with vertical field of view [fovRadiansY] and
  /// width over height [aspectRatio].
  // TODO(model-viewer): Fit a tighter sphere. This one is the box's, out to
  // its corners, so a model that does not fill them sits small in the frame.
  // Take the largest distance from the center to a vertex once geometry
  // reports one without a vertex walk.
  factory ModelFraming.fit(
    Aabb3 bounds, {
    required double fovRadiansY,
    required double aspectRatio,
  }) {
    final radius = math.max((bounds.max - bounds.min).length * 0.5, 1e-6);
    final distance = OrbitCameraController.fitDistance(
      radius: radius,
      fovRadiansY: fovRadiansY,
      aspectRatio: aspectRatio,
      margin: margin,
    );
    final minDistance = math.min(radius * minDistanceRadii, distance);
    final maxDistance = distance * maxDistanceScale;
    return ModelFraming(
      center: bounds.center,
      radius: radius,
      distance: distance,
      minDistance: minDistance,
      maxDistance: maxDistance,
      near: math.max((minDistance - radius) * 0.5, radius * 1e-3),
      far: maxDistance + radius * farReachRadii,
    );
  }

  /// The center of the bounding sphere.
  final Vector3 center;

  /// The radius of the bounding sphere.
  final double radius;

  /// The eye distance that frames the sphere.
  final double distance;

  /// The closest and farthest the eye may zoom.
  final double minDistance;
  final double maxDistance;

  /// The clip planes that hold the sphere at every allowed distance.
  final double near;
  final double far;
}
