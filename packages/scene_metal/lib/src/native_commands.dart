part of '../scene_metal.dart';

typedef _EncodeNative = Int32 Function(Pointer<Void>, Pointer<Uint64>, Uint32);
typedef _Encode = int Function(Pointer<Void>, Pointer<Uint64>, int);

// Keep in sync with Packet and Op in native/command_stream.mm.
enum _Op {
  vertex,
  fragment,
  vertexOffset,
  fragmentOffset,
  draw,
  indexed16,
  indexed32,
}

/// Optional synchronous encoder for runs of buffer bindings and direct draws.
/// Build native/command_stream.mm as a dylib and reuse the stream across frames.
/// The library is never loaded by the regular Dart backend.
final class MetalCommandStream implements Finalizable {
  MetalCommandStream.open(String library, {int capacity = 4096})
    : _encode = DynamicLibrary.open(
        library,
      ).lookupFunction<_EncodeNative, _Encode>('scene_metal_encode_v1') {
    RangeError.checkValueInInterval(capacity, 1, 0xffffffff, 'capacity');
    _data = malloc<Uint64>(capacity * 4);
    _words = _data.asTypedList(capacity * 4);
    _free.attach(this, _data.cast(), detach: this, externalSize: capacity * 32);
  }

  static final _free = NativeFinalizer(malloc.nativeFree);
  final _Encode _encode;
  late final Pointer<Uint64> _data;
  late final Uint64List _words;
  final _resources = Set<_Buffer>.identity();
  final _native = Stopwatch();
  _Pass? _pass;
  int _used = 0, _calls = 0;
  bool _disposed = false;

  /// Record synchronously on an open Metal pass. A full stream or another
  /// encoder operation (e.g. a texture or pipeline change) drains packets in
  /// order. Finish the pass or submit only after this returns. As with ordinary
  /// encoding, discard the command buffer if recording throws.
  ({int calls, int nativeUs}) encode(RenderPass pass, void Function() record) {
    final render = pass as _Pass;
    if (_disposed ||
        _pass != null ||
        render._streaming != null ||
        render._ended) {
      throw StateError('Expected an idle stream and open render pass');
    }
    _native.reset();
    _calls = 0;
    _pass = render;
    render._streaming = this;
    var complete = false;
    try {
      // Resolve initial state before the first binding to avoid an extra drain.
      if (render.pipeline != null) render._prepare();
      record();
      _flush();
      complete = true;
      return (calls: _calls, nativeUs: _native.elapsedMicroseconds);
    } finally {
      render._streaming = null;
      _pass = null;
      _used = 0;
      _resources.clear();
      // Earlier chunks may already be on the encoder. Close it and prevent
      // the owning command buffer from submitting a partial frame.
      if (!complete) render._end();
    }
  }

  void _bind(bool vertex, int index, BufferView view, bool offsetOnly) {
    if (index < 0 || index > 30) throw RangeError('Invalid Metal buffer index');
    _view(view, alignment: 1);
    final op = offsetOnly
        ? (vertex ? _Op.vertexOffset : _Op.fragmentOffset)
        : (vertex ? _Op.vertex : _Op.fragment);
    _write(
      op,
      index,
      offsetOnly ? null : view.buffer as _Buffer,
      view.offsetInBytes,
      0,
      0,
    );
  }

  void _draw(int count, int instances, {BufferView? indices}) {
    if (count < 0 ||
        count > 0xffffffff ||
        instances < 0 ||
        instances > 0xffffffff) {
      throw RangeError('Draw counts must fit in uint32');
    }
    final pass = _pass!;
    var op = _Op.draw;
    if (indices != null) {
      final short = pass.indexType == .int16;
      op = short ? _Op.indexed16 : _Op.indexed32;
      _view(
        indices,
        alignment: short ? 2 : 4,
        minimum: count * (short ? 2 : 4),
      );
    }
    _write(
      op,
      pass.primitive.value,
      indices?.buffer as _Buffer?,
      indices?.offsetInBytes ?? 0,
      count,
      instances,
    );
  }

  void _write(
    _Op op,
    int arg,
    _Buffer? buffer,
    int offset,
    int count,
    int instances,
  ) {
    if (_used == _words.length) _flush();
    if (buffer != null) _resources.add(buffer);
    final i = _used;
    _words[i] = op.index | (arg << 32);
    _words[i + 1] = buffer?.native.ref.pointer.address ?? 0;
    _words[i + 2] = offset;
    _words[i + 3] = count | (instances << 32);
    _used += 4;
  }

  void _flush() {
    if (_used == 0) return;
    // The stream owns strong references through the call. A manual release
    // between recording and replay would otherwise leave a dangling pointer.
    for (final buffer in _resources) {
      if (!buffer.isValid) throw StateError('Released buffer');
    }
    final encoder = _pass!._encoder.ref.pointer.cast<Void>();
    _native.start();
    final status = _encode(encoder, _data, _used ~/ 4);
    _native.stop();
    _calls++;
    _used = 0;
    _resources.clear();
    if (status != 0) throw StateError('Native Metal encoding failed ($status)');
  }

  void dispose() {
    if (_pass != null) throw StateError('Cannot dispose an active stream');
    if (_disposed) return;
    _disposed = true;
    _free.detach(this);
    malloc.free(_data);
  }
}
