## Unreleased

* `build_from_source: true` under `hooks: user_defines: flutter_scene_rapier:` forces a source build, and `prebuilt_base_url` moves the download. The environment variables that did this never reached the hook under `flutter build`.
* A source build resolves its crates from the package's `Cargo.lock`.
* BREAKING: world snapshots are encoded by the package's own code, and the native library no longer depends on an unmaintained crate. A snapshot saved by an earlier release no longer loads.

## 0.5.3

* Require `scene` 0.5.0 and build heightfields from `HeightFieldShape.size` and `heightScale`.
* Handle `DistanceJointDesc` in `RapierWorld` (throws `UnsupportedError` until bound in the rapier native crate; `FixedJointDesc` compliance fields are currently ignored).

## 0.5.2

* Widen the `scene` constraint to `^0.4.0`.
* Triangle mesh colliders are cooked with merged duplicate vertices and fixed internal edges, so a character crossing imported terrain stops catching on the seams between triangles.
* BREAKING: triangle mesh colliders collide from their front (counter-clockwise) face only, as `flutter_scene_box3d` already did, so a body behind a face passes through it. Imported glTF and `.fscene` geometry already winds that way; rewind a hand-built mesh whose triangles face away from what touches it.
* Ships rebuilt native binaries and wasm. 0.5.0 and 0.5.1 reused the 0.4.0 prebuilts, which carry the old shape construction.
* Allow `code_assets` 2.x.
* Rewrite the README for the current API and add an example; the quick start used component classes this package no longer has.

## 0.5.1

* Widen the `scene` constraint to `^0.3.0`. No native changes; a release reuses the 0.5.0 binaries and wasm.

## 0.5.0

* BREAKING: `RapierWorld.snapshot` wraps the native payload in an envelope carrying the body set it captured, so snapshots taken by 0.4.0 no longer restore.
* `RapierWorld.restore` reconciles its body registry against the restored world. A body created after the snapshot stops being driven, and one destroyed after it is removed rather than left simulating with no pose target.
* No native changes; reuses the 0.4.0 prebuilt binaries and wasm.

## 0.4.0

* Requires the scene 0.1.1 physics contract.
* `RapierWorld.snapshot`/`restore`, full world serialization for rollback prediction and lag-compensation rewind, on native and web.
* `RapierWorld.setBodyPose`, immediate body teleport for rollback correction.
* Ships new native binaries and wasm (new `fsr_world_snapshot`/`fsr_world_restore`/`fsr_body_set_pose` exports).

## 0.3.0

* Requires flutter_scene 0.20.0.
* BREAKING: implements the `scene` package's `PhysicsSimulation` contract and no longer depends on Flutter, so the simulation runs headless. Drive it with the generic `PhysicsWorld(RapierWorld())`, `RigidBody`, and `Collider` from flutter_scene; the backend-specific `Rapier*` component classes are removed.
* No native changes; reuses the 0.1.0 prebuilt binaries and wasm.

## 0.2.2

* Requires flutter_scene 0.19.0.
* No native changes; this release reuses the 0.1.0 prebuilt binaries and wasm.

## 0.2.1

* Requires flutter_scene 0.18.0.
* No native changes; this release reuses the 0.1.0 prebuilt binaries and wasm.

## 0.2.0

* Requires flutter_scene 0.17.0.
* No native changes; this release reuses the 0.1.0 prebuilt binaries and wasm.

## 0.1.0

First public release. A Rapier 3D physics backend for flutter_scene,
implementing the abstract physics contract added in flutter_scene 0.16.0.

* Rigid bodies (`RapierRigidBody`): fixed, kinematic, and dynamic, with
  mass, damping, axis locks, velocities, impulses/forces, and runtime body
  type changes.
* Colliders (`RapierCollider`) for box, sphere, capsule, cylinder, convex
  hull, triangle mesh, height field, and compound shapes, with friction,
  restitution, collision groups, and sensor (trigger) support.
* Joints: fixed, spherical, revolute, prismatic, and a fully configurable
  6-DOF generic joint, with limits and motors.
* A kinematic character controller
  (`RapierKinematicCharacterController.move`) with move-and-slide, slope
  handling, autostep, snap-to-ground, and optional pushing of dynamic
  bodies.
* Scene queries: raycast, shape cast, and sphere/box overlap, plus a
  collision/trigger event stream.
* Fixed-timestep stepping with transform interpolation, driven
  automatically by the scene.
* Precompiled native libraries downloaded per release (no Rust toolchain
  needed) with a source-build fallback, and a WebAssembly backend for the
  web.
