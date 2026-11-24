import 'dart:typed_data';

/// A direct-mapped cache from 15-bit keys to 8-bit values.
final class Cache1587 {
  /// Initializes the cache to empty.
  Cache1587() {
    clear();
  }
  final Uint16List _values = Uint16List(128);

  /// Clears all cached entries.
  void clear() => _values.fillRange(0, _values.length, 0xffff);

  /// The cached value, or null on a miss.
  int? get(int key) {
    final value = _values[key & 127];
    return value == 0xffff || value >> 8 != key >> 7 ? null : value & 255;
  }

  /// Stores a key and value that fit the cache.
  void set(int key, int value) {
    if (key < 0 || key >= 32768 || value < 0 || value >= 256) return;
    setUnchecked(key, value);
  }

  /// Stores a previously range-checked key and value.
  void setUnchecked(int key, int value) =>
      _values[key & 127] = ((key >> 7) << 8) | value;
}

/// A direct-mapped cache from 21-bit keys to 3-bit values.
final class Cache2138 {
  /// Initializes the cache to empty.
  Cache2138() {
    clear();
  }
  final Uint16List _values = Uint16List(256);

  /// Clears all cached entries.
  void clear() => _values.fillRange(0, _values.length, 0xffff);

  /// The cached value, or null on a miss.
  int? get(int key) {
    final value = _values[key & 255];
    return value == 0xffff || value >> 3 != key >> 8 ? null : value & 7;
  }

  /// Stores a key and value that fit the cache.
  void set(int key, int value) {
    if (key < 0 || key >= 2097152 || value < 0 || value >= 8) return;
    setUnchecked(key, value);
  }

  /// Stores a previously range-checked key and value.
  void setUnchecked(int key, int value) =>
      _values[key & 255] = ((key >> 8) << 3) | value;
}
