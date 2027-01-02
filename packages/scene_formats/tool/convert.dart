// Converts a .glb file to USDZ or STL, for checking the writers by hand.
//
//   dart run tool/convert.dart model.glb model.usdz
//   dart run tool/convert.dart model.glb model.stl
import 'dart:io';

import 'package:scene_3d/export.dart';
import 'package:scene_formats/stl.dart';
import 'package:scene_formats/usdz.dart';

void main(List<String> arguments) {
  if (arguments.length != 2) {
    stderr.writeln('usage: convert.dart <input.glb> <output.usdz|.stl>');
    exitCode = 64;
    return;
  }
  final document = importGlbToSceneDocument(
    File(arguments[0]).readAsBytesSync(),
  );
  final output = arguments[1];
  final bytes = output.endsWith('.stl')
      ? writeSceneStl(document, targetUpAxis: UpAxis.z)
      : writeUsdz(document);
  File(output).writeAsBytesSync(bytes);
  stdout.writeln('wrote $output, ${bytes.length} bytes');
}
