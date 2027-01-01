import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

/// The most clip planes a scene or a material takes, besides its section box.
/// {@category Rendering}
const int kMaxClipPlanes = 6;

/// Whether a scene or a material has ever been given clip planes or a
/// section box. Only their setters turn it on, and everything that cuts is
/// behind it, so an app that never clips carries none of that code.
@internal
bool clipInUse = false;

/// An oriented box that cuts away everything outside it.
///
/// Set one on `Scene.sectionBox` to section the whole scene, or on
/// `Material.sectionBox` for the draws of one material. The fields can be
/// changed in place and take effect on the next frame.
/// {@category Rendering}
class SectionBox {
  /// Creates a box centered on [center] reaching [halfExtents] along each of
  /// its own axes, which [rotation] turns from the world's.
  SectionBox({Vector3? center, Vector3? halfExtents, Quaternion? rotation})
    : center = center ?? Vector3.zero(),
      halfExtents = halfExtents ?? Vector3.all(0.5),
      rotation = rotation ?? Quaternion.identity();

  /// Creates an axis-aligned box covering [bounds].
  SectionBox.fromAabb(Aabb3 bounds)
    : center = bounds.center,
      halfExtents = (bounds.max - bounds.min)..scale(0.5),
      rotation = Quaternion.identity();

  /// The middle of the box, in world space.
  Vector3 center;

  /// How far the box reaches from [center] along each of its own axes.
  Vector3 halfExtents;

  /// The box's orientation.
  Quaternion rotation;

  /// Whether the world-space [point] is inside the box or on its surface.
  bool contains(Vector3 point) {
    final rows = _scratch;
    writePlanes(rows, 0);
    for (var i = 0; i < 24; i += 4) {
      if (rows[i] * point.x +
              rows[i + 1] * point.y +
              rows[i + 2] * point.z +
              rows[i + 3] <
          0) {
        return false;
      }
    }
    return true;
  }

  static final Float32List _scratch = Float32List(24);

  /// Writes the box's six faces into [rows] from float [offset] on, each as
  /// an inward normal then its constant, so a point inside is at zero or
  /// more from all six.
  void writePlanes(Float32List rows, int offset) {
    final axes = rotation.asRotationMatrix();
    for (var axis = 0; axis < 3; axis++) {
      final nx = axes.entry(0, axis);
      final ny = axes.entry(1, axis);
      final nz = axes.entry(2, axis);
      final along = nx * center.x + ny * center.y + nz * center.z;
      final reach = halfExtents[axis];
      final o = offset + axis * 8;
      // Keeps what is above the low face.
      rows[o] = nx;
      rows[o + 1] = ny;
      rows[o + 2] = nz;
      rows[o + 3] = reach - along;
      // Keeps what is below the high face.
      rows[o + 4] = -nx;
      rows[o + 5] = -ny;
      rows[o + 6] = -nz;
      rows[o + 7] = reach + along;
    }
  }
}
