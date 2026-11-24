import 'dart:typed_data';

import '../font/font_data.dart';
import '../font/font_face.dart';
import 'layout_common.dart';

final _tables = Expando<_CachedGpos>();
final _devices = Expando<Map<int, DeviceTable?>>();
final _anchorTables = Expando<Map<int, Anchor?>>();

DeviceTable? _device(FontBytes parent, int offset) {
  if (offset == 0) return null;
  final cache = _devices[parent.data] ??= {};
  return cache.putIfAbsent(
    offset,
    () => layoutOffset(parent, offset, DeviceTable.parse),
  );
}

Anchor? _anchor(FontBytes parent, int offset) {
  if (offset == 0) return null;
  final cache = _anchorTables[parent.data] ??= {};
  return cache.putIfAbsent(
    offset,
    () => layoutOffset(parent, offset, Anchor.parse),
  );
}

/// The face's positioning table, or null when absent or malformed.
GposTable? gposTableOf(FontFace face) {
  final bytes = face.tableBytes('GPOS');
  if (bytes == null) return null;
  return (_tables[bytes] ??= _CachedGpos(
    layoutGuard(() => GposTable.parse(FontBytes(bytes))),
  )).table;
}

final class _CachedGpos {
  _CachedGpos(this.table);
  final GposTable? table;
}

/// Positioning lists with lookups decoded and cached on first use.
final class GposTable {
  GposTable._(this._data, this._header);

  /// Reads an OpenType 1.9.1 GPOS header and its script and feature lists.
  factory GposTable.parse(FontBytes data) =>
      GposTable._(data, LayoutTableHeader.parse(data));

  final FontBytes _data;
  final LayoutTableHeader _header;
  final Map<int, GposLookup?> _lookups = {};

  /// The minor version under major version 1.
  int get minorVersion => _header.minorVersion;

  /// Scripts and languages selecting features.
  ScriptList? get scriptList => _header.scriptList;

  /// Features selecting positioning lookups.
  FeatureList? get featureList => _header.featureList;

  /// Conditional substitutions of feature tables.
  FeatureVariations? get featureVariations => _header.featureVariations;

  /// The number of lookup slots, including invalid offsets.
  int get lookupCount => _header.lookupOffsets.length;

  /// Decodes lookup [index], or returns null for an invalid index or lookup.
  GposLookup? lookup(int index) {
    if (index < 0 || index >= lookupCount) return null;
    final offset = _header.lookupOffsets[index];
    if (_lookups.containsKey(offset)) return _lookups[offset];
    return _lookups[offset] = layoutOffset(_data, offset, GposLookup.parse);
  }
}

/// The options and typed subtables of one positioning lookup.
final class GposLookup {
  GposLookup._(this.type, this.flag, this.markFilteringSet, this.subtables);

  /// Reads a lookup and unwraps extension positioning subtables.
  factory GposLookup.parse(FontBytes data) {
    final originalType = data.u16(0);
    final flag = data.u16(2);
    final storedCount = data.u16(4);
    final count = layoutCount(data, 6, storedCount, 2);
    final markSet = flag & 0x10 == 0
        ? null
        : layoutGuard(() => data.u16(6 + storedCount * 2));
    var type = originalType;
    final offsets = [for (var i = 0; i < count; i++) data.u16(6 + i * 2)];
    if (originalType == 9 && offsets.isNotEmpty) {
      final firstType = layoutOffset(data, offsets.first, (sub) {
        if (sub.u16(0) != 1) {
          throw const FontFormatException('unsupported extension format');
        }
        sub.check(0, 8);
        return sub.u16(2);
      });
      if (firstType != null && firstType != 9) type = firstType;
    }
    final subtables = layoutOffsets(data, offsets, (sub) {
      if (originalType != 9) return _subtable(sub, originalType);
      if (sub.u16(0) != 1 || sub.u16(2) != type || type == 9) {
        throw const FontFormatException('inconsistent extension type');
      }
      final target = layoutOffset(
        sub,
        sub.u32(4),
        (child) => _subtable(child, type),
      );
      if (target == null) {
        throw const FontFormatException('absent extension target');
      }
      return target;
    });
    return GposLookup._(type, flag, markSet, List.unmodifiable(subtables));
  }

  /// The positioning type after unwrapping extensions.
  final int type;

  /// Lookup option bits and the mark attachment class in the high byte.
  final int flag;

  /// The mark filtering set when the corresponding flag is present.
  final int? markFilteringSet;

  /// Positioning subtables in stored order, with invalid entries absent.
  final List<LayoutSubtable?> subtables;
}

LayoutSubtable _subtable(FontBytes data, int type) => switch (type) {
  1 => SinglePositioning.parse(data),
  2 =>
    data.u16(0) == 1
        ? PairPositioning1.parse(data)
        : PairPositioning2.parse(data),
  3 => CursivePositioning.parse(data),
  4 => MarkBasePositioning.parse(data),
  5 => MarkLigaturePositioning.parse(data),
  6 => MarkMarkPositioning.parse(data),
  7 => ContextSubtable.parse(data),
  8 => ChainedContextSubtable.parse(data),
  _ => throw const FontFormatException('unsupported positioning type'),
};

/// Placement and advance adjustments, with their optional device deltas.
final class ValueRecord {
  const ValueRecord._(
    this.format,
    this.xPlacement,
    this.yPlacement,
    this.xAdvance,
    this.yAdvance,
    this.xPlacementDevice,
    this.yPlacementDevice,
    this.xAdvanceDevice,
    this.yAdvanceDevice,
  );

  /// Reads a record whose device offsets are relative to [parent].
  factory ValueRecord.parse(FontBytes parent, int offset, int format) {
    parent.check(offset, sizeOf(format));
    var cursor = offset;
    int value(int bit) {
      if (format & bit == 0) return 0;
      final result = parent.i16(cursor);
      cursor += 2;
      return result;
    }

    DeviceTable? device(int bit) {
      if (format & bit == 0) return null;
      final offset = parent.u16(cursor);
      cursor += 2;
      return _device(parent, offset);
    }

    return ValueRecord._(
      format,
      value(1),
      value(2),
      value(4),
      value(8),
      device(0x10),
      device(0x20),
      device(0x40),
      device(0x80),
    );
  }

  /// The byte count of a record with [format], including reserved fields.
  static int sizeOf(int format) {
    var size = 0;
    for (var bit = 0; bit < 16; bit++) {
      if (format & (1 << bit) != 0) size += 2;
    }
    return size;
  }

  /// Bits identifying the fields present in the record.
  final int format;

  /// Horizontal placement adjustment in font units.
  final int xPlacement;

  /// Vertical placement adjustment in font units.
  final int yPlacement;

  /// Horizontal advance adjustment in font units.
  final int xAdvance;

  /// Vertical advance adjustment in font units.
  final int yAdvance;

  /// Device adjustment for horizontal placement.
  final DeviceTable? xPlacementDevice;

  /// Device adjustment for vertical placement.
  final DeviceTable? yPlacementDevice;

  /// Device adjustment for horizontal advance.
  final DeviceTable? xAdvanceDevice;

  /// Device adjustment for vertical advance.
  final DeviceTable? yAdvanceDevice;
}

/// An attachment location, optionally tied to a contour point or device.
final class Anchor {
  Anchor._(
    this.format,
    this.x,
    this.y,
    this.pointIndex,
    this.xDevice,
    this.yDevice,
  );

  /// Reads anchor format 1, 2 or 3.
  factory Anchor.parse(FontBytes data) {
    final format = data.u16(0);
    final x = data.i16(2), y = data.i16(4);
    switch (format) {
      case 1:
        return Anchor._(format, x, y, null, null, null);
      case 2:
        return Anchor._(format, x, y, data.u16(6), null, null);
      case 3:
        data.check(6, 4);
        return Anchor._(
          format,
          x,
          y,
          null,
          _device(data, data.u16(6)),
          _device(data, data.u16(8)),
        );
      default:
        throw const FontFormatException('unsupported anchor format');
    }
  }

  /// The anchor format from 1 through 3.
  final int format;

  /// Horizontal location in font units.
  final int x;

  /// Vertical location in font units.
  final int y;

  /// The contour point index for format 2.
  final int? pointIndex;

  /// Horizontal device or variation adjustment for format 3.
  final DeviceTable? xDevice;

  /// Vertical device or variation adjustment for format 3.
  final DeviceTable? yDevice;
}

/// Adjustments shared by all covered glyphs or indexed by coverage.
final class SinglePositioning implements LayoutSubtable {
  SinglePositioning._(
    this.format,
    this.coverage,
    this.valueFormat,
    this.values,
  );

  /// Reads single positioning format 1 or 2.
  factory SinglePositioning.parse(FontBytes data) {
    final format = data.u16(0);
    final coverage = layoutOffset(data, data.u16(2), Coverage.parse);
    final valueFormat = data.u16(4);
    if (format == 1) {
      return SinglePositioning._(format, coverage, valueFormat, [
        ValueRecord.parse(data, 6, valueFormat),
      ]);
    }
    _requireFormat(format, 2);
    final size = ValueRecord.sizeOf(valueFormat);
    final requestedCount = data.u16(6);
    if (size == 0) {
      final covered = coverage?.length ?? 0;
      final count = requestedCount < covered ? requestedCount : covered;
      return SinglePositioning._(
        format,
        coverage,
        valueFormat,
        List.unmodifiable(
          List<ValueRecord>.filled(
            count,
            ValueRecord.parse(data, 8, valueFormat),
          ),
        ),
      );
    }
    final count = layoutCount(data, 8, requestedCount, size);
    return SinglePositioning._(
      format,
      coverage,
      valueFormat,
      List.unmodifiable([
        for (var i = 0; i < count; i++)
          ValueRecord.parse(data, 8 + i * size, valueFormat),
      ]),
    );
  }

  @override
  final int format;

  /// The glyphs receiving the adjustments.
  final Coverage? coverage;

  /// The fields present in each value record.
  final int valueFormat;

  /// One shared value for format 1, otherwise values in coverage order.
  final List<ValueRecord> values;
}

/// The second glyph and both adjustments in a pair set.
final class PairValueRecord {
  PairValueRecord._(this.secondGlyph, this.value1, this.value2);

  /// The second glyph id in this pair.
  final int secondGlyph;

  /// Adjustments to the first glyph.
  final ValueRecord value1;

  /// Adjustments to the second glyph.
  final ValueRecord value2;
}

/// Pair positioning with explicit second glyphs for each covered first glyph.
final class PairPositioning1 implements LayoutSubtable {
  PairPositioning1._(
    this.coverage,
    this.valueFormat1,
    this.valueFormat2,
    this.pairSets,
  ) : _orderedSets = Uint8List(pairSets.length) {
    for (var i = 0; i < pairSets.length; i++) {
      final records = pairSets[i];
      if (records == null) continue;
      var ordered = true;
      for (var j = 1; j < records.length; j++) {
        if (records[j].secondGlyph < records[j - 1].secondGlyph) {
          ordered = false;
          break;
        }
      }
      if (ordered) _orderedSets[i] = 1;
    }
  }

  final Uint8List _orderedSets;

  /// Reads pair positioning format 1.
  factory PairPositioning1.parse(FontBytes data) {
    _requireFormat(data.u16(0), 1);
    final coverage = layoutOffset(data, data.u16(2), Coverage.parse);
    final format1 = data.u16(4), format2 = data.u16(6);
    final size1 = ValueRecord.sizeOf(format1);
    final size2 = ValueRecord.sizeOf(format2);
    final offsets = layoutUint16s(data, 10, data.u16(8));
    return PairPositioning1._(
      coverage,
      format1,
      format2,
      List.unmodifiable(
        layoutOffsets(data, offsets, (set) {
          final stride = 2 + size1 + size2;
          final count = layoutCount(set, 2, set.u16(0), stride);
          return List<PairValueRecord>.unmodifiable([
            for (var j = 0; j < count; j++)
              PairValueRecord._(
                set.u16(2 + j * stride),
                ValueRecord.parse(set, 4 + j * stride, format1),
                ValueRecord.parse(set, 4 + j * stride + size1, format2),
              ),
          ]);
        }),
      ),
    );
  }

  @override
  int get format => 1;

  /// The first glyphs in pair set order.
  final Coverage? coverage;

  /// Fields present in the first glyph's adjustments.
  final int valueFormat1;

  /// Fields present in the second glyph's adjustments.
  final int valueFormat2;

  /// Pairs ordered by second glyph id within each coverage slot.
  final List<List<PairValueRecord>?> pairSets;

  /// The first pair for [glyph] in the covered first glyph's [index] slot.
  PairValueRecord? record(int index, int glyph) {
    if (index < 0 || index >= pairSets.length) return null;
    final records = pairSets[index];
    if (records == null) return null;
    if (records.length < 8 || _orderedSets[index] == 0) {
      for (var i = 0; i < records.length; i++) {
        final record = records[i];
        if (record.secondGlyph == glyph) return record;
      }
      return null;
    }
    var low = 0, high = records.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (records[middle].secondGlyph < glyph) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low < records.length && records[low].secondGlyph == glyph
        ? records[low]
        : null;
  }
}

/// Adjustments to a pair of glyph classes.
final class ClassPairRecord {
  ClassPairRecord._(this.value1, this.value2);

  /// Adjustments to the first glyph.
  final ValueRecord value1;

  /// Adjustments to the second glyph.
  final ValueRecord value2;
}

/// A compact class pair matrix with records cached on first use.
final class PairPositioning2 implements LayoutSubtable {
  PairPositioning2._(
    this._data,
    this.coverage,
    this.valueFormat1,
    this.valueFormat2,
    this.classDef1,
    this.classDef2,
    this.class1Count,
    this.class2Count,
    this.recordCount,
    this._size1,
    this._recordSize,
  );

  /// Reads pair positioning format 2 without expanding its value matrix.
  factory PairPositioning2.parse(FontBytes data) {
    _requireFormat(data.u16(0), 2);
    data.check(0, 16);
    final format1 = data.u16(4), format2 = data.u16(6);
    final count1 = data.u16(12), count2 = data.u16(14);
    final size1 = ValueRecord.sizeOf(format1);
    final size = size1 + ValueRecord.sizeOf(format2);
    return PairPositioning2._(
      data,
      layoutOffset(data, data.u16(2), Coverage.parse),
      format1,
      format2,
      layoutOffset(data, data.u16(8), ClassDef.parse),
      layoutOffset(data, data.u16(10), ClassDef.parse),
      count1,
      count2,
      size == 0 ? 0 : layoutCount(data, 16, count1 * count2, size),
      size1,
      size,
    );
  }

  final FontBytes _data;
  final int _size1;
  final int _recordSize;
  final Map<int, ClassPairRecord> _records = {};

  @override
  int get format => 2;

  /// The first glyphs eligible for this matrix.
  final Coverage? coverage;

  /// Fields present in the first glyph's adjustments.
  final int valueFormat1;

  /// Fields present in the second glyph's adjustments.
  final int valueFormat2;

  /// Classes of first glyphs, with class zero implicit.
  final ClassDef? classDef1;

  /// Classes of second glyphs, with class zero implicit.
  final ClassDef? classDef2;

  /// The stored number of first glyph classes, including zero.
  final int class1Count;

  /// The stored number of second glyph classes, including zero.
  final int class2Count;

  /// The number of complete matrix entries backed by bytes.
  final int recordCount;

  /// The adjustment for a class pair, or null outside the available matrix.
  ClassPairRecord? record(int class1, int class2) {
    if (class1 < 0 ||
        class1 >= class1Count ||
        class2 < 0 ||
        class2 >= class2Count) {
      return null;
    }
    final index = _recordSize == 0 ? 0 : class1 * class2Count + class2;
    if (_recordSize != 0 && index >= recordCount) return null;
    final cached = _records[index];
    if (cached != null) return cached;
    final offset = 16 + index * _recordSize;
    try {
      return _records[index] = ClassPairRecord._(
        ValueRecord.parse(_data, offset, valueFormat1),
        ValueRecord.parse(_data, offset + _size1, valueFormat2),
      );
    } on FontFormatException {
      return null;
    }
  }
}

/// The entry and exit anchors of a cursive glyph.
final class EntryExitRecord {
  EntryExitRecord._(this.entryAnchor, this.exitAnchor);

  /// The attachment point for the preceding glyph.
  final Anchor? entryAnchor;

  /// The attachment point for the following glyph.
  final Anchor? exitAnchor;
}

/// Cursive connections in coverage order.
final class CursivePositioning implements LayoutSubtable {
  CursivePositioning._(this.coverage, this.entries);

  /// Reads cursive positioning format 1.
  factory CursivePositioning.parse(FontBytes data) {
    _requireFormat(data.u16(0), 1);
    final coverage = layoutOffset(data, data.u16(2), Coverage.parse);
    final count = layoutCount(data, 6, data.u16(4), 4);
    return CursivePositioning._(
      coverage,
      List.unmodifiable([
        for (var i = 0; i < count; i++)
          EntryExitRecord._(
            _anchor(data, data.u16(6 + i * 4)),
            _anchor(data, data.u16(8 + i * 4)),
          ),
      ]),
    );
  }

  @override
  int get format => 1;

  /// Glyphs with cursive anchors.
  final Coverage? coverage;

  /// Entry and exit anchors in coverage order.
  final List<EntryExitRecord> entries;
}

/// A mark's attachment class and anchor.
final class MarkRecord {
  MarkRecord._(this.classValue, this.anchor);

  /// The class selecting a column of the receiving anchor array.
  final int classValue;

  /// The mark's attachment point.
  final Anchor? anchor;
}

/// Mark attachment to base glyphs.
final class MarkBasePositioning implements LayoutSubtable {
  MarkBasePositioning._(
    this.markCoverage,
    this.baseCoverage,
    this.classCount,
    this.marks,
    this.baseAnchors,
  );

  /// Reads mark-to-base positioning format 1.
  factory MarkBasePositioning.parse(FontBytes data) {
    _requireFormat(data.u16(0), 1);
    data.check(0, 12);
    final classes = data.u16(6);
    return MarkBasePositioning._(
      layoutOffset(data, data.u16(2), Coverage.parse),
      layoutOffset(data, data.u16(4), Coverage.parse),
      classes,
      layoutOffset(data, data.u16(8), _marks),
      layoutOffset(data, data.u16(10), (bytes) => _anchors(bytes, classes)),
    );
  }

  @override
  int get format => 1;

  /// Mark glyphs in mark record order.
  final Coverage? markCoverage;

  /// Base glyphs in anchor row order.
  final Coverage? baseCoverage;

  /// The number of mark classes and anchor columns.
  final int classCount;

  /// Mark attachment records in coverage order.
  final List<MarkRecord>? marks;

  /// Base glyph rows with one anchor per mark class.
  final List<List<Anchor?>>? baseAnchors;
}

/// Mark attachment to individual ligature components.
final class MarkLigaturePositioning implements LayoutSubtable {
  MarkLigaturePositioning._(
    this.markCoverage,
    this.ligatureCoverage,
    this.classCount,
    this.marks,
    this.ligatureAnchors,
  );

  /// Reads mark-to-ligature positioning format 1.
  factory MarkLigaturePositioning.parse(FontBytes data) {
    _requireFormat(data.u16(0), 1);
    data.check(0, 12);
    final classes = data.u16(6);
    return MarkLigaturePositioning._(
      layoutOffset(data, data.u16(2), Coverage.parse),
      layoutOffset(data, data.u16(4), Coverage.parse),
      classes,
      layoutOffset(data, data.u16(8), _marks),
      layoutOffset(data, data.u16(10), (array) {
        return List.unmodifiable(
          layoutOffsets(
            array,
            layoutUint16s(array, 2, array.u16(0)),
            (attach) => _anchors(attach, classes),
          ),
        );
      }),
    );
  }

  @override
  int get format => 1;

  /// Mark glyphs in mark record order.
  final Coverage? markCoverage;

  /// Ligature glyphs in ligature array order.
  final Coverage? ligatureCoverage;

  /// The number of mark classes and anchor columns.
  final int classCount;

  /// Mark attachment records in coverage order.
  final List<MarkRecord>? marks;

  /// Ligatures containing component rows with one anchor per mark class.
  final List<List<List<Anchor?>>?>? ligatureAnchors;
}

/// Mark attachment to other marks.
final class MarkMarkPositioning implements LayoutSubtable {
  MarkMarkPositioning._(
    this.mark1Coverage,
    this.mark2Coverage,
    this.classCount,
    this.marks,
    this.mark2Anchors,
  );

  /// Reads mark-to-mark positioning format 1.
  factory MarkMarkPositioning.parse(FontBytes data) {
    _requireFormat(data.u16(0), 1);
    data.check(0, 12);
    final classes = data.u16(6);
    return MarkMarkPositioning._(
      layoutOffset(data, data.u16(2), Coverage.parse),
      layoutOffset(data, data.u16(4), Coverage.parse),
      classes,
      layoutOffset(data, data.u16(8), _marks),
      layoutOffset(data, data.u16(10), (bytes) => _anchors(bytes, classes)),
    );
  }

  @override
  int get format => 1;

  /// Attaching mark glyphs in mark record order.
  final Coverage? mark1Coverage;

  /// Receiving mark glyphs in anchor row order.
  final Coverage? mark2Coverage;

  /// The number of mark classes and anchor columns.
  final int classCount;

  /// Attaching mark records in coverage order.
  final List<MarkRecord>? marks;

  /// Receiving mark rows with one anchor per mark class.
  final List<List<Anchor?>>? mark2Anchors;
}

List<MarkRecord> _marks(FontBytes data) {
  final count = layoutCount(data, 2, data.u16(0), 4);
  return List.unmodifiable([
    for (var i = 0; i < count; i++)
      MarkRecord._(data.u16(2 + i * 4), _anchor(data, data.u16(4 + i * 4))),
  ]);
}

List<List<Anchor?>> _anchors(FontBytes data, int columns) {
  final storedRows = data.u16(0);
  if (columns == 0) return const [];
  final count = layoutCount(data, 2, storedRows, columns * 2);
  return List.unmodifiable([
    for (var row = 0; row < count; row++)
      List<Anchor?>.unmodifiable([
        for (var col = 0; col < columns; col++)
          _anchor(data, data.u16(2 + (row * columns + col) * 2)),
      ]),
  ]);
}

void _requireFormat(int actual, int expected) {
  if (actual != expected) {
    throw const FontFormatException('unsupported positioning format');
  }
}
