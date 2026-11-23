import 'dart:typed_data';

import '../font/font_data.dart';
import '../font/variations.dart';
import 'layout_common.dart';

/// Reads a delta-set index map, retaining complete entries of a short array.
DeltaSetIndexMap? layoutDeltaSetIndexMap(FontBytes data) => layoutGuard(() {
  final format = data.u8(0), entryFormat = data.u8(1);
  if (format > 1 || entryFormat & 0xc0 != 0) {
    throw const FontFormatException('invalid delta-set index map format');
  }
  final requested = format == 0 ? data.u16(2) : data.u32(2);
  final start = format == 0 ? 4 : 6;
  final size = ((entryFormat >> 4) & 3) + 1;
  final count = layoutCount(data, start, requested, size);
  if (count == requested) return DeltaSetIndexMap.parse(data, 0);
  final repaired = Uint8List(start + count * size);
  for (var i = 0; i < repaired.length; i++) {
    repaired[i] = data.u8(i);
  }
  final out = ByteData.sublistView(repaired);
  if (format == 0) {
    out.setUint16(2, count);
  } else {
    out.setUint32(2, count);
  }
  return DeltaSetIndexMap.parse(FontBytes(out), 0);
});

/// Reads an item variation store, isolating malformed item data offsets.
ItemVariationStore? layoutVariationStore(FontBytes data) =>
    layoutGuard(() => _readStore(data));

ItemVariationStore _readStore(FontBytes data) {
  if (data.u16(0) != 1) {
    throw const FontFormatException('unsupported item variation store format');
  }
  final regionOffset = data.u32(2);
  if (regionOffset == 0) {
    throw const FontFormatException('missing variation region list');
  }
  final regions = data.from(regionOffset);
  final axes = regions.u16(0);
  final strict = layoutGuard(
    () => ItemVariationStore.parse(data, 0, axisCount: axes),
  );
  if (strict != null) return strict;

  // OpenType 1.9.1, Common table formats, Item Variation Store.
  final repaired = Uint8List(data.length);
  for (var i = 0; i < repaired.length; i++) {
    repaired[i] = data.u8(i);
  }
  final out = ByteData.sublistView(repaired);
  final itemCount = layoutCount(data, 8, data.u16(6), 4);
  out.setUint16(6, itemCount);
  var regionCount = regions.u16(2);
  if (regionCount >= 0x8000) regionCount = 0x7fff;
  if (axes != 0) {
    regionCount = layoutCount(regions, 4, regionCount, axes * 6);
  }
  out.setUint16(regionOffset + 2, regionCount);
  final invalidRegions = <int>{};
  for (var region = 0; region < regionCount; region++) {
    for (var axis = 0; axis < axes; axis++) {
      for (var component = 0; component < 3; component++) {
        final offset = 4 + (region * axes + axis) * 6 + component * 2;
        final value = regions.i16(offset);
        if (value < -16384 || value > 16384) {
          invalidRegions.add(region);
          out.setInt16(regionOffset + offset, 0);
        }
      }
    }
  }

  final validItems = <int, bool>{};
  for (var i = 0; i < itemCount; i++) {
    final offset = data.u32(8 + i * 4);
    if (offset == 0) continue;
    final valid = validItems.putIfAbsent(offset, () {
      return layoutOffset(data, offset, (item) {
            final rows = item.u16(0);
            final wordField = item.u16(2);
            final requestedColumns = item.u16(4);
            final columns = layoutCount(item, 6, requestedColumns, 2);
            final requestedWords = wordField & 0x7fff;
            if (requestedWords > requestedColumns) return false;
            final words = requestedWords < columns ? requestedWords : columns;
            out.setUint16(offset + 2, (wordField & 0x8000) | words);
            for (var column = 0; column < columns; column++) {
              final region = item.u16(6 + column * 2);
              if (region >= regionCount || invalidRegions.contains(region)) {
                return false;
              }
            }
            out.setUint16(offset + 4, columns);
            final rowSize =
                (columns + words) * (wordField & 0x8000 != 0 ? 2 : 1);
            final completeRows = columns != requestedColumns
                ? 0
                : rowSize == 0
                ? rows
                : layoutCount(item, 6 + columns * 2, rows, rowSize);
            out.setUint16(offset, completeRows);
            return true;
          }) ??
          false;
    });
    if (!valid) out.setUint32(8 + i * 4, 0);
  }
  return ItemVariationStore.parse(FontBytes(out), 0, axisCount: axes);
}
