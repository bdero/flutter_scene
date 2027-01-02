/// Writing scenes out to interchange formats.
///
/// [exportGlb] writes a [SceneDocument] as a binary glTF file, and
/// [exportNodeToGlb] does the same for a live `Node` graph:
///
/// ```dart
/// import 'package:flutter_scene/export.dart';
///
/// final Uint8List glb = await exportNodeToGlb(model);
/// ```
///
/// Importing what these write gives back the same scene wherever glTF can
/// carry it. [flattenSceneMeshes] lists a document's primitives with their
/// world transforms and plain materials, which is what the exporters for
/// other formats in `package:scene_formats` are built on.
///
/// Nothing here is reached by an app that does not import this library, so
/// the writers add nothing to its size.
library;

import 'package:scene/scene.dart' show SceneDocument;
import 'package:scene_3d/export.dart';

export 'package:scene_3d/export.dart';
