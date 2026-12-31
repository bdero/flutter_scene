# Assets in and out

How models get into a scene from formats other than glTF, how a scene gets back out as a file, and how to keep a large load from stalling the app.

## What reads what

| Format | How it loads |
| --- | --- |
| glTF 2.0 (`.glb`, `.gltf`) | Read directly, at run time with `Node.fromGlbBytes` and at build time by `buildScenes`. |
| OBJ, STL, PLY | Read by `package:scene_formats`, one library a format, into a `MeshData`. |
| FBX, USD (`.usd`, `.usda`, `.usdc`, `.usdz`) | Converted to `.glb` offline, then loaded like any glTF file. |

The glTF importer reads the core format and these extensions: `KHR_materials_*` (anisotropy, clearcoat, diffuse transmission, dispersion, emissive strength, ior, iridescence, sheen, specular, transmission, unlit, variants, volume), the legacy `KHR_materials_pbrSpecularGlossiness`, `KHR_texture_transform`, `KHR_texture_basisu`, `EXT_texture_webp`, `EXT_texture_avif`, `KHR_lights_punctual`, `EXT_lights_image_based`, `KHR_node_visibility`, `KHR_animation_pointer`, `EXT_mesh_gpu_instancing`, `KHR_mesh_quantization`, `EXT_meshopt_compression`, `KHR_draco_mesh_compression`, and the `OMI_physics_*` pair.

An instanced node (`EXT_mesh_gpu_instancing`) becomes one `InstancedMesh` a primitive. AVIF decodes with the platform's codec at run time, and falls back to the texture's other image where the platform has none, which is also what the build does. A specular-glossiness material is restated as a dielectric with a specular layer, with its roughness texture derived from the glossiness alpha.

## OBJ, STL and PLY

```dart
import 'package:scene_formats/obj.dart';
import 'package:scene_formats/ply.dart';
import 'package:scene_formats/stl.dart';

final part = MeshGeometry.fromMeshData(
  readStl(bytes, options: const StlReadOptions(sourceUpAxis: UpAxis.z)),
);
final scan = readPlyMesh(plyBytes);   // a point list when the file has no faces
final model = readObj(objBytes);      // one mesh a material
```

Each reader takes bytes and returns `MeshData`, with no `dart:io`, so it runs on the web and inside a build hook. `readPly` returns the raw typed columns of every element, for properties a mesh has no slot for.

## FBX and USD

Neither format is parsed by the engine. A source is converted once to a `.glb` that sits beside it and is committed with it:

```sh
dart run flutter_scene:convert assets/robot.fbx
```

That needs Blender 5.0 or newer, found on the path, in its usual install place, or through `FLUTTER_SCENE_BLENDER`. The `.glb` is stamped with the hash of the source it came from, so `dart run flutter_scene:convert --check assets/robot.fbx` tells a continuous integration run whether the pair still agree.

`buildScenes` discovers the source and builds from the `.glb`, and the app loads it by the source's own path:

```dart
final robot = await loadScene('assets/robot.fbx');
```

When the `.glb` is missing or was converted from an earlier version of the source, the build converts the source itself where it finds Blender, without touching the project, and otherwise fails naming the file and both fixes. It never builds from a stale conversion.

## Writing a scene out

```dart
import 'package:flutter_scene/export.dart';

// A live node graph, an imported model or one built in code.
final Uint8List glb = await exportNodeToGlb(model);

// Or a document, with no renderer involved.
final document = importGlbToSceneDocument(sourceBytes);
final Uint8List copy = exportGlb(document);
```

The file carries nodes, meshes, skins, morph targets, animations, materials and textures, and every extension the importer reads back. Importing it gives the same scene. Content glTF has no form for (custom shader materials, cameras, physics, the stage's render settings) is left out and named through `onWarning`.

`exportNodeToGlb` treats its node like a loaded model's root, writing the children as the file's root nodes. Pass `includeRoot: true` to write an arbitrary subtree with its own transform. Geometry must be readable, which holds for imported models and meshes built from arrays.

For other formats, `package:scene_formats` writes a document as USDZ, for an augmented reality viewer on a phone, and as STL, for a slicer:

```dart
import 'package:scene_formats/stl.dart';
import 'package:scene_formats/usdz.dart';

final usdz = writeUsdz(document);
final stl = writeSceneStl(document, targetUpAxis: UpAxis.z);
```

Both write the scene as it stands, with no animation. A writer for another format starts from `flattenSceneMeshes(document)`, which lists every drawn primitive with its world transform, mesh data and a plain material.

## Cancelling a load and showing progress

```dart
final token = LoadCancelToken();
final model = Node.fromGlbBytes(
  bytes,
  cancelToken: token,
  onProgress: (progress) => bar.value = progress.fraction,
);
// When the screen closes first.
token.cancel();
```

A cancelled load completes with a `LoadCancelledException` and skips the textures it had not decoded yet. `loadScene`, `Node.fromGlbAsset` and `Node.fromGltfBytes` take the same two arguments. `LoadProgress.stage` names the step (`reading`, `geometry`, `textures`, `materials`, `building`), and `fraction` only moves forward.

A `SceneModel` widget needs no token. Its import stops when the last widget showing the model is removed or given another source, and it reports through `onProgress`. A custom `SceneModelSource` reads `LoadCancelToken.current` to stop work of its own, a download say, and calls `reportLoadProgress` for it.

## Keeping decode work off the web's main thread

Natively the engine packs meshes and decodes textures on isolates. A web page has one thread, so a large model can hold up frames while it loads. A pool of web workers takes that work:

```sh
dart run flutter_scene:decode_worker --output web/decode_worker.dart.js
```

```dart
await enableDecodeWorkers();   // once, at startup
```

The script is served beside the page and fetched only by that call. Workers then parse and pack glTF meshes, decode Draco and meshopt data, transcode KTX2 textures and decode splat files. When the script is missing or workers are forbidden, the call completes with false and everything runs as it did before.
