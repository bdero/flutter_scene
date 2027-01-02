import 'dart:typed_data';

import 'package:scene/scene.dart' show SceneDocument, sceneLog;
import 'package:scene_3d/export.dart';
import 'package:scene_3d/gpu.dart' show PrimitiveType;

import '../up_axis.dart';
import 'stl_writer.dart';

/// Writes every triangle [document] draws as one binary STL solid, each
/// mesh placed by its world transform.
///
/// The scene is written as it stands, a skinned mesh in the pose its nodes
/// hold. STL carries triangles alone, so materials and textures are not
/// written. Hidden nodes are left out unless [includeHidden] is set, and
/// lines and points are left out with a note to [onWarning], which prints
/// when absent. [targetUpAxis] set to [UpAxis.z] rotates the Y-up scene into
/// a Z-up file, which is what most slicers expect.
/// {@category STL}
Uint8List writeSceneStl(
  SceneDocument document, {
  String header = '',
  UpAxis targetUpAxis = UpAxis.y,
  bool includeHidden = false,
  SceneExportWarningCallback? onWarning,
}) {
  final warn = onWarning ?? sceneLog;
  var skipped = 0;
  final parts = <StlPart>[];
  for (final primitive in flattenSceneMeshes(
    document,
    includeHidden: includeHidden,
    onWarning: warn,
  )) {
    if (primitive.mesh.primitiveType != PrimitiveType.triangle) {
      skipped++;
      continue;
    }
    parts.add(StlPart(primitive.mesh, primitive.transform));
  }
  if (skipped > 0) {
    warn('STL export left out $skipped primitives that are not triangles.');
  }
  return writeStlBinaryParts(parts, header: header, targetUpAxis: targetUpAxis);
}
