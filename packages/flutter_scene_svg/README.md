# flutter_scene_svg

SVG drawings for the [Flutter Scene](https://fscene.dev) 2D canvas, drawn on the GPU as paths, gradients, clips and layers, in screen layers, world layers and `CanvasRenderer`.

- Compile an app's SVG files in its build hook, so the app ships no SVG parser.
- Draws what Flutter's SVG rendering draws, from the same compiled commands.
- Keeps each path's geometry as compiled, with nothing read back from `dart:ui` paths.

## Compile in the build hook

Add a `hook/build.dart` to the app:

```dart
import 'package:flutter_scene_svg/build_hooks.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) {
  build(args, (input, output) async {
    buildSvgs(input, output);
  });
}
```

Every `.svg` under `assets/` compiles into `flutter_scene_svg_generated/`. List that directory under `flutter: assets:` and add it to `.gitignore`. Then load a drawing by its source path:

```dart
final logo = await SvgDrawing.loadAsset('assets/logo.svg');
```

## Draw

Show a drawing in a canvas layer with `Svg2D`, or draw it into any `DrawList2D`:

```dart
layer.add(Node2D()..addComponent(Svg2D(logo, width: 128)));

logo.draw(list);
```

## Parse at runtime

`package:flutter_scene_svg/svg_parser.dart` compiles SVG source in the app, at the cost of carrying the SVG and XML parsers:

```dart
final drawing = await parseSvg(source);
```

## Not drawn yet

Text, blur filters, blend modes that read the destination (such as multiply), and pattern strokes. `SvgDrawing.unsupported` names what a drawing skips.
