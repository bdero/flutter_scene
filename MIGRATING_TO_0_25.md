# Migrating to the right-handed world (0.25)

In flutter_scene 0.25, world space is right-handed, the same as `vector_math` and glTF. `+X` points right, `+Y` points up, and `+Z` points toward the viewer. Cameras, lights, and `Node.forward` look along local `-Z`.

If your code places objects, rotates them, or sets up cameras with hand-written coordinates, the scene will appear flipped left to right after upgrading. Scenes loaded from `.fscene` files are converted for you.

## Why we changed it

### vector_math assumes a right-handed world

flutter_scene uses `vector_math` for every vector, quaternion, and matrix, and Flutter does too. Several of its helpers only give correct results in a right-handed world where the camera looks along `-Z`.

- `makeViewMatrix` and `setViewMatrix` point the camera down `-Z`. They build the view's Z axis from `eye - target`.
- `setModelMatrix` and `setRotationMatrix` place an object's forward direction on `-Z` and compute its right direction with `forward.cross(up)`.
- `makePerspectiveMatrix`, `makeFrustumMatrix`, `makeOrthographicMatrix`, `pickRay`, and `unproject` expect a view space that looks down `-Z`.
- `Vector3.cross`, `Quaternion.axisAngle`, and `Matrix4.rotationY` follow the right-hand rule. With `+Z` pointing at the viewer, `forward.cross(up)` gives the right vector and a positive yaw turns the view left. With `+Z` pointing into the screen, both come out reversed.

The left-handed world in 0.24 came from Metal's and Impeller's clip space, which looks along `+Z`. Code that used `vector_math` the usual way still compiled and ran, but its output was mirrored.

![The 0.24 and 0.25 axes. 0.24 points +Z into the screen. 0.25 points +Z toward the viewer and looks along -Z.](doc/migrating_to_0_25/handedness.svg)

### What this did to agent-written code

Most of the graphics code that coding agents learn from is right-handed. The camera rigs and procedural meshes they wrote for flutter_scene assumed `-Z` forward, and nearly all of it came out mirrored. Right vectors pointed left, the `A` and `D` keys moved the camera the wrong way, mouse look turned backward, and textures appeared flipped. Flipped text was the easiest to spot. We added warnings to code comments, the README, and the bundled agent skills, but they didn't help much, since the agents' training material points the other way.

![forward.cross(up) gives the left vector in 0.24 and the right vector in 0.25.](doc/migrating_to_0_25/cross_product.svg)

![A sign built by agent-written code reads mirrored in 0.24 and correctly in 0.25.](doc/migrating_to_0_25/mirrored_text.svg)

### We did the same thing in 0.23

In 0.23, front faces switched from clockwise to counter-clockwise for the same reason. Clockwise winding came from the engine flutter_scene grew out of. After agent-written code became common, many of the flutter_scene demos people shared had inside-out geometry, because the agents used the counter-clockwise winding that almost every other renderer uses.

This release removes the remaining mismatch of that kind. Code written against `vector_math` now behaves the way it does elsewhere. glTF, WebXR, OpenXR, Rapier, and SoLoud share the new convention too, and flutter_scene no longer converts anything at those boundaries. The migration is a one-time cost, and we're taking it while the API is still pre-1.0.

## What converts itself

`.fscene` documents in formats 2 through 5 are migrated when they load. Their transforms and bounds are reflected across Z. So are the vectors on lights, joints, particles, and physics components, any prefab overrides of those values, and the editor camera. Each environment is given `environmentMirrorZ` to hold the sky where it was relative to the content.

Binary payloads inside those documents (vertices, skins, animations, collider meshes, and splats) aren't rewritten. They're tagged `legacyLeftHanded` and reflected every time they load. Saving keeps the tag, which means a re-saved document still holds the old bytes. To get converted payloads on disk, re-import the scene from its source assets.

The format change only goes one way. Versions before 0.25 can't open format 6 documents, and everyone who shares documents needs to upgrade at the same time.

glTF files now import with no conversion, and models face `+Z` as glTF intends. If your 0.24 scene rotated a model 180 degrees to face a camera on `+Z`, the model now faces away from it. Take the rotation out.

Nodes aimed with `lookAt`, `lookAtFrom`, or `lookAtTransform` need no changes. To point an imported model's front (`+Z`) at a target instead of its `-Z`, pass `modelFront: true`.

## Code-built scenes

Reflect every value you wrote by hand across Z.

For positions and directions, negate Z. `(x, y, z)` becomes `(x, y, -z)`.

For quaternions, negate X and Y. `(x, y, z, w)` becomes `(-x, -y, z, w)`.

For matrices, multiply by the Z mirror on both sides. This negates storage indices 2, 6, 8, 9, 11, and 14.

```dart
final mirror = Matrix4.diagonal3Values(1, 1, -1);
final converted = mirror * authored * mirror;
```

For geometry you build yourself, negate Z on positions, normals, and tangents, negate each tangent's `w`, and reverse the index order of every triangle. A reflection turns front faces away from the camera, and reversing the order turns them back. Symmetric shapes can skip this.

Textures on the built-in primitives and on `WidgetComponent` now read correctly from the front. For `PlaneGeometry` and `DiscGeometry`, that means a texture appears flipped compared with 0.24. The other primitives look the same as before.

A camera node built from a view matrix (`Matrix4.inverted(viewMatrix)`) now looks backward, because camera nodes face local `-Z`. Build it with `Node.lookAtTransform(eye, target)` instead.

## Heightfields

`HeightFieldShape` replaces `scale` with two fields. `size` is the footprint on X and Z, and `heightScale` multiplies the heights. The physics backend always treated `scale` as the footprint, and your existing values carry over unchanged.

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

The camera controllers now use standard spherical coordinates, with angle 0 on the `+Z` side. To keep a saved view, convert its yaw with the table below. Pitch doesn't change.

| Controller | Old value | New value |
| --- | --- | --- |
| `OrbitCameraController.azimuth` | `a` | `-a` |
| `FollowCameraController.yaw` | `y` | `-y` |
| `FlyCameraController.yaw` | `y` | `pi - y` |

## Environments

Equirect images and procedural skies are sampled along the same world directions as in 0.24. The content around them is now reflected, though, and the sky looks mirrored relative to it. To keep the old placement, set `Scene.environmentTransform` to a Z mirror.

```dart
scene.environmentTransform = Matrix3.identity()..setEntry(2, 2, -1);
```

The sun light that a sky drives uses the same transform.

## Custom shaders and components

If your shader or component code hard-codes a world-space direction, such as a light direction, wind, gravity, or an offset, reflect it across Z as well. View space hasn't changed. The view matrix still looks down `+Z` with positive view depth, and view-space math in shaders works as before.

## Companion packages

Upgrade these packages together with flutter_scene 0.25.

- flutter_scene_xr now passes runtime poses through unchanged, because XR runtimes use the same convention as the engine.
- flutter_scene_soloud passes vectors through unchanged, and flutter_scene_fmod converts them into FMOD's left-handed space. Older releases of either package swap left and right in stereo panning when used with 0.25.
