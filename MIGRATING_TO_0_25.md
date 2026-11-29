# Migrating to the right-handed world (0.25)

flutter_scene 0.25 makes world space right-handed, matching glTF and `vector_math`. `+X` is right, `+Y` is up, `+Z` points toward the viewer, and cameras, lights, and `Node.forward` look along local `-Z`. A scene written for 0.24 renders as its horizontal mirror until it is converted. This guide lists what converts itself and what needs a change.

## Why

glTF, the format most assets arrive in, is right-handed with `-Z` forward. So are `vector_math`'s view and projection helpers, the WebXR and OpenXR runtimes, Rapier physics, and SoLoud audio. In 0.24 every one of those boundaries needed a conversion. Imported models got a mirrored root node, XR poses and audio vectors were reflected, and math taken from almost any graphics reference came out backwards. Each conversion was a place for bugs to hide. Matching the convention everything else uses removes them, so models import as authored, XR poses pass straight through, and standard formulas work unchanged. The cost is a one-time migration, taken while the API is still pre-1.0.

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
