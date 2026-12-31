part of '../scene_metal.dart';

String? _diagnostic(objc.NSError? error) =>
    error?.localizedDescription.toDartString();
void _finish(MTLCommandBuffer command) {
  command.commit();
  command.waitUntilCompleted();
  if (command.status != MTLCommandBufferStatus.completed) {
    throw StateError('Metal submission failed: ${_diagnostic(command.error)}');
  }
}

/// Metal execution timestamps for one scope, excluding empty queue fences.
final class MetalGpuTiming {
  MetalGpuTiming._();
  final _commands = <MTLCommandBuffer>[];

  int get submissionCount => _commands.length;

  final _clock = Stopwatch()..start();
  int _mappingReuses = 0;
  int _directDraws = 0, _indexedDraws = 0, _maxDirect = 0;
  int _packetCalls = 0, _packetDraws = 0, _batchDraws = 0;

  int _uploadTicks = 0, _submitTicks = 0, _encoderTicks = 0;
  int _uploadBytes = 0,
      _commits = 0,
      _folded = 0,
      _memoryless = 0,
      _skipped = 0,
      _offsets = 0;

  int _micros(int ticks) => (ticks * 1000000 / _clock.frequency).round();

  /// CPU intervals overlap. Encoder lifetime includes Scene work while the
  /// pass is open. Submit covers handler registration and commit, not GPU wait.
  Map<String, int> get metrics => {
    'uploadUs': _micros(_uploadTicks),
    'uploadBytes': _uploadBytes,
    'mappingReuses': _mappingReuses,
    'encoderOpenUs': _micros(_encoderTicks),
    'submitUs': _micros(_submitTicks),
    'commits': _commits,
    'foldedFences': _folded,
    'memorylessAttachments': _memoryless,
    'skippedBindings': _skipped,
    'offsetOnlyBindings': _offsets,
    'directDraws': _directDraws,
    'indexedDraws': _indexedDraws,
    'maxDirectPerPass': _maxDirect,
    'packetCalls': _packetCalls,
    'packetDraws': _packetDraws,
    'batchDraws': _batchDraws,
  };

  /// Sum of the command buffer intervals, not a CPU-to-GPU latency or a
  /// measure of GPU utilization. Returns null when timestamps are unavailable.
  Duration? get elapsed {
    if (_commands.isEmpty) return null;
    var seconds = 0.0;
    for (final command in _commands) {
      if (command.status != MTLCommandBufferStatus.completed) {
        throw StateError('Metal work did not complete: ${command.status}');
      }
      final start = command.gpuStartTime;
      final end = command.gpuEndTime;
      if (start <= 0 || end < start) return null;
      seconds += end - start;
    }
    return Duration(microseconds: (seconds * 1e6).round());
  }
}

// Metal copies one block per tracked submission. While its completion is
// pending on this isolate, an immediately following queue fence can join it.
final class _Completion {
  _Completion(this.callback);
  final CompletionCallback callback;
  List<CompletionCallback>? fences;

  void finish(CompletionStatus status) {
    try {
      callback(status);
    } finally {
      // Isolate independent callbacks even if an earlier listener throws.
      for (final notify in fences ?? const <CompletionCallback>[]) {
        scheduleMicrotask(() => notify(status));
      }
    }
  }
}

final class _Commands extends CommandBuffer {
  _Commands(this.context) {
    if (!context.foldFences) _native = context.queue.makeCommandBuffer()!;
  }
  final _Context context;
  MTLCommandBuffer? _native;
  MTLCommandBuffer get cmd => _native ??= context.queue.makeCommandBuffer()!;
  int? _encoderStart;
  MetalGpuTiming? _encoderTiming;
  _Pass? active;
  _ComputePass? compute;
  bool submitted = false;
  bool _hasWork = false;
  _Texture? _output;

  void _trackOutput(Texture? texture) {
    if (texture is! _Texture || texture.drawable == null) return;
    if (!texture.isValid ||
        texture.presented ||
        (_output != null && !identical(_output, texture))) {
      throw StateError('Expected one live drawable per submission');
    }
    _output = texture;
  }

  void checkOpen() {
    if (submitted) throw StateError('Command buffer already submitted');
    if (active?._ended == true) throw StateError('Metal encoding failed');
  }

  void endPass() {
    compute?.end();
    active?._end();
    active = null;
    if (_encoderTiming case final timing?) {
      timing._encoderTicks += timing._clock.elapsedTicks - _encoderStart!;
      _encoderTiming = null;
    }
  }

  @override
  RenderPass createRenderPass(RenderTarget renderTarget) {
    checkOpen();
    endPass();
    final timing = _encoderTiming = context.timing;
    _encoderStart = timing?._clock.elapsedTicks;
    final d = MTLRenderPassDescriptor();
    for (final (i, a) in renderTarget.colorAttachments.indexed) {
      _trackOutput(a.texture);
      _trackOutput(a.resolveTexture);
      final color = a.texture as _Texture;
      color.checkActions(a.loadAction, a.storeAction);
      if (color.memoryless && timing != null) timing._memoryless++;
      final c = a.clearValue;
      d.colorAttachments[i]
        ..texture = color.native
        ..level = a.mipLevel
        ..slice = a.slice
        ..loadAction = _loads[a.loadAction.index]
        ..storeAction = _stores[a.storeAction.index]
        ..clearColor = MTLClearColorMake(c.x, c.y, c.z, c.w)
        ..resolveTexture = (a.resolveTexture as _Texture?)?.native;
    }
    if (renderTarget.depthStencilAttachment case final a?) {
      final depth = a.texture as _Texture;
      depth.checkActions(a.depthLoadAction, a.depthStoreAction);
      depth.checkActions(a.stencilLoadAction, a.stencilStoreAction);
      if (depth.memoryless && timing != null) timing._memoryless++;
      final t = depth.native;
      if (a.texture.format != .s8UInt) {
        d.depthAttachment
          ..texture = t
          ..level = a.mipLevel
          ..slice = a.slice
          ..clearDepth = a.depthClearValue
          ..loadAction = _loads[a.depthLoadAction.index]
          ..storeAction = _stores[a.depthStoreAction.index];
      }
      d.stencilAttachment
        ..texture = t
        ..level = a.mipLevel
        ..slice = a.slice
        ..clearStencil = a.stencilClearValue
        ..loadAction = _loads[a.stencilLoadAction.index]
        ..storeAction = _stores[a.stencilStoreAction.index];
    }
    _hasWork = true;
    final stream = context.automaticStream;
    if (stream?._pass != null) {
      throw StateError('A packet stream requires sequential render passes');
    }
    final pass = active = _Pass(
      context,
      renderTarget,
      cmd.makeRenderCommandEncoder(descriptor: d)!,
    );
    if (stream != null) {
      stream._pass = pass;
      pass._streaming = stream;
    }
    return pass;
  }

  @override
  void copyBufferToTexture(BufferView source, TextureRegion destination) {
    checkOpen();
    endPass();
    _hasWork = true;
    final t = destination.texture as _Texture;
    if (t.memoryless) throw UnsupportedError('Cannot upload to tile memory');
    final level = destination.mipLevel;
    final w = destination.width == -1
        ? t.w(level) - destination.x
        : destination.width;
    final h = destination.height == -1
        ? t.h(level) - destination.y
        : destination.height;
    final stride = w * t.bytesPerTexel;
    final volume = t.textureType == .texture3D;
    final slice = destination.slice;
    if (level < 0 ||
        level >= t.mipLevelCount ||
        slice < 0 ||
        slice >= (volume ? math.max(1, t.layerCount >> level) : t.sliceCount) ||
        destination.x < 0 ||
        destination.y < 0 ||
        w <= 0 ||
        h <= 0 ||
        destination.x + w > t.w(level) ||
        destination.y + h > t.h(level) ||
        source.lengthInBytes < stride * h ||
        source.offsetInBytes < 0 ||
        source.offsetInBytes % t.bytesPerTexel != 0 ||
        source.offsetInBytes + source.lengthInBytes >
            source.buffer.sizeInBytes) {
      throw RangeError('Invalid Metal texture copy');
    }
    final b = cmd.makeBlitCommandEncoder()!;
    b.copyWithOptions(
      from: (source.buffer as _Buffer).native,
      sourceOffset: source.offsetInBytes,
      sourceBytesPerRow: stride,
      sourceBytesPerImage: volume ? stride * h : 0,
      sourceSize: MTLSizeMake(w, h, 1),
      to: t.native,
      destinationSlice: volume ? 0 : slice,
      destinationLevel: level,
      destinationOrigin: MTLOriginMake(
        destination.x,
        destination.y,
        volume ? slice : 0,
      ),
      options: const MTLBlitOption.fromRaw(0),
    );
    b.endEncoding();
  }

  @override
  void submit({CompletionCallback? completionCallback}) {
    checkOpen();
    endPass();
    submitted = true;
    if (_output case final output?) {
      if (!output.isValid || output.presented) {
        throw StateError('Drawable was already presented or released');
      }
      cmd.present(output.drawable!);
      output.presented = true;
    }
    final timing = context.timing;
    final start = timing?._clock.elapsedTicks;
    final previous = context.tail;
    // Only a never-materialized buffer can be a pure fence. Any native
    // encoder (including a readback blit) or presentation forces a commit.
    if (_native == null && previous != null && completionCallback != null) {
      (previous.fences ??= []).add(completionCallback);
      if (timing != null) {
        timing._folded++;
        timing._submitTicks += timing._clock.elapsedTicks - start!;
      }
      return;
    }
    if (_hasWork) timing?._commands.add(cmd);
    context.tail = null;
    if (completionCallback != null) {
      final completion = context.foldFences && _hasWork
          ? _Completion(completionCallback)
          : null;
      final notify = completion?.finish ?? completionCallback;
      // Metal calls back on its own thread. The listener posts to the
      // submitting isolate, so it cannot re-enter Scene during encoding.
      final handler = raw.ObjCBlock_ffiVoid_idMTLCommandBuffer.listener((
        buffer,
      ) {
        if (identical(context.tail, completion)) context.tail = null;
        final completed = MTLCommandBuffer.fromRaw(buffer);
        if (completed.status == MTLCommandBufferStatus.completed) {
          notify(.successful);
        } else {
          stderr.writeln(
            'Metal submission failed: ${_diagnostic(completed.error)}',
          );
          notify(.error);
        }
      });
      try {
        cmd.addCompletedHandler(handler);
        context.tail = completion;
      } finally {
        // Metal copied the block and holds it through completion.
        handler.ref.release();
      }
    }
    cmd.commit();
    if (timing != null) {
      timing._commits++;
      timing._submitTicks += timing._clock.elapsedTicks - start!;
    }
  }
}

const _loads = <MTLLoadAction>[.dontCare, .load, .clear];
const _stores = <MTLStoreAction>[
  .dontCare,
  .store,
  .multisampleResolve,
  .storeAndMultisampleResolve,
];
const _compare = <MTLCompareFunction>[
  .never,
  .always,
  .less,
  .equal,
  .lessEqual,
  .greater,
  .notEqual,
  .greaterEqual,
];
const _stencil = <MTLStencilOperation>[
  .keep,
  .zero,
  .replace,
  .incrementClamp,
  .decrementClamp,
  .invert,
  .incrementWrap,
  .decrementWrap,
];
const _addresses = <MTLSamplerAddressMode>[
  .clampToEdge,
  .repeat,
  .mirrorRepeat,
];
const _primitives = <MTLPrimitiveType>[
  .triangle,
  .triangleStrip,
  .line,
  .lineStrip,
  .point,
];

typedef _Blend = ({
  bool enabled,
  BlendOperation op,
  BlendOperation alphaOp,
  BlendFactor src,
  BlendFactor dst,
  BlendFactor srcAlpha,
  BlendFactor dstAlpha,
});
typedef _Face = (
  CompareFunction,
  StencilOperation,
  StencilOperation,
  StencilOperation,
  int,
  int,
);

MTLStencilDescriptor? _stencilDescriptor(_Face? f) => f == null
    ? null
    : MTLStencilDescriptor(
        stencilCompareFunction: _compare[f.$1.index],
        stencilFailureOperation: _stencil[f.$2.index],
        depthFailureOperation: _stencil[f.$3.index],
        depthStencilPassOperation: _stencil[f.$4.index],
        readMask: f.$5,
        writeMask: f.$6,
      );

final class _Pass extends RenderPass {
  _Pass(this.context, this.target, this._encoder);
  final _Context context;
  final RenderTarget target;
  final MTLRenderCommandEncoder _encoder;
  MetalCommandStream? _streaming;
  bool _ended = false;

  // Direct encoder operations are barriers for the optional packet stream.
  MTLRenderCommandEncoder get encoder {
    if (_ended) throw StateError('Render pass has ended');
    _streaming?._flush();
    return _encoder;
  }

  void _end() {
    final stream = _streaming;
    if (stream != null && !identical(stream, context.automaticStream)) {
      throw StateError('Cannot end a streaming pass');
    }
    try {
      stream?._flush();
    } finally {
      stream?._detach();
      _encoder.endEncoding();
      _ended = true;
    }
  }

  final blend = <int, _Blend>{};
  final _equations = <int, ColorBlendEquation>{};
  _Pipeline? pipeline;
  BufferView? indices;
  IndexType indexType = .int16;
  MTLPrimitiveType primitive = .triangle;
  CompareFunction compare = .always;
  bool write = false;
  _Face? front, back;
  @override
  void bindPipeline(RenderPipeline pipeline) {
    if (!identical(this.pipeline, pipeline)) _explicit.clear();
    this.pipeline = pipeline as _Pipeline;
  }

  @override
  void bindVertexBuffer(BufferView bufferView, {int slot = 0}) {
    _bindBuffer(true, _stream(slot), bufferView);
  }

  // Stream, storage and uniform buffers share the stage's Metal index space.
  // Cache on the encoder, never across passes. Use scalar snapshots because
  // Scene's viewport and scissor objects are mutable.
  late final _buffers = <(bool, int), (MTLBuffer, int)>{};
  late final _textures = <(bool, int), MTLTexture>{};
  CullMode? _cull;
  PolygonMode? _polygon;
  WindingOrder? _winding;
  int? _reference;
  (int, int, int, int)? _scissor;
  (int, int, int, int, double, double)? _viewport;

  bool _skip(bool unchanged) {
    if (!context.cacheBindings || !unchanged) return false;
    final timing = context.timing;
    if (timing != null) timing._skipped++;
    return true;
  }

  void _bindBuffer(bool vertex, int index, BufferView view) {
    final buffer = (view.buffer as _Buffer).native;
    final offset = view.offsetInBytes;
    final stream = _streaming;
    if (context.cacheBindings) {
      final key = (vertex, index);
      final previous = _buffers[key];
      final same = previous != null && identical(previous.$1, buffer);
      if (_skip(same && previous.$2 == offset)) return;
      _buffers[key] = (buffer, offset);
      if (same) {
        final timing = context.timing;
        if (timing != null) timing._offsets++;
        if (stream != null) return stream._bind(vertex, index, view, true);
        if (vertex) {
          encoder.setVertexBufferOffset(offset, index: index);
        } else {
          encoder.setFragmentBufferOffset(offset, index: index);
        }
        return;
      }
    }
    if (stream != null) return stream._bind(vertex, index, view, false);
    if (vertex) {
      encoder.setVertexBuffer(buffer, offset: offset, index: index);
    } else {
      encoder.setFragmentBuffer(buffer, offset: offset, index: index);
    }
  }

  void _bindTexture(bool vertex, int index, MTLTexture texture) {
    if (context.cacheBindings) {
      final key = (vertex, index);
      if (_skip(identical(_textures[key], texture))) return;
      _textures[key] = texture;
    }
    if (vertex) {
      encoder.setVertexTexture(texture, index: index);
    } else {
      encoder.setFragmentTexture(texture, index: index);
    }
  }

  @override
  void bindIndexBuffer(BufferView bufferView, IndexType indexType) {
    indices = bufferView;
    this.indexType = indexType;
  }

  // The same name can occur in both stages. An explicit stage binding
  // overrides an implicit one, irrespective of the order of the calls.
  final _explicit = Set<_Slot>.identity();
  ({_Slot? vertex, _Slot? fragment}) _bindings(UniformSlot slot) {
    final p =
        pipeline ?? (throw StateError('Bind a pipeline before its resources'));
    final name = slot.uniformName;
    final vertex = p.vertexShader.getUniformSlot(name);
    final fragment = p.fragmentShader.getUniformSlot(name);
    if (slot.shader.stage == .vertex) {
      _explicit.add(vertex);
      return (
        vertex: vertex,
        fragment: _explicit.contains(fragment) ? null : fragment,
      );
    }
    _explicit.add(fragment);
    return (
      vertex: _explicit.contains(vertex) ? null : vertex,
      fragment: fragment,
    );
  }

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) {
    final bindings = _bindings(slot);
    if (bindings.vertex?.bufferIndex case final index?) {
      _bindBuffer(true, index, bufferView);
    }
    if (bindings.fragment?.bufferIndex case final index?) {
      _bindBuffer(false, index, bufferView);
    }
  }

  // These bindings belong to the encoder. Vertex and fragment stages have
  // independent index spaces, even when they use the same uniform name.
  final _vertexSamplers = <int, MTLSamplerState>{};
  final _fragmentSamplers = <int, MTLSamplerState>{};

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    if ((texture as _Texture).memoryless) {
      throw UnsupportedError('Cannot sample a memoryless attachment');
    }
    final t = texture.native;
    final bindings = _bindings(slot);
    final vertex = bindings.vertex?.textureIndex;
    final fragment = bindings.fragment?.textureIndex;
    if (vertex == null && fragment == null) return;
    final state = context.samplerFor(texture, sampler);
    if (vertex != null) {
      _bindTexture(true, vertex, t);
      if (!identical(_vertexSamplers[vertex], state)) {
        encoder.setVertexSamplerState(state, index: vertex);
        _vertexSamplers[vertex] = state;
      }
    }
    if (fragment != null) {
      _bindTexture(false, fragment, t);
      if (!identical(_fragmentSamplers[fragment], state)) {
        encoder.setFragmentSamplerState(state, index: fragment);
        _fragmentSamplers[fragment] = state;
      }
    }
  }

  @override
  void clearBindings() {
    _explicit.clear();
    indices = null;
  }

  @override
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) {
    final e = _equations[colorAttachmentIndex] ?? ColorBlendEquation();
    final next = (
      enabled: enable,
      op: e.colorBlendOperation,
      alphaOp: e.alphaBlendOperation,
      src: e.sourceColorBlendFactor,
      dst: e.destinationColorBlendFactor,
      srcAlpha: e.sourceAlphaBlendFactor,
      dstAlpha: e.destinationAlphaBlendFactor,
    );
    if (blend[colorAttachmentIndex] != next) {
      _resolved = null;
      blend[colorAttachmentIndex] = next;
    }
  }

  @override
  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  }) {
    _equations[colorAttachmentIndex] = equation;
    setColorBlendEnable(
      blend[colorAttachmentIndex]?.enabled ?? false,
      colorAttachmentIndex: colorAttachmentIndex,
    );
  }

  @override
  void setDepthWriteEnable(bool enable) {
    write = enable;
  }

  @override
  void setDepthCompareOperation(CompareFunction compareFunction) {
    compare = compareFunction;
  }

  @override
  void setStencilReference(int referenceValue) {
    if (_skip(_reference == referenceValue)) return;
    _reference = referenceValue;
    encoder.setStencilReferenceValue(referenceValue);
  }

  @override
  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  }) {
    final c = configuration;
    final face = (
      c.compareFunction,
      c.stencilFailureOperation,
      c.depthFailureOperation,
      c.depthStencilPassOperation,
      c.readMask,
      c.writeMask,
    );
    if (targetFace != .back) front = face;
    if (targetFace != .front) back = face;
  }

  @override
  void setCullMode(CullMode cullMode) {
    if (_skip(_cull == cullMode)) return;
    _cull = cullMode;
    encoder.setCullMode(switch (cullMode) {
      .none => .none,
      .frontFace => .front,
      .backFace => .back,
    });
  }

  @override
  void setPolygonMode(PolygonMode polygonMode) {
    if (_skip(_polygon == polygonMode)) return;
    _polygon = polygonMode;
    encoder.setTriangleFillMode(polygonMode == .fill ? .fill : .lines);
  }

  @override
  void setPrimitiveType(PrimitiveType primitiveType) {
    primitive = _primitives[primitiveType.index];
  }

  @override
  void setWindingOrder(WindingOrder windingOrder) {
    if (_skip(_winding == windingOrder)) return;
    _winding = windingOrder;
    encoder.setFrontFacing(
      windingOrder == .clockwise ? .clockwise : .counterClockwise,
    );
  }

  @override
  void setScissor(Scissor scissor) {
    final rect = (scissor.x, scissor.y, scissor.width, scissor.height);
    if (_skip(_scissor == rect)) return;
    _scissor = rect;
    using((arena) {
      encoder.setScissorRect(
        MTLScissorRect.$allocate(
          arena,
          x: scissor.x,
          y: scissor.y,
          width: scissor.width,
          height: scissor.height,
        ).ref,
      );
    });
  }

  @override
  void setViewport(Viewport viewport) {
    final bounds = (
      viewport.x,
      viewport.y,
      viewport.width,
      viewport.height,
      viewport.depthRange.zNear,
      viewport.depthRange.zFar,
    );
    if (_skip(_viewport == bounds)) return;
    _viewport = bounds;
    using((arena) {
      encoder.setViewport(
        MTLViewport.$allocate(
          arena,
          originX: viewport.x.toDouble(),
          originY: viewport.y.toDouble(),
          width: viewport.width.toDouble(),
          height: viewport.height.toDouble(),
          znear: viewport.depthRange.zNear,
          zfar: viewport.depthRange.zFar,
        ).ref,
      );
    });
  }

  MTLRenderPipelineState? _boundPipeline;
  _Pipeline? _resolved;
  int _vertexGeneration = -1, _fragmentGeneration = -1;
  bool _indirect = false;
  MTLDepthStencilState? _boundDepth;

  void _prepare({bool indirectCommands = false}) {
    // Resolve the variant first. Blend state or shader generations can change
    // while the same logical pipeline is bound.
    final p = pipeline!;
    if (!context.cacheBindings ||
        !identical(p, _resolved) ||
        _vertexGeneration != p.vertexShader.generation ||
        _fragmentGeneration != p.fragmentShader.generation ||
        _indirect != indirectCommands) {
      final variant = p.state(this, indirectCommands);
      if (!identical(_boundPipeline, variant)) {
        encoder.setRenderPipelineState(variant);
        _boundPipeline = variant;
      }
      _resolved = p;
      _vertexGeneration = p.vertexShader.generation;
      _fragmentGeneration = p.fragmentShader.generation;
      _indirect = indirectCommands;
    }
    if (target.depthStencilAttachment == null) return;
    final state = context.depthStates.putIfAbsent(
      (write, compare, front, back),
      () => context.device.makeDepthStencilState(
        descriptor: MTLDepthStencilDescriptor(
          isDepthWriteEnabled: write,
          depthCompareFunction: _compare[compare.index],
          frontFaceStencil: _stencilDescriptor(front),
          backFaceStencil: _stencilDescriptor(back),
        ),
      )!,
    );
    if (!identical(_boundDepth, state)) {
      encoder.setDepthStencilState(state);
      _boundDepth = state;
    }
  }

  int _directInPass = 0;
  void _countDirect(MetalGpuTiming timing, int count) {
    timing._directDraws += count;
    _directInPass += count;
    timing._maxDirect = math.max(timing._maxDirect, _directInPass);
  }

  @override
  void draw(int vertexCount, {int instanceCount = 1}) {
    _prepare();
    if (context.timing case final timing?) _countDirect(timing, 1);
    if (_streaming case final stream?) {
      return stream._draw(vertexCount, instanceCount);
    }
    encoder.drawPrimitivesWithInstanceCount(
      type: primitive,
      vertexStart: 0,
      vertexCount: vertexCount,
      instanceCount: instanceCount,
    );
  }

  @override
  void drawIndexed(int indexCount, {int instanceCount = 1}) {
    _prepare();
    final view = indices!;
    if (context.timing case final timing?) timing._indexedDraws++;
    if (_streaming case final stream?) {
      return stream._draw(indexCount, instanceCount, indices: view);
    }
    encoder.drawIndexedPrimitivesWithInstanceCount(
      type: primitive,
      indexCount: indexCount,
      indexType: indexType == .int16 ? .uint16 : .uint32,
      indexBuffer: (view.buffer as _Buffer).native,
      indexBufferOffset: view.offsetInBytes,
      instanceCount: instanceCount,
    );
  }
}
