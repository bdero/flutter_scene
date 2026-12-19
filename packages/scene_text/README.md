# scene_text

Pure Dart text for the Scene engine. It parses fonts (TrueType, CFF, variable, color and web fonts), shapes text with OpenType features and complex scripts, and lays out lines with bidirectional text, hyphenation and ellipsis.

Nothing here depends on Flutter, `dart:ui` or `dart:io`, so it runs the same on the VM, in AOT builds and on the web. [`flutter_scene`](https://pub.dev/packages/flutter_scene) draws what it lays out, in 2D with `Text2D` and `DrawList2D.drawText`.

```dart
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';

TextLayout layOut(Uint8List fontBytes) {
  final fonts = FontCollection()..add(fontBytes, family: 'Body');
  return TextLayout(fonts, maxWidth: 360, [
    const StyledText(
      'Glyphs in the scene.',
      TextRunStyle(family: 'Body', size: 28, color: 0xffffffff),
    ),
  ]);
}
```

No font ships with the package. An app supplies its own font bytes.
