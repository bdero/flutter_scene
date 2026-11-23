// Prints instance outlines and advances for comparison with variations_oracle.py.
import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> args) {
  final benchmark = args.contains('--benchmark');
  final coordinates = <String, double>{};
  for (final arg in args.skip(1)) {
    if (arg.startsWith('--')) continue;
    final pair = arg.split('=');
    coordinates[pair[0]] = double.parse(pair[1]);
  }
  final face = FontFace.parse(File(args[0]).readAsBytesSync());
  final watch = Stopwatch()..start();
  final instance = face.instance(coordinates);
  final instanceMicros = watch.elapsedMicroseconds;
  final out = StringBuffer();
  var points = 0;
  for (var g = 0; g < instance.glyphCount; g++) {
    final outline = instance.outline(g);
    points += outline.points.length ~/ 2;
    if (benchmark) continue;
    final sink = _TextSink();
    outline.replay(sink);
    out.writeln('$g ${sink.text}A ${_n(instance.advanceOf(g))}');
  }
  watch.stop();
  if (benchmark) {
    stdout.writeln(
      'glyphs=${instance.glyphCount} points=$points '
      'instance_us=$instanceMicros total_us=${watch.elapsedMicroseconds}',
    );
  } else {
    stdout.write(out);
  }
}

String _n(double value) {
  final scaled = value * 1000;
  final lower = scaled.floor();
  final rounded =
      (scaled - lower == 0.5
          ? (lower.isEven ? lower : lower + 1)
          : scaled.round()) /
      1000;
  return rounded == rounded.roundToDouble()
      ? rounded.toInt().toString()
      : rounded.toString();
}

final class _TextSink implements PathSink {
  final StringBuffer _buffer = StringBuffer();
  String get text => _buffer.toString();

  @override
  void moveTo(double x, double y) => _buffer.write('M ${_n(x)} ${_n(y)} ');

  @override
  void lineTo(double x, double y) => _buffer.write('L ${_n(x)} ${_n(y)} ');

  @override
  void quadTo(double cx, double cy, double x, double y) =>
      _buffer.write('Q ${_n(cx)} ${_n(cy)} ${_n(x)} ${_n(y)} ');

  @override
  void cubicTo(double a, double b, double c, double d, double x, double y) =>
      _buffer.write('C ${_n(a)} ${_n(b)} ${_n(c)} ${_n(d)} ${_n(x)} ${_n(y)} ');

  @override
  void close() => _buffer.write('Z ');
}
