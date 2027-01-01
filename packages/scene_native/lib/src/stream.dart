/// The command stream a graphics shim runs. See `native/sn_abi.h`.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Stream opcodes, matching `SN_OP_*`.
abstract final class Op {
  static const int beginRenderPass = 1;
  static const int endPass = 2;
  static const int setPipeline = 3;
  static const int setDepthStencil = 4;
  static const int setVertexBuffer = 5;
  static const int setIndexBuffer = 6;
  static const int setUniform = 7;
  static const int setTexture = 8;
  static const int setViewport = 9;
  static const int setScissor = 10;
  static const int setCullMode = 11;
  static const int setWinding = 12;
  static const int setPolygonMode = 13;
  static const int setStencilReference = 14;
  static const int draw = 15;
  static const int drawIndexed = 16;
  static const int copyBufferToTexture = 17;
  static const int present = 18;
}

/// Texture usage bits, matching `SN_USAGE_*`.
abstract final class Usage {
  static const int renderTarget = 1;
  static const int shaderRead = 2;
  static const int shaderWrite = 4;
}

/// A growable run of 32-bit words in native memory, which the shim reads
/// in place.
final class WordWriter {
  WordWriter([int capacity = 1024]) : _capacity = capacity {
    _words = malloc<Uint32>(capacity);
    _view();
  }

  int _capacity;
  late Pointer<Uint32> _words;
  late Uint32List _ints;
  late Float32List _floats;
  int _length = 0;
  int _record = -1;

  /// The words written so far.
  Pointer<Uint32> get words => _words;

  /// How many words have been written.
  int get length => _length;

  void _view() {
    _ints = _words.asTypedList(_capacity);
    _floats = _words.cast<Float>().asTypedList(_capacity);
  }

  void _reserve(int count) {
    if (_length + count <= _capacity) return;
    var capacity = _capacity * 2;
    while (capacity < _length + count) {
      capacity *= 2;
    }
    final grown = malloc<Uint32>(capacity);
    grown.asTypedList(_length).setRange(0, _length, _ints);
    malloc.free(_words);
    _words = grown;
    _capacity = capacity;
    _view();
  }

  /// Starts a record. Its length is filled in by [end].
  void begin(int opcode) {
    assert(_record < 0, 'The previous record was not ended.');
    _reserve(1);
    _record = _length;
    _ints[_length++] = opcode;
  }

  /// Ends the record started by [begin].
  void end() {
    final words = _length - _record;
    assert(words < 0x10000, 'A record is too long for its header.');
    _ints[_record] |= words << 16;
    _record = -1;
  }

  void u32(int value) {
    _reserve(1);
    _ints[_length++] = value;
  }

  void f32(double value) {
    _reserve(1);
    _floats[_length++] = value;
  }

  /// A 64-bit value as two words, low then high.
  void u64(int value) {
    _reserve(2);
    _ints[_length++] = value & 0xFFFFFFFF;
    _ints[_length++] = (value >> 32) & 0xFFFFFFFF;
  }

  /// Writes a one-word record.
  void op(int opcode) {
    begin(opcode);
    end();
  }

  /// Writes a record holding [value].
  void op1(int opcode, int value) {
    begin(opcode);
    u32(value);
    end();
  }

  /// Forgets everything written, keeping the memory.
  void clear() {
    _length = 0;
    _record = -1;
  }

  void dispose() => malloc.free(_words);
}
