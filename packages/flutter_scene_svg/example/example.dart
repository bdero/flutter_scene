// Show an SVG drawing over a scene, parsed at runtime.
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_svg/flutter_scene_svg.dart';
import 'package:flutter_scene_svg/svg_parser.dart';

const _badge = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <circle cx="32" cy="32" r="30" fill="#0b5fff"/>
  <path d="M20 33l9 9 16-19" fill="none" stroke="#fff" stroke-width="6"/>
</svg>
''';

Future<void> main() async {
  final scene = Scene();

  // An app that compiles its SVG files in a build hook loads them with
  // SvgDrawing.loadAsset('assets/badge.svg') and ships no parser.
  final drawing = await parseSvg(_badge);

  // An overlay layer draws over the finished 3D image.
  scene.add(
    Node()
      ..addComponent(CanvasLayer())
      ..add(Node2D()..addComponent(Svg2D(drawing, width: 128))),
  );

  // What the drawing uses that is not drawn yet, such as text.
  assert(drawing.unsupported.isEmpty);

  // Display the scene with a SceneView, as in any Flutter Scene app.
}
