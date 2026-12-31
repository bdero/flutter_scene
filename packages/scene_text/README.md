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

## Scripts written without spaces

Thai, Lao, Khmer and Burmese put no spaces between words, so without a word list a whole phrase stays on one line. Give a style the dictionary for its language and lines break between words.

```dart
import 'package:scene_text/dictionaries/thai.dart';
import 'package:scene_text/scene_text.dart';

final style = TextRunStyle(
  family: 'Body',
  size: 28,
  wordDictionaries: [thaiDictionary],
);
```

Each language is its own library, `thai.dart`, `lao.dart`, `khmer.dart` and `burmese.dart`, so an app carries only the word lists it imports, 90 to 310 KB each. A list is unpacked the first time its script is laid out. `WordDictionary(UnicodeScript.thai, words)` builds one from your own words. The bundled lists come from ICU, under the licenses in `THIRD_PARTY_NOTICES.md`.
