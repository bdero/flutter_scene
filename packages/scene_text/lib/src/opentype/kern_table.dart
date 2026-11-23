import '../font/font_data.dart';
import '../font/font_face.dart';

final _cache = Expando<_CachedKern>();

final class _CachedKern {
  _CachedKern(this.value);
  final KernTable? value;
}

/// The face's legacy kerning table, shared by its variation instances.
KernTable? kernTableOf(FontFace face) {
  final bytes = face.tableBytes('kern');
  if (bytes == null) return null;
  return (_cache[bytes] ??= _CachedKern(
    KernTable.parse(FontBytes(bytes)),
  )).value;
}

T? _guard<T>(T Function() read) {
  try {
    return read();
  } on FontFormatException {
    return null;
  }
}

int _count(FontBytes bytes, int offset, int count, int stride) =>
    offset < 0 || offset > bytes.length
    ? 0
    : count.clamp(0, (bytes.length - offset) ~/ stride);

/// OpenType and Apple legacy kerning subtables.
final class KernTable {
  KernTable._(this.version, this.subtables);

  /// Reads a table, returning null for an invalid header.
  static KernTable? parse(FontBytes bytes) => _guard(() {
    final major = bytes.u16(0);
    final apple = major == 1;
    if (major != 0 && major != 1) {
      throw const FontFormatException('unsupported kern version');
    }
    if (apple && bytes.u32(0) != 0x00010000) {
      throw const FontFormatException('unsupported kern version');
    }
    final requested = apple ? bytes.u32(4) : bytes.u16(2);
    var offset = apple ? 8 : 4;
    final headerSize = apple ? 8 : 6;
    final count = _count(bytes, offset, requested, headerSize);
    final tables = <KernSubtable?>[];
    for (var i = 0; i < count && offset + headerSize <= bytes.length; i++) {
      var length = apple ? bytes.u32(offset) : bytes.u16(offset + 2);
      if (length < headerSize) break;
      length = length.clamp(headerSize, bytes.length - offset);
      final subtable = bytes.sub(offset, length);
      tables.add(_guard(() => KernSubtable._parse(subtable, apple)));
      offset += length;
    }
    return KernTable._(apple ? 0x00010000 : 0, List.unmodifiable(tables));
  });

  /// The stored version, zero or 0x00010000.
  final int version;

  /// Subtables in file order, with malformed entries absent.
  final List<KernSubtable?> subtables;
}

/// One legacy kerning subtable and its coverage flags.
final class KernSubtable {
  KernSubtable._(
    this.format,
    this.coverage,
    this.apple,
    this.tupleIndex,
    this.data,
  );

  static KernSubtable _parse(FontBytes bytes, bool apple) {
    final format = bytes.u8(apple ? 5 : 4);
    final coverage = bytes.u8(apple ? 4 : 5);
    final headerSize = apple ? 8 : 6;
    final data = _guard<KernData>(
      () => switch (format) {
        0 => KernPairs._parse(bytes.from(headerSize)),
        1 => const KernStateMachine(),
        2 => KernClasses._parse(bytes, headerSize),
        3 => KernIndexes._parse(bytes.from(headerSize)),
        _ => throw const FontFormatException('unsupported kern format'),
      },
    );
    return KernSubtable._(
      format,
      coverage,
      apple,
      apple ? bytes.u16(6) : null,
      data,
    );
  }

  /// The subtable format number.
  final int format;

  /// The stored coverage byte.
  final int coverage;

  /// Whether this subtable uses the Apple header.
  final bool apple;

  /// The variation tuple index from an Apple header.
  final int? tupleIndex;

  /// Whether the adjustments apply to horizontal text.
  bool get horizontal => apple ? coverage & 0x80 == 0 : coverage & 1 != 0;

  /// Whether the values specify minimum distances.
  bool get minimum => !apple && coverage & 2 != 0;

  /// Whether the adjustments apply perpendicular to the text flow.
  bool get crossStream => coverage & (apple ? 0x40 : 4) != 0;

  /// Whether the values replace earlier adjustments.
  bool get override => !apple && coverage & 8 != 0;

  /// Whether this subtable contains variation values.
  bool get variation => apple && coverage & 0x20 != 0;

  /// Parsed data, absent for unsupported or malformed contents.
  final KernData? data;
}

/// Data carried by one legacy kerning subtable.
sealed class KernData {
  /// Creates kerning data for a concrete subtable format.
  const KernData();
}

/// A glyph pair and its signed adjustment in font units.
final class KernPair {
  /// Creates a pair adjustment.
  const KernPair(this.left, this.right, this.value);

  /// The first glyph identifier.
  final int left;

  /// The second glyph identifier.
  final int right;

  /// The signed kerning adjustment.
  final int value;
}

/// Format 0 sorted glyph pairs.
final class KernPairs extends KernData {
  KernPairs._(this.pairs);
  static KernPairs _parse(FontBytes bytes) {
    bytes.check(0, 8);
    final count = _count(bytes, 8, bytes.u16(0), 6);
    return KernPairs._(
      List.unmodifiable([
        for (var i = 0; i < count; i++)
          KernPair(
            bytes.u16(8 + i * 6),
            bytes.u16(10 + i * 6),
            bytes.i16(12 + i * 6),
          ),
      ]),
    );
  }

  /// Pairs in their stored order.
  final List<KernPair> pairs;

  /// The adjustment for a pair, or zero when absent.
  int adjustment(int left, int right) {
    var low = 0, high = pairs.length;
    final key = left * 65536 + right;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      final pair = pairs[mid];
      final other = pair.left * 65536 + pair.right;
      if (other < key) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low < pairs.length &&
            pairs[low].left == left &&
            pairs[low].right == right
        ? pairs[low].value
        : 0;
  }
}

/// An uninterpreted format 1 state machine.
final class KernStateMachine extends KernData {
  /// Records the presence of a state machine.
  const KernStateMachine();
  // TODO(text-kern-format1): parse the state transitions and kerning actions.
}

/// A contiguous glyph range mapped to class byte offsets.
final class KernClassTable {
  KernClassTable._(this.firstGlyph, this.offsets);
  static KernClassTable _parse(FontBytes bytes) {
    final first = bytes.u16(0);
    final count = _count(bytes, 4, bytes.u16(2), 2).clamp(0, 65536 - first);
    return KernClassTable._(
      first,
      List.unmodifiable([for (var i = 0; i < count; i++) bytes.u16(4 + i * 2)]),
    );
  }

  /// The first mapped glyph.
  final int firstGlyph;

  /// Byte offsets in glyph order.
  final List<int> offsets;

  /// The class byte offset for a glyph, or [fallback] when absent.
  int offsetOf(int glyph, {int fallback = 0}) {
    final index = glyph - firstGlyph;
    return index >= 0 && index < offsets.length ? offsets[index] : fallback;
  }
}

/// Format 2 class tables and their kerning matrix.
final class KernClasses extends KernData {
  KernClasses._(
    this.rowWidth,
    this.left,
    this.right,
    this.arrayOffset,
    this.values,
  );
  static KernClasses _parse(FontBytes bytes, int headerSize) {
    final rowWidth = bytes.u16(headerSize);
    final leftOffset = bytes.u16(headerSize + 2);
    final rightOffset = bytes.u16(headerSize + 4);
    final arrayOffset = bytes.u16(headerSize + 6);
    KernClassTable? classes(int offset) => offset == 0
        ? null
        : _guard(() => KernClassTable._parse(bytes.from(offset)));
    final count = _count(bytes, arrayOffset, bytes.length ~/ 2, 2);
    return KernClasses._(
      rowWidth,
      classes(leftOffset),
      classes(rightOffset),
      arrayOffset,
      List.unmodifiable([
        for (var i = 0; i < count; i++) bytes.i16(arrayOffset + i * 2),
      ]),
    );
  }

  /// The width of each matrix row in bytes.
  final int rowWidth;

  /// First-glyph row offsets, including [arrayOffset].
  final KernClassTable? left;

  /// Second-glyph column offsets.
  final KernClassTable? right;

  /// The array's byte offset from the subtable header.
  final int arrayOffset;

  /// Signed values beginning at the array offset.
  final List<int> values;

  /// The adjustment for a glyph pair, or zero for an invalid cell.
  int adjustment(int first, int second) {
    if (left == null || right == null) return 0;
    final offset =
        left!.offsetOf(first, fallback: arrayOffset) +
        right!.offsetOf(second) -
        arrayOffset;
    if (offset < 0 || offset.isOdd || offset ~/ 2 >= values.length) return 0;
    return values[offset ~/ 2];
  }
}

/// Format 3 glyph classes and indices into a compact value array.
final class KernIndexes extends KernData {
  KernIndexes._(
    this.glyphCount,
    this.leftClassCount,
    this.rightClassCount,
    this.flags,
    this.values,
    this.leftClasses,
    this.rightClasses,
    this.indices,
  );
  static KernIndexes _parse(FontBytes bytes) {
    final glyphCount = bytes.u16(0);
    final valueCount = bytes.u8(2);
    final leftCount = bytes.u8(3),
        rightCount = bytes.u8(4),
        flags = bytes.u8(5);
    final values = [
      for (var i = 0; i < _count(bytes, 6, valueCount, 2); i++)
        bytes.i16(6 + i * 2),
    ];
    final leftOffset = 6 + valueCount * 2;
    final rightOffset = leftOffset + glyphCount;
    final indexOffset = rightOffset + glyphCount;
    List<int> array(int offset, int count) => List.unmodifiable([
      for (var i = 0; i < _count(bytes, offset, count, 1); i++)
        bytes.u8(offset + i),
    ]);
    return KernIndexes._(
      glyphCount,
      leftCount,
      rightCount,
      flags,
      List.unmodifiable(values),
      array(leftOffset, glyphCount),
      array(rightOffset, glyphCount),
      array(indexOffset, leftCount * rightCount),
    );
  }

  /// The declared glyph count.
  final int glyphCount;

  /// The number of first-glyph classes.
  final int leftClassCount;

  /// The number of second-glyph classes.
  final int rightClassCount;

  /// Reserved flags stored in the table.
  final int flags;

  /// Signed adjustment values.
  final List<int> values;

  /// First-glyph classes in glyph order.
  final List<int> leftClasses;

  /// Second-glyph classes in glyph order.
  final List<int> rightClasses;

  /// Value indices in row-major class order.
  final List<int> indices;

  /// The adjustment for a pair, or zero for an invalid index.
  int adjustment(int first, int second) {
    if (first < 0 ||
        first >= leftClasses.length ||
        second < 0 ||
        second >= rightClasses.length) {
      return 0;
    }
    final left = leftClasses[first], right = rightClasses[second];
    if (left >= leftClassCount || right >= rightClassCount) return 0;
    final cell = left * rightClassCount + right;
    if (cell >= indices.length || indices[cell] >= values.length) return 0;
    return values[indices[cell]];
  }
}
