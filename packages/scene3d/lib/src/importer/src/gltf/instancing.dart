import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'accessor.dart';
import 'types.dart';

/// The instance transforms of an `EXT_mesh_gpu_instancing` node, as
/// column-major matrices, 16 floats each, relative to the node.
///
/// The instance count is the shortest attribute's, since the extension
/// requires them to agree. Returns an empty list when no attribute is set.
Float32List readGltfInstanceMatrices(
  GltfMeshInstancing instancing,
  List<GltfAccessor> accessors,
  List<GltfBufferView> bufferViews,
  Uint8List bufferData,
) {
  Float32List? read(int? index, int components) {
    if (index == null || index < 0 || index >= accessors.length) return null;
    final accessor = accessors[index];
    if (accessor.type.componentCount != components) return null;
    return readAccessorAsFloat32(accessor, bufferViews, bufferData);
  }

  final translations = read(instancing.translation, 3);
  final rotations = read(instancing.rotation, 4);
  final scales = read(instancing.scale, 3);
  int? count;
  void limit(Float32List? values, int components) {
    if (values == null) return;
    final n = values.length ~/ components;
    count = count == null || n < count! ? n : count;
  }

  limit(translations, 3);
  limit(rotations, 4);
  limit(scales, 3);
  final instances = count ?? 0;
  final out = Float32List(instances * 16);
  final translation = Vector3.zero();
  final rotation = Quaternion.identity();
  final scale = Vector3.all(1);
  final matrix = Matrix4.zero();
  for (var i = 0; i < instances; i++) {
    if (translations != null) {
      translation.setValues(
        translations[i * 3],
        translations[i * 3 + 1],
        translations[i * 3 + 2],
      );
    }
    if (rotations != null) {
      rotation
        ..setValues(
          rotations[i * 4],
          rotations[i * 4 + 1],
          rotations[i * 4 + 2],
          rotations[i * 4 + 3],
        )
        ..normalize();
    }
    if (scales != null) {
      scale.setValues(scales[i * 3], scales[i * 3 + 1], scales[i * 3 + 2]);
    }
    matrix.setFromTranslationRotationScale(translation, rotation, scale);
    out.setAll(i * 16, matrix.storage);
  }
  return out;
}
