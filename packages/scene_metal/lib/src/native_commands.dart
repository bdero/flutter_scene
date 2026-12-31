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

abstract base class _PacketBuffer implements Finalizable {
  _PacketBuffer(String library, int capacity)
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
  final _native = Stopwatch();
  bool _disposed = false;

  void _submit(_Pass pass, int packets) {
    final encoder = pass._encoder.ref.pointer.cast<Void>();
    _native.start();
    final status = _encode(encoder, _data, packets);
    _native.stop();
    if (status != 0) throw StateError('Native Metal encoding failed ($status)');
  }

  void _dispose() {
    _disposed = true;
    _free.detach(this);
    malloc.free(_data);
  }
}

/// Optional synchronous encoder for runs of buffer bindings and direct draws.
/// Build native/command_stream.mm as a dylib and reuse the stream across frames.
/// The library is never loaded by the regular Dart backend.
final class MetalCommandStream extends _PacketBuffer {
  MetalCommandStream.open(String library, {int capacity = 4096})
    : super(library, capacity);

  final _resources = Set<_Buffer>.identity();
  _Pass? _pass;
  int _used = 0, _calls = 0;
  bool _automatic = false;

  /// Stream all sequential render passes opened and submitted synchronously
  /// by [render]. Each pass and each immediate state change drains the stream.
  T encodePasses<T>(MetalBackend backend, T Function() render) {
    final context = backend._context;
    if (_disposed ||
        _automatic ||
        _pass != null ||
        context.automaticStream != null) {
      throw StateError('Expected an idle stream and Metal backend');
    }
    _automatic = true;
    context.automaticStream = this;
    _native.reset();
    _calls = 0;
    try {
      final result = render();
      if (_pass != null) throw StateError('Render pass left open');
      return result;
    } finally {
      context.automaticStream = null;
      _automatic = false;
      if (_pass case final pass?) {
        _detach();
        pass._end();
      }
    }
  }

  void _detach() {
    _pass!._streaming = null;
    _pass = null;
    _used = 0;
    _resources.clear();
  }

  /// Record synchronously on an open Metal pass. A full stream or another
  /// encoder operation (e.g. a texture or pipeline change) drains packets in
  /// order. Finish the pass or submit only after this returns. As with ordinary
  /// encoding, discard the command buffer if recording throws.
  ({int calls, int nativeUs}) encode(RenderPass pass, void Function() record) {
    final render = pass as _Pass;
    if (_disposed ||
        _automatic ||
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
      _detach();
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
    if (pass.context.timing case final timing?) timing._packetDraws++;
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
    _submit(_pass!, _used ~/ 4);
    if (_pass!.context.timing case final timing?) timing._packetCalls++;
    _calls++;
    _used = 0;
    _resources.clear();
  }

  void dispose() {
    if (_pass != null || _automatic) {
      throw StateError('Cannot dispose an active stream');
    }
    if (_disposed) return;
    _dispose();
  }
}

/// Replayable direct draws with a common pipeline, primitive and vertex buffer.
///
/// [capacity] counts draws. Each draw still emits a vertex binding and a Metal
/// draw. Use [MetalCommandStream] for mixed states, buffers or indexed draws.
final class MetalVertexBatch extends _PacketBuffer {
  /// Identify the current pipeline when recording inside a Scene geometry.
  static RenderPipeline pipelineOf(RenderPass pass) =>
      (pass as _Pass).pipeline ?? (throw StateError('No pipeline bound'));

  MetalVertexBatch.open(
    String library, {
    required RenderPipeline pipeline,
    required this.capacity,
    required int vertexCount,
    int instanceCount = 1,
    int slot = 0,
    PrimitiveType primitive = .triangle,
  }) : _pipeline = pipeline as _Pipeline,
       _index = _stream(slot),
       _primitive = _primitives[primitive.index],
       _counts = vertexCount | (instanceCount << 32),
       super(
         library,
         RangeError.checkValueInInterval(capacity, 1, 0x7fffffff, 'capacity') *
             2,
       ) {
    RangeError.checkValueInInterval(vertexCount, 1, 0xffffffff, 'vertexCount');
    RangeError.checkValueInInterval(
      instanceCount,
      1,
      0xffffffff,
      'instanceCount',
    );
    final layout = _pipeline.layout;
    if (layout == null ||
        slot < 0 ||
        slot > 30 ||
        slot >= layout.buffers.length) {
      throw ArgumentError('Expected an explicit layout for the batch slot');
    }
    final input = layout.buffers[slot];
    final stride = input.strideInBytes;
    if (input.stepMode != .vertex ||
        stride <= 0 ||
        stride > 0x7fffffff ||
        stride % 4 != 0 ||
        input.attributes.any(
          (a) =>
              a.offsetInBytes < 0 ||
              a.offsetInBytes > stride - a.format.bytesPerElement,
        )) {
      throw ArgumentError('Expected a valid per-vertex stream');
    }
    _bytesPerDraw = stride * vertexCount;
  }

  final int capacity;
  final _Pipeline _pipeline;
  final MTLPrimitiveType _primitive;
  final int _index, _counts;
  late final int _bytesPerDraw;
  _Buffer? _buffer;
  int _length = 0;

  int get length => _length;

  /// Append a draw at an arbitrary byte offset in the same vertex buffer.
  void add(BufferView view) => addRange(view, 1);

  /// Append [drawCount] contiguous draws starting at [view]'s byte offset.
  /// Validate the whole range once, then emit the ordinary packet ABI.
  void addRange(BufferView view, int drawCount) {
    if (_disposed) throw StateError('Disposed vertex batch');
    RangeError.checkValueInInterval(
      drawCount,
      1,
      capacity - _length,
      'drawCount',
    );
    final buffer = view.buffer as _Buffer;
    if (!identical(buffer.context, _pipeline.context) ||
        (_buffer != null && !identical(buffer, _buffer))) {
      throw ArgumentError('Use one Metal vertex buffer per batch');
    }
    _view(view, alignment: 4);
    if (drawCount > view.lengthInBytes ~/ _bytesPerDraw) {
      throw ArgumentError('Vertex range is too short');
    }

    final words = _words;
    final changeOffset = _Op.vertexOffset.index | (_index << 32);
    final draw = _Op.draw.index | (_primitive.value << 32);
    var offset = view.offsetInBytes;
    var i = _length * 8;
    final end = i + drawCount * 8;
    while (i < end) {
      words[i] = changeOffset;
      words[i + 1] = 0;
      words[i + 2] = offset;
      words[i + 3] = 0;
      words[i + 4] = draw;
      words[i + 5] = 0;
      words[i + 6] = 0;
      words[i + 7] = _counts;
      offset += _bytesPerDraw;
      i += 8;
    }
    if (_length == 0) {
      // The first packet must bind the resource on every new encoder.
      words[0] = _Op.vertex.index | (_index << 32);
      words[1] = buffer.native.ref.pointer.address;
      _buffer = buffer;
    }
    _length += drawCount;
  }

  /// Replay on the bound pipeline. Other bindings and state come from [pass].
  /// The packet memory can be reused as soon as the synchronous call returns.
  ({int calls, int nativeUs}) execute(RenderPass pass) {
    final render = pass as _Pass;
    if (_disposed ||
        render._ended ||
        render._streaming != null ||
        !identical(render.pipeline, _pipeline) ||
        render.primitive != _primitive ||
        !identical(render.context, _pipeline.context)) {
      throw StateError(
        'Expected an open pass with the batch pipeline and primitive',
      );
    }
    if (_length == 0) return (calls: 0, nativeUs: 0);
    final buffer = _buffer!;
    if (!buffer.isValid) throw StateError('Released vertex buffer');
    render._prepare();
    _native.reset();
    try {
      _submit(render, _length * 2);
    } catch (_) {
      render._end();
      rethrow;
    }
    if (render.context.cacheBindings) {
      final lastOffset = _words[(_length - 1) * 8 + 2];
      render._buffers[(true, _index)] = (buffer.native, lastOffset);
    }
    final timing = render.context.timing;
    if (timing != null) {
      timing._offsets += _length - 1;
      timing._batchDraws += _length;
      timing._packetCalls++;
      render._countDirect(timing, _length);
    }
    return (calls: 1, nativeUs: _native.elapsedMicroseconds);
  }

  /// Forget the recorded bindings and draws while retaining packet storage.
  void clear() {
    _length = 0;
    _buffer = null;
  }

  void dispose() {
    if (_disposed) return;
    clear();
    _dispose();
  }
}
