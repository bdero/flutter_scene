---
name: flutter_scene-idioms
version: 57
description: Write correct flutter_scene code. Use this whenever building 3D with the flutter_scene Dart/Flutter engine (rendering a scene, geometry, materials, lighting, loading a .glb model, animation, custom shaders). It corrects the wrong assumptions models carry from three.js, Godot, and Unity, and names the APIs and traps that are specific to this engine.
---

# Building with flutter_scene

flutter_scene is a realtime 3D engine for Flutter, built on Flutter GPU. It has a retained scene graph (`Scene` holds `Node`s, nodes carry a `Mesh`), physically based materials, image-based lighting, and a deep post-processing stack.

**The one thing to internalize: this is not three.js, Godot, or Unity, and the API diverges from all three in specific ways.** Most first-attempt failures come from reaching for another engine's spelling. The corrections below are the highest-value part of this skill; read them before writing code.

## Do not reach for these (they do not exist or will break the build)

- **Not the master channel.** flutter_scene runs on **Flutter 3.47.6 stable or newer**. Do not run `flutter channel master`; it resolves worse, not better.
- **Not `--enable-impeller`, not `--enable-experiment=native-assets`.** The run flag is **`--enable-flutter-gpu`** and nothing else. `--enable-experiment=native-assets` actively breaks the build on Dart 3.10+.
- **Not `package:vector_math/vector_math_64.dart`.** flutter_scene uses **`package:vector_math/vector_math.dart`**. The `_64` types are a different, incompatible `Vector3`.
- **Not `Node.fromAsset(...)`, not `loadModel(...)`.** Load a preprocessed model with **`loadScene('assets/x.glb')`** (returns `Future<Node>`), or a runtime glTF with `Node.fromGlbAsset` / `Node.fromGlbBytes`.
- **Not a hand-rolled `CustomPainter` + `Ticker`.** Display a scene with the **`SceneView`** widget; it drives the per-frame loop for you.
- **Not `node.position.set(x, y, z)`.** See transforms below.
- **Not `.model` files or `buildModels`.** The offline format is `.fsceneb`, produced by the `flutter_scene:init` build hook; you load it by source path with `loadScene`.
- **Not the removed `Environment` class.** Environment lighting is `EnvironmentMap` on `Scene.environment`.

## Setup

```sh
flutter pub add flutter_scene
dart run flutter_scene:init      # installs the build hook, sets up assets
flutter run --enable-flutter-gpu # native; add -d chrome for web
```

For a new game, `dart run flutter_scene:init --template <name>` also writes a small complete game under `lib/` to start from: `stacker` (one-tap timing), `runner` (three-lane runner) or `arena` (top-down survival). Each keeps its simulation in `lib/game.dart` with no Flutter in it, builds the scene in `lib/world.dart` (which also holds the table of what each quality tier draws), puts the widget and input in `lib/main.dart`, the settings and their storage in `lib/shell.dart`, and the whole drawn interface (type, controls, motion) in `lib/interface.dart`. Its fonts land in `assets/fonts/` with their licenses and its recordings in `assets/sounds/`, and `init` lists them in the pubspec and adds `scene_text`, `shared_preferences` and `flutter_scene_soloud`. The games come from the `flutter_scene_starters` package, which `init` downloads from pub.dev when the project does not already depend on it. `dart run flutter_scene:dev run` runs the app so the other `flutter_scene:dev` commands can capture and drive it (see the verification loop skill).

`flutter_scene:init` is required setup, not optional. Rendering is gated on `Scene.initializeStaticResources()`; until it completes the engine prints "Flutter Scene is not ready to render. Skipping frame." If that load fails (a web build that could not fetch its shader bundle, say), a `SceneView` with an `errorBuilder: (context, error, retry)` shows it and calls `retry()` when the app chooses; nothing retries on its own, and without an `errorBuilder` the view reports the error and stays on its loading widget.

## Minimal scene (this compiles as-is)

```dart
import 'package:flutter/material.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

void main() => runApp(const MaterialApp(home: CubeView()));

class CubeView extends StatefulWidget {
  const CubeView({super.key});
  @override
  State<CubeView> createState() => _CubeViewState();
}

class _CubeViewState extends State<CubeView> {
  final Scene scene = Scene();
  bool ready = false;

  @override
  void initState() {
    super.initState();
    // Geometry and materials touch the shader bundle, so build them only
    // after the engine's static resources are up.
    Scene.initializeStaticResources().then((_) {
      scene.add(Node(
        mesh: Mesh(CuboidGeometry(vm.Vector3(1, 1, 1)), PhysicallyBasedMaterial()),
      ));
      if (mounted) setState(() => ready = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!ready) return const SizedBox.expand();
    return SceneView(scene, camera: PerspectiveCamera(position: vm.Vector3(2, 2, 4)));
  }
}
```

An unset `Scene.environment` still gives image-based lighting (a default studio map is resolved at render), so a bare `PhysicallyBasedMaterial()` is lit without any light setup.

## Choosing declarative or imperative

flutter_scene has two ways to build a scene, and picking the wrong one is a structural decision that is expensive to undo later. Choose up front by what the app does, not by which reads nicer.

**Declarative (inline widgets).** Describe the scene as Flutter widgets under `SceneView.declarative(children: [...])`, using `SceneMesh`, `SceneNode`, and `SceneModel`. Flutter's own rebuild diffing keeps the rendered scene in sync with your widget state, the same way it keeps the UI in sync. Reach for this when app state maps cleanly onto a fixed set of objects on screen and nothing is simulation-like, for example a product configurator where a few `SceneMesh`es track some `setState` values.

**Imperative (retained scene graph).** Own a `Scene`, add `Node`s, attach `Component`s, and display it with `SceneView(scene, camera: ..., onTick: ...)`. Track state the way you would in another game engine. The cleanest shape is a plain Dart `Game` class that owns the `Scene` and holds the game state, with the scene build and per-frame tick routed into it, and behavior living in custom `Component`s attached to nodes that the engine runs through the component lifecycle hooks. Reach for this for anything with real simulation.

**Go imperative when** the scene has complex physics, network replication, a character walking around, or procedural generation. Any one of these means imperative.
**Stay declarative when** state maps directly to a fixed set of shown objects and nothing ticks or simulates.

The two interoperate. A mostly-declarative scene can drop to an imperative node where it needs one, and an imperative scene can mount declarative subtrees. See `references/architecture.md` for the `Game`-class pattern, component-driven nodes, and the hybrid seam.

## The API shape (where it diverges from what you expect)

**Transforms.** `Node` has `position`, `rotation` (a `Quaternion`), and `scale`, but they are whole-value get/set, not the mutable spelling other engines use. Assign the whole vector (`node.position = vm.Vector3(0, 1, 0)` or `node.position += ...`). The getters return copies, so `node.position.x = 5` does nothing and throws in debug. For a raw matrix edit use `node.localTransform = matrix` or `node.mutateLocalTransform((m) => m.translateByVector3(...))`; a bare in-place edit of `node.localTransform` never moves the node, because the cache is not told. `node.forward`, `node.right`, and `node.up` return the node's unit world-space basis axes (`-Z`, `+X`, `+Y`), and `node.lookAt(target)` or `node.lookAtFrom(eye, target)` aims local `-Z` at `target`; pass `modelFront: true` to aim local `+Z`, the side glTF models face, so an imported character turns toward the target instead of showing its back.

**Geometry.** Ten built-in primitives (`CuboidGeometry`, `SphereGeometry`, `IcosphereGeometry`, `CylinderGeometry` with separate top/bottom radii so cones are free, `CapsuleGeometry`, `TorusGeometry`, `PlaneGeometry`, `DiscGeometry`, `RingGeometry`, `WedgeGeometry`), plus swept geometry (`ExtrudeGeometry`, `TubeGeometry`, `RibbonGeometry`), lines (`PolylineGeometry`), solid lettering (`TextGeometry.extrude` for a whole `TextLayout` as one mesh, `TextGeometry.extrudeGlyphs` for a mesh and position per letter to animate, with `TextBevel` for the edge), and `GeometryBuilder`/`MeshData` for custom meshes. Do not hand-pack a `ByteData` vertex buffer before checking these, and do not triangulate glyph outlines yourself, which loses the holes in letters.

**Materials.** `PhysicallyBasedMaterial` (base color, metallic, roughness, normal, emissive, plus clearcoat/sheen/transmission/etc., each of which the material's `definition` must list, see `references/what-exists.md`), `UnlitMaterial`, `ShaderMaterial` for custom shaders. Texture slots take a `TextureSource` (from `loadTexture(path)`), not a raw `gpu.Texture`.

**Camera and coordinate basis.** `PerspectiveCamera(position: ..., target: ...)`, or `OrthographicCamera(position: ..., target: ..., projection: OrthographicProjection(size: OrthographicSize.height(12)))` for isometric, top-down, and pixel-art views. Every depth effect works under both. Prefer attaching `OrbitCameraController`, `FollowCameraController`, or `FlyCameraController` to a camera node (driven with the `CameraControls` widget) over hand-rolling spherical camera math. World space is **right-handed (`+X` right, `+Y` up, `+Z` out of the screen toward the viewer, `-Z` forward)**.
- Default camera placement sits on the `+Z` side (`(0, 0, 5)`) looking along `-Z` at the origin, where world `+X` points screen-right.
- Read `camera.right`, `camera.horizontalRight`, `camera.horizontalForward`, or `node.right` (or compute `forward.cross(up).normalized()`) for camera-relative movement and panning.

**Sections and large scenes.** To cut a model open, set `scene.clipPlanes` (up to six `Plane`s, the side a normal points at is kept) or `scene.sectionBox = SectionBox(center: ..., halfExtents: ...)`, and `scene.sectionCapMaterial` to fill the cut faces of closed meshes. Do not write a discard shader for it; the built-in cut also reaches shadows, depth effects, outlines and `scene.raycast`. `SceneMesh(edges: MeshEdges())` traces a mesh's crease edges. Do not merge still meshes by hand or hide what walls cover; meshes that hold still are batched on their own when they share a material, and a view skips what its large opaque meshes hide.

## What you are probably underestimating (it is all here)

Models trained on older or thinner information assume flutter_scene has no lighting, no shadows, and no post-processing. It has all of it. Before hand-rolling any of these, know they exist: **directional/point/spot/area lights, shadows (PCSS, contact shadows), GTAO ambient occlusion, screen-space reflections, parallax-corrected reflection probes, SSGI, an irradiance probe field (screen-space or compute ray-traced), depth of field, motion blur, god rays, fog, auto exposure, LUT color grading, bloom, lens flares, MSAA/SMAA/FXAA, tone mapping, instancing, LOD, toon and matcap materials, stylized post effects (pixelation, halftone, glitch, edge lines, scanlines, scene transitions), order-independent transparency.** See `references/what-exists.md` for the full surface with the class names.

Low-end and GLES-class GPUs (Raspberry Pi, web, integrated Linux) get a budget, not a different engine: `scene.renderQuality.tier` (`RenderQualityTier.low`, `medium`, `high`; null picks the platform default) decides what `AntiAliasingMode.auto` and the scene color capture budget resolve to, and `scene.renderQuality.adaptive = true` lowers the render scale and then the tier from measured frame periods when frames overrun `targetFrameRate`. Transmissive (glass) materials are the expensive thing on such devices; `scene.sceneColorCaptureBatches = 1` makes them all share one capture. On the weakest GPUs the lit fragment shader itself is the cost, more than geometry or shadow maps, so a game's low tier should draw with `UnlitMaterial`, shading baked into color and shadows drawn on the ground from a `CanvasLayer`. Listen to `scene.renderQuality.changes` and rebuild the look from `effectiveTier`.

## Animation, from one clip to a character

- **One clip** is `model.createAnimationClip(model.findAnimationByName('Walk')!)..loop = true..play()`. Change to another with `walk.crossFadeTo(run)`.
- **A character** is an `AnimationGraph`. Typed parameters go in, a blend space by speed and a state machine sit inside, and game code only sets `speed.value` and calls `jump.fire()`.
- **Feet, hands and heads** are fixed up after the animation by `TwoBoneIkComponent` and `LookAtComponent`, never by setting bones in `onTick`.
- **A camera move, a product reveal or a scroll story** is a `SceneTimeline` played by a `SequenceDirectorComponent`, with a `clock` when something other than time should drive it.
- **When it plays the wrong thing,** `dart run flutter_scene:dev animation` prints every clip's weight, each machine's state, and which conditions hold for each way out.

## Assets in and out

- **glTF is the native format.** `Node.fromGlbBytes` at run time, `loadScene('assets/model.glb')` for one cooked by `buildScenes`. GPU instancing, AVIF and WebP textures, Draco, meshopt, KTX2, punctual lights, material variants and the physical material extensions all import.
- **OBJ, STL and PLY come through `package:scene_formats`** (`readObj`, `readStl`, `readPlyMesh`), each returning `MeshData` for `MeshGeometry.fromMeshData`. Do not write a parser.
- **FBX and USD have no runtime reader.** Run `dart run flutter_scene:convert assets/model.fbx` (needs Blender 5.0 or newer), commit the `.glb` it writes beside the source, and load with `loadScene('assets/model.fbx')`.
- **Export exists.** `package:flutter_scene/export.dart` has `exportNodeToGlb(node)` and `exportGlb(document)`. `scene_formats` adds `writeUsdz` and `writeSceneStl`.
- **Loads cancel and report progress.** Pass `cancelToken: LoadCancelToken()` and `onProgress:` to `loadScene` or `Node.fromGlbBytes`. A cancelled load throws `LoadCancelledException`, so catch it. `SceneModel` cancels by itself when it unmounts and takes `onProgress`.
- **On the web, call `await enableDecodeWorkers()` at startup** after serving the script from `dart run flutter_scene:decode_worker`, so a large model does not stall frames. It returns false and changes nothing when the script is absent.

## Traps that fail silently (wrong pixels, no error)

- **Custom `ShaderMaterial` output is linear HDR premultiplied by alpha.** No tone mapping or gamma in your shader; the `ResolvePass` applies exposure, tone mapping, and the display transform. Linearize sRGB texture samples yourself. See `doc/materials.md`.
- **Flutter colors are sRGB, engine color fields are linear.** Assigning a `Color`'s channels (or `vector_math`'s `Colors.*`) to `baseColorFactor`, `emissiveFactor`, a light's or fog's `color` washes out midtones. Use `material.setBaseColor(color.toRgba())`, `setEmissiveColor`, `light.setColor`, `fog.setColor` (each takes an `Rgba`, which `Color.toRgba()` gives), or `color.toLinearRgba()`/`toLinearRgb()`. Even then the default `pbrNeutral` tone curve moves unlit colors (white lands at 240). For flat content that must match widgets, set `scene.toneMapping = ToneMappingMode.linear`; to keep the curve for the rest of the scene, set `displayReferred = true` on those `UnlitMaterial`s instead (costs an extra layer and pass).
- **Never hand-roll a per-triangle winding flip to fix glTF orientation.** The importers handle the coordinate conversion; a manual flip leaves normals and IBL wrong.
- **Do not emit a vertex buffer at the wrong stride.** Unskinned is 72 bytes/vertex, skinned is 104; the attribute order is fixed. Use `GeometryBuilder`, do not guess the layout.
- **Surfaces that share a plane flicker as the camera moves (z-fighting), and one screenshot can look fine.**
  - Never let two different-looking faces overlap in one plane. Repeated pieces abut (a piece's length equals its spacing), perpendicular runs meet at a corner post, and flat patches at one height never overlap. No depth setting fixes an exact overlap.
  - An overlay that lies on a surface (a sign or screen on a wall, road paint, a decal quad, a rug) gets `material.depthLayer = 1` and wins at any distance; an overlay on that overlay gets 2. Place it flush or a few millimetres off, not at a guessed gap.
  - Leave the camera's near plane at its default unless geometry clips. The engine fits the plane it rasterizes with to visible content every frame.
  - Prove it in motion. `await scene.probeDepthConflicts()` names every pair of nodes that trades pixels from a camera; drive its `conflicts` to empty. `scene.debug.overlays.add(DebugOverlay.depthConflicts)` marks fights live in magenta, and debug builds print overlapping coplanar faces once the scene holds still.
- **When pixels look wrong, look at the surface before guessing.** `scene.debug.view = const DebugView(channel: SurfaceDebugChannel.roughness)` (or `uv0`, `worldNormal`, `baseColor`, `validation`, any `SurfaceDebugChannel`) replaces the lit result with that value on every material, `scene.debug.split = 0.5` compares it against the lit half, `scene.debug.overlays.add(DebugOverlay.wireframe)` traces the mesh, and `node.debugView = DebugView.none` excludes a subtree. The material channels need the views compiled in, which costs shader build time, so they are off by default: set `hooks: user_defines: flutter_scene: debug_views: true` in the app's pubspec (the workspace root's in a pub workspace), plus `flutter_scene_debug_views: true` under the app's own name if its hook calls `buildMaterials` or `buildEngineAssets`, and rebuild. Without it only the geometry and identity channels draw, and the app prints how to turn them on. A `.fmat` shows any intermediate through `material.debug` and the `custom` channel.

## More depth

- `references/architecture.md` for the declarative-vs-imperative choice in depth, the `Game`-class pattern, component-driven nodes, and hybrid interop.
- `references/what-exists.md` for the full API surface (the false-absence fix).
- `references/traps.md` for the complete silent-failure list.
- `references/depth-and-layering.md` for why surfaces fight, a catalog of the overlaps generated content makes, and how to find and fix them.
- The repo's `doc/materials.md` for the custom-shader contract.

## Keeping this skill current

This skill ships inside the flutter_scene package, so upgrading flutter_scene can carry a newer revision of it than the copy installed in the project. To check, run:

```sh
dart run flutter_scene:skills --check
```

It reports the installed and bundled skill versions and exits non-zero when an update is available. If the installed flutter_scene ships a newer skill than what is installed, tell the user, since they are working against out-of-date guidance, and offer to update it with `dart run flutter_scene:skills` (which touches only the skill, not their build hook or pubspec). Worth a check when you start substantial flutter_scene work or when the user mentions upgrading the package.