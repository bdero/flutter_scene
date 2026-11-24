// Shapes text and prints it in hb-shape's format (`hb-shape
// --no-glyph-names`) to diff against the reference shaper. `--simple` uses
// SimpleShaper, comparable to the reference with substitutions off.
//
//   dart run tool/shape.dart [--simple] [--rtl] <font> <text>
import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> arguments) {
  final args = [...arguments];
  final simple = args.remove('--simple');
  final rtl = args.remove('--rtl');
  final face = FontFace.parse(File(args[0]).readAsBytesSync());
  final text = args[1];
  final TextShaper shaper = simple
      ? const SimpleShaper()
      : const OpenTypeShaper();
  final run = shaper.shape(text, 0, text.length, face, rightToLeft: rtl);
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
