import 'dart:typed_data';

/// Approximate glyph membership with three independent 32-bit filters.
final class SetDigest {
  /// Creates an empty membership filter.
  SetDigest();
  final Uint32List _masks = Uint32List(3);
  static const _shifts = [4, 0, 6];
  static int _bit(int value) => value == 31 ? 0x80000000 : 1 << value;

  /// Clears every filter.
  void clear() => _masks.fillRange(0, 3, 0);

  /// Includes a glyph in the filter.
  void add(int glyph) {
    for (var i = 0; i < 3; i++) {
      _masks[i] |= _bit((glyph >> _shifts[i]) & 31);
    }
  }

  /// Includes an inclusive glyph range.
  void addRange(int first, int last) {
    if (last < first) return;
    for (var i = 0; i < 3; i++) {
      final start = first >> _shifts[i], end = last >> _shifts[i];
      if (end - start >= 31) {
        _masks[i] = 0xffffffff;
      } else {
        for (var value = start; value <= end; value++) {
          _masks[i] |= _bit(value & 31);
        }
      }
    }
  }

  /// Includes a list of glyphs.
  void addArray(Iterable<int> values) {
    for (final value in values) {
      add(value);
    }
  }

  /// Whether a glyph might occur in the covered set.
  bool mayHave(int glyph) {
    for (var i = 0; i < 3; i++) {
      if ((_masks[i] & _bit((glyph >> _shifts[i]) & 31)) == 0) return false;
    }
    return true;
  }

  /// Whether two covered sets might intersect.
  bool mayIntersects(SetDigest other) {
    for (var i = 0; i < 3; i++) {
      if ((_masks[i] & other._masks[i]) == 0) return false;
    }
    return true;
  }
}
