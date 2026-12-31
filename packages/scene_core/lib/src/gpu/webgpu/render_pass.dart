part of 'webgpu_backend.dart';

/// Records passes into one `GPUCommandEncoder` and submits them together.
/// Starting a pass ends the previous one, as on WebGL2.
/// A pass recording into a command buffer until the buffer starts the next
/// one or is submitted.
abstract interface class _WebGpuOpenPass {
  void _end();
}

final Finalizer<_WebGpuContext> _commandBufferFinalizer = Finalizer(
  (context) => context._onCommandBufferClosed(),
);

final class _WebGpuCommandBuffer extends CommandBuffer {
  _WebGpuCommandBuffer(this._context)
    : _encoder = _context.device.device.createCommandEncoder();

  final _WebGpuContext _context;
  final GPUCommandEncoder _encoder;
  _WebGpuOpenPass? _active;
  bool _hasWork = false;
  bool _submitted = false;

  void _markOpen() {
    if (_hasWork) return;
    _hasWork = true;
    _context._onCommandBufferOpened();
    _commandBufferFinalizer.attach(this, _context, detach: this);
  }

  @override
  RenderPass createRenderPass(RenderTarget renderTarget) {
    if (_submitted) {
      throw StateError('This command buffer was already submitted.');
    }
    validateRenderTarget(renderTarget);
    _markOpen();
    _active?._end();
    final pass = _WebGpuRenderPass(_context, _encoder, renderTarget);
    _active = pass;
    return pass;
  }

  _WebGpuComputePass _createComputePass() {
    if (_submitted) {
      throw StateError('This command buffer was already submitted.');
    }
    _markOpen();
    _active?._end();
    final pass = _WebGpuComputePass(_context, _encoder);
    _active = pass;
    return pass;
  }

  @override
  void copyBufferToTexture(BufferView source, TextureRegion destination) {
    if (_submitted) {
      throw StateError('This command buffer was already submitted.');
    }
    validateCopyBufferToTexture(source, destination);
    _markOpen();
    _active?._end();
    _active = null;
    final texture = destination.texture as _WebGpuTexture;
    final format = texture._format;
    final mip = destination.mipLevel;
    final levelWidth = texture._mipExtent(texture.width, mip);
    final levelHeight = texture._mipExtent(texture.height, mip);
    final width = destination.width < 0
        ? levelWidth - destination.x
        : destination.width;
    final height = destination.height < 0
        ? levelHeight - destination.y
        : destination.height;
    final rowBytes = width * format.bytesPerBlock;
    final buffer = (source.buffer as _WebGpuDeviceBuffer).buffer;
    void copy(int offset, int y, int rows, int? bytesPerRow) =>
        _encoder.copyBufferToTexture(
          _obj({
            'buffer': buffer,
            'offset': offset,
            'bytesPerRow': ?bytesPerRow,
          }),
          _obj({
            'texture': texture.texture,
            'mipLevel': mip,
            'origin': [destination.x, y, destination.slice],
          }),
          _arr([width, rows, 1]),
        );
    // WebGPU wants a 256-byte row pitch for a multi-row copy, and the source
    // is tightly packed, so a misaligned pitch copies a row at a time.
    if (rowBytes % 256 == 0) {
      copy(source.offsetInBytes, destination.y, height, rowBytes);
      return;
    }
    for (var row = 0; row < height; row++) {
      copy(source.offsetInBytes + row * rowBytes, destination.y + row, 1, null);
    }
  }

  void _discard() {
    if (_submitted) return;
    _submitted = true;
    _active?._end();
    _active = null;
    if (_hasWork) {
      _hasWork = false;
      _commandBufferFinalizer.detach(this);
      _context._onCommandBufferClosed();
      _context._flushDeferredDestroys();
    }
  }

  @override
  void submit({CompletionCallback? completionCallback}) {
    if (_submitted) {
      throw StateError('This command buffer was already submitted.');
    }
    _submitted = true;
    _active?._end();
    _active = null;
    if (_hasWork) {
      _hasWork = false;
      _commandBufferFinalizer.detach(this);
      _context._onCommandBufferClosed();
    }
    _context.enqueueCommandBuffer(_encoder.finish());
    if (completionCallback == null) return;
    _context.enqueueSubmissionCallback(completionCallback);
  }
}

final class _WebGpuRenderPass extends RenderPass implements _WebGpuOpenPass {
  _WebGpuRenderPass(this._context, GPUCommandEncoder encoder, this._target)
    : _bindings = _context.acquireBindingTable() {
    final colors = _target.colorAttachments;
    final first = colors.first;
    final firstTexture = first.texture as _WebGpuTexture;
    _width = _mipExtent(firstTexture.width, first.mipLevel);
    _height = _mipExtent(firstTexture.height, first.mipLevel);
    final depth = _target.depthStencilAttachment;
    final depthTexture = depth?.texture as _WebGpuTexture?;
    _shape = _TargetShape.of(
      [for (final c in colors) (c.texture as _WebGpuTexture)._format],
      depthTexture?._format,
      firstTexture.sampleCount,
    );
    final JSArray<GPURenderPassColorAttachment> colorAttachments;
    if (colors.length == 1) {
      final a0 = _colorAttachment(colors[0], 0);
      final cached = _context._oneColorArray;
      if (cached == null) {
        colorAttachments = _context._oneColorArray = [a0].toJS;
      } else {
        cached[0] = a0;
        colorAttachments = cached;
      }
    } else if (colors.length == 2) {
      final a0 = _colorAttachment(colors[0], 0);
      final a1 = _colorAttachment(colors[1], 1);
      final cached = _context._twoColorArray;
      if (cached == null) {
        colorAttachments = _context._twoColorArray = [a0, a1].toJS;
      } else {
        cached[0] = a0;
        cached[1] = a1;
        colorAttachments = cached;
      }
    } else {
      colorAttachments = <GPURenderPassColorAttachment>[
        for (var i = 0; i < colors.length; i++) _colorAttachment(colors[i], i),
      ].toJS;
    }
    final GPURenderPassDescriptor descriptor;
    if (depth != null && depthTexture != null) {
      final depthAttachment = _depthAttachment(depth, depthTexture);
      final cached = _context._passDescriptorWithDepth;
      if (cached == null) {
        descriptor = _context._passDescriptorWithDepth =
            GPURenderPassDescriptor(
              colorAttachments: colorAttachments,
              depthStencilAttachment: depthAttachment,
            );
      } else {
        cached.colorAttachments = colorAttachments;
        cached.depthStencilAttachment = depthAttachment;
        descriptor = cached;
      }
    } else {
      final cached = _context._passDescriptorNoDepth;
      if (cached == null) {
        descriptor = _context._passDescriptorNoDepth = GPURenderPassDescriptor(
          colorAttachments: colorAttachments,
        );
      } else {
        cached.colorAttachments = colorAttachments;
        descriptor = cached;
      }
    }
    _encoder = encoder.beginRenderPass(descriptor);
  }

  final _WebGpuContext _context;
  final RenderTarget _target;
  late final GPURenderPassEncoder _encoder;
  late final _TargetShape _shape;
  late final int _width;
  late final int _height;
  final _RenderState _state = _RenderState();
  bool _ended = false;

  _WebGpuRenderPipeline? _pipeline;

  /// Bound resources by binding number, pooled on [_context] across passes.
  final PassBindingTable<_WebGpuDeviceBuffer, _WebGpuTexture, SamplerOptions>
  _bindings;
  final Map<int, BufferView> _storageBuffers = {};

  _WebGpuDeviceBuffer? _indexBuffer;
  int _indexOffset = 0;
  bool _hasIndexBuffer = false;
  IndexType _indexType = IndexType.int32;

  // What the encoder already holds, to skip repeated calls.
  GPURenderPipeline? _encodedPipeline;
  GPUBindGroup? _encodedGroup;
  final Uint32List _encodedOffsets = Uint32List(64);
  int _encodedOffsetCount = -1;
  final List<_WebGpuDeviceBuffer?> _encodedVertexBuffers = List.filled(
    8,
    null,
    growable: true,
  );
  final List<int> _encodedVertexOffsets = List.filled(8, -1, growable: true);
  _WebGpuDeviceBuffer? _encodedIndexBuffer;
  int _encodedIndexOffset = -1;
  IndexType _encodedIndexType = IndexType.int32;

  static int _mipExtent(int base, int mipLevel) {
    final size = base >> mipLevel;
    return size < 1 ? 1 : size;
  }

  GPURenderPassColorAttachment _colorAttachment(ColorAttachment c, int slot) {
    final texture = c.texture as _WebGpuTexture;
    final resolve = c.resolveTexture as _WebGpuTexture?;
    final resolves =
        texture.sampleCount > 1 &&
        resolve != null &&
        (c.storeAction == StoreAction.multisampleResolve ||
            c.storeAction == StoreAction.storeAndMultisampleResolve);
    final view = texture.attachmentView(c.mipLevel, c.slice);
    final loadOp = _loadOp(c.loadAction);
    final storeOp =
        c.storeAction == StoreAction.store ||
            c.storeAction == StoreAction.storeAndMultisampleResolve
        ? 'store'
        : 'discard';
    final GPUColorDict clearValue;
    if (slot < _context._clearColors.length) {
      clearValue = _context._clearColors[slot]
        ..r = c.clearValue.x
        ..g = c.clearValue.y
        ..b = c.clearValue.z
        ..a = c.clearValue.w;
    } else {
      clearValue = GPUColorDict(
        r: c.clearValue.x,
        g: c.clearValue.y,
        b: c.clearValue.z,
        a: c.clearValue.w,
      );
    }
    if (resolves) {
      final resolveView = resolve.attachmentView(0, 0);
      if (slot < _context._resolveColorAttachments.length) {
        final cached = _context._resolveColorAttachments[slot];
        if (cached != null) {
          return cached
            ..view = view
            ..resolveTarget = resolveView
            ..loadOp = loadOp
            ..storeOp = storeOp
            ..clearValue = clearValue;
        }
        return _context._resolveColorAttachments[slot] =
            GPURenderPassColorAttachment(
              view: view,
              resolveTarget: resolveView,
              loadOp: loadOp,
              storeOp: storeOp,
              clearValue: clearValue,
            );
      }
      return GPURenderPassColorAttachment(
        view: view,
        resolveTarget: resolveView,
        loadOp: loadOp,
        storeOp: storeOp,
        clearValue: clearValue,
      );
    }
    if (slot < _context._plainColorAttachments.length) {
      final cached = _context._plainColorAttachments[slot];
      if (cached != null) {
        return cached
          ..view = view
          ..loadOp = loadOp
          ..storeOp = storeOp
          ..clearValue = clearValue;
      }
      return _context._plainColorAttachments[slot] =
          GPURenderPassColorAttachment(
            view: view,
            loadOp: loadOp,
            storeOp: storeOp,
            clearValue: clearValue,
          );
    }
    return GPURenderPassColorAttachment(
      view: view,
      loadOp: loadOp,
      storeOp: storeOp,
      clearValue: clearValue,
    );
  }

  GPURenderPassDepthStencilAttachment _depthAttachment(
    DepthStencilAttachment d,
    _WebGpuTexture texture,
  ) {
    final view = texture.attachmentView(d.mipLevel, d.slice);
    final hasDepth = texture._format.depth;
    final hasStencil = texture._format.stencil;
    if (hasDepth && hasStencil) {
      final cached = _context._depthStencilAttachment;
      if (cached != null) {
        return cached
          ..view = view
          ..depthLoadOp = _loadOp(d.depthLoadAction)
          ..depthStoreOp = _storeOp(d.depthStoreAction)
          ..depthClearValue = d.depthClearValue.clamp(0.0, 1.0)
          ..stencilLoadOp = _loadOp(d.stencilLoadAction)
          ..stencilStoreOp = _storeOp(d.stencilStoreAction)
          ..stencilClearValue = d.stencilClearValue;
      }
      return _context._depthStencilAttachment =
          GPURenderPassDepthStencilAttachment(
            view: view,
            depthLoadOp: _loadOp(d.depthLoadAction),
            depthStoreOp: _storeOp(d.depthStoreAction),
            depthClearValue: d.depthClearValue.clamp(0.0, 1.0),
            stencilLoadOp: _loadOp(d.stencilLoadAction),
            stencilStoreOp: _storeOp(d.stencilStoreAction),
            stencilClearValue: d.stencilClearValue,
          );
    }
    if (hasDepth) {
      final cached = _context._depthOnlyAttachment;
      if (cached != null) {
        return cached
          ..view = view
          ..depthLoadOp = _loadOp(d.depthLoadAction)
          ..depthStoreOp = _storeOp(d.depthStoreAction)
          ..depthClearValue = d.depthClearValue.clamp(0.0, 1.0);
      }
      return _context._depthOnlyAttachment =
          GPURenderPassDepthStencilAttachment(
            view: view,
            depthLoadOp: _loadOp(d.depthLoadAction),
            depthStoreOp: _storeOp(d.depthStoreAction),
            depthClearValue: d.depthClearValue.clamp(0.0, 1.0),
          );
    }
    if (hasStencil) {
      final cached = _context._stencilOnlyAttachment;
      if (cached != null) {
        return cached
          ..view = view
          ..stencilLoadOp = _loadOp(d.stencilLoadAction)
          ..stencilStoreOp = _storeOp(d.stencilStoreAction)
          ..stencilClearValue = d.stencilClearValue;
      }
      return _context._stencilOnlyAttachment =
          GPURenderPassDepthStencilAttachment(
            view: view,
            stencilLoadOp: _loadOp(d.stencilLoadAction),
            stencilStoreOp: _storeOp(d.stencilStoreAction),
            stencilClearValue: d.stencilClearValue,
          );
    }
    return GPURenderPassDepthStencilAttachment(view: view);
  }

  /// WebGPU has no "don't care" load; clearing is the cheapest defined one.
  static String _loadOp(LoadAction action) =>
      action == LoadAction.load ? 'load' : 'clear';

  static String _storeOp(StoreAction action) =>
      action == StoreAction.store ||
          action == StoreAction.storeAndMultisampleResolve
      ? 'store'
      : 'discard';

  @override
  void _end() {
    if (_ended) return;
    _ended = true;
    _encoder.end();
    _context.releaseBindingTable(_bindings);
  }

  void _checkOpen() {
    if (_ended) {
      throw StateError(
        'This render pass has ended; a command buffer ends a pass when it '
        'starts the next one or is submitted.',
      );
    }
  }

  // ---- binding -------------------------------------------------------------

  @override
  void bindPipeline(RenderPipeline pipeline) {
    _checkOpen();
    _pipeline = pipeline as _WebGpuRenderPipeline;
  }

  _WebGpuRenderPipeline _bound(String call) =>
      _pipeline ?? (throw StateError('$call called before bindPipeline'));

  @override
  void bindVertexBuffer(BufferView bufferView, {int slot = 0}) {
    _checkOpen();
    final pipeline = _bound('bindVertexBuffer');
    final slots = pipeline.vertexSlotCount;
    if (slot < 0 || slot >= slots) {
      throw RangeError.value(
        slot,
        'slot',
        pipeline.vertexLayout == null
            ? 'Slots other than 0 need an explicit pipeline VertexLayout'
            : 'Pipeline VertexLayout declares $slots buffers',
      );
    }
    assert(() {
      GpuValidation.bindVertexBuffer(
        slot: slot,
        offsetInBytes: bufferView.offsetInBytes,
        lengthInBytes: bufferView.lengthInBytes,
        bufferSizeInBytes: bufferView.buffer.sizeInBytes,
      );
      return true;
    }());
    _bindings.bindVertexBuffer(
      slot,
      bufferView.buffer as _WebGpuDeviceBuffer,
      bufferView.offsetInBytes,
    );
  }

  @override
  void bindIndexBuffer(BufferView bufferView, IndexType indexType) {
    _checkOpen();
    assert(() {
      GpuValidation.bindIndexBuffer(
        offsetInBytes: bufferView.offsetInBytes,
        lengthInBytes: bufferView.lengthInBytes,
        bufferSizeInBytes: bufferView.buffer.sizeInBytes,
        indexSizeInBytes: indexType == IndexType.int16 ? 2 : 4,
      );
      return true;
    }());
    _indexBuffer = bufferView.buffer as _WebGpuDeviceBuffer;
    _indexOffset = bufferView.offsetInBytes;
    _hasIndexBuffer = true;
    _indexType = indexType;
    _state.setStripIndexType(indexType);
  }

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) {
    _checkOpen();
    final pipeline = _bound('bindUniform');
    final s = slot as _WebGpuUniformSlot;
    final isVertex = s.shader.stage == ShaderStage.vertex;
    final own = isVertex ? pipeline.vertexShader : pipeline.fragmentShader;
    final other = isVertex ? pipeline.fragmentShader : pipeline.vertexShader;
    final ownBlock = s._uniformIn(own);
    final otherBlock = s._uniformIn(other);
    if (ownBlock == null &&
        otherBlock == null &&
        s._uniformIn(s.shader) == null) {
      throw StateError(
        'Failed to bind uniform. This shader declares no uniform block named '
        '"${s.uniformName}". A block binds by its type name, not its instance '
        'name, and a block nothing in the shader reads is optimized out by the '
        'compiler and reflects as absent. $_staleBundleHint',
      );
    }
    final buffer = bufferView.buffer as _WebGpuDeviceBuffer;
    final offset = bufferView.offsetInBytes;
    final length = bufferView.lengthInBytes;
    assert(() {
      // A block Tint dropped binds nothing, so its size is not held.
      var blockSize = 0;
      if (ownBlock != null && ownBlock.declared) blockSize = ownBlock.size;
      if (otherBlock != null &&
          otherBlock.declared &&
          otherBlock.size > blockSize) {
        blockSize = otherBlock.size;
      }
      GpuValidation.bindUniform(
        name: s.uniformName,
        offsetInBytes: offset,
        lengthInBytes: length,
        bufferSizeInBytes: buffer.sizeInBytes,
        offsetAlignment: _context.minimumUniformByteAlignment,
        blockSizeInBytes: blockSize,
      );
      return true;
    }());
    if (ownBlock != null) {
      _bindings.bindUniform(
        ownBlock.binding,
        buffer,
        offset,
        length,
        explicit: true,
      );
    }
    if (otherBlock != null) {
      _bindings.bindUniform(
        otherBlock.binding,
        buffer,
        offset,
        length,
        explicit: false,
      );
    }
  }

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    _checkOpen();
    final pipeline = _bound('bindTexture');
    final s = slot as _WebGpuUniformSlot;
    final isVertex = s.shader.stage == ShaderStage.vertex;
    final own = isVertex ? pipeline.vertexShader : pipeline.fragmentShader;
    final other = isVertex ? pipeline.fragmentShader : pipeline.vertexShader;
    final ownSlot = s._textureIn(own);
    final otherSlot = s._textureIn(other);
    if (ownSlot == null && otherSlot == null) {
      throw StateError(
        'Failed to bind texture. This shader declares no texture named '
        '"${s.uniformName}". Check the sampler name spelling, and note that a '
        'sampler nothing in the shader reads is optimized out by the compiler '
        'and reflects as absent. $_staleBundleHint',
      );
    }
    final tex = texture as _WebGpuTexture;
    assert(() {
      GpuValidation.bindTexture(
        name: s.uniformName,
        sampleCount: tex.sampleCount,
        shaderReadable: tex.enableShaderReadUsage,
        passAttachment: isRenderTargetAttachment(_target, tex),
      );
      return true;
    }());
    if (ownSlot != null) {
      _bindings.bindTexture(ownSlot.binding, tex, sampler, explicit: true);
    }
    if (otherSlot != null) {
      _bindings.bindTexture(otherSlot.binding, tex, sampler, explicit: false);
    }
  }

  void bindStorageBuffer(GpuStorageBufferSlot slot, BufferView bufferView) {
    _checkOpen();
    final pipeline = _bound('bindStorageBuffer');
    final s = slot as _WebGpuStorageBufferSlot;
    final alignment = _context.computeLimits.minStorageBufferOffsetAlignment;
    s._validate(bufferView, alignment);
    final isVertex = s.shader.stage == ShaderStage.vertex;
    final own = isVertex ? pipeline.vertexShader : pipeline.fragmentShader;
    final other = isVertex ? pipeline.fragmentShader : pipeline.vertexShader;
    final ownBlock = own.storageBuffers[s.storageBufferName];
    final otherBlock = other.storageBuffers[s.storageBufferName];
    if (ownBlock != null) {
      _storageBuffers[ownBlock.binding] = bufferView;
    }
    if (otherBlock != null) {
      _storageBuffers.putIfAbsent(otherBlock.binding, () => bufferView);
    }
  }

  @override
  void clearBindings() {
    _checkOpen();
    _bindings.clear();
    _storageBuffers.clear();
    _hasIndexBuffer = false;
  }

  // ---- fixed-function state --------------------------------------------------

  @override
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) =>
      _state.setColorBlendEnable(enable, colorAttachmentIndex);

  @override
  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  }) => _state.setColorBlendEquation(equation, colorAttachmentIndex);

  void setExtendedColorBlendEquation({
    required int colorOp,
    required int alphaOp,
    required BlendFactor srcColor,
    required BlendFactor dstColor,
    required BlendFactor srcAlpha,
    required BlendFactor dstAlpha,
    int colorAttachmentIndex = 0,
  }) => _state.setExtendedColorBlendEquation(
    colorOp: colorOp,
    alphaOp: alphaOp,
    srcColor: srcColor,
    dstColor: dstColor,
    srcAlpha: srcAlpha,
    dstAlpha: dstAlpha,
    attachment: colorAttachmentIndex,
  );

  @override
  void setDepthWriteEnable(bool enable) => _state.setDepthWriteEnable(enable);

  @override
  void setDepthCompareOperation(CompareFunction compareFunction) =>
      _state.setDepthCompare(compareFunction);

  @override
  void setStencilReference(int referenceValue) {
    _checkOpen();
    _encoder.setStencilReference(referenceValue);
  }

  @override
  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  }) => _state.setStencilConfig(configuration, targetFace);

  @override
  void setCullMode(CullMode cullMode) => _state.setCullMode(cullMode);

  // TODO(webgpu-polygon-mode): WebGPU has no line fill mode; draw the
  // triangles' edges as a line list to support PolygonMode.line. WebGL2
  // ignores it the same way.
  @override
  void setPolygonMode(PolygonMode polygonMode) {}

  @override
  void setPrimitiveType(PrimitiveType primitiveType) =>
      _state.setPrimitiveType(primitiveType);

  @override
  void setWindingOrder(WindingOrder windingOrder) =>
      _state.setWindingOrder(windingOrder);

  @override
  void setScissor(Scissor scissor) {
    _checkOpen();
    assert(() {
      GpuValidation.setScissor(
        x: scissor.x,
        y: scissor.y,
        width: scissor.width,
        height: scissor.height,
      );
      return true;
    }());
    // WebGPU rejects a rect past the attachment; GL clips it.
    final x0 = scissor.x.clamp(0, _width);
    final y0 = scissor.y.clamp(0, _height);
    final x1 = (scissor.x + scissor.width).clamp(x0, _width);
    final y1 = (scissor.y + scissor.height).clamp(y0, _height);
    _encoder.setScissorRect(x0, y0, x1 - x0, y1 - y0);
  }

  @override
  void setViewport(Viewport viewport) {
    _checkOpen();
    assert(() {
      GpuValidation.setViewport(
        x: viewport.x,
        y: viewport.y,
        width: viewport.width,
        height: viewport.height,
      );
      return true;
    }());
    final near = viewport.depthRange.zNear.clamp(0.0, 1.0);
    final far = viewport.depthRange.zFar.clamp(0.0, 1.0);
    // TODO(webgpu-reversed-depth-range): WebGPU needs minDepth <= maxDepth;
    // a reversed range would need the shader's depth flipped instead.
    _encoder.setViewport(
      viewport.x.toDouble(),
      viewport.y.toDouble(),
      viewport.width.toDouble(),
      viewport.height.toDouble(),
      near < far ? near : far,
      near < far ? far : near,
    );
  }

  // ---- drawing ---------------------------------------------------------------

  @override
  void draw(int vertexCount, {int instanceCount = 1}) {
    _checkOpen();
    final pipeline = _bound('draw');
    assert(() {
      GpuValidation.draw(
        vertexCount: vertexCount,
        instanceCount: instanceCount,
      );
      return true;
    }());
    if (vertexCount == 0 || instanceCount == 0) return;
    assert(_debugValidateVertexRanges(pipeline, vertexCount, instanceCount));
    _prepare(pipeline);
    _encoder.draw(vertexCount, instanceCount);
  }

  @override
  void drawIndexed(int indexCount, {int instanceCount = 1}) {
    _checkOpen();
    final pipeline = _bound('drawIndexed');
    assert(() {
      GpuValidation.drawIndexed(
        indexCount: indexCount,
        instanceCount: instanceCount,
      );
      return true;
    }());
    if (indexCount == 0 || instanceCount == 0) return;
    final buffer = _indexBuffer;
    if (!_hasIndexBuffer || buffer == null) {
      throw StateError('drawIndexed called before bindIndexBuffer');
    }
    assert(() {
      GpuValidation.drawIndexRange(
        indexCount: indexCount,
        indexSizeInBytes: _indexType == IndexType.int16 ? 2 : 4,
        availableBytes: buffer.sizeInBytes - _indexOffset,
      );
      return _debugValidateVertexRanges(pipeline, null, instanceCount);
    }());
    _prepare(pipeline);
    if (!identical(_encodedIndexBuffer, buffer) ||
        _encodedIndexOffset != _indexOffset ||
        _encodedIndexType != _indexType) {
      _encoder.setIndexBuffer(
        buffer.buffer,
        _indexType == IndexType.int16 ? 'uint16' : 'uint32',
        _indexOffset,
      );
      _encodedIndexBuffer = buffer;
      _encodedIndexOffset = _indexOffset;
      _encodedIndexType = _indexType;
    }
    _encoder.drawIndexed(indexCount, instanceCount);
  }

  /// Checks what the draw reads from each bound vertex buffer. An indexed
  /// draw passes no [vertexCount], since its indices decide the vertices.
  bool _debugValidateVertexRanges(
    _WebGpuRenderPipeline pipeline,
    int? vertexCount,
    int instanceCount,
  ) {
    pipeline._refresh();
    for (var slot = 0; slot < pipeline.vertexSlotCount; slot++) {
      // [_setVertexBuffers] reports a slot with nothing bound.
      if (!_bindings.hasVertexBuffer(slot)) continue;
      final perInstance = pipeline.slotStepsPerInstance(slot);
      final count = perInstance ? instanceCount : vertexCount;
      if (count == null) continue;
      GpuValidation.drawVertexRange(
        slot: slot,
        count: count,
        perInstance: perInstance,
        strideInBytes: pipeline.slotStride(slot),
        elementSizeInBytes: pipeline.slotElementSize(slot),
        availableBytes:
            _bindings.vertexBuffer(slot).sizeInBytes -
            _bindings.vertexOffset(slot),
      );
    }
    return true;
  }

  void drawIndirect(DeviceBuffer indirectBuffer, {int offsetInBytes = 0}) {
    _checkOpen();
    final pipeline = _bound('drawIndirect');
    if (offsetInBytes < 0 || (offsetInBytes & 3) != 0) {
      throw ArgumentError.value(
        offsetInBytes,
        'offsetInBytes',
        'must be non-negative and 4-byte aligned',
      );
    }
    _prepare(pipeline);
    _encoder.drawIndirect(
      (indirectBuffer as _WebGpuDeviceBuffer).buffer,
      offsetInBytes,
    );
  }

  void drawIndexedIndirect(
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) {
    _checkOpen();
    final pipeline = _bound('drawIndexedIndirect');
    if (offsetInBytes < 0 || (offsetInBytes & 3) != 0) {
      throw ArgumentError.value(
        offsetInBytes,
        'offsetInBytes',
        'must be non-negative and 4-byte aligned',
      );
    }
    final buffer = _indexBuffer;
    if (!_hasIndexBuffer || buffer == null) {
      throw StateError('drawIndexedIndirect called before bindIndexBuffer');
    }
    _prepare(pipeline);
    if (!identical(_encodedIndexBuffer, buffer) ||
        _encodedIndexOffset != _indexOffset ||
        _encodedIndexType != _indexType) {
      _encoder.setIndexBuffer(
        buffer.buffer,
        _indexType == IndexType.int16 ? 'uint16' : 'uint32',
        _indexOffset,
      );
      _encodedIndexBuffer = buffer;
      _encodedIndexOffset = _indexOffset;
      _encodedIndexType = _indexType;
    }
    _encoder.drawIndexedIndirect(
      (indirectBuffer as _WebGpuDeviceBuffer).buffer,
      offsetInBytes,
    );
  }

  /// Sets the variant, bind group, and vertex buffers a draw needs.
  void _prepare(_WebGpuRenderPipeline pipeline) {
    final sampled = pipeline.sampledTextures;
    final f32 = _context.float32Filterable;
    final samples = _context.sampleLanesScratch..reset();
    for (var i = 0; i < sampled.length; i++) {
      final entry = sampled[i];
      if (!_bindings.hasTexture(entry.binding)) {
        samples.add(entry.defaultCode);
        continue;
      }
      final format = _bindings.texture(entry.binding)._format;
      samples.add(
        resolveSampleSlotCode(
          shape: entry.slot.shape!,
          formatDepth: format.depth,
          formatFloat32: format.float32,
          formatUnfilterable: !format.filterable,
          samplerFilters: _filters(_bindings.sampler(entry.binding)),
          float32Filterable: f32,
        ),
      );
    }

    final variant = pipeline.variantForLanes(_state, _shape, samples);
    if (!identical(variant.pipeline, _encodedPipeline)) {
      _encoder.setPipeline(variant.pipeline);
      _encodedPipeline = variant.pipeline;
    }
    _setBindGroup(pipeline, variant.bindings);
    _setVertexBuffers(pipeline);
  }

  static bool _filters(SamplerOptions? options) =>
      options != null &&
      (options.minFilter == MinMagFilter.linear ||
          options.magFilter == MinMagFilter.linear ||
          options.mipFilter == MipFilter.linear);

  void _setBindGroup(_WebGpuRenderPipeline pipeline, _BindingLayout layout) {
    var keyScratch = _context.groupKeyScratch;
    if (keyScratch.length < layout.keyLength) {
      keyScratch = _context.growGroupKeyScratch(layout.keyLength);
    }
    var keyIndex = 0;
    final offsets = _context.dynamicOffsets;
    var dynamicCount = 0;
    final entries = layout.entries;
    final alignmentMask = _context._uniformAlignmentMask;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      switch (entry.kind) {
        case _EntryKind.uniform:
          final size = pipeline.uniformSize(entry.binding);
          if (!_bindings.hasUniform(entry.binding)) {
            final zero = _context.zeroUniformBuffer(size);
            keyScratch[keyIndex++] = zero._id;
            keyScratch[keyIndex++] = size;
            if (entry.dynamic) {
              offsets[dynamicCount++] = 0;
            } else {
              keyScratch[keyIndex++] = 0;
            }
            continue;
          }
          final buffer = _bindings.uniformBuffer(entry.binding);
          final offset = _bindings.uniformOffset(entry.binding);
          // Checked at the bind in a debug build, and here in every build.
          if ((offset & alignmentMask) != 0) {
            GpuValidation.uniformOffsetAlignment(
              offsetInBytes: offset,
              offsetAlignment: _context.minimumUniformByteAlignment,
            );
          }
          // Never past the buffer, even where the block is padded beyond
          // what was written.
          final room = buffer.sizeInBytes - offset;
          final bindSize = size <= room ? size : room;
          keyScratch[keyIndex++] = buffer._id;
          keyScratch[keyIndex++] = bindSize;
          if (entry.dynamic) {
            offsets[dynamicCount++] = offset;
          } else {
            keyScratch[keyIndex++] = offset;
          }
        case _EntryKind.storage:
          final bound = _storageBuffers[entry.binding];
          if (bound == null) {
            final scratch = _context.unboundStorageScratchBuffer(4096);
            keyScratch[keyIndex++] = scratch._id;
            keyScratch[keyIndex++] = 0;
            keyScratch[keyIndex++] = 4096;
          } else {
            final buffer = bound.buffer as _WebGpuDeviceBuffer;
            keyScratch[keyIndex++] = buffer._id;
            keyScratch[keyIndex++] = bound.offsetInBytes;
            keyScratch[keyIndex++] = bound.lengthInBytes;
          }
        case _EntryKind.texture:
          keyScratch[keyIndex++] = _textureOrBlank(entry)._id;
        case _EntryKind.sampler:
          keyScratch[keyIndex++] = _samplerKey(entry);
      }
    }
    final group =
        layout.groups.lookup(keyScratch, keyIndex) ??
        layout.groups.put(keyScratch, keyIndex, _createGroup(pipeline, layout));
    if (identical(group, _encodedGroup) && _sameOffsets(dynamicCount)) return;
    _encoder.setBindGroup(0, group, _context.dynamicOffsetsJs, 0, dynamicCount);
    _encodedGroup = group;
    _encodedOffsetCount = dynamicCount;
    for (var i = 0; i < dynamicCount; i++) {
      _encodedOffsets[i] = offsets[i];
    }
  }

  static final SamplerOptions _defaultSampler = SamplerOptions();

  _WebGpuTexture _textureOrBlank(_LayoutEntry entry) =>
      _bindings.hasTexture(entry.binding)
      ? _bindings.texture(entry.binding)
      : _context.blankTexture(entry.viewDimension!);

  int _samplerKey(_LayoutEntry entry) {
    final texBinding = entry.binding - WgslBindingMap.splitSamplerOffset;
    final sampler = _bindings.hasTexture(texBinding)
        ? (_bindings.sampler(texBinding) ?? _defaultSampler)
        : _defaultSampler;
    return _SamplerCache.keyOf(sampler, nonFiltering: entry.nonFiltering);
  }

  bool _sameOffsets(int count) {
    if (_encodedOffsetCount != count) return false;
    final offsets = _context.dynamicOffsets;
    for (var i = 0; i < count; i++) {
      if (_encodedOffsets[i] != offsets[i]) return false;
    }
    return true;
  }

  /// Builds a bind group directly from the currently bound resources on a
  /// cache miss.
  GPUBindGroup _createGroup(
    _WebGpuRenderPipeline pipeline,
    _BindingLayout layout,
  ) {
    final entries = <GPUBindGroupEntry>[];
    for (final entry in layout.entries) {
      switch (entry.kind) {
        case _EntryKind.uniform:
          final size = pipeline.uniformSize(entry.binding);
          final _WebGpuDeviceBuffer buffer;
          final int bindSize;
          final int offset;
          if (!_bindings.hasUniform(entry.binding)) {
            buffer = _context.zeroUniformBuffer(size);
            bindSize = size;
            offset = 0;
          } else {
            buffer = _bindings.uniformBuffer(entry.binding);
            final boundOffset = _bindings.uniformOffset(entry.binding);
            final room = buffer.sizeInBytes - boundOffset;
            bindSize = size <= room ? size : room;
            offset = entry.dynamic ? 0 : boundOffset;
          }
          entries.add(
            GPUBindGroupEntry(
              binding: entry.binding,
              resource: GPUBufferBinding(
                buffer: buffer.buffer,
                offset: offset,
                size: bindSize,
              ),
            ),
          );
        case _EntryKind.storage:
          final bound = _storageBuffers[entry.binding];
          final _WebGpuDeviceBuffer buffer;
          final int offset;
          final int size;
          if (bound == null) {
            buffer = _context.unboundStorageScratchBuffer(4096);
            offset = 0;
            size = 4096;
          } else {
            buffer = bound.buffer as _WebGpuDeviceBuffer;
            offset = bound.offsetInBytes;
            size = bound.lengthInBytes;
          }
          entries.add(
            GPUBindGroupEntry(
              binding: entry.binding,
              resource: GPUBufferBinding(
                buffer: buffer.buffer,
                offset: offset,
                size: size,
              ),
            ),
          );
        case _EntryKind.texture:
          entries.add(
            GPUBindGroupEntry(
              binding: entry.binding,
              resource: _textureOrBlank(entry).sampledView,
            ),
          );
        case _EntryKind.sampler:
          entries.add(
            GPUBindGroupEntry(
              binding: entry.binding,
              resource: _context.samplers.byKey(_samplerKey(entry)),
            ),
          );
      }
    }
    return _context.device.device.createBindGroup(
      GPUBindGroupDescriptor(layout: layout.layout, entries: entries.toJS),
    );
  }

  void _setVertexBuffers(_WebGpuRenderPipeline pipeline) {
    final slots = pipeline.vertexSlotCount;
    while (_encodedVertexBuffers.length < slots) {
      _encodedVertexBuffers.add(null);
      _encodedVertexOffsets.add(-1);
    }
    for (var slot = 0; slot < slots; slot++) {
      if (!_bindings.hasVertexBuffer(slot)) {
        throw StateError(
          'Draw with "${pipeline.vertexShader.name}" has no vertex buffer '
          'bound to slot $slot.',
        );
      }
      final buffer = _bindings.vertexBuffer(slot);
      final offset = _bindings.vertexOffset(slot);
      if (identical(_encodedVertexBuffers[slot], buffer) &&
          _encodedVertexOffsets[slot] == offset) {
        continue;
      }
      _encoder.setVertexBuffer(slot, buffer.buffer, offset);
      _encodedVertexBuffers[slot] = buffer;
      _encodedVertexOffsets[slot] = offset;
    }
  }
}

/// Appended to a missing-binding error, since a bundle from an earlier build
/// reflects the same way as a name the shader never declared.
const String _staleBundleHint =
    'If the app was just rebuilt, a cache in front of the server (a service '
    'worker, a CDN) may be serving a shader bundle from the previous build.';
