# scene_formats

Mesh file format readers and writers for the Scene engine, in pure Dart. Each format is its own library, takes bytes and returns a `MeshData` from `package:scene_3d`, so it runs on every platform including the web, and inside a build hook.

| Library | Reads | Writes |
| --- | --- | --- |
| `package:scene_formats/obj.dart` | Wavefront OBJ, MTL | |
| `package:scene_formats/stl.dart` | STL, binary and ASCII | STL, binary and ASCII |
| `package:scene_formats/ply.dart` | PLY, ASCII and both binary byte orders | |
| `package:scene_formats/usdz.dart` | | USDZ |
| `package:scene_formats/point_cloud.dart` | PLY, PCD, XYZ and LAS point clouds | |

Meshes come back right-handed and Y-up with counter-clockwise front faces and a top-left texture origin. Files authored Z-up convert with the `sourceUpAxis` option on each reader.

## OBJ

```dart
import 'package:scene_formats/obj.dart';

final model = readObj(objBytes);
final materials = readMtl(mtlBytes);
for (final mesh in model.meshes) {
  final material = materials[mesh.materialName];
  // mesh.data is an indexed triangle list.
}
```

`readObj` gives one mesh per material within each object or group, and `model.merged()` joins them into one. Materials are plain data, colors, scalars and texture file names.

## STL

```dart
import 'package:scene_formats/stl.dart';

final mesh = readStl(
  stlBytes,
  options: const StlReadOptions(sourceUpAxis: UpAxis.z, weld: true),
);
final bytes = writeStlBinary(mesh, targetUpAxis: UpAxis.z);
```

`readStl` tells binary from ASCII by content. `writeStlBinaryParts` and `writeStlAsciiParts` write several meshes, each with its own transform, as one solid.

## PLY

```dart
import 'package:scene_formats/ply.dart';

// A triangle mesh, or a point list when the file has no faces.
final mesh = readPlyMesh(plyBytes);

// The raw columns, for properties a mesh has no slot for.
final file = readPly(plyBytes);
final opacity = file.element('vertex')!.property('opacity')!.values;
```

`readPly` decodes every element into typed list columns, whatever the element and property names, so point clouds and splat files read the same way as meshes.

## USDZ

```dart
import 'package:scene_formats/usdz.dart';

final usdz = writeUsdz(document);
```

`writeUsdz` takes a `SceneDocument` and writes a package an augmented reality viewer on a phone opens, with each mesh at its world transform and a preview surface material with its textures. Animation is not written. `writeSceneStl` in `stl.dart` writes the same scene as one solid.

A document comes from `importGlbToSceneDocument` in `package:scene_3d/export.dart`, or from a live node graph through `serializeSceneForExport`.

## Point clouds

```dart
import 'package:scene_formats/point_cloud.dart';

final loaded = await loadPointCloud(
  bytes,
  options: const PointCloudReadOptions(
    maxPoints: 5000000,
    sourceUpAxis: UpAxis.z,
  ),
);
scene.add(Node()..addComponent(PointsComponent(loaded.cloud)));
```

`readPointCloud` sniffs the format and returns positions, 8-bit colors and intensity as a `PointCloudData`, and `loadPointCloud` also sorts them into the chunks a `PointsComponent` uploads a few a frame and draws under its point budget. There is a reader for each format too.

| Format | Read by | Notes |
| --- | --- | --- |
| PLY | `readPlyPointCloud` | The `vertex` element of an ASCII or binary file |
| PCD | `readPcdPointCloud` | `ascii`, `binary` and `binary_compressed`, unmeasured points dropped |
| XYZ | `readXyzPointCloud` | Text with a point a line, optional intensity and color columns |
| LAS | `readLasPointCloud` | Versions 1.0 to 1.4, point formats 0 to 10. Compressed LAZ is refused by name |

`maxPoints` is the budget. A file with more points is read at an even stride, so what is kept still covers the whole cloud. Positions are recentered in double precision before they narrow to floats, since survey coordinates run to millions of meters, and `PointCloudData.originX`, `originY` and `originZ` say what was taken off.

## Other formats

FBX and USD have no reader here. The engine's convert command turns them into a format it loads, offline.
