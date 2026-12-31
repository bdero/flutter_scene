/// Wavefront OBJ and MTL readers.
///
/// ```dart
/// import 'package:scene_formats/obj.dart';
///
/// final model = readObj(objBytes);
/// for (final mesh in model.meshes) {
///   print('${mesh.name} ${mesh.materialName} ${mesh.data.triangleCount}');
/// }
/// final materials = readMtl(mtlBytes);
/// final everything = model.merged();
/// ```
library;

export 'src/obj/mtl_reader.dart' show ObjMaterial, readMtl;
export 'src/obj/obj_reader.dart'
    show ObjMesh, ObjModel, ObjReadOptions, readObj;
export 'src/up_axis.dart' show UpAxis;
