/// Physics for flutter_scene, an optional pluggable-backend contract.
///
/// The generic scene-graph components ([PhysicsWorld], [RigidBody],
/// [Collider], the joints, [KinematicCharacterController]) plus the
/// re-exported `scene` contract they drive. Attach a backend, `PhysicsWorld(
/// RapierWorld())` from `package:flutter_scene_rapier`, or `BasicSimulation()`
/// for pure-Dart queries and triggers. Import this only when a build needs
/// physics; the core `package:flutter_scene/scene.dart` does not carry it.
///
/// For a backend feature beyond the shared contract, downcast
/// [PhysicsWorld.simulation] and drive it by [RigidBody.handle] /
/// [Collider.handles] / [Joint.handle]; the components are subclassable for
/// typed backend companions.
library;

export 'package:flutter_scene_3d/physics.dart';
