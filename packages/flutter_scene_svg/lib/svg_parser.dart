/// Compiles SVG source at runtime, which brings the SVG and XML parsers into
/// the app. An app whose drawings are known when it builds compiles them in
/// its build hook instead (see `package:flutter_scene_svg/build_hooks.dart`).
library;

import 'package:flutter_scene_svg/flutter_scene_svg.dart';

import 'src/compile.dart';

export 'src/compile.dart' show compileSvg;

/// Compiles the SVG [source] and decodes it into a drawing.
///
/// {@category SVG}
Future<SvgDrawing> parseSvg(String source) =>
    SvgDrawing.decode(compileSvg(source));
