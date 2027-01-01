---
name: flutter_scene-kit
version: 12
description: Build interactive 3D gameplay, character controllers, camera rigs, dynamic day/night cycles, water surfaces, audio, pooling, motion (easing, springs, timelines), and debug overlays in flutter_scene. Use when creating game mechanics, animating titles, scores or hits, camera controls, NPC behaviors, atmospheric environments, or diagnostic HUDs.
---

# Gameplay, camera, and atmosphere kit in flutter_scene

Flutter Scene provides high-level gameplay components and ergonomic building blocks in `package:flutter_scene/kit.dart` so games and interactive experiences do not need to re-implement standard mechanics from scratch.

When choosing components, consider existing engine alternatives:
- For physics-driven character navigation with collider capsules, wall sliding, and autostep, use `KinematicCharacterController` from `package:flutter_scene/physics.dart`.
- For interactive mouse/touch orbit cameras with inertia, use `OrbitCameraController` or `FollowCameraController`.
- For framing a standalone `PerspectiveCamera`, use `PerspectiveCamera.framing`. Use `BoundsFraming` when computing a transform for a `NodeCamera` mounted in the scene graph.
- When driving custom camera-relative movement or ground panning (WASD strafing, RTS/strategy camera drag), read `camera.horizontalRight` and `camera.horizontalForward` (or `camera.right` and `node.right`), which use `forward.cross(up)` in `flutter_scene`'s right-handed (`-Z` forward, `+X` right, `+Y` up) world space.

## Imports

```dart
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene/kit.dart';
import 'package:vector_math/vector_math.dart' as vm;
```

## Camera rigs and smoothing

### SpringArmComponent

`SpringArmComponent` attaches to a target character node and mounts a camera node at the arm's socket. It casts rays against the scene hierarchy to prevent geometry clipping, smoothly pulling the camera inward when colliding with walls.

Note on offsets: `targetOffset` is applied in world space from the character node's origin, and `socketOffset` acts in the camera socket's local plane along X (right) and Y (up).

Leave the mounted camera's near plane at its default. Every pass rasterizes with a near plane fitted to visible content each frame, so a chase or follow camera gets the depth precision of a much larger near without clipping the character when the arm pulls in. Raising `near` by hand clips the character at close range and gains nothing; the fit falls back to the authored value only when the camera sits inside an item's bounds (a sky sphere), so draw skies with `scene.skybox`.

```dart
final characterNode = Node();
final cameraNode = Node();
final cameraArm = SpringArmComponent(
  targetLength: 5.0,
  targetOffset: vm.Vector3(0, 1.6, 0), // Eye height
  socketOffset: vm.Vector3(0.5, 0, 0), // Over-the-shoulder
  enablePositionLag: true,
  positionLagSpeed: 8.0,
  cameraNode: cameraNode,
);

characterNode.addComponent(cameraArm);
scene.root.add(characterNode);
scene.root.add(cameraNode);
```

### CameraShake

`CameraShake` implements a trauma-decay model driven by deterministic simplex noise for organic multi-axis camera shake (explosions, footsteps, hits).

```dart
final shake = CameraShake(decayRate: 1.2, frequency: 25.0);

// Add trauma on hit
shake.addTrauma(0.6);

// Inside game loop
final offset = shake.update(deltaSeconds);
cameraNode.localTransform = baseTransform * offset.toMatrix4();
```

## Motion

Easing, springs and choreography that advance from the delta you pass them, so they follow scene time, slow motion and the debug clock. Do not write an ease function, a decay timer or a list of timestamps by hand. Pick by what drives the motion:

- A reaction to something that can change at any time (squash, camera follow, a score pop) is a `Spring`.
- A move with a known length is an `Ease` curve over its progress.
- Several moves in order (title reveals, combos, level intros) are a `Timeline`.
- Idle imperfection (sway, flicker, breathing) is a `Wiggle`.

### Springs

Move `target` whenever you like and the value follows without losing its velocity. `response` is roughly the seconds it takes to arrive. A `dampingRatio` of 1 never overshoots, and 0.3 to 0.6 is lively. `Spring2`, `Spring3` and `SpringRotation` work the same way and reuse their own vectors, so copy `value` to keep it.

```dart
final squash = Spring.withResponse(response: 0.3, dampingRatio: 0.4, value: 1);
final follow = Spring3.withResponse(response: 0.6);

// On landing, a kick the spring absorbs.
squash.impulse(-6);

// Per frame.
final y = squash.update(deltaSeconds);
hero.scale = vm.Vector3(2 - y, y, 2 - y);
follow.target.setFrom(hero.position);
cameraRig.position = follow.update(deltaSeconds);
```

### Timelines

Build with a cascade. A `start` counts from the beginning of the timeline, and a piece with no `start` is appended after everything so far. Everything is posed at its start on the first update, so staggered letters stay hidden until their turn.

```dart
final intro = Timeline()
  ..stagger(
    letters.length,
    0.05,
    (i, t) => letters[i].scale = vm.Vector3.all(t),
    duration: 0.5,
    ease: Ease.outBack,
  )
  ..tweenVector3(
    start: 0.2,
    duration: 1.2,
    from: vm.Vector3(0, 6, 12),
    to: vm.Vector3(0, 2, 6),
    ease: Ease.inOutCubic,
    onUpdate: (position) => cameraRig.position = position,
  )
  ..wait(0.3)
  ..then(startGame);

final motion = TimelineComponent([intro]);
scene.root.addComponent(motion);
intro.play();

// One-shots are dropped once they complete.
motion.play(
  Timeline()..tweenDouble(
    duration: 0.4,
    from: 3,
    to: 1,
    ease: Ease.outExpo,
    onUpdate: (glow) => bloomBoost = glow,
  ),
);
```

`at(time, callback)` fires a sound or effect on a beat, `label` and `timeOf` name one, and `add` nests a whole timeline. `replay()` retriggers, `seek(time)` jumps either way without firing callbacks, and pausing inside a callback holds there until `play()`.

A mounted `TimelineComponent` ticks with the scene, which is while the view paints, so a callback there must not call `setState`. Move scene nodes freely, and reach a widget through a post-frame callback, or advance the component yourself from the widget's own update (`motion.update(dt)`) and leave it unmounted.

### Curves and helpers

`Ease` has `in`, `out` and `inOut` forms of `Quad`, `Cubic`, `Quart`, `Quint`, `Expo`, `Sine`, `Circ` and `Back`, plus `linear`, `smooth`, `outElastic` and `outBounce`. `Ease.outBackBy`, `Ease.cubicBezier`, `Ease.steps`, `Ease.reversed`, `Ease.mirrored` and `Ease.chain` build new ones, so keep the result in a field rather than building it each frame.

```dart
final sway = Wiggle(seed: 3, frequency: 0.6, amplitude: 0.05);
final roll = sway.update(deltaSeconds);

// Halves the distance every 0.2 seconds at any frame rate.
zoom = damp(zoom, targetZoom, 0.2, deltaSeconds);
heading = dampAngle(heading, targetHeading, 0.1, deltaSeconds);

final heat = remap(speed, 8, 20, 0, 1, clamp: true);
final fog = smoothstep(10, 40, distance);
```

## Character movement and steering

### ThirdPersonControllerComponent

`ThirdPersonControllerComponent` handles kinematic movement, sprint multipliers, turn smoothing, ground snapping with raycasts, slope sliding, coyote time, and buffered jumps. Input expects `+Y` as forward in 3D.

```dart
final playerNode = Node();
final controller = ThirdPersonControllerComponent(
  walkSpeed: 4.5,
  runMultiplier: 1.8,
  jumpVelocity: 7.0,
  groundPlaneHeight: 0.0, // Optional fallback floor
);
playerNode.addComponent(controller);

// Pass rotatesToMovement: false to move the node without turning it; read
// controller.yaw to drive a child mesh or animation from the heading instead.
// When using VirtualJoystick (where up is -Y in screen space), invert Y:
// controller.setMoveInput(vm.Vector2(joystickDir.x, -joystickDir.y), isRunning: isSprinting);
if (jumpPressed) controller.jump();
```

### Autonomous Steering Behaviors

`Steering` provides math helpers for NPC navigation, flocking, and crowd dynamics.

```dart
// Seek target
final seekForce = Steering.seek(npcPos, npcVel, targetPos, maxSpeed: 4.0);

// Arrive smoothly
final arriveForce = Steering.arrive(npcPos, npcVel, targetPos, slowingRadius: 3.0);

// Flocking separation
final sepForce = Steering.separation(npcPos, npcVel, neighborPositions, desiredDistance: 1.5);
```

## Dynamic environments and atmosphere

### DayNightCycleComponent

`DayNightCycleComponent` moves the sun along a realistic solar arc given latitude and time of day, evaluating sun colors, intensities, and ambient lighting transitions.

```dart
final sunLight = DirectionalLight();
final sunNode = Node()..addComponent(DirectionalLightComponent(sunLight));
scene.root.add(sunNode);

final skyCycle = DayNightCycleComponent(
  timeOfDay: 14.5, // 2:30 PM
  timeSpeed: 0.1,  // Progress 0.1 hours per second
  latitude: 34.0,
  sunLightNode: sunNode,
);
scene.root.addComponent(skyCycle);
```

### WaterSurfaceComponent

`WaterSurfaceComponent` evaluates multi-harmonic Gerstner trochoidal waves for water surfaces and floating buoyancy queries.

```dart
final water = WaterSurfaceComponent();
final surface = water.evaluateAt(vm.Vector2(playerPos.x, playerPos.z));
final waterHeight = surface.displacement.y;
final waterNormal = surface.normal;
```

## Repeated sounds

`AudioTakes` holds several recordings of one sound (footsteps, impacts) and hands them out shuffled, every one before any comes back and never the same one twice running. `SoundManager.playOneShot` adds a small random change of pitch. Loading, buses and effects are in the flutter_scene-audio skill.

```dart
final steps = AudioTakes([
  for (var i = 1; i <= 6; i++) await engine.loadClip('assets/step_$i.ogg'),
]);

// At each step.
SoundManager.playOneShot(engine, steps.next(), volume: 0.3);
```

## Immediate-mode debug visualization

`DebugDraw` provides static immediate-mode line, ray, box, sphere, axis, and physics collider drawing utilities for physics debugging and AI visualizers.

```dart
DebugDraw.line(startPos, endPos, color: vm.Vector4(1, 0, 0, 1));
DebugDraw.box(aabb, color: vm.Vector4(0, 1, 0, 1));
DebugDraw.sphere(center, 1.0, color: vm.Vector4(0, 0, 1, 1));
DebugDraw.axes(node.globalTransform, size: 2.0);

// Every collider under a node, posed the way the simulation sees it.
// Triggers draw in triggerColor. DebugDraw.shape draws a single posed Shape.
DebugDraw.colliders(scene.root);

// Render debug lines: one updatable geometry, rebuilt in place each frame.
final debugGeometry = DebugDraw.createGeometry();
debugNode.mesh = Mesh(debugGeometry, UnlitMaterial());
// Per frame, after the DebugDraw calls:
DebugDraw.flushInto(debugGeometry);
```

`DebugDraw.flushMesh()` builds a new geometry per call; it suits a one-off capture, not a per-frame loop.
