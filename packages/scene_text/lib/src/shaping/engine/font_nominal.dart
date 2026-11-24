import 'dart:typed_data';

import '../../font/cmap.dart';
import '../../font/font_data.dart';
import '../../font/font_face.dart';
import 'font_nominal_data.dart';

/// Adapts nominal mapping for legacy encodings and supplementary trimmed maps.
final class ShapingNominalMap {
  /// Selects the nominal mapping used for shaping.
  ShapingNominalMap(this.face) {
    try {
      final bytes = face.tableBytes('cmap');
      if (bytes == null) return;
      final cmap = FontBytes(bytes);
      final count = cmap.u16(2).clamp(0, (cmap.length - 4) ~/ 8);
      var bestRank = 100;
      for (var i = 0; i < count; i++) {
        final offset = 4 + i * 8;
        final platform = cmap.u16(offset), encoding = cmap.u16(offset + 2);
        final rank = switch ((platform, encoding)) {
          (3, 0) => 0,
          (3, 10) => 1,
          (0, 6) => 2,
          (0, 4) => 3,
          (3, 1) => 4,
          (0, 3) => 5,
          (0, 2) => 6,
          (0, 1) => 7,
          (0, 0) => 8,
          (1, 0) => 9,
          (1, _) => 10,
          _ => 100,
        };
        if (rank >= bestRank) continue;
        final subOffset = cmap.u32(offset + 4);
        if (subOffset >= cmap.length) continue;
        _subtable = cmap.from(subOffset);
        bestRank = rank;
      }
      if (_subtable == null) return;
      _symbol = bestRank == 0;
      _macRoman = bestRank == 9;
      _macOther = bestRank == 10;
      _format10 = _subtable!.u16(0) == 10;
      if (!_symbol && !_macRoman && !_macOther && !_format10) {
        _subtable = null;
        return;
      }
      if (_symbol) {
        final os2Bytes = face.tableBytes('OS/2');
        if (os2Bytes != null) {
          final os2 = FontBytes(os2Bytes);
          _fontPage = os2.u16(0) == 0 ? os2.u16(62) & 0xff00 : 0;
        }
      }
      if (!_format10) {
        // Reuse the nominal reader with a single Unicode-selected subtable.
        final subtable = _subtable!;
        final bytes = Uint8List(12 + subtable.length);
        final header = ByteData.sublistView(bytes);
        header.setUint16(2, 1);
        header.setUint16(6, 3);
        header.setUint32(8, 12);
        bytes.setRange(
          12,
          bytes.length,
          subtable.data.buffer.asUint8List(
            subtable.data.offsetInBytes,
            subtable.length,
          ),
        );
        _map = CharacterMap.parse(FontBytes(header));
      }
    } on FontFormatException {
      _subtable = null;
    }
  }

  /// The face used for ordinary Unicode mapping.
  final FontFace face;
  FontBytes? _subtable;
  CharacterMap? _map;
  bool _symbol = false, _macRoman = false, _macOther = false, _format10 = false;
  int _fontPage = 0;

  /// Resolves one code point, returning zero when unmapped.
  int glyphOf(int codePoint) {
    if (codePoint < 0 || codePoint > 0x10ffff) return 0;
    try {
      final subtable = _subtable;
      if (subtable == null) return face.glyphOf(codePoint);
      int lookup(int cp) {
        if (!_format10) return _map?.glyphOf(cp) ?? 0;
        // OpenType 1.9.1, cmap table, format 10.
        final start = subtable.u32(12);
        final count = subtable.u32(16).clamp(0, (subtable.length - 20) ~/ 2);
        final index = cp - start;
        return index >= 0 && index < count ? subtable.u16(20 + index * 2) : 0;
      }

      if (_macRoman || _macOther) {
        if (codePoint < 0x80) return lookup(codePoint);
        final mapped = _macRoman ? legacyMacRoman[codePoint] : null;
        return mapped == null ? 0 : lookup(mapped);
      }
      final direct = lookup(codePoint);
      if (direct != 0 || !_symbol) return direct;
      final mapped = switch (_fontPage) {
        0 => codePoint <= 0xff ? codePoint + 0xf000 : null,
        0xb200 => legacySimplifiedArabic[codePoint],
        0xb300 => legacyTraditionalArabic[codePoint],
        _ => null,
      };
      return mapped == null ? 0 : lookup(mapped);
    } on FontFormatException {
      return 0;
    }
  }
}
