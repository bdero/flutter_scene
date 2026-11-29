# Migrating to the right-handed world (0.25)

flutter_scene 0.25 makes world space right-handed, matching `vector_math` and glTF. `+X` is right, `+Y` is up, `+Z` points toward the viewer, and cameras, lights, and `Node.forward` look along local `-Z`. A scene written for 0.24 renders as its horizontal mirror until it is converted. This guide lists what converts itself and what needs a change.

## Why

### vector_math is right-handed, and it is everywhere

Every vector, quaternion, and matrix in flutter_scene, and in Flutter itself, is a `vector_math` type, and its helpers assume a right-handed world that looks along `-Z`.

- `makeViewMatrix` and `setViewMatrix` aim the camera down `-Z`, building the view's Z axis as `eye - target`.
- `setModelMatrix` and `setRotationMatrix` map an object's forward onto `-Z` and take its right as `forward.cross(up)`.
- `makePerspectiveMatrix`, `makeFrustumMatrix`, `makeOrthographicMatrix`, `pickRay`, and `unproject` expect view space to look down `-Z`.
- `Vector3.cross`, `Quaternion.axisAngle`, and `Matrix4.rotationY` follow the right-hand rule. `forward.cross(up)` is the right vector, and a positive yaw turns left, only when `+Z` points toward the viewer.

0.24 took its left-handed, `+Z` forward world from the clip space of Metal and Impeller underneath it. The math library and the world disagreed, so standard formulas compiled, ran, and produced a mirror image.

![The 0.24 and 0.25 axes. 0.24 points +Z into the screen; 0.25 points +Z toward the viewer and looks along -Z.](doc/migrating_to_0_25/handedness.svg)

### The contradiction defeated coding agents

Code written the standard way, by people and especially by coding agents, came out horizontally flipped almost every time. Agents learn graphics from material that is overwhelmingly right-handed, so a generated camera rig or procedural mesh assumed `-Z` forward. Right vectors pointed left, so the `A` and `D` keys and mouse look turned the wrong way, and textures read mirrored, which is glaring when they hold text. Warnings in code comments, the README, and the bundled agent skills did not fix it, because every example the agents learned from points the other way.

![forward.cross(up) gives the left vector in 0.24 and the right vector in 0.25.](doc/migrating_to_0_25/cross_product.svg)

![A sign built by agent-written code reads mirrored in 0.24 and correctly in 0.25.](doc/migrating_to_0_25/mirrored_text.svg)

### The same fix as 0.23

0.23 changed front faces to counter-clockwise for the same reason. Clockwise front faces were a quirk inherited from the engine flutter_scene grew out of, and once agent-written code became common, many shared demos showed inside-out geometry, since agents assume the counter-clockwise winding nearly every renderer uses. Matching the right-handed convention removes the last trap of this kind, so code written the standard way works the first time. It also lines up with glTF, WebXR and OpenXR, Rapier, and SoLoud, so the conversions at those boundaries disappear. The cost is a one-time migration, taken while the API is still pre-1.0.

## What converts itself

- **`.fscene` documents** from formats 2 through 5 migrate on load. Transforms, bounds, light, joint, particle, and physics vectors, prefab overrides of them, and the editor camera reflect across Z. Environments gain `environmentMirrorZ`, so a sky keeps its place around the content.
- **Binary payloads** in those documents (vertices, skins, animations, collider meshes, splats) are not rewritten. They are tagged `legacyLeftHanded` and reflected each time they load, and saving keeps the tag, so a re-saved document still carries the old bytes. To store converted payloads, re-import the scene from its source assets.
- **Format 6 is one-way.** Engines before 0.25 refuse format 6 documents, so a team that shares documents upgrades together.
- **glTF** imports with no conversion at all. Models face `+Z`, the side glTF assets face, so a model a 0.24 scene turned 180 degrees to face a camera on `+Z` now shows its back. Remove that turn.
- **Nodes aimed with `lookAt`**, `lookAtFrom`, or `lookAtTransform` need no change. Pass `modelFront: true` to turn an imported model's `+Z` front toward a target.

## Code-built scenes

Reflect every value you authored across Z.

- **Positions and directions** negate Z, `(x, y, z)` becomes `(x, y, -z)`.
- **Quaternions** negate X and Y, `(x, y, z, w)` becomes `(-x, -y, z, w)`.
- **Matrices** conjugate by the Z mirror, which negates storage indices 2, 6, 8, 9, 11, and 14:

  ```dart
  final mirror = Matrix4.diagonal3Values(1, 1, -1);
  final converted = mirror * authored * mirror;
  ```

- **Hand-built geometry** negates Z on positions, normals, and tangents, negates the tangent's `w`, and reverses each triangle's index order, since a reflection turns front faces away. Symmetric shapes can skip this.
- **Primitive textures** read unmirrored from the front of every built-in primitive and `WidgetComponent`. A textured `PlaneGeometry` or `DiscGeometry` reads flipped relative to 0.24, while the other primitives keep their reading.
- **Camera nodes built from a view matrix** (`Matrix4.inverted(viewMatrix)`) now look backward, since a camera node's forward is local `-Z`. Build them with `Node.lookAtTransform(eye, target)` instead.

## Heightfields

`HeightFieldShape` takes `size`, its footprint on X and Z, and `heightScale` in place of `scale`. The physics backend always read `scale` as the footprint, so pass the same numbers.

```dart
HeightFieldShape(
  width: 129,
  depth: 129,
  heights: heights,
  size: Vector2(scale.x, scale.z),
  heightScale: scale.y,
)
```

## Camera controllers

The controllers use standard spherical coordinates, with angle 0 on the `+Z` side. To keep a saved view, convert its yaw. Pitch is unchanged.

| Controller | Old value | New value |
| --- | --- | --- |
| `OrbitCameraController.azimuth` | `a` | `-a` |
| `FollowCameraController.yaw` | `y` | `-y` |
| `FlyCameraController.yaw` | `y` | `pi - y` |

## Environments

An equirect image or procedural sky is sampled in the same world directions as before, so around reflected content it reads mirrored. Set `Scene.environmentTransform` to a Z mirror to keep the old placement.

```dart
scene.environmentTransform = Matrix3.identity()..setEntry(2, 2, -1);
```

A sky's sun light follows the same transform.

## Custom shaders and components

Shader and component code that hard-codes a world direction (a light, wind, gravity, an offset) needs the same Z reflection. View space is unchanged, the view matrix still looks down `+Z` with positive view depth, so view-space shader math keeps working.

## Companion packages

Release together with flutter_scene 0.25.

- **flutter_scene_xr** maps runtime poses straight through, since the runtime and the engine now share a convention.
- **flutter_scene_soloud** passes vectors through, and **flutter_scene_fmod** converts them into FMOD's left-handed space. Their earlier releases mirror stereo panning against 0.25.
