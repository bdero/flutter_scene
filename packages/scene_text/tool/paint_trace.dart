import 'package:scene_text/scene_text.dart';

/// Prints a face's paint stream in the paint oracle's text format.
String paintTrace(
  FontFace face, {
  int palette = 0,
  int foreground = 0xff102030,
  int ppem = 0,
}) {
  final painter = PaintTracePainter();
  for (var glyph = 0; glyph < face.glyphCount; glyph++) {
    painter.output.writeln('glyph $glyph');
    face.paintGlyph(
      glyph,
      painter,
      palette: palette,
      foreground: foreground,
      ppem: ppem,
    );
  }
  return painter.output.toString();
}

/// A portable text sink shared by the command line and embedded tests.
final class PaintTracePainter implements GlyphPainter {
  /// Accumulated trace lines.
  final output = StringBuffer();
  int _level = 1;
  void _line(String text) => output.writeln('${'  ' * _level}$text');
  String _numbers(List<double> values) => values.map(_number).join(' ');

  String _number(double value) {
    if (value == 0) return '0.000000';
    if (!value.isFinite) {
      return value.isNaN ? 'nan' : (value.isNegative ? '-inf' : 'inf');
    }
    final scaled = value.abs() * 1000000;
    final whole = scaled.truncateToDouble();
    final fraction = scaled - whole;
    if (fraction != 0.5 && value.abs() < 1e21) {
      return value.toStringAsFixed(6);
    }
    var units = BigInt.from(whole);
    if (fraction > 0.5 || (fraction == 0.5 && units.isOdd)) {
      units += BigInt.one;
    }
    final million = BigInt.from(1000000);
    final integer = units ~/ million;
    final decimal = (units % million).toString().padLeft(6, '0');
    return '${value.isNegative ? '-' : ''}$integer.$decimal';
  }

  String _color(PaintColor color) {
    final c = color.argb;
    return '${color.foreground ? 'fg ' : ''}${(c >> 16) & 255} ${(c >> 8) & 255} ${c & 255} ${(c >> 24) & 255}';
  }

  void _stops(ColorLine line) {
    _level++;
    _line('extend ${line.extend.index}');
    for (final stop in line.stops) {
      _line('stop ${_numbers([stop.offset])} ${_color(stop.color)}');
    }
    _level--;
  }

  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) {
    _line('transform ${_numbers([xx, yx, xy, yy, dx, dy])}');
    _level++;
  }

  @override
  void popTransform() {
    _level--;
    _line('end transform');
  }

  @override
  void pushClipGlyph(int glyph) {
    _line('clip glyph $glyph');
    _level++;
  }

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {
    _line('clip rectangle ${_numbers([xMin, yMin, xMax, yMax])}');
    _level++;
  }

  @override
  void popClip() {
    _level--;
    _line('end clip');
  }

  @override
  void paintColor(PaintColor color) => _line('solid ${_color(color)}');
  @override
  void paintImage(GlyphImage image) {
    var hash = 2166136261;
    for (final byte in image.bytes) {
      hash = (hash ^ byte) & 0xffffffff;
      final low = hash & 65535;
      hash =
          (low * 403 + (((hash >>> 16) * 403 + low * 256) & 65535) * 65536) &
          0xffffffff;
    }
    final e = image.extents;
    _line(
      'image ${image.format} size ${image.width} ${image.height} slant ${_numbers([image.slant])} extents ${e.xBearing.toInt()} ${e.yBearing.toInt()} ${e.width.toInt()} ${e.height.toInt()} bytes ${image.bytes.length} hash ${hash.toRadixString(16).padLeft(8, '0')}',
    );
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
    _line('linear ${_numbers([x0, y0, x1, y1, x2, y2])}');
    _stops(line);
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
    _line('radial ${_numbers([x0, y0, r0, x1, y1, r1])}');
    _stops(line);
  }

  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {
    _line('sweep ${_numbers([cx, cy, startAngle, endAngle])}');
    _stops(line);
  }

  @override
  void pushGroup() {
    _line('group');
    _level++;
  }

  @override
  void popGroup(CompositeMode mode) {
    _level--;
    _line('end group ${mode.index}');
  }
}
