/// Approximate glyph membership with three independent 32-bit filters.
final class SetDigest {
  /// Creates an empty membership filter.
  SetDigest();
  int _middle = 0;
  int _low = 0;
  int _high = 0;
  static int _bit(int value) => value == 31 ? 0x80000000 : 1 << value;

  /// Clears every filter.
  void clear() {
    _middle = 0;
    _low = 0;
    _high = 0;
  }

  /// Includes a glyph in the filter.
  void add(int glyph) {
    _middle |= _bit((glyph >> 4) & 31);
    _low |= _bit(glyph & 31);
    _high |= _bit((glyph >> 6) & 31);
  }

  /// Includes an inclusive glyph range.
  void addRange(int first, int last) {
    if (last < first) return;
    _middle |= _rangeMask(first >> 4, last >> 4);
    _low |= _rangeMask(first, last);
    _high |= _rangeMask(first >> 6, last >> 6);
  }

  static int _rangeMask(int first, int last) {
    if (last - first >= 31) return 0xffffffff;
    var mask = 0;
    for (var value = first; value <= last; value++) {
      mask |= _bit(value & 31);
    }
    return mask;
  }

  /// Includes every glyph covered by [other].
  void union(SetDigest other) {
    _middle |= other._middle;
    _low |= other._low;
    _high |= other._high;
  }

  /// Includes a list of glyphs.
  void addArray(Iterable<int> values) {
    for (final value in values) {
      add(value);
    }
  }

  /// Whether a glyph might occur in the covered set.
  bool mayHave(int glyph) =>
      (_middle & _bit((glyph >> 4) & 31)) != 0 &&
      (_low & _bit(glyph & 31)) != 0 &&
      (_high & _bit((glyph >> 6) & 31)) != 0;

  /// Whether two covered sets might intersect.
  bool mayIntersects(SetDigest other) =>
      (_middle & other._middle) != 0 &&
      (_low & other._low) != 0 &&
      (_high & other._high) != 0;
}
