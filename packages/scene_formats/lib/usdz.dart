/// USDZ writer, for handing a scene to an augmented reality viewer.
///
/// ```dart
/// import 'package:scene_formats/usdz.dart';
///
/// final Uint8List usdz = writeUsdz(document);
/// ```
///
/// A `SceneDocument` comes from the engine's importers, or from a live node
/// graph through `serializeSceneForExport` in
/// `package:flutter_scene/export.dart`.
library;

export 'src/usdz/usdz_writer.dart'
    show UsdzWriteOptions, writeUsda, writeUsdz, writeUsdzPrimitives;
