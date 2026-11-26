/// Prints a 64-bit FNV-1a hash of the straight RGBA scene_text decodes
/// from PNGs, for tool/check_png.py to compare with the reference.
///
/// `dart run tool/dump_png.dart file.png...` prints `path WxH hash` (or
/// `path null`) per file; `dart run tool/dump_png.dart --font FONT PPEM,...`
/// prints `ppem glyph WxH hash` per bitmap glyph of each requested strike.
library;

import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> args) {
  if (args.first == '--font') {
    final face = FontFace.parse(File(args[1]).readAsBytesSync());
    for (final ppem in args[2].split(',').map(int.parse)) {
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        final grab = _ImageGrabber();
        face.paintGlyph(glyph, grab, ppem: ppem);
        final image = grab.image;
        if (image == null) continue;
        stdout.writeln('$ppem $glyph ${_describe(image.decode())}');
      }
    }
    return;
  }
  for (final path in args) {
    stdout.writeln(
      '$path ${_describe(decodePng(File(path).readAsBytesSync()))}',
    );
  }
}

String _describe(GlyphPixels? pixels) => pixels == null
    ? 'null'
    : '${pixels.width}x${pixels.height} ${_fnv(pixels.rgba)}';

// FNV-1a, 64 bits, as tool/check_png.py computes it.
String _fnv(List<int> bytes) {
  var h = 0xcbf29ce484222325;
  for (final b in bytes) {
    h = (h ^ b) * 0x100000001b3;
  }
  String hex(int v) => v.toRadixString(16).padLeft(8, '0');
  return hex(h >>> 32) + hex(h & 0xffffffff);
}

final class _ImageGrabber implements GlyphPainter {
  GlyphImage? image;

  @override
  void paintImage(GlyphImage image) => this.image ??= image;

  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) {}

  @override
  void popTransform() {}

  @override
  void pushClipGlyph(int glyph) {}

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {}

  @override
  void popClip() {}

  @override
  void paintColor(PaintColor color) {}

  @override
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {}

  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {}

  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {}

  @override
  void pushGroup() {}

  @override
  void popGroup(CompositeMode mode) {}
}
