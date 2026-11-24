import '../../font/font_data.dart';
import 'font.dart';
import 'harfbuzz.dart';

/// The scaled tracking adjustment, or zero for an absent optional table.
int trackingAdjustment(
  ShapingFont font,
  ShapingDirection direction, {
  double track = 0,
}) {
  try {
    final bytes = font.face.tableBytes('trak');
    if (bytes == null) return 0;
    final table = FontBytes(bytes);
    table.check(0, 12);
    if (table.u16(0) != 1) return 0;
    final dataOffset = table.u16(direction.isHorizontal ? 6 : 8);
    if (dataOffset == 0) return 0;
    final data = table.from(dataOffset);
    final trackCount = data.u16(0), sizeCount = data.u16(2);
    final sizeOffset = data.u32(4);
    data.check(8, trackCount * 8);
    table.check(sizeOffset, sizeCount * 4);
    if (trackCount == 0 || sizeCount == 0) return 0;
    final ptem = shapingFloat32(font.ptem > 0 ? font.ptem : 12);
    double sizeAt(int i) => shapingFloat32(table.fixed(sizeOffset + i * 4));
    double trackAt(int i) => shapingFloat32(data.fixed(8 + i * 8));
    double valueAt(int index) {
      final offset = data.u16(14 + index * 8);
      table.check(offset, sizeCount * 2);
      int value(int i) => table.i16(offset + i * 2);
      if (sizeCount == 1) return value(0).toDouble();
      var i = 0;
      while (i < sizeCount && sizeAt(i) < ptem) {
        i++;
      }
      if (i == 0) return value(0).toDouble();
      if (i == sizeCount) return value(sizeCount - 1).toDouble();
      if (sizeAt(i) == ptem) return value(i).toDouble();
      var s0 = sizeAt(i - 1), s1 = sizeAt(i);
      var v0 = value(i - 1), v1 = value(i);
      if (s1 < s0) {
        final size = s0;
        s0 = s1;
        s1 = size;
        final val = v0;
        v0 = v1;
        v1 = val;
      }
      if (ptem < s0) return v0.toDouble();
      if (ptem > s1) return v1.toDouble();
      if (s0 == s1) return shapingFloat32((v0 + v1) * 0.5);
      final ratio = shapingFloat32(
        shapingFloat32(ptem - s0) / shapingFloat32(s1 - s0),
      );
      return shapingFloat32(v0 + shapingFloat32(ratio * (v1 - v0)));
    }

    var i = 0, j = trackCount - 1;
    while (i + 1 < trackCount && trackAt(i + 1) <= track) {
      i++;
    }
    while (j > 0 && trackAt(j - 1) >= track) {
      j--;
    }
    var value = valueAt(i);
    if (i != j) {
      final t0 = trackAt(i), t1 = trackAt(j);
      if (t0 == t1) return 0;
      final ratio = shapingFloat32(
        shapingFloat32(track - t0) / shapingFloat32(t1 - t0),
      );
      value = shapingFloat32(
        value + shapingFloat32(ratio * shapingFloat32(valueAt(j) - value)),
      );
    }
    return direction.isHorizontal
        ? font.emScalefX(value)
        : font.emScalefY(value);
  } on FontFormatException {
    return 0;
  }
}
