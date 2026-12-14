# Migrating to the right-handed world (0.25)

Starting with 0.25, flutter_scene uses a right-handed world, the same convention as `vector_math` and glTF. `+X` is right, `+Y` is up, and `+Z` points toward you. Cameras, lights, and `Node.forward` now point along local `-Z`.

> [!WARNING]
> Your app will still compile after you upgrade, and nothing will tell you that something changed. If your code places objects, rotates them, or sets up cameras with hand-written coordinates, your scene will come out flipped left to right. After upgrading, look for
>
> - text and other textures that read backward,
> - the `A` and `D` keys or mouse look turning the wrong way,
> - lights and shadows coming from the opposite side,
> - glTF models you turned to face the camera now facing away from it,
> - saved camera angles pointing somewhere else.
>
> If you load your scenes from `.fscene` files, flutter_scene converts them for you.

## Why we changed it

### vector_math assumes a right-handed world

flutter_scene stores its vectors, quaternions, and matrices as `vector_math` types, and so does Flutter. Several `vector_math` helpers only give the right answer when the camera looks along `-Z`.

- `makeViewMatrix` and `setViewMatrix` point the camera down `-Z`. They build the view's Z axis from `eye - target`.
- `setModelMatrix` and `setRotationMatrix` put an object's forward direction on `-Z` and compute its right direction with `forward.cross(up)`.
- `makePerspectiveMatrix`, `makeFrustumMatrix`, `makeOrthographicMatrix`, `pickRay`, and `unproject` expect a view space that looks down `-Z`.
- `Vector3.cross`, `Quaternion.axisAngle`, and `Matrix4.rotationY` follow the right-hand rule. When `+Z` points at you, `forward.cross(up)` gives you the right vector and a positive yaw turns you left. When `+Z` points into the screen, you get the opposite.

flutter_scene 0.24 took its left-handed world from the clip space of Metal and Impeller, which looks along `+Z`. When you wrote 0.24 code with `vector_math` the usual way, it compiled and ran, and then showed you a mirror image.

![The 0.24 and 0.25 axes. 0.24 points +Z into the screen. 0.25 points +Z toward the viewer and looks along -Z.](migrating_to_0_25/handedness.svg)

### What this did to agent-written code

When people asked coding agents for flutter_scene camera rigs or procedural meshes, the agents usually wrote code that assumed `-Z` forward, and the results came out mirrored. Right vectors pointed left, the `A` and `D` keys moved the camera the wrong way, mouse look turned backward, and textures came out flipped. Flipped text was the easiest to spot. I added warnings to code comments, the README, and the bundled agent skills, but they didn't help much.

I don't know for sure why the agents kept making this mistake. I've seen them write code for left-handed engines without nearly as much trouble, which tells me a training bias toward right-handed math isn't the whole explanation. My best guess is that they learned it from flutter_scene's own dependencies. flutter_scene does its transform math with `vector_math`, and the docstrings on several of the functions above call them OpenGL view, model, and projection matrices, which look along `-Z`. I think agents read those and concluded that flutter_scene's world was right-handed too. Training data probably pushed them the same way.

![forward.cross(up) gives the left vector in 0.24 and the right vector in 0.25.](migrating_to_0_25/cross_product.svg)

![A sign built by agent-written code reads mirrored in 0.24 and correctly in 0.25.](migrating_to_0_25/mirrored_text.svg)

### We did the same thing in 0.23

In 0.23 I switched front faces from clockwise to counter-clockwise. Clockwise winding came from the engine flutter_scene grew out of, and almost no other renderer uses it. Once people started generating flutter_scene code with agents, many of the demos they shared had inside-out geometry. I'm much more confident about the cause in that case. Nearly every renderer the agents learned from used counter-clockwise winding, and they'd seen almost no clockwise code.

With 0.25 I've removed the last mismatch of that kind. flutter_scene's world now agrees with `vector_math`, and code that you or an agent write against `vector_math` will behave the way it would anywhere else. glTF, WebXR, OpenXR, Rapier, and SoLoud use the same convention, and I deleted the conversions flutter_scene used to do at each of those boundaries. You'll pay for this with a one-time migration, and I'd rather ask for it now, while the API is still pre-1.0.

## What flutter_scene converts for you

When 0.25 loads a `.fscene` file saved by an older version (formats 2 through 5), it reflects the file's transforms and bounds across Z. It does the same to the vectors on lights, joints, particles, and physics components, to prefab overrides of those values, and to the editor camera. It also turns on `environmentMirrorZ` for each environment, which keeps your sky where it was relative to your content.

flutter_scene doesn't rewrite the binary data inside those files (vertices, skins, animations, collider meshes, and splats). It tags that data `legacyLeftHanded` and reflects it each time you load the file. If you save the file again, the tag stays and the old bytes stay with it. To get converted data on disk, re-import the scene from its source assets.

Once you save a file from 0.25, older versions won't open it. If your team shares `.fscene` files, upgrade everyone at once.

flutter_scene 0.25 imports glTF files with no conversion, and your models will face `+Z`, the way glTF defines them. If you rotated a model 180 degrees in 0.24 so it faced a camera on `+Z`, it'll face away from that camera now. Remove the rotation.

If you aimed nodes with `lookAt`, `lookAtFrom`, or `lookAtTransform`, you don't need to change them. To point an imported model's front (`+Z`) at a target, pass `modelFront: true`.

## Converting code-built scenes

Reflect each value you wrote by hand across Z.

For positions and directions, negate Z. `(x, y, z)` becomes `(x, y, -z)`.

For quaternions, negate X and Y. `(x, y, z, w)` becomes `(-x, -y, z, w)`.

For matrices, multiply by the Z mirror on both sides. That negates storage indices 2, 6, 8, 9, 11, and 14.

```dart
final mirror = Matrix4.diagonal3Values(1, 1, -1);
final converted = mirror * authored * mirror;
```

For geometry you built yourself, negate Z on positions, normals, and tangents, negate each tangent's `w`, and reverse the index order of each triangle. Reflecting the vertices turns your front faces away from the camera, and reversing the order turns them back. If your shape is symmetric, you can skip this.

I fixed the texture mapping on the built-in primitives and `WidgetComponent` so textures read correctly from the front. If you used `PlaneGeometry` or `DiscGeometry` with a texture, you'll see it flipped compared with 0.24. The other primitives will look the same as before.

If you built a camera node by inverting a view matrix (`Matrix4.inverted(viewMatrix)`), it'll look backward now, because flutter_scene points camera nodes along local `-Z`. Use `Node.lookAtTransform(eye, target)` to build it instead.

## Heightfields

I replaced `HeightFieldShape.scale` with two fields. `size` sets the footprint on X and Z, and `heightScale` multiplies the heights. You can reuse your old values, because the physics backend always read `scale` as the footprint.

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

I moved the camera controllers to standard spherical coordinates, with angle 0 on the `+Z` side. If you saved a view, convert its yaw with this table to get the same view back. You don't need to change pitch.

| Controller | Old value | New value |
| --- | --- | --- |
| `OrbitCameraController.azimuth` | `a` | `-a` |
| `FollowCameraController.yaw` | `y` | `-y` |
| `FlyCameraController.yaw` | `y` | `pi - y` |

## Environments

flutter_scene still samples your equirect image or procedural sky along the same world directions as 0.24. If you reflected your content, the sky will look mirrored around it. To put the sky back where it was, set `Scene.environmentTransform` to a Z mirror.

```dart
scene.environmentTransform = Matrix3.identity()..setEntry(2, 2, -1);
```

If your sky drives a sun light, that light follows the same transform.

## Custom shaders and components

If you hard-coded a world-space direction in a shader or component, such as a light direction, wind, gravity, or an offset, reflect it across Z too. You can leave view-space shader math alone. I didn't change view space, and the view matrix still looks down `+Z` with positive view depth.

## Engine types in place of Flutter's

The engine no longer takes `dart:ui` or Flutter framework types in its own API, which is what lets it run with no Flutter at all. A Flutter app converts at the boundary, and every conversion comes with `package:flutter_scene/scene.dart`.

| 0.24 | 0.25 | Convert with |
| --- | --- | --- |
| `Size` | `Size2D` | `size.toSize2D()`, `size2D.toSize()` |
| `Rect` | `Rect2D` | `rect.toRect2D()`, `rect2D.toRect()` |
| `Offset` | `Vector2` | `offset.toVector2()`, `vector.toOffset()` |
| `Color` | `Rgba` | `color.toRgba()`, `rgba.toColor()` |
| `FilterQuality` | `SamplingQuality` | `quality.toSamplingQuality()`, `sampling.toFilterQuality()` |
| `AssetBundle` | `AssetSource` | `bundle.assetSource` |
| `Listenable`, `ValueListenable` | `SceneListenable`, `SceneValueListenable` | `.listenable`, `.valueListenable` |

`Scene.render`, `renderViews`, `renderViewGroups` and `Texture.asImage()` still take and return Flutter types. They are extensions now, so a file that imports the engine through a `show` list or a prefix adds them to it (`SceneCanvasRendering`, `TextureAsImage`).

The classes in `package:flutter_scene/gpu.dart` are the engine's own on every platform. An app that makes `package:flutter_gpu` textures itself wraps one with `adoptBackendTexture`.

The engine's build switches under `hooks: user_defines:` move from `flutter_scene:` to `scene_world_3d:`, the package whose hook compiles the shaders. A build that still sets one under the old name fails and says so.

## Material features are declared

A `PhysicallyBasedMaterial` now draws with the shaders of its definition, a list of the features it can use, and its properties only hold values. In 0.24 setting `clearcoat` on a material swapped its shader on the spot, which could stall a frame in the middle of play. In 0.25 the same line throws unless the material's definition lists the feature.

```dart
// 0.24
final body = PhysicallyBasedMaterial()..clearcoat = 0.3;

// 0.25
final carBody = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.clearcoat,
  },
);
final body = PhysicallyBasedMaterial(definition: carBody)..clearcoat = 0.3;
```

Keep each definition in a top-level or static `final` and write its features as a `const` set. Any number of materials can share one.

| Property | Feature |
| --- | --- |
| `normalTexture` | `normalMap` |
| `specularTexture`, `specularColorTexture` | `specularMap` |
| `clearcoat` | `clearcoat` |
| `sheenColor` | `sheen` |
| `transmission` | `transmission` |
| `diffuseTransmission` | `diffuseTransmission` |
| `iridescence` | `iridescence` |
| `anisotropy` | `anisotropy` |
| `lightmapTexture` | `lightmap` |
| `parallaxScale` | `parallaxOcclusion` |

- A material made without a definition uses `PhysicallyBasedMaterial.standard`, which has `normalMap`. If you only set base color, metallic, roughness, emissive, occlusion and a normal map, you change nothing.
- The other properties of a feature (`clearcoatRoughness`, `sheenRoughness`, `thickness` and the rest) need nothing. Neither do `ior`, `specular` and `specularColor`.
- Setting a property back to its unused value (`clearcoat = 0`, a null texture) never throws.
- Materials from `loadScene`, a `.glb` or a `.fscene` get a definition from what the file uses. To set a feature the file did not use, assign `material.definition` first.
- `material.definition = other` moves a material to another definition. It throws if a property that is set needs a feature the new one lacks.

`PreprocessedMaterial` is now `FmatMaterial`. The old name still works and is deprecated. Its unnamed constructor now takes a definition and loads in the background, so code that built one from a loaded shader and sidecar calls `FmatMaterial.loaded(fragmentShader: ..., metadata: ...)`, and a subclass forwards to `super.loaded()`.

## Release builds make shaders for the app

A profile or release build of an app whose pubspec lists `flutter_scene_generated/` under its assets (any app set up with `dart run flutter_scene:init`) now also builds lit shader variants with only the lighting the app can use. They load and compile faster on the device, and the generic shaders stay as the fallback. Nothing in the app has to change.

- Release builds take longer, and the app grows by the size of the variants. `dart run flutter_scene:shaders` lists them.
- A pub workspace names its app with `shader_variants_app` under `hooks: user_defines: scene_world_3d:`, or it stays on the generic shaders.
- `shader_variants: generic` in the same place turns this off, which suits an app that mostly draws content the build cannot see.

See [`shader_variants.md`](shader_variants.md).

## Companion packages

Upgrade these packages along with flutter_scene 0.25.

- flutter_scene_xr now passes poses from the XR runtime straight through, since the runtime and flutter_scene use the same convention.
- flutter_scene_soloud now passes vectors straight through, and flutter_scene_fmod converts them into FMOD's left-handed space. If you keep an older release of either one with 0.25, you'll hear left and right swapped.
