<p align="center">
  <a href="https://fscene.dev"><img alt="" width="96" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/DashColorTransparent.svg"></a>
</p>

<h1 align="center">Flutter Scene</h1>

<p align="center">
  <b>Flutter's 3D engine.</b><br>
  A complete game engine with rendering, physics, audio, and an asset pipeline.<br>
  You write Dart and ship to every platform Flutter supports.
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="https://fscene.dev">Website</a> ·
  <a href="https://fscene.dev/getting-started/">Docs</a> ·
  <a href="https://fscene.dev/editor/">Editor</a> ·
  <a href="https://github.com/bdero/flutter_scene/tree/master/examples/flutter_app">Examples</a> ·
  <a href="https://discord.gg/BfGKrcheRj">Discord</a>
</p>

<p align="center">
  <a href="https://www.youtube.com/watch?v=rVVPM4otiDE"><picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/hero.avif"><img alt="A rainy mountain inn, a market hall, a library courtyard, and a tulip, all rendered with Flutter Scene" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/hero.webp" width="100%"></picture></a>
</p>

<p align="center"><sub>Rendered with Flutter Scene. <a href="https://www.youtube.com/watch?v=rVVPM4otiDE">Watch the 0.25 film</a>.</sub></p>

<p align="center">
  <a href="https://pub.dev/packages/flutter_scene"><img alt="pub.dev version" src="https://img.shields.io/pub/v/flutter_scene.svg"></a>
  <a href="https://github.com/bdero/flutter_scene/actions/workflows/flutter.yml?query=event%3Apush+branch%3Amaster"><img alt="Flutter CI" src="https://github.com/bdero/flutter_scene/actions/workflows/flutter.yml/badge.svg?branch=master&event=push"></a>
  <a href="https://codemagic.io/app/6a758ce0a34611cf3c8db6ae/smoke-macos/latest_build"><img alt="Codemagic build status" src="https://api.codemagic.io/apps/6a758ce0a34611cf3c8db6ae/smoke-macos/status_badge.svg"></a>
  <a href="https://app.argos-ci.com/scene/flutter_scene"><img alt="Covered by Argos Visual Testing" src="https://argos-ci.com/badge.svg"></a>
</p>

## Rendering

Physically based materials, soft shadows, global illumination, and a full set of post effects. Here is one shot, a pass at a time.

<p align="center"><picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/frame.avif"><img alt="One shot of a courtyard shown as geometry, then normals, then sunlight, then the final frame" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/frame.webp" width="100%"></picture></p>

Light takes on the color of whatever it passes through or bounces off.

<p align="center">
  <picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/window.avif"><img alt="A stained glass disc casting its colors across paper" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/window.webp" width="49%"></picture>
  <picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/flower.avif"><img alt="Sunlight glowing through the petals of a tulip" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/flower.webp" width="49%"></picture>
</p>

<p align="center">
  <picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/lamp.avif"><img alt="A red lamp tinting a marble die beside it" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/lamp.webp" width="49%"></picture>
  <picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/paint.avif"><img alt="Metallic car paint, brushed metal, and carbon fiber side by side" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/paint.webp" width="49%"></picture>
</p>

Write your own materials in GLSL with [`.fmat` files](https://fscene.dev/guides/custom-materials/), which compile for every platform and hot reload as you edit.

## Quick start

Add the package and set up its asset pipeline.

```sh
flutter pub add flutter_scene vector_math
dart run flutter_scene:init
```

Paste this into `lib/main.dart`. It is a whole app, a gold ring lit by the sky behind it.

```dart
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

void main() {
  runApp(
    WidgetsApp(
      color: const Color(0xff10141c),
      builder: (context, _) => const FirstScene(),
    ),
  );
}

class FirstScene extends StatefulWidget {
  const FirstScene({super.key});

  @override
  State<FirstScene> createState() => _FirstSceneState();
}

class _FirstSceneState extends State<FirstScene> {
  // The sky is drawn behind the scene and lights it.
  final sky = PhysicalSkySource()..sunDirection = vm.Vector3(0.6, 0.25, 0.5);
  late final scene = Scene()
    ..skybox = Skybox(sky)
    ..skyEnvironment = SkyEnvironment(sky);

  final gold = PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(1.0, 0.71, 0.29, 1.0)
    ..metallicFactor = 1.0
    ..roughnessFactor = 0.2;

  @override
  Widget build(BuildContext context) {
    return SceneView(
      scene,
      cameraBuilder: (elapsed) {
        final angle = elapsed.inMilliseconds / 2000;
        return PerspectiveCamera(
          position: vm.Vector3(sin(angle) * 3, 0.3, cos(angle) * 3),
        );
      },
      children: [
        SceneMesh(
          geometry: TorusGeometry(),
          material: gold,
          rotation: vm.Quaternion.axisAngle(vm.Vector3(1, 0, 0), 1),
        ),
      ],
    );
  }
}
```

Then run it. Native platforms need Flutter GPU [turned on](#enable-flutter-gpu), and the web needs nothing.

```sh
flutter run --enable-flutter-gpu   # iOS, Android, macOS, Windows, Linux
flutter run -d chrome              # web
```

To load your own model, drop it under `assets/` and use its path. The build converts it to a format that loads fast, and a hot reload picks up your edits.

```dart
scene.add(await loadScene('assets/level.glb'));
```

To start from a complete game instead, run `dart run flutter_scene:init --template stacker` (or `runner`, or `arena`). Each has its own drawn, animated interface and three quality tiers that scale it from a weak GPU to a strong one. The games ship in the `flutter_scene_starters` package, which `init` fetches for you.

[Your first scene](https://fscene.dev/getting-started/your-first-scene/) goes on from here, and the [guides](https://fscene.dev/guides/) cover each part of the engine with live demos.

## Built for Flutter

A scene is a widget. Describe it in `build()` like the rest of your UI, or drive a scene graph directly. Put [live Flutter widgets](https://fscene.dev/guides/widgets/) on 3D surfaces, expose objects to screen readers, and draw 2D sprites, shapes, and text in the same frame.

<p align="center"><picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/canvas.avif"><img alt="Ribbons of 2D text and shapes refracted through a glass sphere" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/canvas.webp" width="100%"></picture></p>

## A scene editor, and tools for agents

The [Flutter Scene Editor](https://fscene.dev/editor/) is a desktop app for building scenes by hand. It includes an MCP server, so a coding agent can edit the same scene you have open.

<p align="center"><picture><source type="image/avif" srcset="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/editor.avif"><img alt="Lighting a street scene in the Flutter Scene Editor" src="https://raw.githubusercontent.com/bdero/flutter_scene_media/main/readme/editor.webp" width="100%"></picture></p>

The package also ships skills that teach coding assistants to write good Scene code. `init` offers to install them, and `dart run flutter_scene:skills` updates them.

`dart run flutter_scene:dev` lets a script or an agent see a running app and drive it. It captures frames, reads and edits the live scene, steps time, sends input and forces a quality tier, from the command line or as MCP tools. See [dev_tools.md](https://github.com/bdero/flutter_scene/blob/master/doc/dev_tools.md).

## Packages

`flutter_scene` holds the engine. Add the others when you need them.

| Package | What it adds |
| --- | --- |
| [`flutter_scene_rapier`](https://pub.dev/packages/flutter_scene_rapier) | Physics with Rapier, on native platforms and the web |
| [`flutter_scene_box3d`](https://pub.dev/packages/flutter_scene_box3d) | Physics with box3d |
| [`flutter_scene_soloud`](https://pub.dev/packages/flutter_scene_soloud) | Positional audio with SoLoud |
| [`flutter_scene_fmod`](https://pub.dev/packages/flutter_scene_fmod) | Audio with FMOD Studio |
| [`flutter_scene_input`](https://pub.dev/packages/flutter_scene_input) | Rebindable keyboard, mouse, and gamepad input |
| [`flutter_scene_net`](https://pub.dev/packages/flutter_scene_net) | Multiplayer, with networked objects as scene nodes |
| [`flutter_scene_svg`](https://pub.dev/packages/flutter_scene_svg) | SVG drawings on the 2D canvas |
| [`flutter_scene_xr`](https://pub.dev/packages/flutter_scene_xr) | Headset support through WebXR, in preview |

## Platforms

| iOS | Android | macOS | Windows | Linux | Web |
| :---: | :---: | :---: | :---: | :---: | :---: |
| ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

Scene needs Flutter 3.47.6 or newer, on the stable channel. Native platforms render through [Flutter GPU](https://github.com/flutter/flutter/blob/main/docs/engine/impeller/Flutter-GPU.md). The web uses a WebGL2 backend that comes with the package and works with both the CanvasKit and Skwasm renderers.

### Enable Flutter GPU

`--enable-flutter-gpu` covers `flutter run`. To turn it on for good, including in the app you ship, edit one file per platform.

On **iOS** and **macOS**, in `Runner/Info.plist`, inside the top-level `<dict>`

```xml
<key>FLTEnableFlutterGPU</key>
<true/>
```

On **Android**, in `android/app/src/main/AndroidManifest.xml`, inside `<application>`

```xml
<meta-data
    android:name="io.flutter.embedding.android.EnableFlutterGPU"
    android:value="true" />
```

On **Windows**, in `windows/runner/main.cpp`, after `project` is created

```cpp
project.set_enable_flutter_gpu(true);
```

On **Linux**, in `linux/runner/my_application.cc`, after `project` is created

```c
fl_dart_project_set_enable_flutter_gpu(project, TRUE);
```

## Built with Scene

- [Dashsurfers](https://github.com/bdero/dashsurfers), an endless runner with physics and particles.
- [Dashmap](https://github.com/bdero/dashmap), a 3D world map with streaming terrain and buildings.
- [Dashcraft](https://github.com/bdero/dashcraft), a voxel building game.
- The [examples app](https://github.com/bdero/flutter_scene/tree/master/examples/flutter_app), with about 50 small demos to copy from.

## All features

<details>
<summary>Show the full list</summary>

#### Rendering

- Physically based materials with clearcoat, sheen, anisotropy, and transmission, lit by image-based lighting (prefiltered radiance plus spherical-harmonic diffuse), with a built-in procedural studio environment so an imported model looks good with zero lighting setup.
- Sky materials with live IBL rebaking, HDR/EXR environment import, smooth environment cross-fades, and parallax-corrected reflection probes.
- Directional, point, spot, and rect area lights, shaded through per-view froxel clustering so a scene scales to many lights, with light channels to control what each light touches.
- Shadows from directional, spot, and point lights. Cascaded directional shadows with percentage-closer soft shadows and screen-space contact shadows, cube-face point shadows, cached shadow tiles for static geometry, and alpha-masked casters.
- Global illumination from a world-space irradiance probe field with probe visibility and offline or progressive baking, plus screen-space indirect light and ground-truth ambient occlusion.
- A full post-processing stack, with HDR tone mapping, physical camera exposure, automatic eye adaptation, bloom with lens flares, fog, god rays, screen-space reflections, depth of field with bokeh, film-look color grading from `.cube` LUTs, chromatic aberration, and radial screen distortion.
- Anti-aliasing with FXAA, SMAA, and temporal anti-aliasing, geometric specular anti-aliasing, and resolution scaling.
- Projected box decals, 3D Gaussian splatting from PLY, `.splat`, SPZ, SOG and glTF captures, point clouds of millions of points with eye-dome lighting, GPU picking of both, instanced rendering, automatic geometry LODs, mesh chunking at import, and an allocation-light frame loop.
- A particle system driven by configurable emitter and behavior modules.
- Terrain with sculpting and painting, up to 32 textured layers, continuous level of detail, holes, colliders, and automatic foliage.

#### Materials and shaders

- A custom-material workflow (`.fmat`) covering fragment, vertex, and sky stages, with per-instance attributes, engine inputs, and shader hot reload.
- Per-frame scene inputs for custom shaders, including scene depth, world position, and shadow data, plus a depth-aware and shadow-aware custom post-pass API.
- Barycentric wireframe helpers and a noise library with matched CPU and GPU implementations.

#### Assets and animation

- glTF (`.glb` and multi-buffer `.gltf`) import at runtime, or pre-converted at build time into the engine's `.fsceneb` format through build hooks, loaded by source path. Sparse accessors, `KHR_materials_variants` with instant switching, and `KHR_texture_basisu`.
- The `.fscene`/`.fsceneb` scene description format, human-readable as text and fast to load as binary, with prefabs and declarative components.
- KTX2 compressed textures with full mip chains, `.fstex` texture builds, standard ETC1S (Basis Universal) texture builds and transcoding, and HDR/EXR environment decoding.
- Skinned meshes, morph targets, and an animation system that scales from one clip to graphs with blend spaces and state machines, plus retargeting, IK, and timelines that play by time or by scroll ([animation.md](https://github.com/bdero/flutter_scene/blob/master/doc/animation.md)).
- Hot reload for models, shaders, textures, environments, and scene documents.

#### App integration

- A `SceneView` widget with both an imperative scene-graph API and a fully declarative widget API (`SceneNode`, `SceneMesh`, and `SceneModel` with async loading placeholders).
- Orbit, fly, and follow camera controllers, raycast picking, and interactive Flutter widgets embedded on 3D surfaces.
- A gameplay kit (`package:flutter_scene/kit.dart`) with a camera boom, character controller, day/night cycle, water surface, audio, pooling, and debug components.
- Screen-reader accessibility, exposing scene content through Flutter semantics.
- Render-target control, split-screen and multi-view layouts, synchronous frame capture as `ui.Image`, and platform textures (video, camera preview) as material inputs.
- Geometry readback, procedural geometry builders with derivation operations, and a GPU memory report with explicit release.
- A `ModelViewer` widget that shows one model with no setup, with orbit, hotspots and capture ([model_viewer.md](https://github.com/bdero/flutter_scene/blob/master/doc/model_viewer.md)).
- Quality tiers and adaptive scaling (`Scene.renderQuality`) that hold a frame rate on weak GPUs and use the headroom on strong ones.
- Three starter games from `dart run flutter_scene:init --template <name>`, and `dart run flutter_scene:dev` to see and drive a running app.
- Agent skills that teach coding assistants idiomatic Scene, installed by `dart run flutter_scene:init`.

</details>

## FAQ

### Is it ready for production?

Companies are building products with it today, and it runs on stable Flutter. It is still before 1.0, so a minor release can change an API, and the [changelog](https://github.com/bdero/flutter_scene/blob/master/packages/flutter_scene/CHANGELOG.md) lists every change.

### Can I load a model my users provide?

Yes. `Node.fromGlbAsset` and `Node.fromGlbBytes` import a `.glb` while the app runs, with no build step. For models that ship with your app, `loadScene` is faster.

### Where did Scene come from?

It began inside the Flutter engine as part of Impeller. Flutter GPU was built so that Scene could live outside the engine as an ordinary Dart package. Both come from the same engineer, who spent four years on the Flutter team, most of it building Impeller, and maintains Scene today.

## Contributing

Bug reports and pull requests are welcome on [GitHub](https://github.com/bdero/flutter_scene), and [Discord](https://discord.gg/BfGKrcheRj) is the place for questions. These commands run the examples from a clone.

```sh
flutter pub get
cd examples/flutter_app
flutter create . --platforms=macos,ios,android,linux,windows,web --project-name example_app
flutter run --enable-flutter-gpu
```

## Sponsors

Sponsors fund Scene's development. You can [sponsor on GitHub](https://github.com/sponsors/bdero) from $5 a month, and [fscene.dev/sponsors](https://fscene.dev/sponsors/) has the company tiers.

### Silver

<p><a href="https://primio.dev"><img alt="Primio" src="https://fscene.dev/sponsors/primio-badge.png" width="312"></a></p>

### Infrastructure

[Codemagic](https://codemagic.io) provides the macOS build machines, and [Argos](https://argos-ci.com) provides visual regression testing.
