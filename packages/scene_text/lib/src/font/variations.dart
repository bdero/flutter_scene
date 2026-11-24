import 'dart:math' as math;
import 'dart:typed_data';

import 'font_data.dart';

/// One design axis and its user coordinate range.
final class VariationAxis {
  const VariationAxis._(
    this.tag,
    this.minValue,
    this.defaultValue,
    this.maxValue,
    this.flags,
    this.nameId,
  );

  /// The four-character axis tag.
  final String tag;

  /// The smallest supported user coordinate.
  final double minValue;

  /// The user coordinate of the default design.
  final double defaultValue;

  /// The largest supported user coordinate.
  final double maxValue;

  /// The axis flags from the font variations table.
  final int flags;

  /// The name table identifier for the axis display name.
  final int nameId;
}

/// A named position in a font's design space.
final class NamedInstance {
  NamedInstance._(
    this.nameId,
    this.flags,
    Map<String, double> coordinates,
    this.postScriptNameId,
  ) : coordinates = Map.unmodifiable(coordinates);

  /// The name table identifier for the instance subfamily name.
  final int nameId;

  /// The instance flags from the font variations table.
  final int flags;

  /// The user coordinates, keyed by axis tag.
  final Map<String, double> coordinates;

  /// The optional name table identifier for the PostScript name.
  final int? postScriptNameId;
}

/// Axis definitions and optional axis normalization maps.
final class VariationTables {
  VariationTables._(this.axes, this.namedInstances, this._maps);

  /// Parses the OpenType fvar and avar tables.
  factory VariationTables.parse(FontBytes fvar, FontBytes? avar) {
    // OpenType 1.9.1, fvar table.
    fvar.check(0, 16);
    if (fvar.u16(0) != 1) {
      throw const FontFormatException('unsupported fvar version');
    }
    final axisOffset = fvar.u16(4);
    final axisCount = fvar.u16(8);
    if (axisCount == 0) return VariationTables._(const [], const [], null);
    final axisSize = fvar.u16(10);
    final instanceCount = fvar.u16(12);
    final instanceSize = fvar.u16(14);
    if (axisOffset < 16 || axisSize < 20 || instanceSize < 4 + axisCount * 4) {
      throw const FontFormatException('invalid fvar record size');
    }
    fvar.check(axisOffset, axisCount * axisSize);
    final instanceOffset = axisOffset + axisCount * axisSize;
    fvar.check(instanceOffset, instanceCount * instanceSize);
    final axes = <VariationAxis>[];
    for (var i = 0; i < axisCount; i++) {
      final o = axisOffset + i * axisSize;
      final def = fvar.fixed(o + 8);
      // A range that excludes the default widens to include it, and axes
      // that share a tag are kept; a coordinate for that tag sets them all.
      axes.add(
        VariationAxis._(
          tagName(fvar.u32(o)),
          math.min(fvar.fixed(o + 4), def),
          def,
          math.max(fvar.fixed(o + 12), def),
          fvar.u16(o + 16),
          fvar.u16(o + 18),
        ),
      );
    }
    final instances = <NamedInstance>[];
    for (var i = 0; i < instanceCount; i++) {
      final o = instanceOffset + i * instanceSize;
      final coordinates = <String, double>{};
      for (var j = 0; j < axisCount; j++) {
        coordinates[axes[j].tag] = fvar.fixed(o + 4 + j * 4);
      }
      final psName = instanceSize >= 6 + axisCount * 4
          ? fvar.u16(o + 4 + axisCount * 4)
          : null;
      instances.add(
        NamedInstance._(
          fvar.u16(o),
          fvar.u16(o + 2),
          coordinates,
          psName == 0xffff ? null : psName,
        ),
      );
    }
    return VariationTables._(
      List.unmodifiable(axes),
      List.unmodifiable(instances),
      avar == null || axisCount == 0 ? null : _readAvar(avar, axisCount),
    );
  }

  /// The axes in their stored order.
  final List<VariationAxis> axes;

  /// The named design positions in their stored order.
  final List<NamedInstance> namedInstances;

  final List<List<(double, double)>>? _maps;

  static List<List<(double, double)>> _readAvar(FontBytes data, int axisCount) {
    // OpenType 1.9.1, avar table, segment maps.
    data.check(0, 8);
    if (data.u16(0) == 2) {
      // TODO(text-avar2): apply version 2 index maps and variation store deltas.
      throw const FontFormatException('avar version 2 is not supported yet');
    }
    if (data.u16(0) != 1 || data.u16(2) != 0 || data.u16(6) != axisCount) {
      throw const FontFormatException('invalid avar header');
    }
    data.check(8, axisCount * 2);
    var o = 8;
    final maps = <List<(double, double)>>[];
    for (var i = 0; i < axisCount; i++) {
      final count = data.u16(o);
      o += 2;
      data.check(o, count * 4);
      final map = <(double, double)>[];
      for (var j = 0; j < count; j++) {
        final from = data.f2dot14(o);
        final to = data.f2dot14(o + 2);
        o += 4;
        if (from < -1 || from > 1 || to < -1 || to > 1) {
          throw const FontFormatException('avar coordinate out of range');
        }
        if (map.isNotEmpty && (from <= map.last.$1 || to < map.last.$2)) {
          continue;
        }
        map.add((from, to));
      }
      final anchors =
          map.contains((-1.0, -1.0)) &&
          map.contains((0.0, 0.0)) &&
          map.contains((1.0, 1.0));
      maps.add(anchors ? map : const []);
    }
    return maps;
  }

  /// Clamps and maps user coordinates to normalized F2DOT14 values.
  Float64List normalize(Map<String, double> coordinates) =>
      _normalize(coordinates, fixedPrecision: true);

  /// Normalizes user coordinates without quantizing interpolation values.
  ///
  /// Use [normalize] for stored F2DOT14 coordinates and range comparisons.
  Float64List normalizeForInterpolation(Map<String, double> coordinates) =>
      _normalize(coordinates, fixedPrecision: false);

  Float64List _normalize(
    Map<String, double> coordinates, {
    required bool fixedPrecision,
  }) {
    // OpenType 1.9.1, Variations overview, coordinate normalization.
    final result = Float64List(axes.length);
    for (var i = 0; i < axes.length; i++) {
      final axis = axes[i];
      var value = coordinates[axis.tag] ?? axis.defaultValue;
      if (value.isNaN) {
        throw const FontFormatException('variation coordinate is NaN');
      }
      value = value.clamp(axis.minValue, axis.maxValue);
      if (fixedPrecision) value = _fixed(value);
      var normalized = value < axis.defaultValue
          ? (value - axis.defaultValue) / (axis.defaultValue - axis.minValue)
          : value > axis.defaultValue
          ? (value - axis.defaultValue) / (axis.maxValue - axis.defaultValue)
          : 0.0;
      if (fixedPrecision) normalized = _fixed(normalized);
      normalized = normalized.clamp(-1.0, 1.0);
      final map = _maps?[i];
      if (map != null && map.isNotEmpty) {
        for (var j = 1; j < map.length; j++) {
          final (x1, y1) = map[j];
          if (normalized > x1) continue;
          final (x0, y0) = map[j - 1];
          var ratio = (normalized - x0) / (x1 - x0);
          if (fixedPrecision) ratio = _fixed(ratio);
          var delta = ratio * (y1 - y0);
          if (fixedPrecision) delta = _fixed(delta);
          normalized = y0 + delta;
          break;
        }
      }
      normalized = normalized.clamp(-1.0, 1.0);
      // Floor division rather than a shift, which is unsigned on the web.
      result[i] = fixedPrecision
          ? (((normalized * 65536).round() + 2) / 4).floor() / 16384
          : normalized;
    }
    return result;
  }

  static double _fixed(double value) => (value * 65536 + 0.5).floor() / 65536;
}

/// An OpenType item variation store shared by metrics and outline readers.
final class ItemVariationStore {
  ItemVariationStore._(
    this.axisCount,
    this._regionCount,
    this._regions,
    this._items,
  );

  /// Parses a store starting at [offset] within [data].
  factory ItemVariationStore.parse(
    FontBytes data,
    int offset, {
    required int axisCount,
  }) {
    // OpenType 1.9.1, Common table formats, Item Variation Store.
    final bytes = data.from(offset);
    if (bytes.u16(0) != 1) {
      throw const FontFormatException(
        'unsupported item variation store format',
      );
    }
    final regionOffset = bytes.u32(2);
    final itemCount = bytes.u16(6);
    bytes.check(8, itemCount * 4);
    final regions = bytes.from(regionOffset);
    final storedAxes = regions.u16(0);
    final regionCount = regions.u16(2);
    if (storedAxes != axisCount || regionCount >= 0x8000) {
      throw const FontFormatException('invalid variation region list');
    }
    regions.check(4, storedAxes * regionCount * 6);
    final values = Float64List(storedAxes * regionCount * 3);
    for (var i = 0; i < values.length; i++) {
      values[i] = regions.f2dot14(4 + i * 2);
      if (values[i] < -1 || values[i] > 1) {
        throw const FontFormatException(
          'variation region coordinate out of range',
        );
      }
    }
    final items = <_ItemData?>[];
    for (var i = 0; i < itemCount; i++) {
      final itemOffset = bytes.u32(8 + i * 4);
      if (itemOffset == 0) {
        items.add(null);
        continue;
      }
      final item = bytes.from(itemOffset);
      final rows = item.u16(0);
      final wordField = item.u16(2);
      final columns = item.u16(4);
      final words = wordField & 0x7fff;
      final longWords = wordField & 0x8000 != 0;
      if (words > columns) {
        throw const FontFormatException(
          'word delta count exceeds region count',
        );
      }
      item.check(6, columns * 2);
      final indexes = Uint16List(columns);
      for (var j = 0; j < columns; j++) {
        final index = item.u16(6 + j * 2);
        if (index >= regionCount) {
          throw const FontFormatException(
            'variation region index out of range',
          );
        }
        indexes[j] = index;
      }
      final rowSize = (columns + words) * (longWords ? 2 : 1);
      final deltas = item.sub(6 + columns * 2, rowSize * rows);
      items.add(_ItemData(rows, words, longWords, indexes, deltas, rowSize));
    }
    return ItemVariationStore._(axisCount, regionCount, values, items);
  }

  /// The number of normalized coordinates each region uses.
  final int axisCount;
  final int _regionCount;
  final Float64List _regions;
  final List<_ItemData?> _items;

  /// The region scalars at [coordinates], in stored region order.
  Float64List scalars(List<double> coordinates) {
    if (coordinates.length != axisCount) {
      throw const FontFormatException('variation coordinate count mismatch');
    }
    final result = Float64List(_regionCount);
    for (var region = 0; region < result.length; region++) {
      var scalar = 1.0;
      for (var axis = 0; axis < axisCount; axis++) {
        final o = (region * axisCount + axis) * 3;
        final start = _regions[o],
            peak = _regions[o + 1],
            end = _regions[o + 2];
        final coordinate = coordinates[axis];
        if (peak == 0 || start > peak || peak > end || (start < 0 && end > 0)) {
          continue;
        }
        if (coordinate == peak) continue;
        if (coordinate <= start || coordinate >= end) {
          scalar = 0;
          break;
        }
        scalar *= coordinate < peak
            ? (coordinate - start) / (peak - start)
            : (end - coordinate) / (end - peak);
      }
      result[region] = scalar;
    }
    return result;
  }

  /// The region indices item data [outer] weights its deltas by, which is
  /// all a CFF2 store's item data holds.
  Uint16List regionIndexes(int outer) {
    if (outer < 0 || outer >= _items.length) {
      throw const FontFormatException('variation outer index out of range');
    }
    return _items[outer]?.indexes ?? Uint16List(0);
  }

  /// Evaluates the delta set selected by [outer] and [inner].
  double delta(int outer, int inner, List<double> coordinates) =>
      deltaForScalars(outer, inner, scalars(coordinates));

  /// Evaluates a delta set using previously computed region [scalars].
  double deltaForScalars(int outer, int inner, List<double> scalars) {
    if (outer == 0xffff && inner == 0xffff) return 0;
    if (outer < 0 || outer >= _items.length) {
      throw const FontFormatException('variation outer index out of range');
    }
    final item = _items[outer];
    if (item == null) return 0;
    if (inner < 0 || inner >= item.rows) {
      throw const FontFormatException('variation inner index out of range');
    }
    var o = inner * item.rowSize;
    var result = 0.0;
    for (var i = 0; i < item.indexes.length; i++) {
      final index = item.indexes[i];
      if (index >= scalars.length) {
        throw const FontFormatException('variation scalar count mismatch');
      }
      int value;
      if (item.longWords) {
        value = i < item.words ? item.data.i32(o) : item.data.i16(o);
        o += i < item.words ? 4 : 2;
      } else {
        value = i < item.words ? item.data.i16(o) : item.data.i8(o);
        o += i < item.words ? 2 : 1;
      }
      result += value * scalars[index];
    }
    return result;
  }
}

final class _ItemData {
  _ItemData(
    this.rows,
    this.words,
    this.longWords,
    this.indexes,
    this.data,
    this.rowSize,
  );

  final int rows;
  final int words;
  final bool longWords;
  final Uint16List indexes;
  final FontBytes data;
  final int rowSize;
}

/// A compact map from item indices to outer and inner delta-set indices.
final class DeltaSetIndexMap {
  DeltaSetIndexMap._(this._entries, this._innerBits);

  /// Parses either count format at [offset] within [data].
  factory DeltaSetIndexMap.parse(FontBytes data, int offset) {
    final bytes = data.from(offset);
    final format = bytes.u8(0);
    final entryFormat = bytes.u8(1);
    if (format > 1 || entryFormat & 0xc0 != 0) {
      throw const FontFormatException('invalid delta-set index map format');
    }
    final count = format == 0 ? bytes.u16(2) : bytes.u32(2);
    final start = format == 0 ? 4 : 6;
    final size = ((entryFormat >> 4) & 3) + 1;
    final innerBits = (entryFormat & 15) + 1;
    if (count == 0 || innerBits > size * 8) {
      throw const FontFormatException('invalid delta-set index map entry');
    }
    bytes.check(start, count * size);
    final entries = Uint32List(count);
    for (var i = 0; i < count; i++) {
      final o = start + i * size;
      entries[i] = switch (size) {
        1 => bytes.u8(o),
        2 => bytes.u16(o),
        3 => bytes.u24(o),
        _ => bytes.u32(o),
      };
    }
    return DeltaSetIndexMap._(entries, innerBits);
  }

  final Uint32List _entries;
  final int _innerBits;

  /// Maps [index], repeating the last mapping for larger indices.
  ({int outer, int inner}) index(int index) {
    if (index < 0) {
      throw const FontFormatException('negative delta-set mapping index');
    }
    final entry =
        _entries[index < _entries.length ? index : _entries.length - 1];
    final divisor = 1 << _innerBits;
    return (outer: entry ~/ divisor, inner: entry % divisor);
  }
}

/// Horizontal advance variations and their shared item variation store.
final class HvarTable {
  HvarTable._(this.store, this._advances);

  /// Parses an OpenType HVAR table for [axisCount] axes.
  factory HvarTable.parse(FontBytes data, {required int axisCount}) {
    // OpenType 1.9.1, HVAR table.
    data.check(0, 20);
    if (data.u16(0) != 1 || data.u16(2) != 0 || data.u32(4) == 0) {
      throw const FontFormatException('invalid HVAR header');
    }
    final store = ItemVariationStore.parse(
      data,
      data.u32(4),
      axisCount: axisCount,
    );
    final mapOffset = data.u32(8);
    final map = mapOffset == 0 ? null : DeltaSetIndexMap.parse(data, mapOffset);
    return HvarTable._(store, map);
  }

  /// The item variation store used by this table.
  final ItemVariationStore store;
  final DeltaSetIndexMap? _advances;

  /// The advance delta for [glyph] at [coordinates].
  double advanceDelta(int glyph, List<double> coordinates) {
    final index = _advances?.index(glyph) ?? (outer: 0, inner: glyph);
    return store.delta(index.outer, index.inner, coordinates);
  }
}

/// Tagged font metric variations and their shared item variation store.
final class MvarTable {
  MvarTable._(this.store, this._records);

  /// Parses an OpenType MVAR table for [axisCount] axes.
  factory MvarTable.parse(FontBytes data, {required int axisCount}) {
    // OpenType 1.9.1, MVAR table.
    data.check(0, 12);
    if (data.u16(0) != 1 || data.u16(2) != 0) {
      throw const FontFormatException('invalid MVAR version');
    }
    final size = data.u16(6);
    final count = data.u16(8);
    final offset = data.u16(10);
    if (size < 8 || (count > 0 && offset == 0)) {
      throw const FontFormatException('invalid MVAR records');
    }
    data.check(12, count * size);
    final records = <String, ({int outer, int inner})>{};
    for (var i = 0; i < count; i++) {
      final o = 12 + i * size;
      records[tagName(data.u32(o))] = (
        outer: data.u16(o + 4),
        inner: data.u16(o + 6),
      );
    }
    return MvarTable._(
      offset == 0
          ? null
          : ItemVariationStore.parse(data, offset, axisCount: axisCount),
      records,
    );
  }

  /// The optional item variation store used by this table.
  final ItemVariationStore? store;
  final Map<String, ({int outer, int inner})> _records;

  /// The metric delta for [tag], or zero for a metric without variations.
  double delta(String tag, List<double> coordinates) {
    final index = _records[tag];
    if (index == null) return 0;
    return store!.delta(index.outer, index.inner, coordinates);
  }
}
