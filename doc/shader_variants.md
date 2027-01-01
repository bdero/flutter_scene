# Shader variants in flutter_scene

A lit surface can be shaded with ambient occlusion, an irradiance field, rect area lights, blended environments, parallax-corrected reflections, point light shadows and cross-faded sun shadow cascades. Most apps use a few of these. A shader that carries all of them is larger to download, slower to compile on first draw, and slower to run on low-end GPUs, even when the features are switched off.

flutter_scene builds each lit shader in several variants and draws with the smallest one that fits the frame. Every app gets the generic set. A profile or release build of an app set up with `dart run flutter_scene:init` also gets variants made for exactly what it draws.

## The generic set

Every app ships these, and a debug build draws with nothing else.

- A lean variant with none of the seven features above, drawn while the scene uses none of them.
- A full variant with all seven, drawn as soon as one is in use.
- Each of those with and without shadow sampling, and for each layout of the environment's reflections.

Switching from the lean to the full variant happens on its own when a feature is first used. That first draw compiles a pipeline, so warm it up front if the switch happens during play (see [Warming up](#warming-up)).

## Variants built for your app

A profile or release build works out which features the app can turn on, then compiles variants with only those. Beyond the seven features above, a variant leaves out the loop over point, spot and area lights when the app has none, and one that samples shadows leaves out the kinds of shadow the app cannot have, spot light shadows without a spot light, and the sun's soft filters (PCSS and VSM) and colored shadow tint without a directional light. An app with a directional light gets its shadowed variant both with the cascade cross-fade (`DirectionalLight.cascadeOverlap`) and without it.

This needs no setting. It happens for any app whose pubspec lists `flutter_scene_generated/` under `flutter: assets:`, which `dart run flutter_scene:init` adds, since that is how the variants reach the app. An app without the entry draws with the generic set, and a profile build says so the first time it draws a full generic shader.

The variants land in the app's `flutter_scene_generated/` directory beside the generic ones and ship with it. The generic set stays, so a draw the build did not foresee still renders, with a larger shader. Nothing can render wrong because the build guessed short.

In a pub workspace the build cannot tell which app it is building. Name it in the root pubspec.

```yaml
hooks:
  user_defines:
    flutter_scene:
      shader_variants_app: apps/my_game/
```

`shader_variants` in the same place overrides the default.

| Value | Effect |
| --- | --- |
| not set | Variants for an app that ships generated assets. A problem building them leaves the app on the generic set and is reported by `dart run flutter_scene:shaders`. |
| `exact` | Variants always. A problem, a missing assets entry included, fails the build. |
| `generic` | No variants, and ones an earlier build left are cleared. For an app that draws what the build cannot see, such as a viewer for downloaded models, where they would only add size. |

### What the build reads

The build looks at the code the compiler kept, so it follows only what the app can reach.

| The app does this | The build learns |
| --- | --- |
| `FmatMaterial.define(source, features: const {...})` | Which materials exist and which of their features are on |
| `loadFmatMaterial('assets/glow.fmat')` | That material, with none of its features |
| `loadScene`, `Node.fromGlbAsset`, `loadFsceneAsset`, `loadFscenebAsset` with a constant path | The file's materials, lights and probes, by reading the file |
| Constructs a directional, point, spot or area light | That shadows of that kind of light, contact shadows or area lights may be on |
| Enables ambient occlusion or global illumination, uses environment settings, a reflection probe or a parallax box | That the matching feature may be on |

Three habits keep the plan narrow.

- **Keep definitions in a top-level or static `final`, with a `const` feature set.** A set built at run time still draws correctly, but the build cannot read it.
- **Load by a constant path to a file in the app.** A path made at run time, bytes, or a file fetched over the network could hold anything, so every feature a file can carry then counts as reachable.
- **Leave out what you never use.** A light class the app never constructs costs nothing.

### Saying what your scenes use

Some features are values, not calls. Any directional light could use any shadow filter, and a second one would shade with the point and spot lights, so an app with a sun keeps the PCSS and VSM filters, the colored shadow tint and the loop over punctual lights in its variants even if it never uses them. Declare what a scene uses and the build compiles for exactly that. A scene whose sun sets `cascadeOverlap` lists `SceneFeature.cascadeBlending`.

```dart
final outdoors = SceneFeatures.define(const {
  SceneFeature.shadows,
  SceneFeature.ambientOcclusion,
});

final scene = Scene()..features = outdoors;
```

- Write the set as a `const` literal, and keep the result in a top-level or static `final` that a scene is given.
- Declare one set for each kind of scene the app shows. Each gets its own variants, and the build stops inferring.
- A set with `shadows` builds the shader that samples them and no second one without. A frame of that scene with nothing casting draws with the same shader. Declare another set without `shadows` for a kind of scene that never casts.
- `SceneFeature` has the names `lighting_features` takes, `shadows` for any light that casts, and `punctualLights` for a point, spot or area light or a directional light past the first. A kind of shadow (`spotShadows`, `pcssShadows`, `cascadeBlending` and the rest) includes `shadows`, and what a punctual light does (`rectAreaLights`, `spotShadows`, `pointShadows`) includes `punctualLights`.
- Assigning `Scene.features` changes nothing about how the scene draws. A frame that uses a feature its scene did not declare draws with a broader shader. A debug build says which feature, and a profile build reports the first draw that fell back to a generic shader.

### Your own `.fmat` materials

An app's or a package's own lit or unlit `.fmat` gets variants too, one family for each definition of it. Each is compiled with that definition's `features:` fixed, so a feature that is off is gone from the shader, and with only the lighting the app can reach. See [Features](materials.md#features) for definitions.

### Checking what was built

`dart run flutter_scene:shaders` prints the last build's plan.

```sh
flutter build apk --release
dart run flutter_scene:shaders
```

It lists the definitions and scene features it found, the content it read, the variants it built, and anything it could not see. It also lists any variant the build left out and why, such as a material that takes a screen-space derivative after an early `return`, which misbehaves on some backends. A material in that list still draws, with its generic shader. `--check` exits non-zero when part of what the app draws was not visible to the build or a variant was left out, which suits CI. A profile build prints the same two lists once when it starts, since a build that succeeds shows none of this. `--json` prints the plan as JSON.

Two build flags help while tuning.

| Flag | Effect |
| --- | --- |
| `--dart-define=flutter_scene.log_shader_variants=true` | Prints each shader variant the first time a draw uses it |
| `--dart-define=flutter_scene.strict_shader_variants=true` | Throws when a draw falls back to a generic variant with features it does not need, for a test run |

### Limits

- Variants are built and drawn in profile and release only. A debug build draws with the generic set, which is what lets a `.fmat` hot reload.
- A variant is used only beside the build of the shaders it was made from. One left over from an earlier build is ignored until the next profile or release build replaces it.
- The variants are written once and reused while what they were built from is unchanged. If you delete files under `flutter_scene_generated/` by hand, run `flutter clean` too, so the build makes them again.
- Text drawn in 3D, shadow catchers, and `.fmat` materials named by a scene file draw with the generic set.
- Each variant adds roughly 100 KB of shader source per graphics backend before compression. Real apps need a handful.

## Compiling features out of every shader

When the whole app never uses a feature, `lighting_features` removes it from every shader, the generic ones included. This is coarser than an app's own variants and works in debug builds too.

```yaml
hooks:
  user_defines:
    flutter_scene:
      lighting_features:
        irradiance_field: false
        rect_area_lights: false
```

An app that builds its own `.fmat` materials sets the same list as `flutter_scene_lighting_features` under its own package name, so its materials match.

`light_profiles: false` removes `PointLight.profile` and `SpotLight.profile`. A light that has one then draws as a plain point or spot light.

## On the web

A web build writes each variant as its own file, the generic ones and your own, and each screen-space effect's shaders as another, so a page can fetch only what it draws with.

```dart
await Scene.preload(effects: false, shaderVariants: false);
```

- Called before the first `Scene` exists, this leaves each file to be fetched when a draw or an effect first needs it. Without it, or with the defaults, everything is fetched before the first frame.
- A scene holds its last frame while a shader arrives, so nothing is shown half drawn. A draw whose variant is on its way uses a loaded one that draws the same when there is one.
- `Scene.shownFrameCount` stays at zero until the first frame is up, for a loading screen.

## Warming up

A pipeline compiles the first time something draws with it, which can stall a frame. Warm-up compiles them ahead of time, offscreen.

```dart
await scene.warmUp(
  views,
  sliceBudget: const Duration(milliseconds: 8),
  allShadingTiers: true,
  onProgress: (progress) => loadingBar.value = progress.fraction,
);
```

- `SceneView(scene, warmUp: true)` does this for the view's own camera and reports through `onWarmUpProgress`. `warmUpAllShadingTiers` is its `allShadingTiers`.
- `sliceBudget` spreads the work over frames, so a loading screen keeps animating.
- `allShadingTiers: true` also compiles the variants the scene is not using yet. In an app with variants of its own that means the lean variant and the app's own, not a full shader it would never draw.
- `scene.prepare(node)` warms content before it joins a scene that is already showing, such as a spawned prefab.
- On the WebGPU web backend, pipelines found during a warm-up build off the frame, a few at a time.

Warm through the real content. A pipeline depends on the mesh's vertex layout and the passes the scene has on, so a placeholder mesh warms a different pipeline than the real one.

## See also

- [`materials.md`](materials.md): custom materials, `features:` and definitions.
- [`migrating_to_0_25.md`](migrating_to_0_25.md): material definitions on `PhysicallyBasedMaterial`.
