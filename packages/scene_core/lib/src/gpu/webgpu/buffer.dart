part of 'webgpu_backend.dart';

int _align4(int value) => (value + 3) & ~3;

/// Every role a buffer can play in a draw or dispatch, since a flutter_gpu
/// DeviceBuffer is untyped and the engine binds one range as vertices and
/// another as indices, uniforms, or compute storage.
const int _bufferUsage =
    GPUBufferUsage.vertex |
    GPUBufferUsage.index |
    GPUBufferUsage.uniform |
    GPUBufferUsage.storage |
    GPUBufferUsage.indirect |
    GPUBufferUsage.copyDst |
    GPUBufferUsage.copySrc;

/// Destroys a buffer's GPU allocation once its Dart wrapper is collected.
/// Routes through [_WebGpuContext.destroyBuffer] so any queued command buffers
/// referencing it are submitted before destruction.
final Finalizer<(_WebGpuContext, GPUBuffer)> _bufferFinalizer = Finalizer(
  (pair) => pair.$1.destroyBuffer(pair.$2),
);

/// Chunk size for large unshadowed uploads on dart2wasm, bounding temporary JS
/// typed-array allocations during multi-megabyte buffer uploads.
const int _kWasmUploadChunkBytes = 4 * 1024 * 1024;

/// A [DeviceBuffer] over a `GPUBuffer`.
///
/// `writeBuffer` takes only 4-byte-aligned offsets and sizes and nothing reads
/// back synchronously, so a general host-visible buffer keeps a CPU shadow and
/// uploads the aligned span around each write, as WebGL2 keeps its staging. A
/// geometry or storage buffer ([_WebGpuDeviceBuffer.geometry],
/// [_WebGpuDeviceBuffer.storage]) skips the shadow because its writes start
/// 4-byte aligned and its tail padding absorbs a short final write.
final class _WebGpuDeviceBuffer extends DeviceBuffer {
  _WebGpuDeviceBuffer._(
    this._context,
    this.storageMode,
    this.sizeInBytes, {
    required bool shadowed,
  }) : buffer = _context.device.device.createBuffer(
         GPUBufferDescriptor(
           size: _allocatedSize(storageMode, sizeInBytes),
           usage: _bufferUsage,
         ),
       ) {
    if (shadowed) {
      // Word storage, since dart2wasm hands typed data to JS one element at a
      // time. Writing into a JS-backed shadow instead boxes every byte.
      final words = Uint32List(buffer.size >> 2);
      _shadowWords = words;
      if (kIsWasm) {
        _shadowByteData = ByteData.sublistView(words);
      } else {
        _shadowBytes = words.buffer.asUint8List();
      }
    }
    _bufferFinalizer.attach(this, (_context, buffer), detach: this);
  }

  /// A host-visible buffer for [writeGeometryData], with no CPU shadow.
  _WebGpuDeviceBuffer.geometry(_WebGpuContext context, int sizeInBytes)
    : this._(context, StorageMode.hostVisible, sizeInBytes, shadowed: false);

  /// A buffer for `StorageBuffer`, with no CPU shadow.
  _WebGpuDeviceBuffer.storage(
    _WebGpuContext context,
    StorageMode storageMode,
    int sizeInBytes,
  ) : this._(context, storageMode, sizeInBytes, shadowed: false);

  /// The GPU buffer's size for a request of [sizeInBytes], checked first.
  static int _allocatedSize(StorageMode storageMode, int sizeInBytes) {
    GpuValidation.createDeviceBuffer(
      sizeInBytes: sizeInBytes,
      transient: storageMode == StorageMode.deviceTransient,
    );
    return _align4(sizeInBytes < 4 ? 4 : sizeInBytes);
  }

  static int _nextId = 1;

  /// Monotonic integer identity for unboxed bind-group cache keys.
  final int _id = _nextId++;

  final _WebGpuContext _context;
  final GPUBuffer buffer;
  Uint32List? _shadowWords;
  // A byte view of the shadow for dart2js, where it shares the JS buffer.
  Uint8List? _shadowBytes;
  // The view dart2wasm writes unaligned head and tail bytes through.
  ByteData? _shadowByteData;

  @override
  final StorageMode storageMode;

  @override
  final int sizeInBytes;

  @override
  bool get isValid => !_released;

  bool _released = false;

  void _release() {
    if (_released) return;
    _released = true;
    _bufferFinalizer.detach(this);
    _shadowWords = null;
    _shadowBytes = null;
    _shadowByteData = null;
    _context.destroyBuffer(buffer);
  }

  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) {
    GpuValidation.writeBuffer(
      destinationOffsetInBytes: destinationOffsetInBytes,
      hostVisible: storageMode == StorageMode.hostVisible,
    );
    return _write(sourceBytes, destinationOffsetInBytes);
  }

  bool _write(TypedData source, int offset) {
    GpuValidation.writeBuffer(
      destinationOffsetInBytes: offset,
      hostVisible: true,
    );
    final length = source.lengthInBytes;
    if (offset + length > sizeInBytes) return false;
    if (length == 0) return true;
    _context.flushPendingSubmits();
    final queue = _context.device.device.queue;
    final shadowWords = _shadowWords;
    if (shadowWords == null) {
      if (offset & 3 != 0) {
        throw StateError(
          'An unshadowed buffer write must start 4-byte aligned (offset $offset).',
        );
      }
      if (kIsWasm && length > _kWasmUploadChunkBytes) {
        _writeChunkedWasm(queue, offset, source);
      } else if (length & 3 == 0) {
        queue.writeBuffer(buffer, offset, _jsViewOf(_context, source));
      } else {
        queue.writeBuffer(
          buffer,
          offset,
          _context.copyTypedDataToJs(source, padTo4: true),
        );
      }
      return true;
    }

    if (kIsWasm) {
      _copyWords(shadowWords, _shadowByteData!, offset, source, length);
    } else {
      _shadowBytes!.setRange(
        offset,
        offset + length,
        source.buffer.asUint8List(source.offsetInBytes, length),
      );
    }
    final start = offset & ~3;
    final end = _align4(offset + length);
    final span = Uint32List.sublistView(shadowWords, start >> 2, end >> 2);
    queue.writeBuffer(buffer, start, span.toJS);
    return true;
  }

  /// Copies [length] bytes of [source] to [dstOffset] in [dstWords] a word at
  /// a time, through [dstBytes] (a view of [dstWords]) for unaligned ends.
  ///
  /// Under dart2wasm this is about 7x faster than a byte `setRange` into the
  /// same words. Words are copied as integers, never floats, so NaN payloads
  /// survive.
  static void _copyWords(
    Uint32List dstWords,
    ByteData dstBytes,
    int dstOffset,
    TypedData source,
    int length,
  ) {
    if ((dstOffset & 3) == 0 && (length & 3) == 0) {
      final dstWordBase = dstOffset >> 2;
      final wordCount = length >> 2;
      if (source is Uint32List) {
        dstWords.setRange(dstWordBase, dstWordBase + wordCount, source);
        return;
      }
      final data = source is ByteData ? source : ByteData.sublistView(source);
      for (var i = 0; i < wordCount; i++) {
        dstWords[dstWordBase + i] = data.getUint32(i << 2, Endian.host);
      }
      return;
    }

    final data = source is ByteData ? source : ByteData.sublistView(source);
    final endOffset = dstOffset + length;
    var dstPos = dstOffset;
    var srcPos = 0;
    while (dstPos < endOffset && (dstPos & 3) != 0) {
      dstBytes.setUint8(dstPos, data.getUint8(srcPos));
      dstPos++;
      srcPos++;
    }
    final middleWords = (endOffset - dstPos) >> 2;
    var dstWord = dstPos >> 2;
    for (var i = 0; i < middleWords; i++) {
      dstWords[dstWord + i] = data.getUint32(srcPos, Endian.host);
      srcPos += 4;
    }
    dstPos += middleWords << 2;
    while (dstPos < endOffset) {
      dstBytes.setUint8(dstPos, data.getUint8(srcPos));
      dstPos++;
      srcPos++;
    }
  }

  /// Uploads a large typed list in bounded chunks on dart2wasm so multi-MB
  /// writes do not allocate a single full-size JS typed array on the V8 heap.
  void _writeChunkedWasm(GPUQueue queue, int offset, TypedData source) {
    final totalBytes = source.lengthInBytes;
    switch (source) {
      case Float32List():
        const chunkElems = _kWasmUploadChunkBytes >> 2;
        final totalElems = source.length;
        for (var e = 0; e < totalElems; e += chunkElems) {
          final end = e + chunkElems < totalElems ? e + chunkElems : totalElems;
          queue.writeBuffer(
            buffer,
            offset + (e << 2),
            Float32List.sublistView(source, e, end).toJS,
          );
        }
      case Uint32List():
        const chunkElems = _kWasmUploadChunkBytes >> 2;
        final totalElems = source.length;
        for (var e = 0; e < totalElems; e += chunkElems) {
          final end = e + chunkElems < totalElems ? e + chunkElems : totalElems;
          queue.writeBuffer(
            buffer,
            offset + (e << 2),
            Uint32List.sublistView(source, e, end).toJS,
          );
        }
      case Int32List():
        const chunkElems = _kWasmUploadChunkBytes >> 2;
        final totalElems = source.length;
        for (var e = 0; e < totalElems; e += chunkElems) {
          final end = e + chunkElems < totalElems ? e + chunkElems : totalElems;
          queue.writeBuffer(
            buffer,
            offset + (e << 2),
            Int32List.sublistView(source, e, end).toJS,
          );
        }
      case Uint16List():
        const chunkElems = _kWasmUploadChunkBytes >> 1;
        final totalElems = source.length;
        for (var e = 0; e < totalElems; e += chunkElems) {
          final end = e + chunkElems < totalElems ? e + chunkElems : totalElems;
          final slice = Uint16List.sublistView(source, e, end);
          queue.writeBuffer(
            buffer,
            offset + (e << 1),
            (slice.lengthInBytes & 3) == 0
                ? slice.toJS
                : _context.copyTypedDataToJs(slice, padTo4: true),
          );
        }
      case Int16List():
        const chunkElems = _kWasmUploadChunkBytes >> 1;
        final totalElems = source.length;
        for (var e = 0; e < totalElems; e += chunkElems) {
          final end = e + chunkElems < totalElems ? e + chunkElems : totalElems;
          final slice = Int16List.sublistView(source, e, end);
          queue.writeBuffer(
            buffer,
            offset + (e << 1),
            (slice.lengthInBytes & 3) == 0
                ? slice.toJS
                : _context.copyTypedDataToJs(slice, padTo4: true),
          );
        }
      case Uint8List():
        for (var pos = 0; pos < totalBytes; pos += _kWasmUploadChunkBytes) {
          final end = pos + _kWasmUploadChunkBytes < totalBytes
              ? pos + _kWasmUploadChunkBytes
              : totalBytes;
          final slice = Uint8List.sublistView(source, pos, end);
          queue.writeBuffer(
            buffer,
            offset + pos,
            (slice.lengthInBytes & 3) == 0
                ? slice.toJS
                : _context.copyTypedDataToJs(slice, padTo4: true),
          );
        }
      case Int8List():
        for (var pos = 0; pos < totalBytes; pos += _kWasmUploadChunkBytes) {
          final end = pos + _kWasmUploadChunkBytes < totalBytes
              ? pos + _kWasmUploadChunkBytes
              : totalBytes;
          final slice = Int8List.sublistView(source, pos, end);
          queue.writeBuffer(
            buffer,
            offset + pos,
            (slice.lengthInBytes & 3) == 0
                ? slice.toJS
                : _context.copyTypedDataToJs(slice, padTo4: true),
          );
        }
      default:
        // Fallback (e.g. ByteData): chunk to the reusable upload scratch size.
        const scratchChunk = _WebGpuContext._kMaxUploadScratchWords << 2;
        final bytes = source is ByteData
            ? source
            : ByteData.sublistView(source);
        for (var pos = 0; pos < totalBytes; pos += scratchChunk) {
          final end = pos + scratchChunk < totalBytes
              ? pos + scratchChunk
              : totalBytes;
          final slice = ByteData.sublistView(bytes, pos, end);
          queue.writeBuffer(
            buffer,
            offset + pos,
            _context.copyTypedDataToJs(slice, padTo4: true),
          );
        }
    }
  }

  /// Hands [source] to JS without a copy when its static type matches its
  /// store, which is the cheap case under dart2wasm (see the WebGL2 buffer's
  /// `_jsViewOf` for the measurements).
  static JSObject _jsViewOf(_WebGpuContext context, TypedData source) =>
      switch (source) {
        Float32List() => source.toJS,
        Uint16List() => source.toJS,
        Uint32List() => source.toJS,
        Uint8List() => source.toJS,
        Int8List() => source.toJS,
        Int16List() => source.toJS,
        Int32List() => source.toJS,
        _ => context.copyTypedDataToJs(source),
      };

  /// Host writes reach the GPU through the queue; there is nothing to flush.
  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) {}
}
