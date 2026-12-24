import 'dart:typed_data';

/// Sorts draws by number keys, one key at a time, least significant key first.
///
/// A stable byte-wise radix sort. Its cost grows with the draws and with the
/// key bytes that differ between them, where a comparison sort evaluates the
/// whole key chain O(n log n) times. Most keys are equal across a pass (render
/// order, light channels, cross-fade), and a key whose bytes are all equal
/// costs one read per draw.
///
/// Call [begin], then for each key fill [ints], [floats], or [doubles] by draw
/// index and call the matching sort. [order] is then the sorted draw indices.
final class DrawSorter {
  int _length = 0;
  Uint32List _order = Uint32List(0);
  Uint32List _next = Uint32List(0);

  /// The key to sort by, as an unsigned 32-bit integer per draw.
  Uint32List ints = Uint32List(0);

  /// The key to sort by, as a 32-bit float per draw. Shares [ints]' storage.
  Float32List floats = Float32List(0);

  /// The key to sort by, as a 64-bit float per draw.
  Float64List doubles = Float64List(0);
  Uint32List _doubleWords = Uint32List(0);

  static final Uint32List _counts = Uint32List(256);

  /// The draw indices in sorted order. Longer than the draw count.
  Uint32List get order => _order;

  /// Starts sorting [length] draws, in their submission order.
  void begin(int length) {
    _length = length;
    if (_order.length < length) {
      final capacity = length + (length >> 1) + 16;
      _order = Uint32List(capacity);
      _next = Uint32List(capacity);
      ints = Uint32List(capacity);
      floats = Float32List.sublistView(ints);
      doubles = Float64List(capacity);
      _doubleWords = Uint32List.sublistView(doubles);
    }
    for (var i = 0; i < length; i++) {
      _order[i] = i;
    }
  }

  /// Orders the draws by [ints], keeping the current order between equals.
  void sortByInts() {
    final keys = ints;
    final length = _length;
    var any = 0;
    var all = 0xffffffff;
    for (var i = 0; i < length; i++) {
      final key = keys[i];
      any |= key;
      all &= key;
    }
    final differing = any ^ all;
    for (var shift = 0; shift < 32; shift += 8) {
      if ((differing >> shift) & 0xff != 0) _sortByByte(shift);
    }
  }

  /// Orders the draws by [floats], keeping the current order between equals.
  void sortByFloats() {
    final keys = ints;
    for (var i = 0; i < _length; i++) {
      final bits = keys[i];
      keys[i] = bits & _sign == 0 ? bits | _sign : ~bits & 0xffffffff;
    }
    sortByInts();
  }

  /// Orders the draws by [doubles], keeping the current order between equals.
  void sortByDoubles() {
    final words = _doubleWords;
    for (var i = 0; i < _length; i++) {
      final low = words[i * 2 + _lowWord];
      ints[i] = words[i * 2 + _highWord] & _sign == 0 ? low : ~low & 0xffffffff;
    }
    sortByInts();
    for (var i = 0; i < _length; i++) {
      final high = words[i * 2 + _highWord];
      ints[i] = high & _sign == 0 ? high | _sign : ~high & 0xffffffff;
    }
    sortByInts();
  }

  // Unsigned order is numeric order once a positive float has its sign bit set
  // and a negative one has every bit flipped.
  static const int _sign = 0x80000000;
  static final int _highWord = Endian.host == Endian.little ? 1 : 0;
  static final int _lowWord = 1 - _highWord;

  void _sortByByte(int shift) {
    final keys = ints;
    final order = _order;
    final next = _next;
    final counts = _counts;
    final length = _length;
    counts.fillRange(0, 256, 0);
    for (var i = 0; i < length; i++) {
      counts[(keys[i] >> shift) & 0xff]++;
    }
    var start = 0;
    for (var value = 0; value < 256; value++) {
      final count = counts[value];
      counts[value] = start;
      start += count;
    }
    for (var i = 0; i < length; i++) {
      final draw = order[i];
      final value = (keys[draw] >> shift) & 0xff;
      next[counts[value]++] = draw;
    }
    _order = next;
    _next = order;
  }
}
