import 'package:scene_text/scene_text.dart';

/// [outline] in tool/outlines_oracle.py's text format.
String outlineText(GlyphOutline outline) {
  final sink = _TextSink();
  outline.replay(sink);
  return sink.text;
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
