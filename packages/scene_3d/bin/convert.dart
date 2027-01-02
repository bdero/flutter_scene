import 'dart:io';

// ignore: implementation_imports
import 'package:scene_3d/src/importer/convert_command.dart';

/// Converts FBX and USD sources to `.glb` files to commit beside them.
///
///     dart run scene_3d:convert assets/model.fbx
void main(List<String> arguments) {
  exitCode = runConvertCommand(arguments);
}
