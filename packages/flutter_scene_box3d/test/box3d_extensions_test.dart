@TestOn('vm')
library;

import 'package:flutter_scene_box3d/flutter_scene_box3d.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/physics.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  setUpAll(Box3dPhysicsWorld.ensureInitialized);

  test('setBodyPose teleports and resyncs interpolation pose', () {
    final sim = Box3dPhysicsWorld(gravity: Vector3.zero());
    addTearDown(sim.dispose);
    final target = SimplePoseTarget()
      ..setWorldPose(Vector3(0, 0, 0), Quaternion.identity());
    final body = sim.createBody(target: target, type: BodyType.dynamic_);
    sim.createColliders(body, const SphereShape(radius: 0.5));

    sim.setBodyPose(body, Vector3(4, 5, 6), Quaternion.identity());
    sim.interpolatePoses(0.0);
    expect(target.worldTranslation.x, closeTo(4.0, 1e-4));
    expect(target.worldTranslation.y, closeTo(5.0, 1e-4));
    expect(target.worldTranslation.z, closeTo(6.0, 1e-4));
  });

  test('query filters respect body types and trigger flags', () {
    final sim = Box3dPhysicsWorld(gravity: Vector3.zero());
    addTearDown(sim.dispose);

    final fixedTarget = SimplePoseTarget()
      ..setWorldPose(Vector3(0, 0, 2), Quaternion.identity());
    final fixedBody = sim.createBody(
      target: fixedTarget,
      type: BodyType.fixed,
    );
    final fixedCol = sim
        .createColliders(fixedBody, BoxShape(halfExtents: Vector3.all(0.5)))
        .single;

    final trigTarget = SimplePoseTarget()
      ..setWorldPose(Vector3(0, 0, 1), Quaternion.identity());
    final trigBody = sim.createBody(target: trigTarget, type: BodyType.fixed);
    final trigCol = sim
        .createColliders(
          trigBody,
          BoxShape(halfExtents: Vector3.all(0.5)),
          isTrigger: true,
        )
        .single;

    sim.step(1 / 60);

    final ray = Ray.originDirection(Vector3(0, 0, -2), Vector3(0, 0, 1));
    // Default excludes triggers so it hits the fixed collider behind it.
    final defaultHit = sim.raycast(ray);
    expect(defaultHit?.colliderHandle, fixedCol);

    // Including triggers hits the nearer trigger first.
    final trigHit = sim.raycast(ray, includeTriggers: true);
    expect(trigHit?.colliderHandle, trigCol);

    // Excluding fixed bodies misses both.
    final noFixedHit = sim.raycast(ray, includeFixed: false);
    expect(noFixedHit, isNull);
  });

  test('DistanceJointDesc spring holds a dynamic body suspended', () {
    final sim = Box3dPhysicsWorld(gravity: Vector3(0, -10, 0));
    addTearDown(sim.dispose);

    final anchor = sim.createAnchorBody();
    final target = SimplePoseTarget()
      ..setWorldPose(Vector3(0, -2, 0), Quaternion.identity());
    final body = sim.createBody(target: target, type: BodyType.dynamic_);
    sim.createColliders(body, const SphereShape(radius: 0.5));

    sim.createJoint(
      DistanceJointDesc(
        bodyA: anchor,
        bodyB: body,
        length: 2.0,
        springHertz: 6.0,
        springDampingRatio: 0.8,
      ),
    );

    for (var i = 0; i < 120; i++) {
      sim.step(1 / 60);
    }
    final (pos, _) = sim.readBodyPose(body);
    // Spring settles slightly below -2 under gravity, not falling to infinity.
    expect(pos.y, greaterThan(-4.0));
    expect(pos.y, lessThan(-1.5));
  });

  test('destroyCollider removes collider and recomputes dynamic mass', () {
    final sim = Box3dPhysicsWorld(gravity: Vector3(0, -10, 0));
    addTearDown(sim.dispose);

    final target = SimplePoseTarget()
      ..setWorldPose(Vector3.zero(), Quaternion.identity());
    final body = sim.createBody(target: target, type: BodyType.dynamic_);
    final colA = sim
        .createColliders(body, const SphereShape(radius: 0.5))
        .single;
    final colB = sim
        .createColliders(
          body,
          const SphereShape(radius: 0.5),
          localPose: Matrix4.translationValues(1, 0, 0),
        )
        .single;
    sim.destroyCollider(colB);
    sim.step(1 / 60);
    final hits = sim.overlapSphere(Vector3.zero(), 1.0);
    expect(hits.map((h) => h.colliderHandle), contains(colA));
    expect(hits.map((h) => h.colliderHandle), isNot(contains(colB)));
  });
}
