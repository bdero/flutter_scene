part of '_webgl.dart';

/// A region of GPU-resident memory backed by WebGL2 buffer object(s).
///
/// WebGL2 permanently "types" a buffer the first time it is bound: a buffer
/// ever bound to `ELEMENT_ARRAY_BUFFER` can never be bound to any other
/// target, and vice-versa. flutter_gpu's DeviceBuffer is generic - and
/// flutter_scene in particular packs vertices *and* indices into one
/// DeviceBuffer and binds sub-ranges of it as both a vertex buffer and an
/// index buffer. WebGL2 forbids that with a single buffer object.
///
/// So writes are staged in a Dart-side byte array, and up to two GL buffers
/// are created lazily from it: one for element (index) use and one for
/// everything else (vertex / uniform / copy). Both mirror the full staging,
/// so the caller's absolute byte offsets line up in either. The duplication
/// is web-only and limited to buffers actually used as both.
///
/// A caller that knows a buffer's single role does not need any of that; see
/// [WebGlDeviceBuffer._initializeTyped] and [_createGeometryBuffers].
final class WebGlDeviceBuffer extends DeviceBuffer {
  WebGlDeviceBuffer._initialize(
    WebGlContext webGlContext,
    this.storageMode,
    this.sizeInBytes,
  ) : _gpuContext = webGlContext,
      _typedTarget = null {
    _staging = Uint8List(sizeInBytes);
    _valid = true;
    _gpuContext._liveBuffers.add(this);
  }

  /// A buffer whose single GL role is known up front ([target] is
  /// `ARRAY_BUFFER` or `ELEMENT_ARRAY_BUFFER`).
  ///
  /// The staging mirror exists only because a generic DeviceBuffer may later
  /// be bound as BOTH kinds. When the caller commits to one, there is nothing
  /// to defer: the GL data store is allocated here, [overwrite] goes straight
  /// to `bufferSubData` from the caller's bytes, and no CPU copy is kept.
  WebGlDeviceBuffer._initializeTyped(
    WebGlContext webGlContext,
    this.sizeInBytes,
    int target,
  ) : _gpuContext = webGlContext,
      storageMode = StorageMode.hostVisible,
      _typedTarget = target {
    _allocateTyped(target);
    _staging = Uint8List(0);
    _valid = true;
    _gpuContext._liveBuffers.add(this);
  }

  void _allocateTyped(int target) {
    final gl = _gpuContext._gl;
    final buffer = gl.createBuffer();
    if (buffer == null) {
      throw StateError('Failed to create WebGL buffer');
    }
    _bindForUpload(gl, target, buffer);
    gl.bufferData(
      target,
      sizeInBytes.toJS,
      web.WebGL2RenderingContext.STATIC_DRAW,
    );
    if (target == web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER) {
      _glElementBuffer = buffer;
    } else {
      _glOtherBuffer = buffer;
    }
  }

  // Only a role-typed buffer needs its writes kept. The staged kind has them.
  RetainedContents? _contents;

  @override
  void retainContents() {
    if (_typedTarget == null || !recoverLostGraphicsContext) return;
    // Mesh data is written once, so it need not sit in the heap.
    _contents ??= RetainedContents(sizeInBytes, mirrorLimitInBytes: 1024);
  }

  /// Replaces the GL buffers a lost context took. A staged buffer uploads its
  /// bytes again at its next bind.
  void _revive() {
    if (!_valid) return;
    _glElementBuffer = null;
    _glOtherBuffer = null;
    final target = _typedTarget;
    if (target != null) _allocateTyped(target);
  }

  Future<void> _refill(bool Function() isCurrent) async => _contents?.replay((
    key,
    bytes,
  ) {
    if (!_valid) return;
    final target = _typedTarget!;
    _bindForUpload(
      _gpuContext._gl,
      target,
      (_glElementBuffer ?? _glOtherBuffer)!,
    );
    _gpuContext._gl.bufferSubData(
      target,
      key.$1,
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes).toJS,
    );
  }, isCurrent: isCurrent);

  /// Binds [buffer] to its own [target] for an upload.
  ///
  /// ELEMENT_ARRAY_BUFFER is per-VAO state, so binding it here would silently
  /// re-point whichever cached VAO the last draw left bound, and a later draw
  /// through that VAO would read this buffer's indices. Drop to the default
  /// VAO first; RenderPass re-binds its VAO on every draw.
  static void _bindForUpload(
    web.WebGL2RenderingContext gl,
    int target,
    web.WebGLBuffer buffer,
  ) {
    if (target == web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER) {
      gl.bindVertexArray(null);
    }
    gl.bindBuffer(target, buffer);
  }

  final WebGlContext _gpuContext;
  static int _nextId = 0;

  /// Identifies this buffer in VAO cache keys; never reused.
  final int _id = ++_nextId;

  late final Uint8List _staging;

  /// Non-null for a buffer created by [WebGlDeviceBuffer._initializeTyped].
  final int? _typedTarget;

  /// A float view over the whole staging buffer, used by the uniform upload
  /// path with srcOffset/srcLength so no per-draw views are created.
  late final Float32List _stagingFloats = _staging.buffer.asFloat32List(
    _staging.offsetInBytes,
    _staging.lengthInBytes >> 2,
  );
  web.WebGLBuffer? _glElementBuffer;
  web.WebGLBuffer? _glOtherBuffer;
  bool _valid = false;

  @override
  final StorageMode storageMode;
  @override
  final int sizeInBytes;

  @override
  bool get isValid => _valid;

  /// Deletes the GL buffers. A cached VAO that captured one keeps it alive
  /// in the driver until that VAO is evicted.
  void _release() {
    if (!_valid) return;
    _valid = false;
    final gl = _gpuContext._gl;
    if (_glElementBuffer != null) gl.deleteBuffer(_glElementBuffer);
    if (_glOtherBuffer != null) gl.deleteBuffer(_glOtherBuffer);
    _glElementBuffer = null;
    _glOtherBuffer = null;
    _contents = null;
  }

  int get _usage => storageMode == StorageMode.devicePrivate
      ? web.WebGL2RenderingContext.STATIC_DRAW
      : web.WebGL2RenderingContext.DYNAMIC_DRAW;

  /// Tail padding on the non-element GL data store. A uniform bind may extend
  /// past the staged bytes to reach the driver-reported block data size (see
  /// RenderPass.bindUniform); the padding keeps that range inside the buffer.
  static const int _kUniformTailPaddingBytes = 256;

  /// Internal: bind the GL buffer appropriate for [target], creating and
  /// uploading it from the staging bytes on first use. Index buffers get a
  /// dedicated element-typed buffer; all other targets share a non-element
  /// buffer.
  web.WebGLBuffer _bindForTarget(int target) {
    assert(_valid, 'A released DeviceBuffer was bound.');
    final gl = _gpuContext._gl;
    final isElement = target == web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER;
    var buffer = isElement ? _glElementBuffer : _glOtherBuffer;
    if (buffer == null && _typedTarget != null) {
      final role =
          _typedTarget == web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER
          ? 'index'
          : 'vertex';
      throw StateError(
        'A DeviceBuffer created for $role use was bound to the other target.',
      );
    }
    if (buffer == null) {
      buffer = gl.createBuffer();
      if (buffer == null) {
        throw StateError('Failed to create WebGL buffer');
      }
      gl.bindBuffer(target, buffer);
      if (isElement) {
        _glElementBuffer = buffer;
        gl.bufferData(target, _staging.toJS, _usage);
      } else {
        _glOtherBuffer = buffer;
        gl.bufferData(
          target,
          (sizeInBytes + _kUniformTailPaddingBytes).toJS,
          _usage,
        );
        gl.bufferSubData(target, 0, _staging.toJS);
      }
    } else {
      gl.bindBuffer(target, buffer);
    }
    return buffer;
  }

  /// The non-element GL buffer, created on first use but otherwise not bound,
  /// for `bindBufferRange`, which binds `UNIFORM_BUFFER` itself.
  web.WebGLBuffer _ensureNonElementBuffer() {
    assert(_valid, 'A released DeviceBuffer was bound.');
    final existing = _glOtherBuffer;
    if (existing != null) return existing;
    return _bindForTarget(web.WebGL2RenderingContext.UNIFORM_BUFFER);
  }

  /// Overwrite a byte range. Source bytes must fit at the destination
  /// offset. Returns true on success.
  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) {
    if (storageMode != StorageMode.hostVisible) {
      throw Exception(
        'DeviceBuffer.overwrite can only be used with DeviceBuffers that are host visible',
      );
    }
    if (destinationOffsetInBytes < 0) {
      throw Exception('destinationOffsetInBytes must be positive');
    }
    final length = sourceBytes.lengthInBytes;
    if (destinationOffsetInBytes + length > sizeInBytes) {
      return false;
    }
    if (_typedTarget != null) {
      return overwriteTypedData(
        sourceBytes,
        destinationOffsetInBytes: destinationOffsetInBytes,
      );
    }
    _staging.setRange(
      destinationOffsetInBytes,
      destinationOffsetInBytes + length,
      sourceBytes.buffer.asUint8List(sourceBytes.offsetInBytes, length),
    );
    // Push the changed range to any already-resident GL buffers. Buffers not
    // yet created pick up the full staging on first bind.
    final gl = _gpuContext._gl;
    final sub = Uint8List.sublistView(
      _staging,
      destinationOffsetInBytes,
      destinationOffsetInBytes + length,
    );
    if (_glOtherBuffer != null) {
      gl.bindBuffer(web.WebGL2RenderingContext.ARRAY_BUFFER, _glOtherBuffer);
      gl.bufferSubData(
        web.WebGL2RenderingContext.ARRAY_BUFFER,
        destinationOffsetInBytes,
        sub.toJS,
      );
    }
    if (_glElementBuffer != null) {
      _bindForUpload(
        gl,
        web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER,
        _glElementBuffer!,
      );
      gl.bufferSubData(
        web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER,
        destinationOffsetInBytes,
        sub.toJS,
      );
    }
    return true;
  }

  /// [overwrite] for a caller that still knows its data's element type.
  ///
  /// On a role-typed buffer [source] crosses to JS as the typed array it is,
  /// which matters under dart2wasm: a `Float32List` is backed by a wasm array
  /// of f32, so reading it through a byte view (what a [ByteData] over it is)
  /// goes element by element, ~35x slower than crossing it as floats. On
  /// dart2js every typed list is already a JS typed array and all of this is
  /// free. A staged buffer takes the ordinary [overwrite] path.
  bool overwriteTypedData(
    TypedData source, {
    int destinationOffsetInBytes = 0,
  }) {
    final target = _typedTarget;
    if (target == null) {
      return overwrite(
        source is ByteData ? source : ByteData.sublistView(source),
        destinationOffsetInBytes: destinationOffsetInBytes,
      );
    }
    if (destinationOffsetInBytes < 0) {
      throw Exception('destinationOffsetInBytes must be positive');
    }
    if (destinationOffsetInBytes + source.lengthInBytes > sizeInBytes) {
      return false;
    }
    final gl = _gpuContext._gl;
    _bindForUpload(gl, target, (_glElementBuffer ?? _glOtherBuffer)!);
    final view = _jsViewOf(source);
    gl.bufferSubData(target, destinationOffsetInBytes, view);
    _contents?.record(
      (destinationOffsetInBytes, source.lengthInBytes),
      source,
      () => view,
    );
    return true;
  }

  /// [source] as a JS `ArrayBufferView`, without reinterpreting its elements.
  ///
  /// The element types mesh data arrives in cross as a view of their own kind.
  /// Anything else - a [ByteData], say - is COPIED into a byte list of its
  /// own first: handing `toJS` a byte view over someone else's typed list is
  /// the slowest thing there is under dart2wasm (see [overwriteTypedData]),
  /// several times worse than copying the bytes and crossing the copy.
  ///
  /// What decides the cost is the backing store, not the static type, so the
  /// pass-through cases below are only fast when the caller passed the type
  /// its store was allocated as. Measured on 4.65 MB under dart2wasm, a
  /// matched list crosses in 1.4 ms (floats) to 4.4 ms (bytes), a mismatched
  /// view in 90 ms to 340 ms, and the copy this falls back to in 45 ms. The
  /// copy is why a [ByteData] over float storage is not handed over as a byte
  /// view. `Geometry._uploadStreams` documents what each producer allocates.
  static JSObject _jsViewOf(TypedData source) => switch (source) {
    Float32List() => source.toJS,
    Uint16List() => source.toJS,
    Uint32List() => source.toJS,
    Uint8List() => source.toJS,
    _ => Uint8List.fromList(
      source.buffer.asUint8List(source.offsetInBytes, source.lengthInBytes),
    ).toJS,
  };

  /// On native this flushes host-coherent caches. WebGL2 has no equivalent;
  /// `bufferSubData` is immediately visible to the GL implementation.
  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) {}
}
