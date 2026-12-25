## Unreleased

* A not-a-number height in a `HeightFieldShape` is a hole.

## 0.2.3

* Require `scene` 0.5.0.
* Implement `setBodyPose` and dynamic `recomputeMass` on collider removal and material updates in `Box3dPhysicsWorld`.
* Support body-type and trigger filtering (`includeFixed`, `includeKinematic`, `includeDynamic`, `includeTriggers`) in `Box3dPhysicsWorld` queries.
* Implement compliant `FixedJointDesc` welds and `DistanceJointDesc` joints in `Box3dPhysicsWorld`.
* A `HeightFieldShape` cooks as a triangle mesh centered on its `size` footprint and split like the other backends, with any local pose. It was anchored at a corner with `scale` read as sample spacing.

## 0.2.2

* Widen the `flutter_scene` constraint to `^0.24.0` and the `scene` constraint to `^0.4.0`.
* Require `box3d` 0.1.2, which allows `code_assets` 2.x.
* Add an example, and fix the README quick start, which lacked the `package:flutter_scene/physics.dart` import.
* Document that a triangle mesh collider collides from its front (counter-clockwise) face only.

## 0.2.1

* Widen the `scene` constraint to `^0.3.0`. No API changes.

## 0.2.0

* BREAKING: the backend now implements the `PhysicsSimulation` contract from `package:scene`; the runtime dependency moved from `flutter_scene` to `scene`.
* BREAKING: removed the `Box3dRigidBody`, `Box3dCollider`, and `Box3dJoint` types; construct only `Box3dPhysicsWorld` and attach flutter_scene's generic `RigidBody`, `Collider`, and joint components.
* BREAKING: wrap the world in flutter_scene's `PhysicsWorld` now, `PhysicsWorld(Box3dPhysicsWorld(...))`, instead of adding the concrete components directly.
* Require `box3d` `^0.1.1` for the Android native load fix.

## 0.1.0

- Initial release. Implements the physics simulation contract from
  `package:scene` against box3d: rigid bodies, colliders (sphere, box,
  capsule, cylinder, convex hull, triangle mesh, height field, compound),
  fixed/spherical/revolute/prismatic joints, scene queries, and
  contact/trigger events. The generic 6-DOF joint, character controller,
  and explicit mass override are not yet wired up.
