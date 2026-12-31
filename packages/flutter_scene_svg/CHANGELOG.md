## Unreleased

* Add an example.

## 0.1.0

* `SvgDrawing` decodes a drawing compiled to the vector graphics format and draws it into a `DrawList2D`: paths, linear and radial gradients (focal points included), strokes, clips, group opacity, blend modes, luminance masks and embedded images.
* `Svg2D` shows a drawing in a canvas layer at a size and anchor.
* `buildSvgs` compiles an app's `.svg` files in its build hook, so `SvgDrawing.loadAsset` loads them with no parser in the app.
* `parseSvg` in `package:flutter_scene_svg/svg_parser.dart` compiles SVG source at runtime.
