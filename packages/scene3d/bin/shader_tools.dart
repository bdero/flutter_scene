import 'dart:io';

// ignore: implementation_imports
import 'package:scene3d/src/standalone/shader_tools_command.dart';

/// Publishes the shader compilers a web page compiles `.fmat` materials with.
///
///     dart run scene3d:shader_tools --output web/shader_tools
Future<void> main(List<String> arguments) async {
  exitCode = await runShaderToolsCommand(arguments);
}
