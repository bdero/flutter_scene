/// PLY reader for meshes, point clouds and arbitrary element tables.
///
/// ```dart
/// import 'package:scene_formats/ply.dart';
///
/// final file = readPly(plyBytes);
/// final vertex = file.element('vertex')!;
/// final x = vertex.property('x')?.toFloat32List();
/// final opacity = vertex.property('opacity')?.toFloat32List();
/// ```
library;

export 'src/ply/ply_file.dart'
    show PlyElement, PlyFile, PlyFormat, PlyProperty, PlyScalarType;
export 'src/ply/ply_reader.dart' show readPly;
