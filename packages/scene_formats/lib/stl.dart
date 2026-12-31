/// STL reader and writers, binary and ASCII.
///
/// ```dart
/// import 'package:scene_formats/stl.dart';
///
/// final mesh = readStl(
///   stlBytes,
///   options: const StlReadOptions(sourceUpAxis: UpAxis.z),
/// );
/// final binary = writeStlBinary(mesh, targetUpAxis: UpAxis.z);
/// final text = writeStlAscii(mesh, name: 'part');
///
/// // A whole scene as one solid, ready for a slicer.
/// final print = writeSceneStl(document, targetUpAxis: UpAxis.z);
/// ```
library;

export 'src/stl/stl_reader.dart' show StlReadOptions, readStl;
export 'src/stl/stl_scene.dart' show writeSceneStl;
export 'src/stl/stl_writer.dart'
    show
        StlPart,
        writeStlAscii,
        writeStlAsciiParts,
        writeStlBinary,
        writeStlBinaryParts;
export 'src/up_axis.dart' show UpAxis;
