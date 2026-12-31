# scene_formats

Mesh file format readers for the Scene engine, in pure Dart. Each format is its own library and takes bytes, so it runs on every platform including the web, and inside a build hook.

| Library | Reads |
| --- | --- |
| `package:scene_formats/obj.dart` | Wavefront OBJ, MTL |
| `package:scene_formats/stl.dart` | STL, binary and ASCII |
| `package:scene_formats/ply.dart` | PLY, ASCII and both binary byte orders |

This is a prerelease. Writers and more readers arrive in later versions.

Meshes come back as `MeshData` from `package:scene3d`, right-handed and Y-up with counter-clockwise front faces and a top-left texture origin. Files authored Z-up convert with the `sourceUpAxis` option on each reader.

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
```

## PLY

```dart
import 'package:scene_formats/ply.dart';

final file = readPly(plyBytes);
final opacity = file.element('vertex')!.property('opacity')!.values;
```

`readPly` decodes every element into typed list columns, whatever the element and property names, so point clouds and splat files read the same way as meshes.
