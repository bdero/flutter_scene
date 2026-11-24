import 'dart:math' as math;
import 'dart:typed_data';

import '../font/font_data.dart';
import 'glyph_painter.dart';

/// Validated CPAL colors shared by paint operations.
final class PaletteTable {
  const PaletteTable._(this.palettes);

  /// An absent or invalid palette table.
  const PaletteTable.empty() : palettes = const [];

  /// Reads CPAL versions zero and one, including optional metadata bounds.
  factory PaletteTable.parse(FontBytes data) {
    // OpenType 1.9.1, CPAL table.
    data.check(0, 12);
    final entries = data.u16(2), count = data.u16(4);
    final records = data.u16(6), offset = data.u32(8);
    data.check(12, count * 2);
    data.check(offset, records * 4);
    if (data.u16(0) != 0) {
      final tail = 12 + count * 2;
      data.check(tail, 12);
      for (var i = 0; i < 3; i++) {
        final at = data.u32(tail + i * 4);
        if (at != 0) {
          data.check(at, (i == 2 ? entries : count) * (i == 0 ? 4 : 2));
        }
      }
    }
    final colors = Uint32List(records);
    for (var i = 0; i < records; i++) {
      final at = offset + i * 4;
      colors[i] =
          data.u8(at + 3) * 0x1000000 +
          data.u8(at + 2) * 65536 +
          data.u8(at + 1) * 256 +
          data.u8(at);
    }
    final palettes = <List<int>>[];
    for (var i = 0; i < count; i++) {
      final start = math.min(data.u16(12 + i * 2), records);
      palettes.add(
        Uint32List.sublistView(
          colors,
          start,
          math.min(start + entries, records),
        ).asUnmodifiableView(),
      );
    }
    return PaletteTable._(List.unmodifiable(palettes));
  }

  /// The available palettes as packed ARGB colors.
  final List<List<int>> palettes;

  /// Resolves a palette entry and applies a paint's opacity.
  PaintColor resolve(
    int palette,
    int paletteIndex,
    double alpha,
    int foreground,
  ) {
    final isForeground = paletteIndex == 0xffff;
    var color = foreground;
    if (!isForeground) {
      final colors = palettes.isEmpty
          ? const <int>[]
          : palettes[palette >= 0 && palette < palettes.length ? palette : 0];
      color = paletteIndex >= 0 && paletteIndex < colors.length
          ? colors[paletteIndex]
          : 0;
    }
    final opacity = paintFloat(
      paintFloat(((color >> 24) & 255) * alpha.clamp(0.0, 1.0)) + 0.5,
    ).floor();
    return PaintColor(
      argb: opacity * 0x1000000 + (color & 0xffffff),
      foreground: isForeground,
      paletteIndex: isForeground ? null : paletteIndex,
      alpha: alpha,
    );
  }
}
