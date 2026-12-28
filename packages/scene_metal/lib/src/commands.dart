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

final class _Commands extends CommandBuffer {
  _Commands(this.context) : cmd = context.queue.makeCommandBuffer()!;
  final _Context context;
  final MTLCommandBuffer cmd;
  MTLRenderCommandEncoder? active;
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
  }

  void endPass() {
    active?.endEncoding();
    active = null;
  }

  @override
  RenderPass createRenderPass(RenderTarget renderTarget) {
    checkOpen();
    endPass();
    final d = MTLRenderPassDescriptor();
    for (final (i, a) in renderTarget.colorAttachments.indexed) {
      _trackOutput(a.texture);
      _trackOutput(a.resolveTexture);
      final c = a.clearValue;
      d.colorAttachments[i]
        ..texture = (a.texture as _Texture).native
        ..level = a.mipLevel
        ..slice = a.slice
        ..loadAction = _loads[a.loadAction.index]
        ..storeAction = _stores[a.storeAction.index]
        ..clearColor = MTLClearColorMake(c.x, c.y, c.z, c.w)
        ..resolveTexture = (a.resolveTexture as _Texture?)?.native;
    }
    if (renderTarget.depthStencilAttachment case final a?) {
      final t = (a.texture as _Texture).native;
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
    active = cmd.makeRenderCommandEncoder(descriptor: d)!;
    return _Pass(context, renderTarget, active!);
  }

  @override
  void copyBufferToTexture(BufferView source, TextureRegion destination) {
    checkOpen();
    endPass();
    _hasWork = true;
    final t = destination.texture as _Texture;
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
    if (_hasWork) context.timing?._commands.add(cmd);
    if (completionCallback != null) {
      // Metal calls back on its own thread. The listener posts to the
      // submitting isolate, so it cannot re-enter Scene during encoding.
      final handler = raw.ObjCBlock_ffiVoid_idMTLCommandBuffer.listener((
        buffer,
      ) {
        final completed = MTLCommandBuffer.fromRaw(buffer);
        if (completed.status == MTLCommandBufferStatus.completed) {
          completionCallback(.successful);
        } else {
          stderr.writeln(
            'Metal submission failed: ${_diagnostic(completed.error)}',
          );
          completionCallback(.error);
        }
      });
      try {
        cmd.addCompletedHandler(handler);
      } finally {
        // Metal copied the block and holds it through completion.
        handler.ref.release();
      }
    }
    cmd.commit();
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
  _Pass(this.context, this.target, this.encoder);
  final _Context context;
  final RenderTarget target;
  final MTLRenderCommandEncoder encoder;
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
    encoder.setVertexBuffer(
      (bufferView.buffer as _Buffer).native,
      offset: bufferView.offsetInBytes,
      index: _stream(slot),
    );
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
    final b = (bufferView.buffer as _Buffer).native;
    final bindings = _bindings(slot);
    if (bindings.vertex?.bufferIndex case final index?) {
      encoder.setVertexBuffer(
        b,
        offset: bufferView.offsetInBytes,
        index: index,
      );
    }
    if (bindings.fragment?.bufferIndex case final index?) {
      encoder.setFragmentBuffer(
        b,
        offset: bufferView.offsetInBytes,
        index: index,
      );
    }
  }

  // These bindings belong to the encoder. Vertex and fragment stages have
  // independent index spaces, even when they use the same uniform name.
  static final _defaultSampler = SamplerOptions();
  final _vertexSamplers = <int, MTLSamplerState>{};
  final _fragmentSamplers = <int, MTLSamplerState>{};

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    final t = (texture as _Texture).native;
    final bindings = _bindings(slot);
    final vertex = bindings.vertex?.textureIndex;
    final fragment = bindings.fragment?.textureIndex;
    if (vertex == null && fragment == null) return;
    final s = sampler ?? _defaultSampler;
    final mips = texture.mipLevelCount > 1;
    final key = (
      s.minFilter,
      s.magFilter,
      s.mipFilter,
      s.widthAddressMode,
      s.heightAddressMode,
      s.maxAnisotropy,
      mips,
    );
    final state = context.samplers.putIfAbsent(
      key,
      () => context.device.makeSamplerState(
        descriptor: MTLSamplerDescriptor(
          minFilter: s.minFilter == .nearest ? .nearest : .linear,
          magFilter: s.magFilter == .nearest ? .nearest : .linear,
          mipFilter: !mips
              ? .notMipmapped
              : s.mipFilter == .nearest
              ? .nearest
              : .linear,
          sAddressMode: _addresses[s.widthAddressMode.index],
          tAddressMode: _addresses[s.heightAddressMode.index],
          maxAnisotropy: s.maxAnisotropy,
        ),
      )!,
    );
    if (vertex != null) {
      encoder.setVertexTexture(t, index: vertex);
      if (!identical(_vertexSamplers[vertex], state)) {
        encoder.setVertexSamplerState(state, index: vertex);
        _vertexSamplers[vertex] = state;
      }
    }
    if (fragment != null) {
      encoder.setFragmentTexture(t, index: fragment);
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
    blend[colorAttachmentIndex] = (
      enabled: enable,
      op: e.colorBlendOperation,
      alphaOp: e.alphaBlendOperation,
      src: e.sourceColorBlendFactor,
      dst: e.destinationColorBlendFactor,
      srcAlpha: e.sourceAlphaBlendFactor,
      dstAlpha: e.destinationAlphaBlendFactor,
    );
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
  void setStencilReference(int referenceValue) =>
      encoder.setStencilReferenceValue(referenceValue);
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
  void setCullMode(CullMode cullMode) => encoder.setCullMode(switch (cullMode) {
    .none => .none,
    .frontFace => .front,
    .backFace => .back,
  });
  @override
  void setPolygonMode(PolygonMode polygonMode) =>
      encoder.setTriangleFillMode(polygonMode == .fill ? .fill : .lines);
  @override
  void setPrimitiveType(PrimitiveType primitiveType) {
    primitive = _primitives[primitiveType.index];
  }

  @override
  void setWindingOrder(WindingOrder windingOrder) => encoder.setFrontFacing(
    windingOrder == .clockwise ? .clockwise : .counterClockwise,
  );
  @override
  void setScissor(Scissor scissor) => using((arena) {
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
  @override
  void setViewport(Viewport viewport) => using((arena) {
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

  MTLRenderPipelineState? _boundPipeline;
  MTLDepthStencilState? _boundDepth;

  void _prepare() {
    // Resolve the variant first. Blend state or shader generations can change
    // while the same logical pipeline is bound.
    final variant = pipeline!.state(this);
    if (!identical(_boundPipeline, variant)) {
      encoder.setRenderPipelineState(variant);
      _boundPipeline = variant;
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

  @override
  void draw(int vertexCount, {int instanceCount = 1}) {
    _prepare();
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
