import 'dart:typed_data';

import '../font/font_data.dart';

/// Converts a malformed optional layout structure to an absent value.
T? layoutGuard<T>(T Function() read) {
  try {
    return read();
  } on FontFormatException {
    return null;
  }
}

/// Clamps a record count to the complete records remaining in [bytes].
int layoutCount(FontBytes bytes, int offset, int count, int stride) {
  if (offset < 0 || offset > bytes.length || count < 0 || stride <= 0) {
    return 0;
  }
  final available = (bytes.length - offset) ~/ stride;
  return count < available ? count : available;
}

/// Resolves a nonzero offset, isolating a malformed target.
T? layoutOffset<T>(FontBytes bytes, int offset, T Function(FontBytes) read) {
  if (offset <= 0 || offset >= bytes.length) return null;
  return layoutGuard(() => read(bytes.from(offset)));
}

/// Resolves an offset array, decoding shared targets only once.
List<T?> layoutOffsets<T>(
  FontBytes bytes,
  Iterable<int> offsets,
  T Function(FontBytes) read,
) {
  final cache = <int, T?>{};
  return [
    for (final offset in offsets)
      cache.putIfAbsent(offset, () => layoutOffset(bytes, offset, read)),
  ];
}

/// Reads complete unsigned 16-bit entries, truncating an overlong count.
List<int> layoutUint16s(FontBytes bytes, int offset, int count) => [
  for (var i = 0; i < layoutCount(bytes, offset, count, 2); i++)
    bytes.u16(offset + i * 2),
];

/// A layout lookup's typed payload.
abstract interface class LayoutSubtable {
  /// The subtable format number.
  int get format;
}

/// Common lookup qualifier bits.
abstract final class LookupFlags {
  /// Attach cursive glyphs from right to left.
  static const int rightToLeft = 0x0001;

  /// Ignore base glyphs.
  static const int ignoreBaseGlyphs = 0x0002;

  /// Ignore ligature glyphs.
  static const int ignoreLigatures = 0x0004;

  /// Ignore mark glyphs.
  static const int ignoreMarks = 0x0008;

  /// Restrict marks to the lookup's mark filtering set.
  static const int useMarkFilteringSet = 0x0010;

  /// The mark attachment class occupies the high byte.
  static const int markAttachmentTypeMask = 0xff00;
}

/// A consecutive glyph range and the coverage index of its first glyph.
final class CoverageRange {
  /// Creates a coverage range.
  const CoverageRange(this.first, this.last, this.firstIndex);

  /// The first glyph.
  final int first;

  /// The last glyph, inclusive.
  final int last;

  /// The coverage index of [first].
  final int firstIndex;
}

/// Glyph membership and coverage order in OpenType common table formats.
final class Coverage {
  Coverage._(this.format, this.ranges, this.length)
    : _starts = Uint16List(ranges.length),
      _ends = Uint16List(ranges.length),
      _indices = Uint32List(ranges.length),
      _firstGlyph = ranges.isEmpty ? 0 : ranges.first.first,
      _denseIndices = _coverageIndices(ranges) {
    for (var i = 0; i < ranges.length; i++) {
      final range = ranges[i];
      _starts[i] = range.first;
      _ends[i] = range.last;
      _indices[i] = range.firstIndex;
    }
  }

  final Uint16List _starts;
  final Uint16List _ends;
  final Uint32List _indices;
  final int _firstGlyph;
  final Uint32List? _denseIndices;

  /// Reads coverage format 1 or 2.
  ///
  /// Some fonts list a glyph twice in a row, or in two neighboring ranges. Such
  /// a glyph keeps its first index.
  factory Coverage.parse(FontBytes bytes) {
    final format = bytes.u16(0);
    final count = bytes.u16(2);
    final ranges = <CoverageRange>[];
    var length = 0;
    if (format == 1) {
      final glyphs = layoutUint16s(bytes, 4, count);
      for (var i = 1; i < glyphs.length; i++) {
        if (glyphs[i] < glyphs[i - 1]) {
          throw const FontFormatException('unordered coverage glyphs');
        }
      }
      for (var i = 0; i < glyphs.length; i++) {
        final first = i;
        while (i + 1 < glyphs.length && glyphs[i + 1] == glyphs[i] + 1) {
          i++;
        }
        ranges.add(CoverageRange(glyphs[first], glyphs[i], first));
        while (i + 1 < glyphs.length && glyphs[i + 1] == glyphs[i]) {
          i++;
        }
      }
      length = glyphs.length;
    } else if (format == 2) {
      for (var i = 0; i < layoutCount(bytes, 4, count, 6); i++) {
        final at = 4 + i * 6;
        var first = bytes.u16(at);
        final last = bytes.u16(at + 2);
        var index = bytes.u16(at + 4);
        if (last < first) continue;
        final end = index + last - first + 1;
        if (end > length) length = end;
        if (ranges.isNotEmpty) {
          final previous = ranges.last.last;
          if (first < previous) {
            throw const FontFormatException('unordered coverage ranges');
          }
          if (first == previous) {
            first++;
            index++;
            if (last < first) continue;
          }
        }
        ranges.add(CoverageRange(first, last, index));
      }
    } else {
      throw const FontFormatException('unsupported coverage format');
    }
    return Coverage._(format, ranges, length);
  }

  /// The original coverage format.
  final int format;

  /// The stored ranges in coverage order.
  final List<CoverageRange> ranges;

  /// One more than the greatest coverage index, or zero when empty.
  final int length;

  /// Returns a coverage index, or -1 when [glyph] is absent.
  int indexOf(int glyph) {
    final dense = _denseIndices;
    if (dense != null) {
      final at = glyph - _firstGlyph;
      return at >= 0 && at < dense.length ? dense[at] - 1 : -1;
    }
    final starts = _starts, ends = _ends;
    var low = 0, high = starts.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      final first = starts[mid];
      if (glyph < first) {
        high = mid;
      } else if (glyph > ends[mid]) {
        low = mid + 1;
      } else {
        return _indices[mid] + glyph - first;
      }
    }
    return -1;
  }

  /// Visits each stored range with its first coverage index.
  void forEachRange(void Function(int first, int last, int firstIndex) visit) {
    for (final range in ranges) {
      visit(range.first, range.last, range.firstIndex);
    }
  }
}

Uint32List? _coverageIndices(List<CoverageRange> ranges) {
  if (ranges.isEmpty) return null;
  final first = ranges.first.first;
  final span = ranges.last.last - first + 1;
  if (span > 4096) return null;
  var count = 0;
  for (final range in ranges) {
    count += range.last - range.first + 1;
  }
  if (count * 4 < span && ranges.length < 16) return null;
  final indices = Uint32List(span);
  for (final range in ranges) {
    for (var glyph = range.first; glyph <= range.last; glyph++) {
      indices[glyph - first] = range.firstIndex + glyph - range.first + 1;
    }
  }
  return indices;
}

/// A consecutive glyph range assigned to one class.
final class ClassRange {
  /// Creates a class range.
  const ClassRange(this.first, this.last, this.classValue);

  /// The first glyph.
  final int first;

  /// The last glyph, inclusive.
  final int last;

  /// The assigned class.
  final int classValue;
}

/// Explicit glyph classes, with class zero for unlisted glyphs.
final class ClassDef {
  ClassDef._(this.format, this.ranges)
    : _starts = Uint16List(ranges.length),
      _ends = Uint16List(ranges.length),
      _classes = Uint16List(ranges.length),
      _firstGlyph = ranges.isEmpty ? 0 : ranges.first.first,
      _denseClasses = _classValues(ranges) {
    for (var i = 0; i < ranges.length; i++) {
      final range = ranges[i];
      _starts[i] = range.first;
      _ends[i] = range.last;
      _classes[i] = range.classValue;
    }
  }

  final Uint16List _starts;
  final Uint16List _ends;
  final Uint16List _classes;
  final int _firstGlyph;
  final Uint16List? _denseClasses;

  /// Reads class definition format 1 or 2.
  factory ClassDef.parse(FontBytes bytes) {
    final format = bytes.u16(0);
    final ranges = <ClassRange>[];
    if (format == 1) {
      final first = bytes.u16(2);
      final values = layoutUint16s(bytes, 6, bytes.u16(4));
      for (var i = 0; i < values.length; i++) {
        final start = i;
        while (i + 1 < values.length && values[i + 1] == values[i]) {
          i++;
        }
        if (first + start > 65535) break;
        ranges.add(
          ClassRange(
            first + start,
            first + i > 65535 ? 65535 : first + i,
            values[start],
          ),
        );
      }
    } else if (format == 2) {
      final count = layoutCount(bytes, 4, bytes.u16(2), 6);
      for (var i = 0; i < count; i++) {
        final at = 4 + i * 6;
        final first = bytes.u16(at), last = bytes.u16(at + 2);
        if (last >= first) {
          if (ranges.isNotEmpty && first <= ranges.last.last) {
            throw const FontFormatException('unordered class ranges');
          }
          ranges.add(ClassRange(first, last, bytes.u16(at + 4)));
        }
      }
    } else {
      throw const FontFormatException('unsupported class definition format');
    }
    return ClassDef._(format, ranges);
  }

  /// The original class definition format.
  final int format;

  /// Explicit ranges, including explicit class zero.
  final List<ClassRange> ranges;

  /// Returns the class of [glyph], or zero when it is unlisted.
  int classOf(int glyph) {
    final dense = _denseClasses;
    if (dense != null) {
      final at = glyph - _firstGlyph;
      return at >= 0 && at < dense.length ? dense[at] : 0;
    }
    final starts = _starts, ends = _ends;
    var low = 0, high = starts.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (glyph < starts[mid]) {
        high = mid;
      } else if (glyph > ends[mid]) {
        low = mid + 1;
      } else {
        return _classes[mid];
      }
    }
    return 0;
  }

  /// Visits the explicitly listed glyph ranges and their classes.
  void forEachRange(void Function(int first, int last, int classValue) visit) {
    for (final range in ranges) {
      visit(range.first, range.last, range.classValue);
    }
  }
}

Uint16List? _classValues(List<ClassRange> ranges) {
  if (ranges.isEmpty) return null;
  final first = ranges.first.first;
  final span = ranges.last.last - first + 1;
  if (span > 4096) return null;
  var count = 0;
  for (final range in ranges) {
    count += range.last - range.first + 1;
  }
  if (count * 4 < span) return null;
  final classes = Uint16List(span);
  for (final range in ranges) {
    classes.fillRange(
      range.first - first,
      range.last - first + 1,
      range.classValue,
    );
  }
  return classes;
}

/// A pixel-size adjustment or variation-store reference.
sealed class DeviceTable {
  /// Creates a device table.
  const DeviceTable();

  /// Reads a hinting device or variation index table.
  static DeviceTable parse(FontBytes bytes) {
    final first = bytes.u16(0), second = bytes.u16(2);
    final format = bytes.u16(4);
    if (format == 0x8000) return VariationDevice(first, second);
    if (format < 1 || format > 3 || second < first) {
      throw const FontFormatException('unsupported device table');
    }
    final bits = 1 << format, perWord = 16 ~/ (1 << format);
    final maximum = ((bytes.length - 6) ~/ 2) * perWord;
    final requested = second - first + 1;
    final count = requested < maximum ? requested : maximum;
    final mask = (1 << bits) - 1, sign = 1 << (bits - 1);
    final values = <int>[];
    for (var i = 0; i < count; i++) {
      var value =
          (bytes.u16(6 + (i ~/ perWord) * 2) >>
              (16 - bits * (i % perWord + 1))) &
          mask;
      if (value & sign != 0) value -= 1 << bits;
      values.add(value);
    }
    return HintingDevice(first, second, format, values);
  }

  /// The stored delta format, or 0x8000 for variation indices.
  int get deltaFormat;
}

/// Pixel corrections over an inclusive range of sizes.
final class HintingDevice extends DeviceTable {
  /// Creates a device correction series.
  const HintingDevice(
    this.startSize,
    this.endSize,
    this.deltaFormat,
    this.values,
  );

  /// The first pixels-per-em size.
  final int startSize;

  /// The last pixels-per-em size.
  final int endSize;

  @override
  final int deltaFormat;

  /// Signed corrections, starting at [startSize].
  final List<int> values;
}

/// A delta-set address in an item variation store.
final class VariationDevice extends DeviceTable {
  /// Creates a variation index.
  const VariationDevice(this.outerIndex, this.innerIndex);

  /// The item variation data index.
  final int outerIndex;

  /// The delta-set index within that data.
  final int innerIndex;

  @override
  int get deltaFormat => 0x8000;
}

/// A tagged layout record, retaining absent offset targets.
final class LayoutRecord<T> {
  /// Creates a tagged record.
  const LayoutRecord(this.tag, this.value);

  /// The four-character tag.
  final String tag;

  /// The target, or null when its offset is malformed.
  final T? value;
}

/// Language-specific required and optional feature indices.
final class LangSys {
  LangSys._(this.requiredFeatureIndex, this.featureIndices);

  /// Reads a language system table.
  factory LangSys.parse(FontBytes bytes) =>
      LangSys._(bytes.u16(2), layoutUint16s(bytes, 6, bytes.u16(4)));

  /// The required feature index, or 0xFFFF when none is required.
  final int requiredFeatureIndex;

  /// Optional feature indices in stored order.
  final List<int> featureIndices;
}

/// Default and tagged language systems for one script.
final class LayoutScript {
  LayoutScript._(this.defaultLangSys, this.languages);

  /// Reads a script table.
  factory LayoutScript.parse(FontBytes bytes) => LayoutScript._(
    layoutOffset(bytes, bytes.u16(0), LangSys.parse),
    _tagged(bytes, 4, bytes.u16(2), LangSys.parse),
  );

  /// The default language system, when present.
  final LangSys? defaultLangSys;

  /// Tagged language systems in stored order.
  final List<LayoutRecord<LangSys>> languages;
}

List<LayoutRecord<T>> _tagged<T>(
  FontBytes bytes,
  int start,
  int count,
  T Function(FontBytes) read,
) {
  final length = layoutCount(bytes, start, count, 6);
  final targets = layoutOffsets(bytes, [
    for (var i = 0; i < length; i++) bytes.u16(start + i * 6 + 4),
  ], read);
  return [
    for (var i = 0; i < length; i++)
      LayoutRecord(tagName(bytes.u32(start + i * 6)), targets[i]),
  ];
}

/// Tagged scripts in a layout table.
final class ScriptList {
  ScriptList._(this.records);

  /// Reads the script list.
  factory ScriptList.parse(FontBytes bytes) =>
      ScriptList._(_tagged(bytes, 2, bytes.u16(0), LayoutScript.parse));

  /// Scripts in stored tag order.
  final List<LayoutRecord<LayoutScript>> records;

  /// Finds the first script with [tag].
  LayoutScript? operator [](String tag) {
    for (final record in records) {
      if (record.tag == tag) return record.value;
    }
    return null;
  }
}

/// Lookup indices and uninterpreted feature parameters.
final class LayoutFeature {
  LayoutFeature._(this.lookupIndices, this.paramsOffset, this.params);

  /// Reads a feature table.
  factory LayoutFeature.parse(FontBytes bytes) {
    final offset = bytes.u16(0);
    return LayoutFeature._(
      layoutUint16s(bytes, 4, bytes.u16(2)),
      offset,
      layoutOffset(bytes, offset, (data) => data),
    );
  }

  /// Lookup indices in application order.
  final List<int> lookupIndices;

  /// The raw feature-parameters offset relative to this feature.
  final int paramsOffset;

  /// Raw bytes from the feature parameters, when its offset is valid.
  final FontBytes? params;
}

/// Indexed, tagged features in a layout table.
final class FeatureList {
  FeatureList._(this.records);

  /// Reads a feature list.
  factory FeatureList.parse(FontBytes bytes) =>
      FeatureList._(_tagged(bytes, 2, bytes.u16(0), LayoutFeature.parse));

  /// Feature records in index order.
  final List<LayoutRecord<LayoutFeature>> records;
}

/// A feature-variation condition.
sealed class LayoutCondition {
  /// Creates a feature condition.
  const LayoutCondition();

  /// The condition format number.
  int get format;

  /// Reads condition formats 1 through 5 with bounded recursion.
  static LayoutCondition parse(FontBytes bytes) => _parse(bytes, 0, {});

  static LayoutCondition _parse(
    FontBytes bytes,
    int depth,
    Map<int, LayoutCondition> cache,
  ) {
    final key = bytes.data.offsetInBytes;
    final cached = cache[key];
    if (cached != null) return cached;
    final parsed = _read(bytes, depth, cache);
    cache[key] = parsed;
    return parsed;
  }

  static LayoutCondition _read(
    FontBytes bytes,
    int depth,
    Map<int, LayoutCondition> cache,
  ) {
    if (depth >= 32) {
      throw const FontFormatException('condition nesting exceeds 32 levels');
    }
    final format = bytes.u16(0);
    switch (format) {
      case 1:
        return AxisRangeCondition(
          bytes.u16(2),
          bytes.f2dot14(4),
          bytes.f2dot14(6),
        );
      case 2:
        return ValueCondition(bytes.i16(2), bytes.u32(4));
      case 3:
      case 4:
        final count = layoutCount(bytes, 3, bytes.u8(2), 3);
        final children = <LayoutCondition?>[
          for (var i = 0; i < count; i++)
            layoutOffset(
              bytes,
              bytes.u24(3 + i * 3),
              (child) => _parse(child, depth + 1, cache),
            ),
        ];
        return format == 3 ? AndCondition(children) : OrCondition(children);
      case 5:
        return NegateCondition(
          layoutOffset(
            bytes,
            bytes.u24(2),
            (child) => _parse(child, depth + 1, cache),
          ),
        );
      default:
        throw const FontFormatException('unsupported feature condition');
    }
  }
}

/// Tests a normalized axis coordinate against an inclusive range.
final class AxisRangeCondition extends LayoutCondition {
  /// Creates an axis range condition.
  const AxisRangeCondition(this.axisIndex, this.minimum, this.maximum);

  @override
  int get format => 1;

  /// The variation axis index.
  final int axisIndex;

  /// The inclusive minimum coordinate.
  final double minimum;

  /// The inclusive maximum coordinate.
  final double maximum;
}

/// Tests whether a default value plus its variation delta is positive.
final class ValueCondition extends LayoutCondition {
  /// Creates a value condition.
  const ValueCondition(this.defaultValue, this.variationIndex);

  @override
  int get format => 2;

  /// The value at the default instance.
  final int defaultValue;

  /// The packed outer and inner item variation indices.
  final int variationIndex;
}

/// Requires every child condition to hold.
final class AndCondition extends LayoutCondition {
  /// Creates a conjunction.
  const AndCondition(this.conditions);

  @override
  int get format => 3;

  /// Child conditions, retaining malformed targets as null.
  final List<LayoutCondition?> conditions;
}

/// Requires at least one child condition to hold.
final class OrCondition extends LayoutCondition {
  /// Creates a disjunction.
  const OrCondition(this.conditions);

  @override
  int get format => 4;

  /// Child conditions, retaining malformed targets as null.
  final List<LayoutCondition?> conditions;
}

/// Negates one child condition.
final class NegateCondition extends LayoutCondition {
  /// Creates a negation.
  const NegateCondition(this.condition);

  @override
  int get format => 5;

  /// The child condition, or null when its offset is malformed.
  final LayoutCondition? condition;
}

/// The conditions that select one feature-table substitution.
final class ConditionSet {
  ConditionSet._(this.conditions);

  /// Reads a condition set.
  factory ConditionSet.parse(FontBytes bytes) {
    final count = layoutCount(bytes, 2, bytes.u16(0), 4);
    final cache = <int, LayoutCondition>{};
    return ConditionSet._(
      layoutOffsets(bytes, [
        for (var i = 0; i < count; i++) bytes.u32(2 + i * 4),
      ], (condition) => LayoutCondition._parse(condition, 0, cache)),
    );
  }

  /// All conditions must hold for the set to match.
  final List<LayoutCondition?> conditions;
}

/// One feature table replacement.
final class FeatureSubstitution {
  /// Creates a feature substitution.
  const FeatureSubstitution(this.featureIndex, this.alternateFeature);

  /// The original feature's index.
  final int featureIndex;

  /// The replacement feature, or null for a malformed target.
  final LayoutFeature? alternateFeature;
}

/// A versioned list of feature table replacements.
final class FeatureTableSubstitution {
  FeatureTableSubstitution._(this.substitutions);

  /// Reads a feature table substitution.
  factory FeatureTableSubstitution.parse(FontBytes bytes) {
    if (bytes.u16(0) != 1) {
      throw const FontFormatException(
        'unsupported feature substitution version',
      );
    }
    final count = layoutCount(bytes, 6, bytes.u16(4), 6);
    final alternates = layoutOffsets(bytes, [
      for (var i = 0; i < count; i++) bytes.u32(8 + i * 6),
    ], LayoutFeature.parse);
    return FeatureTableSubstitution._([
      for (var i = 0; i < count; i++)
        FeatureSubstitution(bytes.u16(6 + i * 6), alternates[i]),
    ]);
  }

  /// Feature replacements in stored order.
  final List<FeatureSubstitution> substitutions;
}

/// Conditions and substitutions for a variable-font feature alternative.
final class FeatureVariationRecord {
  /// Creates a conditional feature alternative.
  const FeatureVariationRecord(this.conditionSet, this.substitutions);

  /// The selecting conditions, or null for a malformed target.
  final ConditionSet? conditionSet;

  /// The replacements, or null for a malformed target.
  final FeatureTableSubstitution? substitutions;
}

/// Conditional alternatives for layout features.
final class FeatureVariations {
  FeatureVariations._(this.records);

  /// Reads feature alternatives under major version 1.
  factory FeatureVariations.parse(FontBytes bytes) {
    if (bytes.u16(0) != 1) {
      throw const FontFormatException('unsupported feature variations version');
    }
    final count = layoutCount(bytes, 8, bytes.u32(4), 8);
    final conditions = layoutOffsets(bytes, [
      for (var i = 0; i < count; i++) bytes.u32(8 + i * 8),
    ], ConditionSet.parse);
    final substitutions = layoutOffsets(bytes, [
      for (var i = 0; i < count; i++) bytes.u32(12 + i * 8),
    ], FeatureTableSubstitution.parse);
    // TODO(text-lookup-variations): Read version 1.1 lookup variation records.
    return FeatureVariations._([
      for (var i = 0; i < count; i++)
        FeatureVariationRecord(conditions[i], substitutions[i]),
    ]);
  }

  /// Alternatives in priority order.
  final List<FeatureVariationRecord> records;
}

/// Shared GSUB and GPOS table header and lists.
final class LayoutTableHeader {
  LayoutTableHeader._(
    this.minorVersion,
    this.scriptList,
    this.featureList,
    this.featureVariations,
    this.lookupOffsets,
  );

  /// Reads a version 1.0 or 1.1 header and independently guarded lists.
  factory LayoutTableHeader.parse(FontBytes bytes) {
    final major = bytes.u16(0), minor = bytes.u16(2);
    if (major != 1 || minor > 1) {
      throw const FontFormatException('unsupported layout table version');
    }
    bytes.check(0, minor == 1 ? 14 : 10);
    final lookupStart = bytes.u16(8);
    final offsets = layoutOffset(
      bytes,
      lookupStart,
      (list) => layoutUint16s(
        list,
        2,
        list.u16(0),
      ).map((offset) => offset == 0 ? 0 : lookupStart + offset).toList(),
    );
    return LayoutTableHeader._(
      minor,
      layoutOffset(bytes, bytes.u16(4), ScriptList.parse),
      layoutOffset(bytes, bytes.u16(6), FeatureList.parse),
      minor == 1
          ? layoutOffset(bytes, bytes.u32(10), FeatureVariations.parse)
          : null,
      offsets ?? [],
    );
  }

  /// The minor version under major version 1.
  final int minorVersion;

  /// Script and language selections.
  final ScriptList? scriptList;

  /// Indexed features.
  final FeatureList? featureList;

  /// Variable feature alternatives.
  final FeatureVariations? featureVariations;

  /// Lookup offsets relative to the layout table, with zero for null entries.
  final List<int> lookupOffsets;
}

/// Applies another lookup at one position in an input sequence.
final class SequenceLookupRecord {
  /// Creates a sequence lookup record.
  const SequenceLookupRecord(this.sequenceIndex, this.lookupListIndex);

  /// The input sequence position.
  final int sequenceIndex;

  /// The lookup to apply.
  final int lookupListIndex;
}

List<SequenceLookupRecord> _lookupRecords(
  FontBytes bytes,
  int offset,
  int count,
) => [
  for (var i = 0; i < layoutCount(bytes, offset, count, 4); i++)
    SequenceLookupRecord(
      bytes.u16(offset + i * 4),
      bytes.u16(offset + i * 4 + 2),
    ),
];

/// One glyph or class sequence rule, with the first input supplied by its set.
final class SequenceRule {
  SequenceRule._(this.input, this.lookupRecords);

  /// Reads a contextual rule.
  factory SequenceRule.parse(FontBytes bytes) {
    final glyphCount = bytes.u16(0), recordCount = bytes.u16(2);
    // A rule with no input still matches, but none of its lookups can run.
    if (glyphCount == 0) return SequenceRule._(const [], const []);
    return SequenceRule._(
      layoutUint16s(bytes, 4, glyphCount - 1),
      _lookupRecords(bytes, 4 + (glyphCount - 1) * 2, recordCount),
    );
  }

  /// Glyph IDs or classes after the first input glyph.
  final List<int> input;

  /// Lookups in application order.
  final List<SequenceLookupRecord> lookupRecords;
}

List<SequenceRule?> _sequenceRules(FontBytes bytes) =>
    layoutOffsets(bytes, _ruleOffsets(bytes), SequenceRule.parse);

// A rule set whose offsets run past the table is dropped whole, not
// truncated.
//
// TODO(text-layout-sanitize): other arrays still clamp to the data they
// index; audit them against the reference, failing the containing record
// wherever the reference rejects it instead of truncating.
List<int> _ruleOffsets(FontBytes bytes) {
  final count = bytes.u16(0);
  bytes.check(2, count * 2);
  return layoutUint16s(bytes, 2, count);
}

/// Shared contextual substitution and positioning formats 1 through 3.
final class ContextSubtable implements LayoutSubtable {
  ContextSubtable._(
    this.format,
    this.coverage,
    this.classDef,
    this.ruleSets,
    this.coverages,
    this.lookupRecords,
  );

  /// Reads a sequence context subtable.
  factory ContextSubtable.parse(FontBytes bytes) {
    final format = bytes.u16(0);
    if (format == 1 || format == 2) {
      final countOffset = format == 1 ? 4 : 6;
      final coverage = layoutOffset(bytes, bytes.u16(2), Coverage.parse);
      final classDef = format == 2
          ? layoutOffset(bytes, bytes.u16(4), ClassDef.parse)
          : null;
      // An absent class definition puts every glyph in class 0.
      if (coverage == null) {
        throw const FontFormatException('missing context coverage');
      }
      return ContextSubtable._(
        format,
        coverage,
        classDef,
        layoutOffsets(
          bytes,
          layoutUint16s(bytes, countOffset + 2, bytes.u16(countOffset)),
          _sequenceRules,
        ),
        [],
        [],
      );
    }
    if (format == 3) {
      final count = bytes.u16(2), lookupCount = bytes.u16(4);
      final coverages = [
        for (final offset in layoutUint16s(bytes, 6, count))
          layoutOffset(bytes, offset, Coverage.parse),
      ];
      return ContextSubtable._(
        format,
        coverages.isEmpty ? null : coverages.first,
        null,
        [],
        coverages,
        _lookupRecords(bytes, 6 + count * 2, lookupCount),
      );
    }
    throw const FontFormatException('unsupported context format');
  }

  @override
  final int format;

  /// The first input coverage.
  final Coverage? coverage;

  /// Input classes for format 2, null when every glyph is class 0.
  final ClassDef? classDef;

  /// Rule sets by first-glyph coverage or class, for formats 1 and 2.
  final List<List<SequenceRule?>?> ruleSets;

  /// Per-input coverage for format 3.
  final List<Coverage?> coverages;

  /// Direct lookup records for format 3.
  final List<SequenceLookupRecord> lookupRecords;
}

/// A chained glyph or class rule, with its first input supplied by its set.
final class ChainedSequenceRule {
  ChainedSequenceRule._(
    this.backtrack,
    this.input,
    this.lookahead,
    this.lookupRecords,
  );

  /// Reads a chained sequence rule.
  factory ChainedSequenceRule.parse(FontBytes bytes) {
    final cursor = _LayoutCursor(bytes, 0);
    final backtrack = cursor.words();
    final inputCount = cursor.u16();
    final input = cursor.words(inputCount == 0 ? 0 : inputCount - 1);
    final lookahead = cursor.words();
    final count = cursor.u16();
    return ChainedSequenceRule._(
      backtrack,
      input,
      lookahead,
      // A rule with no input still matches, but none of its lookups can run.
      inputCount == 0 ? const [] : _lookupRecords(bytes, cursor.offset, count),
    );
  }

  /// Backtrack glyph IDs or classes, nearest first.
  final List<int> backtrack;

  /// Input glyph IDs or classes after the first glyph.
  final List<int> input;

  /// Lookahead glyph IDs or classes in reading order.
  final List<int> lookahead;

  /// Lookups in application order.
  final List<SequenceLookupRecord> lookupRecords;
}

List<ChainedSequenceRule?> _chainedRules(FontBytes bytes) =>
    layoutOffsets(bytes, _ruleOffsets(bytes), ChainedSequenceRule.parse);

/// Shared chained-context substitution and positioning formats 1 through 3.
final class ChainedContextSubtable implements LayoutSubtable {
  ChainedContextSubtable._(
    this.format,
    this.coverage,
    this.backtrackClassDef,
    this.inputClassDef,
    this.lookaheadClassDef,
    this.ruleSets,
    this.backtrackCoverages,
    this.inputCoverages,
    this.lookaheadCoverages,
    this.lookupRecords,
  );

  /// Reads a chained sequence context subtable.
  factory ChainedContextSubtable.parse(FontBytes bytes) {
    final format = bytes.u16(0);
    if (format == 1 || format == 2) {
      final countOffset = format == 1 ? 4 : 10;
      final coverage = layoutOffset(bytes, bytes.u16(2), Coverage.parse);
      final backtrackClassDef = format == 2
          ? layoutOffset(bytes, bytes.u16(4), ClassDef.parse)
          : null;
      final inputClassDef = format == 2
          ? layoutOffset(bytes, bytes.u16(6), ClassDef.parse)
          : null;
      final lookaheadClassDef = format == 2
          ? layoutOffset(bytes, bytes.u16(8), ClassDef.parse)
          : null;
      // An absent class definition puts every glyph in class 0.
      if (coverage == null) {
        throw const FontFormatException('missing chained context coverage');
      }
      return ChainedContextSubtable._(
        format,
        coverage,
        backtrackClassDef,
        inputClassDef,
        lookaheadClassDef,
        layoutOffsets(
          bytes,
          layoutUint16s(bytes, countOffset + 2, bytes.u16(countOffset)),
          _chainedRules,
        ),
        [],
        [],
        [],
        [],
      );
    }
    if (format == 3) {
      final cursor = _LayoutCursor(bytes, 2);
      List<Coverage?> coverages() => [
        for (final offset in cursor.words())
          layoutOffset(bytes, offset, Coverage.parse),
      ];
      final backtrack = coverages(),
          input = coverages(),
          lookahead = coverages();
      final count = cursor.u16();
      return ChainedContextSubtable._(
        format,
        input.isEmpty ? null : input.first,
        null,
        null,
        null,
        [],
        backtrack,
        input,
        lookahead,
        _lookupRecords(bytes, cursor.offset, count),
      );
    }
    throw const FontFormatException('unsupported chained context format');
  }

  @override
  final int format;

  /// The first input coverage.
  final Coverage? coverage;

  /// Backtrack classes for format 2, null when every glyph is class 0.
  final ClassDef? backtrackClassDef;

  /// Input classes for format 2, null when every glyph is class 0.
  final ClassDef? inputClassDef;

  /// Lookahead classes for format 2, null when every glyph is class 0.
  final ClassDef? lookaheadClassDef;

  /// Rule sets by first-glyph coverage or class, for formats 1 and 2.
  final List<List<ChainedSequenceRule?>?> ruleSets;

  /// Backtrack coverages for format 3, nearest first.
  final List<Coverage?> backtrackCoverages;

  /// Input coverages for format 3.
  final List<Coverage?> inputCoverages;

  /// Lookahead coverages for format 3.
  final List<Coverage?> lookaheadCoverages;

  /// Direct lookup records for format 3.
  final List<SequenceLookupRecord> lookupRecords;
}

final class _LayoutCursor {
  _LayoutCursor(this.bytes, this.offset);
  final FontBytes bytes;
  int offset;

  int u16() {
    final value = bytes.u16(offset);
    offset += 2;
    return value;
  }

  List<int> words([int? count]) {
    final length = count ?? u16();
    final out = layoutUint16s(bytes, offset, length);
    offset += length * 2;
    return out;
  }
}
