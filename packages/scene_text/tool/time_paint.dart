import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> args) {
  for (final path in args) {
    final face = FontFace.parse(File(path).readAsBytesSync());
    final painter = _CountPainter();
    void walk() {
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        face.paintGlyph(glyph, painter);
      }
    }

    for (var i = 0; i < 100; i++) {
      walk();
    }
    final samples = <double>[];
    for (var sample = 0; sample < 7; sample++) {
      final timer = Stopwatch()..start();
      for (var i = 0; i < 100; i++) {
        walk();
      }
      timer.stop();
      samples.add(timer.elapsedMicroseconds / (100 * face.glyphCount));
    }
    samples.sort();
    stdout.writeln(
      '$path glyphs=${face.glyphCount} warmup=100 samples=7 walksPerSample=100 medianUsPerGlyph=${samples[3].toStringAsFixed(3)} minUsPerGlyph=${samples.first.toStringAsFixed(3)} operations=${painter.count}',
    );
  }
}

final class _CountPainter implements GlyphPainter {
  int count = 0;
  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) {
    count++;
  }

  @override
  void popTransform() {
    count++;
  }

  @override
  void pushClipGlyph(int glyph) {
    count++;
  }

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {
    count++;
  }

  @override
  void popClip() {
    count++;
  }

  @override
  void paintColor(PaintColor color) {
    count++;
  }

  @override
  void paintImage(GlyphImage image) {
    count++;
  }

  @override
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    count++;
  }

  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {
    count++;
  }

  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {
    count++;
  }

  @override
  void pushGroup() {
    count++;
  }

  @override
  void popGroup(CompositeMode mode) {
    count++;
  }
}
