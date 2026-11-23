// Prints every glyph's outline of a font, one line per glyph, in the format
// tool/outlines_oracle.py prints, so the two can be diffed.
//
//   dart run tool/dump_outlines.dart <font> [face index]
import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> args) {
  final face = FontFace.parse(
    File(args[0]).readAsBytesSync(),
    index: args.length > 1 ? int.parse(args[1]) : 0,
  );
  final out = StringBuffer();
  for (var g = 0; g < face.glyphCount; g++) {
    final sink = _TextSink();
    face.outline(g).replay(sink);
    out.writeln('$g ${sink.text}'.trimRight());
  }
  stdout.write(out);
}

String _n(double v) {
  final r = (v * 1000).round() / 1000;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toString();
}

final class _TextSink implements PathSink {
  final StringBuffer _b = StringBuffer();
  String get text => _b.toString().trim();

  @override
  void moveTo(double x, double y) => _b.write('M ${_n(x)} ${_n(y)} ');
  @override
  void lineTo(double x, double y) => _b.write('L ${_n(x)} ${_n(y)} ');
  @override
  void quadTo(double cx, double cy, double x, double y) =>
      _b.write('Q ${_n(cx)} ${_n(cy)} ${_n(x)} ${_n(y)} ');
  @override
  void cubicTo(double a, double b, double c, double d, double x, double y) =>
      _b.write('C ${_n(a)} ${_n(b)} ${_n(c)} ${_n(d)} ${_n(x)} ${_n(y)} ');
  @override
  void close() => _b.write('Z ');
}
