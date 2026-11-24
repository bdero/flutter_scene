// Prints the same trace as tool/paint_oracle.c.
import 'dart:io';

import 'package:scene_text/scene_text.dart';

import 'paint_trace.dart';

void main(List<String> args) {
  if (args.isEmpty || args.length.isEven) {
    stderr.writeln(
      'usage: dump_paint <font> [--face N] [--palette N] [--ppem N] [--variations tag=value,...] [--foreground RRGGBBAA]',
    );
    exitCode = 2;
    return;
  }
  var index = 0, palette = 0, ppem = 0, foreground = 0xff102030;
  final variations = <String, double>{};
  for (var i = 1; i < args.length; i += 2) {
    final value = args[i + 1];
    switch (args[i]) {
      case '--face':
        index = int.parse(value);
      case '--palette':
        palette = int.parse(value);
      case '--ppem':
        ppem = int.parse(value);
      case '--foreground':
        final rgba = int.parse(value, radix: 16);
        foreground = (rgba & 255) * 0x1000000 + (rgba >>> 8);
      case '--variations':
        var count = 0;
        for (final axis in value.split(',')) {
          if (axis.isEmpty) continue;
          if (count++ == 32) break;
          final parts = axis.split('=');
          variations[parts[0]] = double.parse(parts[1]);
        }
      default:
        throw FormatException('unknown option ${args[i]}');
    }
  }
  var face = FontFace.parse(File(args[0]).readAsBytesSync(), index: index);
  if (variations.isNotEmpty) face = face.instance(variations);
  stdout.write(
    paintTrace(face, palette: palette, foreground: foreground, ppem: ppem),
  );
}
