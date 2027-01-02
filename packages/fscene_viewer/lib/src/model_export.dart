import 'dart:typed_data';

import 'package:scene3d/export.dart';
import 'package:scene3d/scene.dart' show Node;
import 'package:scene_formats/usdz.dart';

/// Writes [model] as a `glb` or a `usdz`.
///
/// A library of its own so a page fetches the writers the first time it
/// exports.
Future<Uint8List> exportModel(Node model, String format) async =>
    switch (format) {
      'glb' => exportNodeToGlb(model, includeRoot: true),
      'usdz' => writeUsdz(
        await serializeSceneForExport(model, includeRoot: true),
      ),
      _ => throw ArgumentError.value(format, 'format', 'not glb or usdz'),
    };
