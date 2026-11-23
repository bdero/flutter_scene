// Shapes text with the provisional shaper and prints it in hb-shape's
// format (`hb-shape --no-glyph-names`), so kerning can be diffed against
// HarfBuzz with ligatures and other substitutions turned off.
//
//   dart run tool/shape.dart <font> <text>
import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> args) {
  final face = FontFace.parse(File(args[0]).readAsBytesSync());
  final text = args[1];
  final run = const SimpleShaper().shape(text, 0, text.length, face);
  String n(double v) => v.round().toString();
  final parts = <String>[];
  for (var i = 0; i < run.length; i++) {
    final ox = run.offsets[i * 2], oy = run.offsets[i * 2 + 1];
    final offset = ox != 0 || oy != 0 ? '@${n(ox)},${n(oy)}' : '';
    parts.add(
      '${run.glyphs[i]}=${run.clusters[i]}$offset+${n(run.advances[i])}',
    );
  }
  stdout.writeln('[${parts.join('|')}]');
}
