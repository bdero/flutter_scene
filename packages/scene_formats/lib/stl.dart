/// STL reader, binary and ASCII.
///
/// ```dart
/// import 'package:scene_formats/stl.dart';
///
/// final mesh = readStl(
///   stlBytes,
///   options: const StlReadOptions(sourceUpAxis: UpAxis.z),
/// );
/// ```
library;

export 'src/stl/stl_reader.dart' show StlReadOptions, readStl;
export 'src/up_axis.dart' show UpAxis;
