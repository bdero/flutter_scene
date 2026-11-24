import 'dart:typed_data';

/// A sparse set of integers using 256-value pages and 32-bit words.
final class IntSet {
  /// Creates an empty set.
  IntSet();
  final Map<int, Uint32List> _pages = {};
  static int _bit(int value) => value == 31 ? 0x80000000 : 1 << value;

  /// Removes every value.
  void clear() => _pages.clear();

  /// Includes [value] in the set.
  void add(int value) {
    if (value < 0 || value > 0xffffffff) return;
    final page = _pages.putIfAbsent(value ~/ 256, () => Uint32List(8));
    page[(value & 255) >> 5] |= _bit(value & 31);
  }

  /// Includes an inclusive range.
  void addRange(int first, int last) {
    if (first < 0 || last > 0xffffffff || last < first) return;
    for (
      var pageNumber = first ~/ 256;
      pageNumber <= last ~/ 256;
      pageNumber++
    ) {
      final page = _pages.putIfAbsent(pageNumber, () => Uint32List(8));
      final from = pageNumber == first ~/ 256 ? first & 255 : 0;
      final to = pageNumber == last ~/ 256 ? last & 255 : 255;
      for (var value = from; value <= to; value++) {
        page[value >> 5] |= _bit(value & 31);
      }
    }
  }

  /// Removes [value] from the set.
  void del(int value) {
    final page = _pages[value ~/ 256];
    if (page == null) return;
    page[(value & 255) >> 5] &= ~_bit(value & 31);
    if (page.every((v) => v == 0)) _pages.remove(value ~/ 256);
  }

  /// Removes [value] from the set.
  void delete(int value) => del(value);

  /// The number of values stored in this set.
  int get length {
    var count = 0;
    for (final page in _pages.values) {
      for (var word in page) {
        while (word != 0) {
          word &= word - 1;
          count++;
        }
      }
    }
    return count;
  }

  /// Whether [value] belongs to the set.
  bool has(int value) {
    final page = _pages[value ~/ 256];
    return page != null && (page[(value & 255) >> 5] & _bit(value & 31)) != 0;
  }

  /// Whether a glyph belongs to the set.
  bool hasGlyph(int glyph) => has(glyph);

  /// Includes a glyph in the set.
  void addGlyph(int glyph) => add(glyph);

  /// Includes every glyph in a sequence.
  void addGlyphs(Iterable<int> glyphs) {
    for (final glyph in glyphs) {
      add(glyph);
    }
  }

  /// Copies set values in increasing order.
  List<int> ints() => values.toList();

  /// Whether every value of [other] belongs to this set.
  bool includes(IntSet other) {
    for (final entry in other._pages.entries) {
      final page = _pages[entry.key];
      if (page == null) return false;
      for (var i = 0; i < 8; i++) {
        if ((entry.value[i] & ~page[i]) != 0) return false;
      }
    }
    return true;
  }

  /// Whether any value belongs to both sets.
  bool intersects(IntSet other) {
    for (final entry in other._pages.entries) {
      final page = _pages[entry.key];
      if (page == null) continue;
      for (var i = 0; i < 8; i++) {
        if ((entry.value[i] & page[i]) != 0) return true;
      }
    }
    return false;
  }

  /// Values in increasing numeric order.
  Iterable<int> get values sync* {
    final numbers = _pages.keys.toList()..sort();
    for (final number in numbers) {
      final page = _pages[number]!;
      for (var value = 0; value < 256; value++) {
        if ((page[value >> 5] & _bit(value & 31)) != 0) {
          yield number * 256 + value;
        }
      }
    }
  }
}
