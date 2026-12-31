import 'dart:typed_data';

/// Assigns dense indices to distinct triples of unsigned 32-bit values.
///
/// An open-addressed hash table with the keys held in flat typed lists, so a
/// lookup allocates nothing. Every key component must fit in 32 bits.
class TripleIndexTable {
  TripleIndexTable([int capacity = 64])
    : _a = Uint32List(capacity),
      _b = Uint32List(capacity),
      _c = Uint32List(capacity),
      _slots = Int32List(capacity * 2),
      _mask = capacity * 2 - 1,
      assert(capacity > 0 && capacity & (capacity - 1) == 0);

  Uint32List _a;
  Uint32List _b;
  Uint32List _c;

  // Entry index plus one per slot, zero when empty.
  Int32List _slots;
  int _mask;

  /// The number of distinct triples seen.
  int length = 0;

  /// The first component of entry [index].
  int a(int index) => _a[index];

  /// The second component of entry [index].
  int b(int index) => _b[index];

  /// The third component of entry [index].
  int c(int index) => _c[index];

  /// The index of the triple, adding it when unseen. A new triple gets the
  /// previous [length].
  int lookupOrAdd(int a, int b, int c) {
    if (length == _a.length) _grow();
    final slots = _slots;
    final mask = _mask;
    var slot = _hash(a, b, c) & mask;
    while (true) {
      final entry = slots[slot];
      if (entry == 0) break;
      final index = entry - 1;
      if (_a[index] == a && _b[index] == b && _c[index] == c) return index;
      slot = (slot + 1) & mask;
    }
    final index = length++;
    _a[index] = a;
    _b[index] = b;
    _c[index] = c;
    slots[slot] = index + 1;
    return index;
  }

  void _grow() {
    final capacity = _a.length * 2;
    _a = Uint32List(capacity)..setRange(0, length, _a);
    _b = Uint32List(capacity)..setRange(0, length, _b);
    _c = Uint32List(capacity)..setRange(0, length, _c);
    final slots = Int32List(capacity * 2);
    final mask = capacity * 2 - 1;
    for (var index = 0; index < length; index++) {
      var slot = _hash(_a[index], _b[index], _c[index]) & mask;
      while (slots[slot] != 0) {
        slot = (slot + 1) & mask;
      }
      slots[slot] = index + 1;
    }
    _slots = slots;
    _mask = mask;
  }

  // Multipliers stay under 16 bits so every product fits in 53 bits, which
  // keeps the hash exact where integers are doubles.
  static int _mix(int h) {
    h ^= h >>> 15;
    h = (h * 0x9E3B) & 0xFFFFFFFF;
    h ^= h >>> 13;
    h = (h * 0xC2B3) & 0xFFFFFFFF;
    return h ^ (h >>> 16);
  }

  static int _hash(int a, int b, int c) => _mix(_mix(_mix(a) ^ b) ^ c);
}
