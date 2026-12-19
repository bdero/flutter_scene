import 'dart:io';

import 'package:scene_text/scene_text.dart';

/// Lays out a paragraph with the font at the path given, and prints how many
/// lines it broke into at a 360 unit width.
void main(List<String> args) {
  final fonts = FontCollection()
    ..add(File(args.single).readAsBytesSync(), family: 'Body');
  final layout = TextLayout(fonts, maxWidth: 360, [
    const StyledText(
      'Glyphs in the scene take the material, at any distance.',
      TextRunStyle(family: 'Body', size: 28),
    ),
  ]);
  stdout.writeln('${layout.lines.length} lines, ${layout.width} wide');
}
