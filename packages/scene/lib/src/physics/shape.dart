import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

/// Geometric description of a collider's volume.
///
/// Shapes are immutable, pure-data descriptors with no engine state. A
/// single [Shape] instance can be shared across many colliders; backends
/// cook each instance into a native acceleration structure on first use
/// and cache the result keyed by identity.
/// {@category Physics}
sealed class Shape {
  const Shape();
}

/// A sphere centered at the collider's local origin.
/// {@category Physics}
class SphereShape extends Shape {
  final double radius;

  const SphereShape({required this.radius});
}

/// An axis-aligned box of the given [halfExtents] centered at the
/// collider's local origin.
/// {@category Physics}
class BoxShape extends Shape {
  final Vector3 halfExtents;

  BoxShape({required this.halfExtents});
}

/// A capsule aligned with the local Y axis. [halfHeight] is the half
/// length of the cylindrical section, excluding the hemispherical caps.
/// {@category Physics}
class CapsuleShape extends Shape {
  final double radius;
  final double halfHeight;

  const CapsuleShape({required this.radius, required this.halfHeight});
}

/// A cylinder aligned with the local Y axis. [halfHeight] is half the
/// total height.
/// {@category Physics}
class CylinderShape extends Shape {
  final double radius;
  final double halfHeight;

  const CylinderShape({required this.radius, required this.halfHeight});
}

/// The convex hull of [points], stored as packed `xyz` triplets.
/// {@category Physics}
class ConvexHullShape extends Shape {
  final Float32List points;

  const ConvexHullShape({required this.points});
}

/// A triangle mesh defined by [vertices] (packed `xyz` triplets) and
/// [indices] (groups of three vertex indices forming one triangle each).
///
/// A triangle collides from its front face only, the side its corners wind
/// counter-clockwise around, which is also the side it renders from. A body
/// behind a face passes through it.
/// {@category Physics}
class TriMeshShape extends Shape {
  final Float32List vertices;
  final Uint32List indices;

  const TriMeshShape({required this.vertices, required this.indices});
}

/// A heightfield of [width] x [depth] samples spanning [size] on the local
/// X and Z axes, centered on the origin. [heights] is row-major
/// (`heights[z * width + x]`), and each height times [heightScale] is the
/// surface's local Y. Raising the sample counts refines the surface without
/// changing its footprint.
///
/// A not-a-number height is a hole, and nothing collides with the triangles
/// that touch it.
/// {@category Physics}
class HeightFieldShape extends Shape {
  /// Samples along X, at least 2.
  final int width;

  /// Samples along Z, at least 2.
  final int depth;

  final Float32List heights;

  /// The footprint on X (`size.x`) and Z (`size.y`).
  final Vector2 size;

  /// Multiplies every height.
  final double heightScale;

  HeightFieldShape({
    required this.width,
    required this.depth,
    required this.heights,
    required this.size,
    this.heightScale = 1.0,
  }) : assert(width >= 2 && depth >= 2, 'A heightfield needs 2x2 samples.'),
       assert(
         heights.length == width * depth,
         'A heightfield needs width * depth heights.',
       );
}

/// One child of a [CompoundShape]: a [shape] positioned by [localPose]
/// relative to the compound's origin.
/// {@category Physics}
class CompoundChild {
  final Shape shape;
  final Matrix4 localPose;

  CompoundChild({required this.shape, required this.localPose});
}

/// A union of [children], each positioned by its own local pose.
///
/// Use this when one collider needs to represent a non-convex shape made
/// of several primitives (for example an L-block made of two boxes).
/// {@category Physics}
class CompoundShape extends Shape {
  final List<CompoundChild> children;

  CompoundShape({required this.children});
}
