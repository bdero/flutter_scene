//! Flutter Scene Rapier native shim.
//!
//! Owns the Rapier PhysicsPipeline state behind opaque pointers and
//! exposes a small C ABI for the Dart bindings. All operations on the
//! world go through this surface; the Dart side never sees Rapier's
//! Rust types directly.

use rapier3d::control::{
    CharacterAutostep, CharacterCollision, CharacterLength, KinematicCharacterController,
};
use rapier3d::parry;
use rapier3d::prelude::*;
use serde::{Deserialize, Serialize};
use std::os::raw::c_int;

mod snapshot_codec;

/// The persistent simulation state captured by [`fsr_world_snapshot`], by
/// reference so serialization does not clone. The stateless pipelines and the
/// transient per-step result buffers are excluded; they rebuild on the next
/// step.
#[derive(Serialize)]
struct WorldSnapshotRef<'a> {
    rigid_body_set: &'a RigidBodySet,
    collider_set: &'a ColliderSet,
    island_manager: &'a IslandManager,
    broad_phase: &'a BroadPhaseBvh,
    narrow_phase: &'a NarrowPhase,
    impulse_joints: &'a ImpulseJointSet,
    multibody_joints: &'a MultibodyJointSet,
    ccd_solver: &'a CCDSolver,
    integration_parameters: &'a IntegrationParameters,
    gravity: &'a Vector,
}

/// The owned counterpart of [`WorldSnapshotRef`], produced by
/// [`fsr_world_restore`] when deserializing.
#[derive(Deserialize)]
struct WorldSnapshotOwned {
    rigid_body_set: RigidBodySet,
    collider_set: ColliderSet,
    island_manager: IslandManager,
    broad_phase: BroadPhaseBvh,
    narrow_phase: NarrowPhase,
    impulse_joints: ImpulseJointSet,
    multibody_joints: MultibodyJointSet,
    ccd_solver: CCDSolver,
    integration_parameters: IntegrationParameters,
    gravity: Vector,
}

/// Owns the full set of Rapier pipeline state for one simulation.
/// Allocated by [`fsr_world_new`], freed by [`fsr_world_destroy`].
pub struct World {
    rigid_body_set: RigidBodySet,
    collider_set: ColliderSet,
    island_manager: IslandManager,
    broad_phase: BroadPhaseBvh,
    narrow_phase: NarrowPhase,
    impulse_joints: ImpulseJointSet,
    multibody_joints: MultibodyJointSet,
    ccd_solver: CCDSolver,
    physics_pipeline: PhysicsPipeline,
    integration_parameters: IntegrationParameters,
    gravity: Vector,
    /// Last query's hit list. Variable-length results are written here
    /// by the raycast / overlap / shape-cast entry points; the Dart
    /// side then reads them out via [`fsr_world_query_result_at`].
    query_hits: Vec<FsrHit>,
    /// Collects collision start/stop events during a step.
    collision_collector: CollisionCollector,
    /// The most recent step's collision events, moved out of the
    /// collector after [`fsr_world_step`] returns. Read by the Dart
    /// side via [`fsr_world_collision_event_at`].
    collision_events: Vec<FsrCollisionEvent>,
    /// Flat buffer of contact points for the most recent step's solid
    /// `started` events. Each event owns the slice
    /// `[contact_start, contact_start + contact_count)`; read by the Dart
    /// side via [`fsr_world_contact_point_at`].
    contact_points: Vec<FsrContactPoint>,
}

/// A collision start/stop event. Same layout as the Dart-side struct
/// in `lib/src/ffi/bindings.dart`.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct FsrCollisionEvent {
    pub collider_a: u64,
    pub collider_b: u64,
    /// 1 for a Started event, 0 for a Stopped event.
    pub started: u8,
    /// 1 when at least one collider in the pair is a sensor (trigger),
    /// 0 for a solid contact.
    pub sensor: u8,
    /// Index of this event's first contact point in the world's flat
    /// contact-point buffer, read via [`fsr_world_contact_point_at`].
    /// Only solid `started` events carry contacts; everything else has
    /// `contact_count == 0`.
    pub contact_start: u32,
    /// Number of contact points belonging to this event.
    pub contact_count: u32,
}

/// One contact-manifold point on a solid [`FsrCollisionEvent`]. Same
/// layout as the Dart-side struct in `lib/src/ffi/bindings.dart`.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct FsrContactPoint {
    /// World-space contact position (on collider A's surface).
    pub px: Real,
    pub py: Real,
    pub pz: Real,
    /// World-space contact normal, pointing from collider A into B.
    pub nx: Real,
    pub ny: Real,
    pub nz: Real,
    /// Normal impulse the solver applied at this contact this step.
    pub impulse: Real,
    /// Gap along the normal: positive when separated, negative when the
    /// shapes interpenetrate.
    pub separation: Real,
}

/// Thread-safe sink that Rapier writes collision events into during a
/// step. EventHandler requires Send + Sync, so the buffer lives behind
/// a Mutex even though the FFI only ever steps on one thread.
#[derive(Default)]
struct CollisionCollector {
    events: std::sync::Mutex<Vec<FsrCollisionEvent>>,
}

impl EventHandler for CollisionCollector {
    fn handle_collision_event(
        &self,
        _bodies: &RigidBodySet,
        _colliders: &ColliderSet,
        event: CollisionEvent,
        _contact_pair: Option<&ContactPair>,
    ) {
        let (a, b, flags, started) = match event {
            CollisionEvent::Started(a, b, f) => (a, b, f, 1u8),
            CollisionEvent::Stopped(a, b, f) => (a, b, f, 0u8),
        };
        let sensor = flags.contains(CollisionEventFlags::SENSOR) as u8;
        if let Ok(mut events) = self.events.lock() {
            // Contact points are resolved after the step, once the solver
            // has filled in impulses; leave the range empty here.
            events.push(FsrCollisionEvent {
                collider_a: collider_to_raw(a),
                collider_b: collider_to_raw(b),
                started,
                sensor,
                contact_start: 0,
                contact_count: 0,
            });
        }
    }

    fn handle_contact_force_event(
        &self,
        _dt: Real,
        _bodies: &RigidBodySet,
        _colliders: &ColliderSet,
        _contact_pair: &ContactPair,
        _total_force_magnitude: Real,
    ) {
    }
}

/// The corrected movement a kinematic character controller resolved for
/// one `fsr_character_move` call. Same layout as the Dart-side struct in
/// `lib/src/ffi/bindings.dart`.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct FsrCharacterMovement {
    /// World-space translation to apply to the character this move.
    pub tx: Real,
    pub ty: Real,
    pub tz: Real,
    /// 1 when the character is touching the ground after the move.
    pub grounded: u8,
    /// 1 when the character is sliding down a slope steeper than the
    /// configured slide angle.
    pub sliding: u8,
}

/// Per-axis configuration for a generic (6DOF) joint. Same layout as the
/// Dart-side struct in `lib/src/ffi/bindings.dart`.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct FsrJointAxis {
    /// 0 locked, 1 free, 2 limited.
    pub motion: u8,
    /// 1 when a motor is configured on this axis.
    pub has_motor: u8,
    /// 0 acceleration-based, 1 force-based.
    pub motor_model: u8,
    /// Limit band, used when `motion == 2`.
    pub lower: Real,
    pub upper: Real,
    /// Motor drive parameters, used when `has_motor != 0`.
    pub target_pos: Real,
    pub target_vel: Real,
    pub stiffness: Real,
    pub damping: Real,
    pub max_force: Real,
}

/// One hit returned by a scene query. Same layout as the Dart-side
/// struct in `lib/src/ffi/bindings.dart`.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct FsrHit {
    pub collider: u64,
    pub distance: Real,
    pub px: Real,
    pub py: Real,
    pub pz: Real,
    pub nx: Real,
    pub ny: Real,
    pub nz: Real,
}

/// Filter bits for scene queries. Matches the constants on the Dart
/// side.
const QUERY_INCLUDE_FIXED: u8 = 1;
const QUERY_INCLUDE_KINEMATIC: u8 = 2;
const QUERY_INCLUDE_DYNAMIC: u8 = 4;
const QUERY_INCLUDE_SENSORS: u8 = 8;

fn query_filter(flags: u8) -> QueryFilter<'static> {
    let mut qf = QueryFilterFlags::empty();
    if flags & QUERY_INCLUDE_FIXED == 0 {
        qf |= QueryFilterFlags::EXCLUDE_FIXED;
    }
    if flags & QUERY_INCLUDE_KINEMATIC == 0 {
        qf |= QueryFilterFlags::EXCLUDE_KINEMATIC;
    }
    if flags & QUERY_INCLUDE_DYNAMIC == 0 {
        qf |= QueryFilterFlags::EXCLUDE_DYNAMIC;
    }
    if flags & QUERY_INCLUDE_SENSORS == 0 {
        qf |= QueryFilterFlags::EXCLUDE_SENSORS;
    }
    let mut filter = QueryFilter::new();
    filter.flags = qf;
    filter
}

fn make_hit(handle: ColliderHandle, distance: Real, point: Vector, normal: Vector) -> FsrHit {
    FsrHit {
        collider: collider_to_raw(handle),
        distance,
        px: point.x,
        py: point.y,
        pz: point.z,
        nx: normal.x,
        ny: normal.y,
        nz: normal.z,
    }
}

impl Default for World {
    fn default() -> Self {
        Self {
            rigid_body_set: RigidBodySet::new(),
            collider_set: ColliderSet::new(),
            island_manager: IslandManager::new(),
            broad_phase: BroadPhaseBvh::default(),
            narrow_phase: NarrowPhase::new(),
            impulse_joints: ImpulseJointSet::new(),
            multibody_joints: MultibodyJointSet::new(),
            ccd_solver: CCDSolver::new(),
            physics_pipeline: PhysicsPipeline::new(),
            integration_parameters: IntegrationParameters::default(),
            gravity: Vector::new(0.0, -9.81, 0.0),
            query_hits: Vec::new(),
            collision_collector: CollisionCollector::default(),
            collision_events: Vec::new(),
            contact_points: Vec::new(),
        }
    }
}

/// Sentinel returned by the proof-of-life entry point. The Dart side
/// can call it to verify the dynamic library loaded.
#[no_mangle]
pub extern "C" fn fsr_proof_of_life() -> c_int {
    42
}

/// Casts a ray and returns the closest hit, if any. `solid` controls
/// whether the ray starting inside a shape registers a hit at the
/// origin.
///
/// # Safety
/// `world` must be live. `out` must point to a writable [`FsrHit`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_raycast(
    world: *mut World,
    ox: Real,
    oy: Real,
    oz: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    max_distance: Real,
    solid: u8,
    filter_flags: u8,
    out: *mut FsrHit,
) -> u8 {
    let w = &mut *world;
    let ray = parry::query::Ray::new(Vector::new(ox, oy, oz), Vector::new(dx, dy, dz).normalize());
    let qp = w.broad_phase.as_query_pipeline(
        w.narrow_phase.query_dispatcher(),
        &w.rigid_body_set,
        &w.collider_set,
        query_filter(filter_flags),
    );
    let Some((handle, hit)) = qp.cast_ray_and_get_normal(&ray, max_distance, solid != 0) else {
        return 0;
    };
    let point = ray.point_at(hit.time_of_impact);
    *out = make_hit(handle, hit.time_of_impact, point, hit.normal);
    1
}

/// Casts a ray and collects every hit along its path. Results are
/// stashed in the world's internal buffer and read out via
/// [`fsr_world_query_result_at`].
///
/// Returns the number of hits collected. The buffer is invalidated on
/// the next scene-query call.
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_raycast_all(
    world: *mut World,
    ox: Real,
    oy: Real,
    oz: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    max_distance: Real,
    solid: u8,
    filter_flags: u8,
) -> usize {
    let w = &mut *world;
    let ray = parry::query::Ray::new(Vector::new(ox, oy, oz), Vector::new(dx, dy, dz).normalize());
    w.query_hits.clear();
    let qp = w.broad_phase.as_query_pipeline(
        w.narrow_phase.query_dispatcher(),
        &w.rigid_body_set,
        &w.collider_set,
        query_filter(filter_flags),
    );
    for (handle, _, hit) in qp.intersect_ray(ray, max_distance, solid != 0) {
        let point = ray.point_at(hit.time_of_impact);
        w.query_hits
            .push(make_hit(handle, hit.time_of_impact, point, hit.normal));
    }
    w.query_hits.sort_by(|a, b| {
        a.distance
            .partial_cmp(&b.distance)
            .unwrap_or(core::cmp::Ordering::Equal)
    });
    w.query_hits.len()
}

/// Collects every collider intersecting a probe ball. Results land in
/// the same buffer as [`fsr_world_raycast_all`]. `distance` and the
/// hit normal are zero for overlap queries.
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_overlap_sphere(
    world: *mut World,
    cx: Real,
    cy: Real,
    cz: Real,
    radius: Real,
    filter_flags: u8,
) -> usize {
    let w = &mut *world;
    w.query_hits.clear();
    let pose = Pose::from_parts(Vector::new(cx, cy, cz), Rotation::IDENTITY);
    let shape = parry::shape::Ball::new(radius);
    let qp = w.broad_phase.as_query_pipeline(
        w.narrow_phase.query_dispatcher(),
        &w.rigid_body_set,
        &w.collider_set,
        query_filter(filter_flags),
    );
    for (handle, _) in qp.intersect_shape(pose, &shape) {
        w.query_hits
            .push(make_hit(handle, 0.0, Vector::ZERO, Vector::ZERO));
    }
    w.query_hits.len()
}

/// Collects every collider intersecting an oriented box. Same result
/// semantics as [`fsr_world_overlap_sphere`].
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_overlap_box(
    world: *mut World,
    cx: Real,
    cy: Real,
    cz: Real,
    hx: Real,
    hy: Real,
    hz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
    filter_flags: u8,
) -> usize {
    let w = &mut *world;
    w.query_hits.clear();
    let pose = Pose::from_parts(Vector::new(cx, cy, cz), Rotation::from_xyzw(qx, qy, qz, qw));
    let shape = parry::shape::Cuboid::new(Vector::new(hx, hy, hz));
    let qp = w.broad_phase.as_query_pipeline(
        w.narrow_phase.query_dispatcher(),
        &w.rigid_body_set,
        &w.collider_set,
        query_filter(filter_flags),
    );
    for (handle, _) in qp.intersect_shape(pose, &shape) {
        w.query_hits
            .push(make_hit(handle, 0.0, Vector::ZERO, Vector::ZERO));
    }
    w.query_hits.len()
}

/// Sweeps `shape` from `pose` along `dir` for at most `distance` and
/// writes the closest contact into `out`. Shared by every
/// `fsr_world_shape_cast_*` entry point.
///
/// # Safety
/// `world` must be live; `out` must point to a writable [`FsrHit`].
unsafe fn shape_cast_impl(
    world: *mut World,
    pose: Pose,
    dir: Vector,
    shape: &dyn parry::shape::Shape,
    distance: Real,
    filter_flags: u8,
    out: *mut FsrHit,
) -> u8 {
    let w = &mut *world;
    let options = parry::query::ShapeCastOptions {
        max_time_of_impact: distance,
        target_distance: 0.0,
        stop_at_penetration: true,
        compute_impact_geometry_on_penetration: true,
    };
    let qp = w.broad_phase.as_query_pipeline(
        w.narrow_phase.query_dispatcher(),
        &w.rigid_body_set,
        &w.collider_set,
        query_filter(filter_flags),
    );
    let Some((handle, hit)) = qp.cast_shape(&pose, dir, shape, options) else {
        return 0;
    };
    *out = make_hit(handle, hit.time_of_impact, hit.witness1, hit.normal1);
    1
}

/// Sweeps a sphere along a direction and returns the closest collider
/// it would contact.
///
/// # Safety
/// `world` must be live. `out` must point to a writable [`FsrHit`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_shape_cast_sphere(
    world: *mut World,
    ox: Real,
    oy: Real,
    oz: Real,
    radius: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    distance: Real,
    filter_flags: u8,
    out: *mut FsrHit,
) -> u8 {
    // A sphere is rotation-invariant, so the probe pose carries no
    // rotation.
    let pose = Pose::from_parts(Vector::new(ox, oy, oz), Rotation::IDENTITY);
    let shape = parry::shape::Ball::new(radius);
    shape_cast_impl(
        world,
        pose,
        Vector::new(dx, dy, dz),
        &shape,
        distance,
        filter_flags,
        out,
    )
}

/// Sweeps an oriented box along a direction. `(qx, qy, qz, qw)` is the
/// probe's world rotation.
///
/// # Safety
/// `world` must be live. `out` must point to a writable [`FsrHit`].
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_world_shape_cast_box(
    world: *mut World,
    ox: Real,
    oy: Real,
    oz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
    hx: Real,
    hy: Real,
    hz: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    distance: Real,
    filter_flags: u8,
    out: *mut FsrHit,
) -> u8 {
    let pose = Pose::from_parts(Vector::new(ox, oy, oz), Rotation::from_xyzw(qx, qy, qz, qw));
    let shape = parry::shape::Cuboid::new(Vector::new(hx, hy, hz));
    shape_cast_impl(
        world,
        pose,
        Vector::new(dx, dy, dz),
        &shape,
        distance,
        filter_flags,
        out,
    )
}

/// Sweeps an oriented Y-axis capsule along a direction.
///
/// # Safety
/// `world` must be live. `out` must point to a writable [`FsrHit`].
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_world_shape_cast_capsule(
    world: *mut World,
    ox: Real,
    oy: Real,
    oz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
    half_height: Real,
    radius: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    distance: Real,
    filter_flags: u8,
    out: *mut FsrHit,
) -> u8 {
    let pose = Pose::from_parts(Vector::new(ox, oy, oz), Rotation::from_xyzw(qx, qy, qz, qw));
    let shape = parry::shape::Capsule::new_y(half_height, radius);
    shape_cast_impl(
        world,
        pose,
        Vector::new(dx, dy, dz),
        &shape,
        distance,
        filter_flags,
        out,
    )
}

/// Sweeps an oriented Y-axis cylinder along a direction.
///
/// # Safety
/// `world` must be live. `out` must point to a writable [`FsrHit`].
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_world_shape_cast_cylinder(
    world: *mut World,
    ox: Real,
    oy: Real,
    oz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
    half_height: Real,
    radius: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    distance: Real,
    filter_flags: u8,
    out: *mut FsrHit,
) -> u8 {
    let pose = Pose::from_parts(Vector::new(ox, oy, oz), Rotation::from_xyzw(qx, qy, qz, qw));
    let shape = parry::shape::Cylinder::new(half_height, radius);
    shape_cast_impl(
        world,
        pose,
        Vector::new(dx, dy, dz),
        &shape,
        distance,
        filter_flags,
        out,
    )
}

/// Copies the i-th entry of the last multi-hit query into `out`.
/// Returns 0 if `index` is out of range.
///
/// # Safety
/// `world` must be live; `out` must point to a writable [`FsrHit`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_query_result_at(
    world: *const World,
    index: usize,
    out: *mut FsrHit,
) -> u8 {
    let w = &*world;
    let Some(hit) = w.query_hits.get(index) else {
        return 0;
    };
    *out = *hit;
    1
}

/// Body kinds matching the abstract `BodyType` on the Dart side.
const BODY_KIND_FIXED: u8 = 0;
const BODY_KIND_KINEMATIC: u8 = 1;
#[allow(dead_code)]
const BODY_KIND_DYNAMIC: u8 = 2;

fn index_to_raw(idx: rapier3d::data::arena::Index) -> u64 {
    let (i, g) = idx.into_raw_parts();
    ((g as u64) << 32) | (i as u64)
}

fn index_from_raw(raw: u64) -> rapier3d::data::arena::Index {
    let i = raw as u32;
    let g = (raw >> 32) as u32;
    rapier3d::data::arena::Index::from_raw_parts(i, g)
}

fn handle_to_raw(h: RigidBodyHandle) -> u64 {
    index_to_raw(h.0)
}

fn handle_from_raw(raw: u64) -> RigidBodyHandle {
    RigidBodyHandle(index_from_raw(raw))
}

fn collider_to_raw(h: ColliderHandle) -> u64 {
    index_to_raw(h.0)
}

fn collider_from_raw(raw: u64) -> ColliderHandle {
    ColliderHandle(index_from_raw(raw))
}

/// Allocates a fresh [`World`] and returns an owning pointer. Caller
/// must release the pointer with [`fsr_world_destroy`].
#[no_mangle]
pub extern "C" fn fsr_world_new() -> *mut World {
    Box::into_raw(Box::new(World::default()))
}

/// Frees a [`World`] previously returned by [`fsr_world_new`]. Null is
/// a no-op so callers can safely double-free a null handle.
///
/// # Safety
/// `world` must have come from [`fsr_world_new`] and must not be used
/// after this call.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_destroy(world: *mut World) {
    if world.is_null() {
        return;
    }
    drop(Box::from_raw(world));
}

/// Serializes the world's persistent simulation state into a freshly
/// allocated byte buffer, writing its length to `out_len` and returning the
/// pointer (null on failure). Release the buffer with
/// [`fsr_world_snapshot_free`]. The stateless pipelines and transient result
/// buffers are not captured; they rebuild on the next step. The bytes restore
/// only in the release of this library that wrote them.
///
/// # Safety
/// `world` must be live; `out_len` must be a valid pointer.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_snapshot(world: *mut World, out_len: *mut usize) -> *mut u8 {
    let w = &*world;
    let snapshot = WorldSnapshotRef {
        rigid_body_set: &w.rigid_body_set,
        collider_set: &w.collider_set,
        island_manager: &w.island_manager,
        broad_phase: &w.broad_phase,
        narrow_phase: &w.narrow_phase,
        impulse_joints: &w.impulse_joints,
        multibody_joints: &w.multibody_joints,
        ccd_solver: &w.ccd_solver,
        integration_parameters: &w.integration_parameters,
        gravity: &w.gravity,
    };
    match snapshot_codec::to_vec(&snapshot) {
        Ok(bytes) => {
            *out_len = bytes.len();
            let mut boxed = bytes.into_boxed_slice();
            let ptr = boxed.as_mut_ptr();
            std::mem::forget(boxed);
            ptr
        }
        Err(_) => {
            *out_len = 0;
            std::ptr::null_mut()
        }
    }
}

/// Frees a buffer returned by [`fsr_world_snapshot`]. Null is a no-op.
///
/// # Safety
/// `ptr`/`len` must come from one [`fsr_world_snapshot`] call and not be
/// reused after this call.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_snapshot_free(ptr: *mut u8, len: usize) {
    if ptr.is_null() {
        return;
    }
    drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)));
}

/// Restores the world's persistent state from a buffer produced by
/// [`fsr_world_snapshot`], returning 1 on success and 0 if the bytes could
/// not be deserialized. Body, collider, and joint handles from the snapshotted
/// world stay valid, so the Dart side keeps its handle mapping.
///
/// # Safety
/// `world` must be live; `ptr`/`len` must describe a readable buffer.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_restore(world: *mut World, ptr: *const u8, len: usize) -> c_int {
    if ptr.is_null() {
        return 0;
    }
    let bytes = std::slice::from_raw_parts(ptr, len);
    match snapshot_codec::from_slice::<WorldSnapshotOwned>(bytes) {
        Ok(s) => {
            let w = &mut *world;
            w.rigid_body_set = s.rigid_body_set;
            w.collider_set = s.collider_set;
            w.island_manager = s.island_manager;
            w.broad_phase = s.broad_phase;
            w.narrow_phase = s.narrow_phase;
            w.impulse_joints = s.impulse_joints;
            w.multibody_joints = s.multibody_joints;
            w.ccd_solver = s.ccd_solver;
            w.integration_parameters = s.integration_parameters;
            w.gravity = s.gravity;
            // Transient per-step results are meaningless after a restore.
            w.query_hits.clear();
            w.collision_events.clear();
            w.contact_points.clear();
            if let Ok(mut events) = w.collision_collector.events.lock() {
                events.clear();
            }
            1
        }
        Err(_) => 0,
    }
}

/// Overwrites the world's gravity vector (in world space, units per
/// second squared).
///
/// # Safety
/// `world` must be a live pointer returned by [`fsr_world_new`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_set_gravity(world: *mut World, x: Real, y: Real, z: Real) {
    let w = &mut *world;
    w.gravity = Vector::new(x, y, z);
}

/// Advances the simulation by exactly `dt` seconds. After the step,
/// resets every body's user-supplied force and torque so the abstract
/// API's "force applied for one step" semantics hold: callers re-apply
/// continuous forces each frame rather than seeing them accumulate
/// across steps.
///
/// # Safety
/// `world` must be a live pointer returned by [`fsr_world_new`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_step(world: *mut World, dt: Real) {
    let w = &mut *world;
    w.integration_parameters.dt = dt;
    let hooks: () = ();
    // Clear last step's collected events before this step's run.
    if let Ok(mut events) = w.collision_collector.events.lock() {
        events.clear();
    }
    w.physics_pipeline.step(
        w.gravity,
        &w.integration_parameters,
        &mut w.island_manager,
        &mut w.broad_phase,
        &mut w.narrow_phase,
        &mut w.rigid_body_set,
        &mut w.collider_set,
        &mut w.impulse_joints,
        &mut w.multibody_joints,
        &mut w.ccd_solver,
        &hooks,
        &w.collision_collector,
    );
    for (_handle, body) in w.rigid_body_set.iter_mut() {
        body.reset_forces(false);
        body.reset_torques(false);
    }
    // Move the step's events out of the collector so the Dart side can
    // read them without holding the lock. For each solid `started` event,
    // resolve its contact manifold now: the solver has run, so the per-
    // point impulses are populated. Trigger and `stopped` events carry no
    // contacts.
    w.collision_events.clear();
    w.contact_points.clear();
    if let Ok(mut collected) = w.collision_collector.events.lock() {
        for mut event in collected.drain(..) {
            if event.started == 1 && event.sensor == 0 {
                let ca = collider_from_raw(event.collider_a);
                let cb = collider_from_raw(event.collider_b);
                if let Some(pair) = w.narrow_phase.contact_pair(ca, cb) {
                    let start = w.contact_points.len() as u32;
                    // The manifold normal points from collider1 toward
                    // collider2; flip it when the pair's ordering is the
                    // reverse of this event's (A, B) so the reported normal
                    // always points from A into B.
                    let flip = pair.collider1 != ca;
                    if let Some(c1) = w.collider_set.get(pair.collider1) {
                        let pos1 = *c1.position();
                        for manifold in &pair.manifolds {
                            let mut normal = manifold.data.normal;
                            if flip {
                                normal = -normal;
                            }
                            // TODO(compound-subshape): subshape_pos1 places
                            // a compound child's contact correctly; plain
                            // colliders leave it None (identity).
                            let to_world =
                                pos1 * manifold.subshape_pos1.unwrap_or_else(Pose::identity);
                            for point in &manifold.points {
                                // local_p1 is a point in collider A's frame;
                                // rotate then translate it into world space.
                                let world =
                                    to_world.rotation * point.local_p1 + to_world.translation;
                                w.contact_points.push(FsrContactPoint {
                                    px: world.x,
                                    py: world.y,
                                    pz: world.z,
                                    nx: normal.x,
                                    ny: normal.y,
                                    nz: normal.z,
                                    impulse: point.data.impulse,
                                    separation: point.dist,
                                });
                            }
                        }
                    }
                    event.contact_start = start;
                    event.contact_count = w.contact_points.len() as u32 - start;
                }
            }
            w.collision_events.push(event);
        }
    }
}

/// Returns the number of collision events generated by the most recent
/// [`fsr_world_step`].
///
/// # Safety
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_world_collision_event_count(world: *const World) -> usize {
    (*world).collision_events.len()
}

/// Copies the i-th collision event from the most recent step into
/// `out`. Returns 0 if `index` is out of range.
///
/// # Safety
/// `world` must be live; `out` must point to a writable
/// [`FsrCollisionEvent`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_collision_event_at(
    world: *const World,
    index: usize,
    out: *mut FsrCollisionEvent,
) -> u8 {
    let w = &*world;
    let Some(event) = w.collision_events.get(index) else {
        return 0;
    };
    *out = *event;
    1
}

/// Copies the contact point at absolute `index` in the most recent
/// step's flat contact-point buffer into `out`. An event's contacts
/// occupy `[contact_start, contact_start + contact_count)`. Returns 0 if
/// `index` is out of range.
///
/// # Safety
/// `world` must be live; `out` must point to a writable
/// [`FsrContactPoint`].
#[no_mangle]
pub unsafe extern "C" fn fsr_world_contact_point_at(
    world: *const World,
    index: usize,
    out: *mut FsrContactPoint,
) -> u8 {
    let w = &*world;
    let Some(point) = w.contact_points.get(index) else {
        return 0;
    };
    *out = *point;
    1
}

/// Inserts a rigid body into the world and returns its packed handle.
/// `kind` is one of `BODY_KIND_*`. The starting pose is given as a
/// translation `(px, py, pz)` plus a unit quaternion `(qx, qy, qz, qw)`.
/// `additional_mass` adds to the body's mass beyond what its
/// colliders' densities contribute; pass `0.0` to leave the body's
/// mass entirely up to its colliders (the usual case once a collider
/// is attached).
///
/// # Safety
/// `world` must be a live pointer returned by [`fsr_world_new`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_create(
    world: *mut World,
    kind: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
    additional_mass: Real,
) -> u64 {
    let w = &mut *world;
    let translation = Vector::new(px, py, pz);
    let rotation = Rotation::from_xyzw(qx, qy, qz, qw);
    let pose = Pose::from_parts(translation, rotation);
    let mut builder = match kind {
        BODY_KIND_FIXED => RigidBodyBuilder::fixed(),
        // Position-based: the user moves the node each tick, the
        // backend pushes the new pose with set_next_kinematic_position
        // so Rapier derives a velocity that pushes dynamic bodies.
        BODY_KIND_KINEMATIC => RigidBodyBuilder::kinematic_position_based(),
        _ => RigidBodyBuilder::dynamic(),
    }
    .pose(pose);
    if additional_mass > 0.0 {
        builder = builder.additional_mass(additional_mass);
    }
    let handle = w.rigid_body_set.insert(builder);
    // The insertion path leaves effective_inv_mass at its default
    // (zero) until the first step touches the body. Recompute now so
    // an apply_impulse called before the first step actually changes
    // velocity. Same for any attached-collider mass recomputation that
    // would otherwise wait until step.
    if let Some(body) = w.rigid_body_set.get_mut(handle) {
        body.recompute_mass_properties_from_colliders(&w.collider_set);
    }
    handle_to_raw(handle)
}

/// Removes a body and any colliders attached to it from the world.
///
/// # Safety
/// `world` must be live and `raw` must be a handle previously returned
/// by [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_destroy(world: *mut World, raw: u64) {
    let w = &mut *world;
    w.rigid_body_set.remove(
        handle_from_raw(raw),
        &mut w.island_manager,
        &mut w.collider_set,
        &mut w.impulse_joints,
        &mut w.multibody_joints,
        true,
    );
}

/// Writes the body's current world-space translation into the 3-float
/// buffer at `out`. No-op when the handle is stale.
///
/// # Safety
/// `out` must point to at least three writable f32s. `world` must be
/// live.
#[no_mangle]
pub unsafe extern "C" fn fsr_body_translation(world: *const World, raw: u64, out: *mut Real) {
    let w = &*world;
    if let Some(body) = w.rigid_body_set.get(handle_from_raw(raw)) {
        let t = body.translation();
        *out.add(0) = t.x;
        *out.add(1) = t.y;
        *out.add(2) = t.z;
    }
}

/// Writes the body's current world-space rotation (unit quaternion,
/// `(x, y, z, w)` order) into the 4-float buffer at `out`.
///
/// # Safety
/// `out` must point to at least four writable f32s. `world` must be
/// live.
#[no_mangle]
pub unsafe extern "C" fn fsr_body_rotation(world: *const World, raw: u64, out: *mut Real) {
    let w = &*world;
    if let Some(body) = w.rigid_body_set.get(handle_from_raw(raw)) {
        let r = body.rotation();
        *out.add(0) = r.x;
        *out.add(1) = r.y;
        *out.add(2) = r.z;
        *out.add(3) = r.w;
    }
}

/// Attaches a sphere collider to an existing body and returns its
/// packed handle. The local pose is relative to the owning body.
///
/// # Safety
/// `world` must be live. `body_handle` must come from
/// [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_sphere(
    world: *mut World,
    body_handle: u64,
    radius: Real,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let translation = Vector::new(px, py, pz);
    let rotation = Rotation::from_xyzw(qx, qy, qz, qw);
    let pose = Pose::from_parts(translation, rotation);
    let builder = ColliderBuilder::ball(radius)
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Attaches a cuboid (axis-aligned box) collider to an existing body.
///
/// # Safety
/// `world` must be live. `body_handle` must come from
/// [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_box(
    world: *mut World,
    body_handle: u64,
    hx: Real,
    hy: Real,
    hz: Real,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
    let builder = ColliderBuilder::cuboid(hx, hy, hz)
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Attaches a Y-axis capsule collider (cylinder segment plus two
/// hemispheres) to an existing body. `half_height` is the half length
/// of the cylindrical section, excluding the caps.
///
/// # Safety
/// `world` must be live. `body_handle` must come from
/// [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_capsule(
    world: *mut World,
    body_handle: u64,
    half_height: Real,
    radius: Real,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
    let builder = ColliderBuilder::capsule_y(half_height, radius)
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Attaches a Y-axis cylinder collider to an existing body.
/// `half_height` is half the total cylinder height.
///
/// # Safety
/// `world` must be live. `body_handle` must come from
/// [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_cylinder(
    world: *mut World,
    body_handle: u64,
    half_height: Real,
    radius: Real,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
    let builder = ColliderBuilder::cylinder(half_height, radius)
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Adds a continuous world-space force to the body for the duration of
/// the current step. When `has_world_point != 0`, the force is applied
/// at `(px, py, pz)` (creates a torque about the center of mass);
/// otherwise it acts at the center of mass.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_apply_force(
    world: *mut World,
    raw: u64,
    fx: Real,
    fy: Real,
    fz: Real,
    has_world_point: u8,
    px: Real,
    py: Real,
    pz: Real,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        let force = Vector::new(fx, fy, fz);
        if has_world_point != 0 {
            body.add_force_at_point(force, Vector::new(px, py, pz), true);
        } else {
            body.add_force(force, true);
        }
    }
}

/// Applies an instantaneous impulse (change in momentum). Same shape
/// as [`fsr_body_apply_force`].
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_apply_impulse(
    world: *mut World,
    raw: u64,
    fx: Real,
    fy: Real,
    fz: Real,
    has_world_point: u8,
    px: Real,
    py: Real,
    pz: Real,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        let impulse = Vector::new(fx, fy, fz);
        if has_world_point != 0 {
            body.apply_impulse_at_point(impulse, Vector::new(px, py, pz), true);
        } else {
            body.apply_impulse(impulse, true);
        }
    }
}

/// Adds a torque around the body's center of mass for the duration of
/// the current step.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_apply_torque(
    world: *mut World,
    raw: u64,
    tx: Real,
    ty: Real,
    tz: Real,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.add_torque(Vector::new(tx, ty, tz), true);
    }
}

/// Applies an instantaneous angular impulse (change in angular
/// momentum) around the body's center of mass.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_apply_angular_impulse(
    world: *mut World,
    raw: u64,
    tx: Real,
    ty: Real,
    tz: Real,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.apply_torque_impulse(Vector::new(tx, ty, tz), true);
    }
}

/// Writes the body's current linear velocity into `out` (3 floats).
///
/// # Safety
/// `out` must point to at least three writable f32s; `world` must be
/// live.
#[no_mangle]
pub unsafe extern "C" fn fsr_body_linear_velocity(world: *const World, raw: u64, out: *mut Real) {
    let w = &*world;
    if let Some(body) = w.rigid_body_set.get(handle_from_raw(raw)) {
        let v = body.linvel();
        *out.add(0) = v.x;
        *out.add(1) = v.y;
        *out.add(2) = v.z;
    }
}

/// Sets the next-step pose for a kinematic body. Rapier integrates
/// the displacement from the body's current pose into a velocity so
/// the body pushes dynamic bodies it contacts.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_next_kinematic_pose(
    world: *mut World,
    raw: u64,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
        body.set_next_kinematic_position(pose);
    }
}

/// Teleports a body to a pose immediately, waking it. Unlike the kinematic
/// target above this does not integrate a velocity; it is meant for rollback
/// correction (restore a snapshot, then adopt the authoritative pose).
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_pose(
    world: *mut World,
    raw: u64,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
        body.set_position(pose, true);
    }
}

/// Changes a body's kind (fixed / kinematic / dynamic) at runtime. Used to
/// park a moving kinematic platform as fixed when it stops, so a kinematic
/// character standing on it is not stuck by the controller's
/// kinematic-platform friction (which cancels input on a stopped platform).
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_kind(world: *mut World, raw: u64, kind: u8) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        let body_type = match kind {
            BODY_KIND_FIXED => RigidBodyType::Fixed,
            BODY_KIND_KINEMATIC => RigidBodyType::KinematicPositionBased,
            _ => RigidBodyType::Dynamic,
        };
        body.set_body_type(body_type, true);
    }
}

/// Sets the body's linear velocity (world space). When `wake_up != 0`,
/// the body wakes from any sleep state.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_linear_velocity(
    world: *mut World,
    raw: u64,
    vx: Real,
    vy: Real,
    vz: Real,
    wake_up: u8,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.set_linvel(Vector::new(vx, vy, vz), wake_up != 0);
    }
}

/// Sets the body's angular velocity (world axes, radians/sec).
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_angular_velocity(
    world: *mut World,
    raw: u64,
    wx: Real,
    wy: Real,
    wz: Real,
    wake_up: u8,
) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.set_angvel(Vector::new(wx, wy, wz), wake_up != 0);
    }
}

/// Sets the body's per-step linear velocity damping factor.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_linear_damping(world: *mut World, raw: u64, damping: Real) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.set_linear_damping(damping);
    }
}

/// Sets the body's per-step angular velocity damping factor.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_angular_damping(world: *mut World, raw: u64, damping: Real) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.set_angular_damping(damping);
    }
}

/// Sets the body's additional mass (added to the mass derived from
/// the attached colliders). Triggers a mass-properties recompute so
/// subsequent impulses use the new effective mass.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_additional_mass(
    world: *mut World,
    raw: u64,
    additional_mass: Real,
) {
    let w = &mut *world;
    let bodies = &mut w.rigid_body_set;
    let colliders = &w.collider_set;
    if let Some(body) = bodies.get_mut(handle_from_raw(raw)) {
        body.set_additional_mass(additional_mass, true);
        body.recompute_mass_properties_from_colliders(colliders);
    }
}

/// Locks or unlocks the body's translation and rotation axes. `locks`
/// is a bitfield matching the constants on the Dart side:
///   bit 0 = X translation, bit 1 = Y, bit 2 = Z,
///   bit 3 = X rotation,    bit 4 = Y, bit 5 = Z.
/// A set bit means that degree of freedom is locked.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_locked_axes(world: *mut World, raw: u64, locks: u8) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        let mut la = LockedAxes::empty();
        if locks & 0b000_001 != 0 {
            la |= LockedAxes::TRANSLATION_LOCKED_X;
        }
        if locks & 0b000_010 != 0 {
            la |= LockedAxes::TRANSLATION_LOCKED_Y;
        }
        if locks & 0b000_100 != 0 {
            la |= LockedAxes::TRANSLATION_LOCKED_Z;
        }
        if locks & 0b001_000 != 0 {
            la |= LockedAxes::ROTATION_LOCKED_X;
        }
        if locks & 0b010_000 != 0 {
            la |= LockedAxes::ROTATION_LOCKED_Y;
        }
        if locks & 0b100_000 != 0 {
            la |= LockedAxes::ROTATION_LOCKED_Z;
        }
        body.set_locked_axes(la, true);
    }
}

/// Sets the body's per-step gravity scale (1.0 = full, 0.0 = no
/// gravity). Used to wire the abstract `useGravity` flag.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_gravity_scale(world: *mut World, raw: u64, scale: Real) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.set_gravity_scale(scale, true);
    }
}

/// Enables or disables continuous collision detection on the body.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_set_ccd_enabled(world: *mut World, raw: u64, enabled: u8) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.enable_ccd(enabled != 0);
    }
}

/// Wakes a sleeping body. No-op for non-dynamic bodies.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_wake_up(world: *mut World, raw: u64) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.wake_up(true);
    }
}

/// Puts a body to sleep immediately.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_sleep(world: *mut World, raw: u64) {
    let w = &mut *world;
    if let Some(body) = w.rigid_body_set.get_mut(handle_from_raw(raw)) {
        body.sleep();
    }
}

/// Returns 1 when the body is currently sleeping, 0 otherwise. Returns
/// 0 for stale handles.
///
/// # Safety
/// `world` must be live; `raw` must come from [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_body_is_sleeping(world: *const World, raw: u64) -> u8 {
    let w = &*world;
    if let Some(body) = w.rigid_body_set.get(handle_from_raw(raw)) {
        body.is_sleeping() as u8
    } else {
        0
    }
}

/// Writes the body's current angular velocity (radians/sec, world axes)
/// into `out` (3 floats).
///
/// # Safety
/// `out` must point to at least three writable f32s; `world` must be
/// live.
#[no_mangle]
pub unsafe extern "C" fn fsr_body_angular_velocity(world: *const World, raw: u64, out: *mut Real) {
    let w = &*world;
    if let Some(body) = w.rigid_body_set.get(handle_from_raw(raw)) {
        let v = body.angvel();
        *out.add(0) = v.x;
        *out.add(1) = v.y;
        *out.add(2) = v.z;
    }
}

/// Attaches a convex hull collider built from `point_count` points
/// (packed `xyz` floats). Returns `u64::MAX` when Rapier could not
/// compute a valid hull from the input.
///
/// # Safety
/// `points` must point to at least `point_count * 3` readable `Real`s;
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_convex_hull(
    world: *mut World,
    body_handle: u64,
    points: *const Real,
    point_count: usize,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let pts: Vec<Vector> = (0..point_count)
        .map(|i| {
            Vector::new(
                *points.add(i * 3),
                *points.add(i * 3 + 1),
                *points.add(i * 3 + 2),
            )
        })
        .collect();
    let Some(builder) = ColliderBuilder::convex_hull(&pts) else {
        return u64::MAX;
    };
    let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
    let builder = builder
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Attaches a triangle mesh collider. Vertices are packed `xyz`
/// floats; indices are packed `u32` triples per triangle. Returns
/// `u64::MAX` when Rapier rejects the mesh.
///
/// # Safety
/// `vertices` must point to at least `vertex_count * 3` readable
/// `Real`s. `indices` must point to at least `triangle_count * 3`
/// readable `u32`s. `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_trimesh(
    world: *mut World,
    body_handle: u64,
    vertices: *const Real,
    vertex_count: usize,
    indices: *const u32,
    triangle_count: usize,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let verts: Vec<Vector> = (0..vertex_count)
        .map(|i| {
            Vector::new(
                *vertices.add(i * 3),
                *vertices.add(i * 3 + 1),
                *vertices.add(i * 3 + 2),
            )
        })
        .collect();
    let tris: Vec<[u32; 3]> = (0..triangle_count)
        .map(|i| {
            [
                *indices.add(i * 3),
                *indices.add(i * 3 + 1),
                *indices.add(i * 3 + 2),
            ]
        })
        .collect();
    // MERGE_DUPLICATE_VERTICES drops the copies a vertex split at a UV or
    // normal seam left behind, which the collider does not need.
    // FIX_INTERNAL_EDGES stops a body crossing the mesh from catching on the
    // shared edge between adjacent triangles and picking up a contact normal
    // pointing the wrong way, which stops or launches a character that should
    // slide. Both change the cooked shape rather than the Dart-side data, so
    // they apply to every triangle mesh rather than hiding behind a knob.
    let Ok(builder) = ColliderBuilder::trimesh_with_flags(
        verts,
        tris,
        TriMeshFlags::MERGE_DUPLICATE_VERTICES | TriMeshFlags::FIX_INTERNAL_EDGES,
    ) else {
        return u64::MAX;
    };
    let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
    let builder = builder
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Attaches a heightfield collider. `nrows` is the number of samples
/// along Z, `ncols` is the number of samples along X. `heights` is
/// row-major: `heights[z * ncols + x]` is the Y value at column `x`
/// row `z`. The grid spans `scale_x` on X and `scale_z` on Z, centered on
/// the origin, and heights multiply by `scale_y`.
///
/// # Safety
/// `heights` must point to at least `nrows * ncols` readable `Real`s;
/// `world` must be live.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_heightfield(
    world: *mut World,
    body_handle: u64,
    nrows: u32,
    ncols: u32,
    heights: *const Real,
    scale_x: Real,
    scale_y: Real,
    scale_z: Real,
    friction: Real,
    restitution: Real,
    density: Real,
    is_sensor: u8,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) -> u64 {
    let w = &mut *world;
    let n_rows = nrows as usize;
    let n_cols = ncols as usize;
    // Parry's Array2 is column-major (data[row + col * nrows]) while
    // our input is row-major. Transpose into a fresh Vec.
    let mut data: Vec<Real> = vec![0.0; n_rows * n_cols];
    for z in 0..n_rows {
        for x in 0..n_cols {
            data[z + x * n_rows] = *heights.add(z * n_cols + x);
        }
    }
    let array = Array2::new(n_rows, n_cols, data);
    let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
    let builder = ColliderBuilder::heightfield(array, Vector::new(scale_x, scale_y, scale_z))
        .friction(friction)
        .restitution(restitution)
        .density(density)
        .sensor(is_sensor != 0)
        .active_events(ActiveEvents::COLLISION_EVENTS)
        .active_collision_types(ActiveCollisionTypes::all())
        .position(pose);
    let handle = w.collider_set.insert_with_parent(
        builder,
        handle_from_raw(body_handle),
        &mut w.rigid_body_set,
    );
    collider_to_raw(handle)
}

/// Updates a collider's friction, restitution, and density (mass
/// recomputed lazily).
///
/// # Safety
/// `world` must be live; `raw` must be a live collider handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_set_material(
    world: *mut World,
    raw: u64,
    friction: Real,
    restitution: Real,
    density: Real,
) {
    let w = &mut *world;
    if let Some(c) = w.collider_set.get_mut(collider_from_raw(raw)) {
        c.set_friction(friction);
        c.set_restitution(restitution);
        c.set_density(density);
    }
}

/// Sets the collider's collision membership and filter as `u32`
/// bitmasks. A pair interacts when each side's membership intersects
/// the other side's filter.
///
/// # Safety
/// `world` must be live; `raw` must be a live collider handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_set_collision_groups(
    world: *mut World,
    raw: u64,
    memberships: u32,
    filter: u32,
) {
    let w = &mut *world;
    if let Some(c) = w.collider_set.get_mut(collider_from_raw(raw)) {
        c.set_collision_groups(InteractionGroups::new(
            Group::from(memberships),
            Group::from(filter),
            InteractionTestMode::And,
        ));
    }
}

/// Flips the collider between solid (responds to contacts) and sensor
/// (overlaps without contact response, fires events instead).
///
/// # Safety
/// `world` must be live; `raw` must be a live collider handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_set_sensor(world: *mut World, raw: u64, is_sensor: u8) {
    let w = &mut *world;
    if let Some(c) = w.collider_set.get_mut(collider_from_raw(raw)) {
        c.set_sensor(is_sensor != 0);
    }
}

/// Updates the collider's pose relative to its parent body.
///
/// # Safety
/// `world` must be live; `raw` must be a live collider handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_set_local_pose(
    world: *mut World,
    raw: u64,
    px: Real,
    py: Real,
    pz: Real,
    qx: Real,
    qy: Real,
    qz: Real,
    qw: Real,
) {
    let w = &mut *world;
    if let Some(c) = w.collider_set.get_mut(collider_from_raw(raw)) {
        let pose = Pose::from_parts(Vector::new(px, py, pz), Rotation::from_xyzw(qx, qy, qz, qw));
        c.set_position_wrt_parent(pose);
    }
}

/// Removes a collider from the world.
///
/// # Safety
/// `world` must be live. `raw` must be a handle previously returned by
/// one of the `fsr_collider_*` constructors.
#[no_mangle]
pub unsafe extern "C" fn fsr_collider_destroy(world: *mut World, raw: u64) {
    let w = &mut *world;
    w.collider_set.remove(
        collider_from_raw(raw),
        &mut w.island_manager,
        &mut w.rigid_body_set,
        true,
    );
}

fn joint_handle_to_raw(h: ImpulseJointHandle) -> u64 {
    index_to_raw(h.0)
}

fn joint_handle_from_raw(raw: u64) -> ImpulseJointHandle {
    ImpulseJointHandle(index_from_raw(raw))
}

// Builds a fixed joint (welds two bodies at the given local anchors).
fn build_fixed_joint(
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    collisions_enabled: u8,
) -> GenericJoint {
    let mut joint: GenericJoint = FixedJointBuilder::new()
        .local_anchor1(Vector::new(ax, ay, az))
        .local_anchor2(Vector::new(bx, by, bz))
        .build()
        .into();
    joint.set_contacts_enabled(collisions_enabled != 0);
    joint
}

// Builds a spherical (ball-and-socket) joint.
fn build_spherical_joint(
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    collisions_enabled: u8,
) -> GenericJoint {
    let mut joint: GenericJoint = SphericalJointBuilder::new()
        .local_anchor1(Vector::new(ax, ay, az))
        .local_anchor2(Vector::new(bx, by, bz))
        .build()
        .into();
    joint.set_contacts_enabled(collisions_enabled != 0);
    joint
}

// Builds a revolute (hinge) joint about a shared axis, with optional
// angular limits and a velocity motor.
#[allow(clippy::too_many_arguments)]
fn build_revolute_joint(
    axis_x: Real,
    axis_y: Real,
    axis_z: Real,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    has_limits: u8,
    lower: Real,
    upper: Real,
    has_motor: u8,
    motor_target_velocity: Real,
    motor_max_force: Real,
    collisions_enabled: u8,
) -> GenericJoint {
    let mut builder = RevoluteJointBuilder::new(Vector::new(axis_x, axis_y, axis_z))
        .local_anchor1(Vector::new(ax, ay, az))
        .local_anchor2(Vector::new(bx, by, bz));
    if has_limits != 0 {
        builder = builder.limits([lower, upper]);
    }
    if has_motor != 0 {
        builder = builder
            .motor_velocity(motor_target_velocity, 1.0e4)
            .motor_max_force(motor_max_force);
    }
    let mut joint: GenericJoint = builder.build().into();
    joint.set_contacts_enabled(collisions_enabled != 0);
    joint
}

// Builds a prismatic (slider) joint along a shared axis, with optional
// linear limits and a velocity motor.
#[allow(clippy::too_many_arguments)]
fn build_prismatic_joint(
    axis_x: Real,
    axis_y: Real,
    axis_z: Real,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    has_limits: u8,
    lower: Real,
    upper: Real,
    has_motor: u8,
    motor_target_velocity: Real,
    motor_max_force: Real,
    collisions_enabled: u8,
) -> GenericJoint {
    let mut builder = PrismaticJointBuilder::new(Vector::new(axis_x, axis_y, axis_z))
        .local_anchor1(Vector::new(ax, ay, az))
        .local_anchor2(Vector::new(bx, by, bz));
    if has_limits != 0 {
        builder = builder.limits([lower, upper]);
    }
    if has_motor != 0 {
        builder = builder
            .motor_velocity(motor_target_velocity, 1.0e4)
            .motor_max_force(motor_max_force);
    }
    let mut joint: GenericJoint = builder.build().into();
    joint.set_contacts_enabled(collisions_enabled != 0);
    joint
}

// Replaces the configuration of an existing joint in place, waking both
// connected bodies. A missing handle is a silent no-op.
unsafe fn update_joint(world: *mut World, raw: u64, data: GenericJoint) {
    let w = &mut *world;
    if let Some(joint) = w.impulse_joints.get_mut(joint_handle_from_raw(raw), true) {
        joint.data = data;
    }
}

/// Inserts a fixed joint welding two bodies together at the given local
/// anchors. Returns the packed joint handle.
///
/// # Safety
/// `world` must be live; both body handles must come from
/// [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_fixed(
    world: *mut World,
    body_a: u64,
    body_b: u64,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    collisions_enabled: u8,
) -> u64 {
    let w = &mut *world;
    let joint = build_fixed_joint(ax, ay, az, bx, by, bz, collisions_enabled);
    let handle = w.impulse_joints.insert(
        handle_from_raw(body_a),
        handle_from_raw(body_b),
        joint,
        true,
    );
    joint_handle_to_raw(handle)
}

/// Reconfigures a fixed joint in place.
///
/// # Safety
/// `world` must be live; `joint` must be a live joint handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_update_fixed(
    world: *mut World,
    joint: u64,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    collisions_enabled: u8,
) {
    update_joint(
        world,
        joint,
        build_fixed_joint(ax, ay, az, bx, by, bz, collisions_enabled),
    );
}

/// Inserts a spherical (ball-and-socket) joint.
///
/// # Safety
/// `world` must be live; both body handles must come from
/// [`fsr_body_create`].
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_spherical(
    world: *mut World,
    body_a: u64,
    body_b: u64,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    collisions_enabled: u8,
) -> u64 {
    let w = &mut *world;
    let joint = build_spherical_joint(ax, ay, az, bx, by, bz, collisions_enabled);
    let handle = w.impulse_joints.insert(
        handle_from_raw(body_a),
        handle_from_raw(body_b),
        joint,
        true,
    );
    joint_handle_to_raw(handle)
}

/// Reconfigures a spherical joint in place.
///
/// # Safety
/// `world` must be live; `joint` must be a live joint handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_update_spherical(
    world: *mut World,
    joint: u64,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    collisions_enabled: u8,
) {
    update_joint(
        world,
        joint,
        build_spherical_joint(ax, ay, az, bx, by, bz, collisions_enabled),
    );
}

/// Inserts a revolute (hinge) joint about a shared axis, with optional
/// angular limits and a velocity motor.
///
/// # Safety
/// `world` must be live; both body handles must come from
/// [`fsr_body_create`].
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_joint_revolute(
    world: *mut World,
    body_a: u64,
    body_b: u64,
    axis_x: Real,
    axis_y: Real,
    axis_z: Real,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    has_limits: u8,
    lower: Real,
    upper: Real,
    has_motor: u8,
    motor_target_velocity: Real,
    motor_max_force: Real,
    collisions_enabled: u8,
) -> u64 {
    let w = &mut *world;
    let joint = build_revolute_joint(
        axis_x,
        axis_y,
        axis_z,
        ax,
        ay,
        az,
        bx,
        by,
        bz,
        has_limits,
        lower,
        upper,
        has_motor,
        motor_target_velocity,
        motor_max_force,
        collisions_enabled,
    );
    let handle = w.impulse_joints.insert(
        handle_from_raw(body_a),
        handle_from_raw(body_b),
        joint,
        true,
    );
    joint_handle_to_raw(handle)
}

/// Reconfigures a revolute joint in place.
///
/// # Safety
/// `world` must be live; `joint` must be a live joint handle.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_joint_update_revolute(
    world: *mut World,
    joint: u64,
    axis_x: Real,
    axis_y: Real,
    axis_z: Real,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    has_limits: u8,
    lower: Real,
    upper: Real,
    has_motor: u8,
    motor_target_velocity: Real,
    motor_max_force: Real,
    collisions_enabled: u8,
) {
    update_joint(
        world,
        joint,
        build_revolute_joint(
            axis_x,
            axis_y,
            axis_z,
            ax,
            ay,
            az,
            bx,
            by,
            bz,
            has_limits,
            lower,
            upper,
            has_motor,
            motor_target_velocity,
            motor_max_force,
            collisions_enabled,
        ),
    );
}

/// Inserts a prismatic (slider) joint along a shared axis, with optional
/// linear limits and a velocity motor.
///
/// # Safety
/// `world` must be live; both body handles must come from
/// [`fsr_body_create`].
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_joint_prismatic(
    world: *mut World,
    body_a: u64,
    body_b: u64,
    axis_x: Real,
    axis_y: Real,
    axis_z: Real,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    has_limits: u8,
    lower: Real,
    upper: Real,
    has_motor: u8,
    motor_target_velocity: Real,
    motor_max_force: Real,
    collisions_enabled: u8,
) -> u64 {
    let w = &mut *world;
    let joint = build_prismatic_joint(
        axis_x,
        axis_y,
        axis_z,
        ax,
        ay,
        az,
        bx,
        by,
        bz,
        has_limits,
        lower,
        upper,
        has_motor,
        motor_target_velocity,
        motor_max_force,
        collisions_enabled,
    );
    let handle = w.impulse_joints.insert(
        handle_from_raw(body_a),
        handle_from_raw(body_b),
        joint,
        true,
    );
    joint_handle_to_raw(handle)
}

/// Reconfigures a prismatic joint in place.
///
/// # Safety
/// `world` must be live; `joint` must be a live joint handle.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_joint_update_prismatic(
    world: *mut World,
    joint: u64,
    axis_x: Real,
    axis_y: Real,
    axis_z: Real,
    ax: Real,
    ay: Real,
    az: Real,
    bx: Real,
    by: Real,
    bz: Real,
    has_limits: u8,
    lower: Real,
    upper: Real,
    has_motor: u8,
    motor_target_velocity: Real,
    motor_max_force: Real,
    collisions_enabled: u8,
) {
    update_joint(
        world,
        joint,
        build_prismatic_joint(
            axis_x,
            axis_y,
            axis_z,
            ax,
            ay,
            az,
            bx,
            by,
            bz,
            has_limits,
            lower,
            upper,
            has_motor,
            motor_target_velocity,
            motor_max_force,
            collisions_enabled,
        ),
    );
}

// Builds a generic (6DOF) joint from two local frames and the per-axis
// configuration. `frames` holds 14 reals: anchor1 (3), basis1 quaternion
// xyzw (4), anchor2 (3), basis2 quaternion xyzw (4). `axes` points at six
// [`FsrJointAxis`] entries in LinX, LinY, LinZ, AngX, AngY, AngZ order.
//
// # Safety
// `frames` must point at 14 reals; `axes` at six `FsrJointAxis`.
unsafe fn build_generic_joint(
    frames: *const Real,
    collisions_enabled: u8,
    axes: *const FsrJointAxis,
) -> GenericJoint {
    let f = std::slice::from_raw_parts(frames, 14);
    let frame1 = Pose::from_parts(
        Vector::new(f[0], f[1], f[2]),
        Rotation::from_xyzw(f[3], f[4], f[5], f[6]),
    );
    let frame2 = Pose::from_parts(
        Vector::new(f[7], f[8], f[9]),
        Rotation::from_xyzw(f[10], f[11], f[12], f[13]),
    );
    let cfgs = std::slice::from_raw_parts(axes, 6);

    let mut joint = GenericJoint::new(JointAxesMask::empty());
    joint.set_local_frame1(frame1);
    joint.set_local_frame2(frame2);
    joint.set_contacts_enabled(collisions_enabled != 0);

    const ALL_AXES: [JointAxis; 6] = [
        JointAxis::LinX,
        JointAxis::LinY,
        JointAxis::LinZ,
        JointAxis::AngX,
        JointAxis::AngY,
        JointAxis::AngZ,
    ];
    let mut locked = JointAxesMask::empty();
    for (i, cfg) in cfgs.iter().enumerate() {
        let axis = ALL_AXES[i];
        match cfg.motion {
            // 0 locked, 1 free, 2 limited.
            0 => locked |= axis.into(),
            2 => {
                joint.set_limits(axis, [cfg.lower, cfg.upper]);
            }
            _ => {}
        }
        if cfg.has_motor != 0 {
            let model = if cfg.motor_model == 0 {
                MotorModel::AccelerationBased
            } else {
                MotorModel::ForceBased
            };
            joint.set_motor_model(axis, model);
            joint.set_motor(
                axis,
                cfg.target_pos,
                cfg.target_vel,
                cfg.stiffness,
                cfg.damping,
            );
            joint.set_motor_max_force(axis, cfg.max_force);
        }
    }
    joint.lock_axes(locked);
    joint
}

/// Inserts a fully configurable generic (6DOF) joint. See
/// [`build_generic_joint`] for the `frames` and `axes` layout.
///
/// # Safety
/// `world` must be live; both body handles must come from
/// [`fsr_body_create`]; `frames` and `axes` must be valid as documented
/// on [`build_generic_joint`].
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_generic(
    world: *mut World,
    body_a: u64,
    body_b: u64,
    frames: *const Real,
    collisions_enabled: u8,
    axes: *const FsrJointAxis,
) -> u64 {
    let joint = build_generic_joint(frames, collisions_enabled, axes);
    let w = &mut *world;
    let handle = w.impulse_joints.insert(
        handle_from_raw(body_a),
        handle_from_raw(body_b),
        joint,
        true,
    );
    joint_handle_to_raw(handle)
}

/// Reconfigures a generic joint in place.
///
/// # Safety
/// `world` must be live; `joint` must be a live joint handle; `frames`
/// and `axes` must be valid as documented on [`build_generic_joint`].
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_update_generic(
    world: *mut World,
    joint: u64,
    frames: *const Real,
    collisions_enabled: u8,
    axes: *const FsrJointAxis,
) {
    let data = build_generic_joint(frames, collisions_enabled, axes);
    update_joint(world, joint, data);
}

/// Removes a joint previously inserted by one of the `fsr_joint_*`
/// constructors.
///
/// # Safety
/// `world` must be live; `raw` must be a live joint handle.
#[no_mangle]
pub unsafe extern "C" fn fsr_joint_destroy(world: *mut World, raw: u64) {
    let w = &mut *world;
    w.impulse_joints.remove(joint_handle_from_raw(raw), true);
}

/// Resolves one kinematic-character move. Casts the character collider's
/// shape from its current pose along `(dx, dy, dz)` against the world
/// (excluding the character's own collider), applying move-and-slide,
/// slope handling, optional autostep, and optional snap-to-ground, and
/// writes the corrected movement into `out`. The caller applies the
/// returned translation to the character itself. `snap_to_ground < 0`
/// disables snapping; `autostep == 0` disables stepping.
///
/// # Safety
/// `world` must be live; `collider` must be a live collider handle; `out`
/// must point to a writable [`FsrCharacterMovement`].
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn fsr_character_move(
    world: *mut World,
    collider: u64,
    // The character's current world position. The cast starts here rather
    // than from the collider's pose in the simulation, which lags the
    // caller's authoritative transform by a step (and by a lot right after
    // a teleport) and would otherwise make the character sink or jitter.
    cx: Real,
    cy: Real,
    cz: Real,
    dx: Real,
    dy: Real,
    dz: Real,
    dt: Real,
    up_x: Real,
    up_y: Real,
    up_z: Real,
    offset: Real,
    slide: u8,
    max_slope_climb_angle: Real,
    min_slope_slide_angle: Real,
    snap_to_ground: Real,
    autostep: u8,
    autostep_max_height: Real,
    autostep_min_width: Real,
    autostep_include_dynamic: u8,
    // Effective mass of the character used when transferring momentum to
    // dynamic bodies it pushes into. Zero disables pushing.
    character_mass: Real,
    out: *mut FsrCharacterMovement,
) {
    let w = &mut *world;
    let handle = collider_from_raw(collider);
    let Some(c) = w.collider_set.get(handle) else {
        *out = FsrCharacterMovement {
            tx: 0.0,
            ty: 0.0,
            tz: 0.0,
            grounded: 0,
            sliding: 0,
        };
        return;
    };
    // Clone the shared shape (cheap Arc bump) and copy the pose so no
    // borrow of the collider set outlives the query-pipeline build.
    let shape = c.shared_shape().clone();
    // Authoritative position from the caller, keeping the collider's
    // current rotation (irrelevant for a symmetric capsule, correct for
    // anything else).
    let pose = Pose::from_parts(Vector::new(cx, cy, cz), c.position().rotation);

    let controller = KinematicCharacterController {
        up: Vector::new(up_x, up_y, up_z).normalize(),
        offset: CharacterLength::Absolute(offset),
        slide: slide != 0,
        autostep: if autostep != 0 {
            Some(CharacterAutostep {
                max_height: CharacterLength::Absolute(autostep_max_height),
                min_width: CharacterLength::Absolute(autostep_min_width),
                include_dynamic_bodies: autostep_include_dynamic != 0,
            })
        } else {
            None
        },
        max_slope_climb_angle,
        min_slope_slide_angle,
        snap_to_ground: if snap_to_ground >= 0.0 {
            Some(CharacterLength::Absolute(snap_to_ground))
        } else {
            None
        },
        normal_nudge_factor: 1.0e-4,
    };

    // Solid obstacles only: sensors (trigger volumes) are skipped so the
    // character passes through them while the simulation still reports the
    // overlap as a trigger event.
    let filter = QueryFilter::new()
        .exclude_sensors()
        .exclude_collider(handle);

    // Collect the per-hit collisions so dynamic bodies can be pushed after
    // the move is resolved.
    let mut collisions: Vec<CharacterCollision> = Vec::new();
    let movement = {
        let query_pipeline = w.broad_phase.as_query_pipeline(
            w.narrow_phase.query_dispatcher(),
            &w.rigid_body_set,
            &w.collider_set,
            filter,
        );
        controller.move_shape(
            dt,
            &query_pipeline,
            shape.as_ref(),
            &pose,
            Vector::new(dx, dy, dz),
            |collision| collisions.push(collision),
        )
    };

    // Transfer momentum into the dynamic bodies the character ran into, so
    // they topple and slide instead of acting as immovable walls.
    if character_mass > 0.0 && !collisions.is_empty() {
        let mut query_pipeline = w.broad_phase.as_query_pipeline_mut(
            w.narrow_phase.query_dispatcher(),
            &mut w.rigid_body_set,
            &mut w.collider_set,
            filter,
        );
        controller.solve_character_collision_impulses(
            dt,
            &mut query_pipeline,
            shape.as_ref(),
            character_mass,
            collisions.iter(),
        );
    }

    *out = FsrCharacterMovement {
        tx: movement.translation.x,
        ty: movement.translation.y,
        tz: movement.translation.z,
        grounded: movement.grounded as u8,
        sliding: movement.is_sliding_down_slope as u8,
    };
}

/// Allocates `size` bytes in this module's memory and returns a pointer
/// to them. Paired with [`fsr_free`]. A caller on the far side of the C
/// ABI uses this to obtain scratch buffers for passing structs in and
/// out, since it cannot allocate inside this module's memory on its own.
/// Returns null for a zero size or on allocation failure.
#[no_mangle]
pub extern "C" fn fsr_alloc(size: usize) -> *mut u8 {
    if size == 0 {
        return std::ptr::null_mut();
    }
    // 16 bytes covers the alignment of every f32/u32/u64 scratch field
    // marshalled across this boundary.
    match std::alloc::Layout::from_size_align(size, 16) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// Frees a buffer returned by [`fsr_alloc`]. `size` must match the value
/// passed to the allocation.
///
/// # Safety
///
/// `ptr` must have come from [`fsr_alloc`] with the same `size` and must
/// not have been freed already.
#[no_mangle]
pub unsafe extern "C" fn fsr_free(ptr: *mut u8, size: usize) {
    if ptr.is_null() || size == 0 {
        return;
    }
    if let Ok(layout) = std::alloc::Layout::from_size_align(size, 16) {
        std::alloc::dealloc(ptr, layout);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn alloc_returns_usable_memory_and_free_releases_it() {
        let size = 12; // three f32 scratch slots
        let ptr = fsr_alloc(size);
        assert!(!ptr.is_null());
        unsafe {
            let floats = ptr as *mut f32;
            *floats.add(0) = 1.5;
            *floats.add(1) = -2.0;
            *floats.add(2) = 3.25;
            assert_eq!(*floats.add(0), 1.5);
            assert_eq!(*floats.add(1), -2.0);
            assert_eq!(*floats.add(2), 3.25);
            fsr_free(ptr, size);
        }
        // A zero-size request yields null and freeing null is a no-op.
        assert!(fsr_alloc(0).is_null());
        unsafe { fsr_free(std::ptr::null_mut(), 0) };
    }

    #[test]
    fn world_steps_without_panicking() {
        unsafe {
            let world = fsr_world_new();
            fsr_world_set_gravity(world, 0.0, -9.81, 0.0);
            for _ in 0..16 {
                fsr_world_step(world, 1.0 / 60.0);
            }
            fsr_world_destroy(world);
        }
    }

    #[test]
    fn proof_of_life_returns_sentinel() {
        assert_eq!(fsr_proof_of_life(), 42);
    }

    #[test]
    fn dynamic_body_falls_under_gravity() {
        unsafe {
            let world = fsr_world_new();
            fsr_world_set_gravity(world, 0.0, -9.81, 0.0);
            let body = fsr_body_create(
                world,
                BODY_KIND_DYNAMIC,
                0.0,
                10.0,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
                1.0,
            );
            for _ in 0..60 {
                fsr_world_step(world, 1.0 / 60.0);
            }
            let mut t = [0.0f32; 3];
            fsr_body_translation(world, body, t.as_mut_ptr());
            assert!(t[1] < 9.0, "body should have fallen, y = {}", t[1]);
            fsr_body_destroy(world, body);
            fsr_world_destroy(world);
        }
    }

    #[test]
    fn sphere_on_box_floor_settles() {
        unsafe {
            let world = fsr_world_new();
            fsr_world_set_gravity(world, 0.0, -9.81, 0.0);

            // Static box floor: 50x0.5x50 centered just below the origin.
            let floor = fsr_body_create(
                world,
                BODY_KIND_FIXED,
                0.0,
                -0.5,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
                0.0,
            );
            fsr_collider_box(
                world, floor, 50.0, 0.5, 50.0, 0.5, 0.0, 1.0, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0,
            );

            let ball = fsr_body_create(
                world,
                BODY_KIND_DYNAMIC,
                0.0,
                5.0,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
                0.0,
            );
            fsr_collider_sphere(
                world, ball, 0.5, 0.5, 0.0, 1.0, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0,
            );

            for _ in 0..240 {
                fsr_world_step(world, 1.0 / 60.0);
            }

            let mut t = [0.0f32; 3];
            fsr_body_translation(world, ball, t.as_mut_ptr());
            // Floor top is at y=0; ball of radius 0.5 settles at y ≈ 0.5.
            assert!(
                t[1] > 0.4 && t[1] < 0.7,
                "ball should rest near y=0.5, got {}",
                t[1]
            );
            fsr_world_destroy(world);
        }
    }

    #[test]
    fn sphere_on_floor_settles() {
        unsafe {
            let world = fsr_world_new();
            fsr_world_set_gravity(world, 0.0, -9.81, 0.0);

            // Static floor (large box collider on a fixed body, but
            // since this commit only ships sphere cooking, use a very
            // wide sphere as a stand-in floor).
            let floor_body = fsr_body_create(
                world,
                BODY_KIND_FIXED,
                0.0,
                -100.0,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
                0.0,
            );
            fsr_collider_sphere(
                world, floor_body, 100.0, 0.5, 0.0, 1.0, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0,
            );

            // Dynamic sphere above the floor.
            let ball_body = fsr_body_create(
                world,
                BODY_KIND_DYNAMIC,
                0.0,
                5.0,
                0.0,
                0.0,
                0.0,
                0.0,
                1.0,
                0.0,
            );
            fsr_collider_sphere(
                world, ball_body, 0.5, 0.5, 0.0, 1.0, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0,
            );

            for _ in 0..240 {
                fsr_world_step(world, 1.0 / 60.0);
            }

            let mut t = [0.0f32; 3];
            fsr_body_translation(world, ball_body, t.as_mut_ptr());
            // Ball at radius 0.5 resting on a sphere of radius 100
            // centered at y=-100 sits at y ≈ 0.5.
            assert!(
                t[1] > 0.0 && t[1] < 1.0,
                "ball should rest near y=0.5, got {}",
                t[1]
            );
            fsr_world_destroy(world);
        }
    }

    #[test]
    fn fixed_body_does_not_move() {
        unsafe {
            let world = fsr_world_new();
            fsr_world_set_gravity(world, 0.0, -9.81, 0.0);
            let body = fsr_body_create(
                world,
                BODY_KIND_FIXED,
                1.0,
                2.0,
                3.0,
                0.0,
                0.0,
                0.0,
                1.0,
                0.0,
            );
            for _ in 0..60 {
                fsr_world_step(world, 1.0 / 60.0);
            }
            let mut t = [0.0f32; 3];
            fsr_body_translation(world, body, t.as_mut_ptr());
            assert!((t[1] - 2.0).abs() < 1e-5, "fixed body should not move");
            fsr_world_destroy(world);
        }
    }

    const IDENTITY_POSE: [Real; 7] = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0];

    unsafe fn body(world: *mut World, kind: u8, x: Real, y: Real, z: Real) -> u64 {
        fsr_body_create(world, kind, x, y, z, 0.0, 0.0, 0.0, 1.0, 0.0)
    }

    /// A stepped world holding every collider shape and three kinds of joint,
    /// with a height field and a triangle mesh large enough to outgrow any
    /// up-front reservation. Returns the world and its dynamic bodies.
    unsafe fn snapshot_test_world() -> (*mut World, Vec<u64>) {
        let [px, py, pz, qx, qy, qz, qw] = IDENTITY_POSE;
        let world = fsr_world_new();
        fsr_world_set_gravity(world, 0.0, -9.81, 0.0);

        let floor = body(world, BODY_KIND_FIXED, 0.0, -0.5, 0.0);
        fsr_collider_box(
            world, floor, 50.0, 0.5, 50.0, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );

        // 80 by 80 samples of gentle hills beside the floor.
        let side = 80u32;
        let heights: Vec<Real> = (0..side * side)
            .map(|i| ((i % side) as Real * 0.3).sin() * ((i / side) as Real * 0.2).cos() * 0.5)
            .collect();
        let hills = body(world, BODY_KIND_FIXED, 100.0, 0.0, 0.0);
        let hills_collider = fsr_collider_heightfield(
            world,
            hills,
            side,
            side,
            heights.as_ptr(),
            40.0,
            1.0,
            40.0,
            0.5,
            0.0,
            1.0,
            0,
            px,
            py,
            pz,
            qx,
            qy,
            qz,
            qw,
        );
        assert_ne!(hills_collider, u64::MAX);

        // A 70 by 70 vertex sheet, wound to face up.
        let grid = 70u32;
        let mut vertices: Vec<Real> = Vec::new();
        for z in 0..grid {
            for x in 0..grid {
                vertices.extend([
                    x as Real * 0.5,
                    ((x + z) % 3) as Real * 0.05,
                    z as Real * 0.5,
                ]);
            }
        }
        let mut indices: Vec<u32> = Vec::new();
        for z in 0..grid - 1 {
            for x in 0..grid - 1 {
                let i = z * grid + x;
                indices.extend([i, i + grid, i + 1, i + 1, i + grid, i + grid + 1]);
            }
        }
        let sheet = body(world, BODY_KIND_FIXED, -100.0, 0.0, 0.0);
        let sheet_collider = fsr_collider_trimesh(
            world,
            sheet,
            vertices.as_ptr(),
            vertices.len() / 3,
            indices.as_ptr(),
            indices.len() / 3,
            0.5,
            0.0,
            1.0,
            0,
            px,
            py,
            pz,
            qx,
            qy,
            qz,
            qw,
        );
        assert_ne!(sheet_collider, u64::MAX);

        let mut dynamic = Vec::new();

        let ball = body(world, BODY_KIND_DYNAMIC, 0.0, 3.0, 0.0);
        fsr_collider_sphere(
            world, ball, 0.5, 0.5, 0.2, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );
        dynamic.push(ball);

        let crate_body = body(world, BODY_KIND_DYNAMIC, 0.2, 5.0, 0.1);
        fsr_collider_box(
            world, crate_body, 0.4, 0.4, 0.4, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );
        dynamic.push(crate_body);

        let capsule = body(world, BODY_KIND_DYNAMIC, 3.0, 2.0, 0.0);
        fsr_collider_capsule(
            world, capsule, 0.5, 0.25, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );
        dynamic.push(capsule);

        let cylinder = body(world, BODY_KIND_DYNAMIC, -3.0, 2.0, 0.0);
        fsr_collider_cylinder(
            world, cylinder, 0.5, 0.25, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );
        dynamic.push(cylinder);

        let hull_points: [Real; 15] = [
            -0.5, 0.0, -0.5, 0.5, 0.0, -0.5, 0.5, 0.0, 0.5, -0.5, 0.0, 0.5, 0.0, 0.8, 0.0,
        ];
        let hull = body(world, BODY_KIND_DYNAMIC, 0.0, 2.0, 4.0);
        let hull_collider = fsr_collider_convex_hull(
            world,
            hull,
            hull_points.as_ptr(),
            hull_points.len() / 3,
            0.5,
            0.0,
            1.0,
            0,
            px,
            py,
            pz,
            qx,
            qy,
            qz,
            qw,
        );
        assert_ne!(hull_collider, u64::MAX);
        dynamic.push(hull);

        // Bodies resting on the hills and the sheet.
        let on_hills = body(world, BODY_KIND_DYNAMIC, 100.0, 2.0, 0.0);
        fsr_collider_sphere(
            world, on_hills, 0.5, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );
        dynamic.push(on_hills);
        let on_sheet = body(world, BODY_KIND_DYNAMIC, -90.0, 2.0, 10.0);
        fsr_collider_box(
            world, on_sheet, 0.5, 0.5, 0.5, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
        );
        dynamic.push(on_sheet);

        // A sensor volume over the floor.
        let trigger = body(world, BODY_KIND_FIXED, 0.0, 1.0, 0.0);
        fsr_collider_box(
            world, trigger, 2.0, 1.0, 2.0, 0.5, 0.0, 1.0, 1, px, py, pz, qx, qy, qz, qw,
        );

        // A pendulum chain off a fixed anchor, one joint of each simple kind.
        let anchor = body(world, BODY_KIND_FIXED, 10.0, 6.0, 0.0);
        let mut previous = anchor;
        for link in 0..3u8 {
            let next = body(world, BODY_KIND_DYNAMIC, 11.0 + link as Real, 6.0, 0.0);
            fsr_collider_sphere(
                world, next, 0.2, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
            );
            let joint = match link {
                0 => fsr_joint_spherical(world, previous, next, 0.5, 0.0, 0.0, -0.5, 0.0, 0.0, 0),
                1 => fsr_joint_revolute(
                    world, previous, next, 0.0, 0.0, 1.0, 0.5, 0.0, 0.0, -0.5, 0.0, 0.0, 1, -1.0,
                    1.0, 1, 0.5, 10.0, 0,
                ),
                _ => fsr_joint_fixed(world, previous, next, 0.5, 0.0, 0.0, -0.5, 0.0, 0.0, 0),
            };
            assert_ne!(joint, u64::MAX);
            dynamic.push(next);
            previous = next;
        }

        for _ in 0..45 {
            fsr_world_step(world, 1.0 / 60.0);
        }
        (world, dynamic)
    }

    unsafe fn snapshot_bytes(world: *mut World) -> Vec<u8> {
        let mut len = 0usize;
        let ptr = fsr_world_snapshot(world, &mut len);
        assert!(!ptr.is_null(), "the world failed to encode");
        let bytes = std::slice::from_raw_parts(ptr, len).to_vec();
        fsr_world_snapshot_free(ptr, len);
        bytes
    }

    unsafe fn poses(world: *mut World, bodies: &[u64]) -> Vec<[Real; 7]> {
        bodies
            .iter()
            .map(|&handle| {
                let mut pose = [0.0; 7];
                fsr_body_translation(world, handle, pose.as_mut_ptr());
                fsr_body_rotation(world, handle, pose.as_mut_ptr().add(3));
                pose
            })
            .collect()
    }

    #[test]
    fn snapshot_round_trips_a_populated_world() {
        unsafe {
            let (world, bodies) = snapshot_test_world();
            let snapshot = snapshot_bytes(world);
            let at_snapshot = poses(world, &bodies);

            for _ in 0..30 {
                fsr_world_step(world, 1.0 / 60.0);
            }
            let stepped = poses(world, &bodies);
            assert_ne!(stepped, at_snapshot);

            // A fresh world takes on the snapshot, handles included, and
            // steps to the same poses.
            let copy = fsr_world_new();
            assert_eq!(
                fsr_world_restore(copy, snapshot.as_ptr(), snapshot.len()),
                1
            );
            assert_eq!(poses(copy, &bodies), at_snapshot);
            for _ in 0..30 {
                fsr_world_step(copy, 1.0 / 60.0);
            }
            assert_eq!(poses(copy, &bodies), stepped);
            fsr_world_destroy(copy);

            // Restoring rewinds every body, and the same steps replay to the
            // same poses.
            assert_eq!(
                fsr_world_restore(world, snapshot.as_ptr(), snapshot.len()),
                1
            );
            assert_eq!(poses(world, &bodies), at_snapshot);
            for _ in 0..30 {
                fsr_world_step(world, 1.0 / 60.0);
            }
            assert_eq!(poses(world, &bodies), stepped);
            fsr_world_destroy(world);
        }
    }

    #[test]
    fn snapshot_layout_matches_the_format_version() {
        unsafe {
            let [px, py, pz, qx, qy, qz, qw] = IDENTITY_POSE;
            let world = fsr_world_new();
            let floor = body(world, BODY_KIND_FIXED, 0.0, 0.0, 0.0);
            fsr_collider_box(
                world, floor, 5.0, 0.5, 5.0, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
            );
            let ball = body(world, BODY_KIND_DYNAMIC, 0.0, 2.0, 0.0);
            fsr_collider_sphere(
                world, ball, 0.5, 0.5, 0.0, 1.0, 0, px, py, pz, qx, qy, qz, qw,
            );
            fsr_joint_spherical(world, floor, ball, 0.0, 2.0, 0.0, 0.0, 0.0, 0.0, 0);

            let snapshot = snapshot_bytes(world);
            assert_eq!(&snapshot[..4], b"FSRW");
            assert_eq!(snapshot[4..8], snapshot_codec::VERSION.to_le_bytes());
            assert_eq!(
                snapshot.len(),
                2194,
                "the snapshot layout changed, so bump snapshot_codec::VERSION and \
                 update this length"
            );
            fsr_world_destroy(world);
        }
    }

    #[test]
    fn restore_rejects_damaged_snapshots_and_keeps_the_world() {
        unsafe {
            let (world, bodies) = snapshot_test_world();
            let snapshot = snapshot_bytes(world);
            let before = poses(world, &bodies);

            assert_eq!(fsr_world_restore(world, std::ptr::null(), 0), 0);
            assert_eq!(fsr_world_restore(world, snapshot.as_ptr(), 0), 0);

            // Every short prefix, then prefixes spread over the rest.
            let spread = (64..snapshot.len()).step_by(snapshot.len() / 257 + 1);
            for len in (0..64).chain(spread) {
                assert_eq!(
                    fsr_world_restore(world, snapshot.as_ptr(), len),
                    0,
                    "a {len} byte prefix restored"
                );
            }

            let mut longer = snapshot.clone();
            longer.push(0);
            assert_eq!(fsr_world_restore(world, longer.as_ptr(), longer.len()), 0);

            let mut foreign = snapshot.clone();
            foreign[0] = b'X';
            assert_eq!(fsr_world_restore(world, foreign.as_ptr(), foreign.len()), 0);

            let mut newer = snapshot.clone();
            newer[4] += 1;
            assert_eq!(fsr_world_restore(world, newer.as_ptr(), newer.len()), 0);

            // The headerless payload, as an earlier layout would arrive.
            assert_eq!(
                fsr_world_restore(world, snapshot[8..].as_ptr(), snapshot.len() - 8),
                0
            );

            assert_eq!(poses(world, &bodies), before);
            assert!(
                snapshot_bytes(world) == snapshot,
                "a failed restore changed the world"
            );
            fsr_world_destroy(world);
        }
    }
}
