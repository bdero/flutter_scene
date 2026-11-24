import 'glyph.dart';
import 'ot_shape_use_machine.g.dart';

/// Filters invisible controls while preserving original glyph indices.
List<int> preprocessInfoUSE(List<GlyphInfo> info) {
  final result = <int>[];
  for (var i = 0; i < info.length; i++) {
    final category = info[i].complexCategory;
    if (category == useSMExCGJ) continue;
    if (category == useSMExZWNJ) {
      var next = i + 1;
      while (next < info.length && info[next].complexCategory == useSMExCGJ) {
        next++;
      }
      if (next < info.length && info[next].isUnicodeMark) continue;
    }
    result.add(i);
  }
  return result;
}
