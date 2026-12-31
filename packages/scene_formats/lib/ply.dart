/// PLY reader for meshes, point clouds and arbitrary element tables.
///
/// ```dart
/// import 'package:scene_formats/ply.dart';
///
/// // A triangle mesh, or a point list when the file has no faces.
/// final mesh = readPlyMesh(plyBytes);
///
/// // Or the raw columns, for properties a mesh has no slot for.
/// final file = readPly(plyBytes);
/// final vertex = file.element('vertex')!;
/// final opacity = vertex.property('opacity')?.toFloat32List();
/// ```
library;

export 'src/ply/ply_file.dart'
    show PlyElement, PlyFile, PlyFormat, PlyProperty, PlyScalarType;
export 'src/ply/ply_mesh.dart' show PlyReadOptions, plyToMeshData, readPlyMesh;
export 'src/ply/ply_reader.dart' show readPly;
export 'src/up_axis.dart' show UpAxis;
