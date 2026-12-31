import 'dart:typed_data';

/// A growable run of 32-bit floats.
class FloatBuffer {
  FloatBuffer([int capacity = 256]) : _data = Float32List(capacity);

  Float32List _data;

  /// The number of floats added.
  int length = 0;

  /// The backing store, valid up to [length].
  Float32List get data => _data;

  void _reserve(int extra) {
    final needed = length + extra;
    if (needed <= _data.length) return;
    var capacity = _data.length * 2;
    while (capacity < needed) {
      capacity *= 2;
    }
    _data = Float32List(capacity)..setRange(0, length, _data);
  }

  void add(double a) {
    _reserve(1);
    _data[length++] = a;
  }

  void add2(double a, double b) {
    _reserve(2);
    final data = _data;
    final at = length;
    data[at] = a;
    data[at + 1] = b;
    length = at + 2;
  }

  void add3(double a, double b, double c) {
    _reserve(3);
    final data = _data;
    final at = length;
    data[at] = a;
    data[at + 1] = b;
    data[at + 2] = c;
    length = at + 3;
  }

  /// Appends [count] copies of [value].
  void fill(int count, double value) {
    _reserve(count);
    _data.fillRange(length, length + count, value);
    length += count;
  }

  /// A copy trimmed to [length].
  Float32List toList() => _data.sublist(0, length);
}

/// A growable run of unsigned 32-bit integers.
class Uint32Buffer {
  Uint32Buffer([int capacity = 256]) : _data = Uint32List(capacity);

  Uint32List _data;

  /// The number of values added.
  int length = 0;

  void add3(int a, int b, int c) {
    final at = length;
    if (at + 3 > _data.length) {
      _data = Uint32List(_data.length * 2)..setRange(0, at, _data);
    }
    final data = _data;
    data[at] = a;
    data[at + 1] = b;
    data[at + 2] = c;
    length = at + 3;
  }

  /// A copy trimmed to [length].
  Uint32List toList() => _data.sublist(0, length);
}
