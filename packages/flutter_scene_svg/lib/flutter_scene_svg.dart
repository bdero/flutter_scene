/// SVG drawings for Flutter Scene's 2D canvas.
///
/// - [SvgDrawing] decodes a drawing compiled from SVG and draws it into a
///   [DrawList2D] on the GPU.
/// - [Svg2D] shows one in a canvas layer.
///
/// Compile an app's SVG files in its build hook with `buildSvgs` (from
/// `package:flutter_scene_svg/build_hooks.dart`), or at runtime with
/// `parseSvg` (from `package:flutter_scene_svg/svg_parser.dart`).
library;

import 'package:flutter_scene/canvas.dart' show DrawList2D;

export 'src/svg_2d.dart' show Svg2D;
export 'src/svg_drawing.dart' show SvgDrawing;
