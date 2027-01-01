part of 'backend.dart';

/// Records passes into a word stream, which the shim runs at [submit].
final class NativeCommandBuffer extends CommandBuffer {
  NativeCommandBuffer._(this._device) : _stream = _device._takeStream();

  final NativeDevice _device;
  final WordWriter _stream;
  NativeRenderPass? _pass;
  bool _submitted = false;

  void _checkOpen() {
    if (_submitted) {
      throw StateError('This command buffer was already submitted.');
    }
  }

  // Starting anything ends the pass before it.
  void _endPass() {
    if (_pass == null) return;
    _pass = null;
    _stream.op(Op.endPass);
  }

  @override
  RenderPass createRenderPass(RenderTarget renderTarget) {
    _checkOpen();
    _endPass();
    final stream = _stream..begin(Op.beginRenderPass);
    stream.u32(renderTarget.colorAttachments.length);
    for (final color in renderTarget.colorAttachments) {
      stream
        ..u32((color.texture as NativeTexture)._id)
        ..u32(color.mipLevel)
        ..u32(color.slice)
        ..u32(color.loadAction.index)
        ..u32(color.storeAction.index)
        ..f32(color.clearValue.x)
        ..f32(color.clearValue.y)
        ..f32(color.clearValue.z)
        ..f32(color.clearValue.w)
        ..u32((color.resolveTexture as NativeTexture?)?._id ?? 0);
    }
    final depth = renderTarget.depthStencilAttachment;
    stream
      ..u32((depth?.texture as NativeTexture?)?._id ?? 0)
      ..u32(depth?.mipLevel ?? 0)
      ..u32(depth?.slice ?? 0)
      ..u32((depth?.depthLoadAction ?? LoadAction.dontCare).index)
      ..u32((depth?.depthStoreAction ?? StoreAction.dontCare).index)
      ..f32(depth?.depthClearValue ?? 0)
      ..u32((depth?.stencilLoadAction ?? LoadAction.dontCare).index)
      ..u32((depth?.stencilStoreAction ?? StoreAction.dontCare).index)
      ..u32(depth?.stencilClearValue ?? 0)
      ..end();
    return _pass = NativeRenderPass._(this, renderTarget);
  }

  @override
  void copyBufferToTexture(BufferView source, TextureRegion destination) {
    _checkOpen();
    _endPass();
    final texture = destination.texture as NativeTexture;
    final mipWidth = (texture.width >> destination.mipLevel).clamp(
      1,
      texture.width,
    );
    final mipHeight = (texture.height >> destination.mipLevel).clamp(
      1,
      texture.height,
    );
    _stream
      ..begin(Op.copyBufferToTexture)
      ..u32((source.buffer as NativeBuffer)._id)
      ..u64(source.offsetInBytes)
      ..u32(texture._id)
      ..u32(destination.x)
      ..u32(destination.y)
      ..u32(
        destination.width < 0 ? mipWidth - destination.x : destination.width,
      )
      ..u32(
        destination.height < 0 ? mipHeight - destination.y : destination.height,
      )
      ..u32(destination.mipLevel)
      ..u32(destination.slice)
      ..end();
  }

  @override
  void submit({CompletionCallback? completionCallback}) {
    _checkOpen();
    _endPass();
    _submitted = true;
    try {
      _device._submit(
        _stream,
        completionCallback == null
            ? null
            : (ok) => completionCallback(
                ok ? CompletionStatus.successful : CompletionStatus.error,
              ),
      );
    } finally {
      _device._giveStream(_stream);
    }
  }
}

/// One render pass of a [NativeCommandBuffer]. State setters are cheap
/// writes into Dart fields, and a draw emits only what changed.
final class NativeRenderPass extends RenderPass {
  NativeRenderPass._(this._commands, this._target) {
    final colors = _target.colorAttachments;
    _blendEnabled = List.filled(colors.length, false);
    _blend = List.filled(colors.length, null);
    final depth = _target.depthStencilAttachment?.texture;
    final first = colors.isEmpty ? depth : colors.first.texture;
    _sampleCount = first?.sampleCount ?? 1;
    _width = first?.width ?? 0;
    _height = first?.height ?? 0;
    // A stencil-only target has no depth plane.
    if (depth != null) {
      _depthFormat = depth.format == PixelFormat.s8UInt
          ? PixelFormat.unknown.index
          : depth.format.index;
      _stencilFormat = depth.format.index;
    }
  }

  final NativeCommandBuffer _commands;
  final RenderTarget _target;
  WordWriter get _stream => _commands._stream;

  int _sampleCount = 1;
  int _width = 0;
  int _height = 0;
  int _depthFormat = 0;
  int _stencilFormat = 0;

  NativeRenderPipeline? _pipeline;
  bool _pipelineDirty = true;
  int _boundVariant = 0;
  late final List<bool> _blendEnabled;
  late final List<ColorBlendEquation?> _blend;

  bool _depthDirty = true;
  bool _depthWrite = false;
  CompareFunction _depthCompare = CompareFunction.always;
  StencilConfig? _stencilFront;
  StencilConfig? _stencilBack;

  PrimitiveType _primitive = PrimitiveType.triangle;
  PolygonMode _polygonMode = PolygonMode.fill;

  // Names bound on purpose, as `stage:name`. A bind on one stage also serves
  // the other unless that one is in here.
  final Set<String> _explicit = {};

  // The buffer and texture indices bound since the last clear, per stage.
  final List<int> _boundBlocks = [0, 0];
  final List<int> _boundTextures = [0, 0];

  void _checkCurrent() {
    if (!identical(_commands._pass, this)) {
      throw StateError('This render pass has ended.');
    }
  }

  @override
  void bindPipeline(RenderPipeline pipeline) {
    _checkCurrent();
    if (identical(pipeline, _pipeline)) return;
    _pipeline = pipeline as NativeRenderPipeline;
    _pipelineDirty = true;
    _explicit.clear();
  }

  @override
  void bindVertexBuffer(BufferView bufferView, {int slot = 0}) {
    _checkCurrent();
    _stream
      ..begin(Op.setVertexBuffer)
      ..u32(_commands._device._streamIndex(slot))
      ..u32((bufferView.buffer as NativeBuffer)._id)
      ..u64(bufferView.offsetInBytes)
      ..end();
  }

  @override
  void bindIndexBuffer(BufferView bufferView, IndexType indexType) {
    _checkCurrent();
    _stream
      ..begin(Op.setIndexBuffer)
      ..u32((bufferView.buffer as NativeBuffer)._id)
      ..u64(bufferView.offsetInBytes)
      ..u32(indexType.index)
      ..end();
  }

  NativeRenderPipeline _requirePipeline() =>
      _pipeline ??
      (throw StateError('Bind a pipeline before binding its resources.'));

  // The shader of the other stage, when it is a different shader.
  NativeShader? _twinOf(NativeShader shader) {
    final pipeline = _requirePipeline();
    final twin = shader.stage == ShaderStage.vertex
        ? pipeline.fragmentShader
        : pipeline.vertexShader;
    return identical(twin, shader) ? null : twin;
  }

  void _emitUniform(ShaderStage stage, int index, BufferView view) {
    if (index == _optimizedOut) return;
    if (index < _maxBinding) _boundBlocks[stage.index] |= 1 << (index & 63);
    _stream
      ..begin(Op.setUniform)
      ..u32(stage.index)
      ..u32(index)
      ..u32((view.buffer as NativeBuffer)._id)
      ..u64(view.offsetInBytes)
      ..u32(view.lengthInBytes)
      ..end();
  }

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) {
    _checkCurrent();
    final shader = (slot as NativeUniformSlot).shader;
    final name = slot.uniformName;
    final block = shader._structs[name];
    if (block == null) {
      throw ArgumentError(
        'The shader ${shader.name} has no uniform block named $name.',
      );
    }
    _emitUniform(shader.stage, block.extRes0, bufferView);
    _explicit.add('${shader.stage.index}:$name');
    final twin = _twinOf(shader);
    final twinBlock = twin?._structs[name];
    if (twinBlock != null &&
        !_explicit.contains('${twin!.stage.index}:$name')) {
      _emitUniform(twin.stage, twinBlock.extRes0, bufferView);
    }
  }

  static int _samplerKey(SamplerOptions? sampler, Texture texture) {
    final options = sampler ?? _defaultSampler;
    return options.minFilter.index |
        (options.magFilter.index << 1) |
        (options.mipFilter.index << 2) |
        ((texture.mipLevelCount > 1 ? 1 : 0) << 3) |
        (options.widthAddressMode.index << 4) |
        (options.heightAddressMode.index << 6) |
        (options.maxAnisotropy.clamp(1, 16) << 8);
  }

  static final SamplerOptions _defaultSampler = SamplerOptions();

  void _emitTexture(ShaderStage stage, int index, Texture texture, int key) {
    if (index == _optimizedOut) return;
    if (index < _maxBinding) {
      _boundTextures[stage.index] |= 1 << (index & 63);
    }
    _stream
      ..begin(Op.setTexture)
      ..u32(stage.index)
      ..u32(index)
      ..u32((texture as NativeTexture)._id)
      ..u32(key)
      ..end();
  }

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    _checkCurrent();
    final shader = (slot as NativeUniformSlot).shader;
    final name = slot.uniformName;
    final entry = shader._textures[name];
    if (entry == null) {
      throw ArgumentError(
        'The shader ${shader.name} has no texture named $name.',
      );
    }
    // The compiler gives a texture and its sampler the same index.
    final key = _samplerKey(sampler, texture);
    _emitTexture(shader.stage, entry.extRes0, texture, key);
    _explicit.add('${shader.stage.index}:$name');
    final twin = _twinOf(shader);
    final twinEntry = twin?._textures[name];
    if (twinEntry != null &&
        !_explicit.contains('${twin!.stage.index}:$name')) {
      _emitTexture(twin.stage, twinEntry.extRes0, texture, key);
    }
  }

  // The encoder keeps what was bound, so the next draw rebinds the defaults
  // over anything this forgets.
  @override
  void clearBindings() {
    _checkCurrent();
    _explicit.clear();
    _boundBlocks[0] = _boundBlocks[1] = 0;
    _boundTextures[0] = _boundTextures[1] = 0;
  }

  // An unbound uniform block reads zeros and an unbound texture reads opaque
  // black, as on every backend.
  void _bindDefaults(NativeShader shader) {
    final stage = shader.stage;
    final missing = shader._blockMask & ~_boundBlocks[stage.index];
    if (missing != 0) {
      final zeros = BufferView(
        _commands._device._zeroBuffer(shader._largestBlock),
        offsetInBytes: 0,
        lengthInBytes: shader._largestBlock,
      );
      for (final block in shader._structs.values) {
        final index = block.extRes0;
        if (index < _maxBinding && missing & (1 << (index & 63)) != 0) {
          _emitUniform(stage, index, zeros);
        }
      }
    }
    for (final MapEntry(key: index, value: type)
        in shader._sampledTypes.entries) {
      if (index >= _maxBinding ||
          _boundTextures[stage.index] & (1 << (index & 63)) != 0) {
        continue;
      }
      _emitTexture(stage, index, _commands._device._blackTexture(type), 0);
    }
  }

  @override
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) {
    if (_blendEnabled[colorAttachmentIndex] == enable) return;
    _blendEnabled[colorAttachmentIndex] = enable;
    _pipelineDirty = true;
  }

  @override
  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  }) {
    // The caller may mutate its equation, so the values are copied.
    _blend[colorAttachmentIndex] = ColorBlendEquation(
      colorBlendOperation: equation.colorBlendOperation,
      sourceColorBlendFactor: equation.sourceColorBlendFactor,
      destinationColorBlendFactor: equation.destinationColorBlendFactor,
      alphaBlendOperation: equation.alphaBlendOperation,
      sourceAlphaBlendFactor: equation.sourceAlphaBlendFactor,
      destinationAlphaBlendFactor: equation.destinationAlphaBlendFactor,
    );
    _pipelineDirty = true;
  }

  @override
  void setDepthWriteEnable(bool enable) {
    _depthWrite = enable;
    _depthDirty = true;
  }

  @override
  void setDepthCompareOperation(CompareFunction compareFunction) {
    _depthCompare = compareFunction;
    _depthDirty = true;
  }

  @override
  void setStencilReference(int referenceValue) {
    _checkCurrent();
    _stream.op1(Op.setStencilReference, referenceValue);
  }

  @override
  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  }) {
    final copy = StencilConfig(
      compareFunction: configuration.compareFunction,
      stencilFailureOperation: configuration.stencilFailureOperation,
      depthFailureOperation: configuration.depthFailureOperation,
      depthStencilPassOperation: configuration.depthStencilPassOperation,
      readMask: configuration.readMask,
      writeMask: configuration.writeMask,
    );
    if (targetFace != StencilFace.back) _stencilFront = copy;
    if (targetFace != StencilFace.front) _stencilBack = copy;
    _depthDirty = true;
  }

  @override
  void setCullMode(CullMode cullMode) {
    _checkCurrent();
    _stream.op1(Op.setCullMode, cullMode.index);
  }

  @override
  void setPolygonMode(PolygonMode polygonMode) {
    _checkCurrent();
    if (polygonMode == _polygonMode) return;
    _polygonMode = polygonMode;
    // Metal sets it on the encoder and Vulkan bakes it into the pipeline.
    _pipelineDirty = true;
    _stream.op1(Op.setPolygonMode, polygonMode.index);
  }

  static int _topologyClass(PrimitiveType type) => switch (type) {
    PrimitiveType.triangle || PrimitiveType.triangleStrip => 0,
    PrimitiveType.line || PrimitiveType.lineStrip => 1,
    PrimitiveType.point => 2,
  };

  @override
  void setPrimitiveType(PrimitiveType primitiveType) {
    if (_topologyClass(primitiveType) != _topologyClass(_primitive)) {
      _pipelineDirty = true;
    }
    _primitive = primitiveType;
  }

  @override
  void setWindingOrder(WindingOrder windingOrder) {
    _checkCurrent();
    _stream.op1(Op.setWinding, windingOrder.index);
  }

  // A scissor past the target is clipped to it, as the other backends do.
  @override
  void setScissor(Scissor scissor) {
    _checkCurrent();
    final x = scissor.x.clamp(0, _width);
    final y = scissor.y.clamp(0, _height);
    _stream
      ..begin(Op.setScissor)
      ..u32(x)
      ..u32(y)
      ..u32((scissor.x + scissor.width).clamp(x, _width) - x)
      ..u32((scissor.y + scissor.height).clamp(y, _height) - y)
      ..end();
  }

  @override
  void setViewport(Viewport viewport) {
    _checkCurrent();
    _stream
      ..begin(Op.setViewport)
      ..f32(viewport.x.toDouble())
      ..f32(viewport.y.toDouble())
      ..f32(viewport.width.toDouble())
      ..f32(viewport.height.toDouble())
      ..f32(viewport.depthRange.zNear)
      ..f32(viewport.depthRange.zFar)
      ..end();
  }

  void _emitStencilFace(StencilConfig? face) {
    final config = face ?? _defaultStencil;
    _stream
      ..u32(config.compareFunction.index)
      ..u32(config.stencilFailureOperation.index)
      ..u32(config.depthFailureOperation.index)
      ..u32(config.depthStencilPassOperation.index)
      ..u32(config.readMask & 0xFFFFFFFF)
      ..u32(config.writeMask & 0xFFFFFFFF);
  }

  static final StencilConfig _defaultStencil = StencilConfig();

  // Emits the pipeline variant and depth state this draw needs, if either
  // changed since the last one.
  void _prepareDraw() {
    _checkCurrent();
    final pipeline =
        _pipeline ?? (throw StateError('Bind a pipeline before drawing.'));
    if (_pipelineDirty) {
      final colors = _target.colorAttachments;
      final head = <int>[
        _sampleCount,
        _depthFormat,
        _stencilFormat,
        _topologyClass(_primitive),
        _polygonMode.index,
        colors.length,
      ];
      for (var i = 0; i < colors.length; i++) {
        final equation = _blendEnabled[i] ? (_blend[i] ?? _defaultBlend) : null;
        head
          ..add(colors[i].texture.format.index)
          ..add(equation == null ? 0 : 1)
          ..add((equation?.sourceColorBlendFactor ?? BlendFactor.one).index)
          ..add(
            (equation?.destinationColorBlendFactor ?? BlendFactor.zero).index,
          )
          ..add((equation?.colorBlendOperation ?? BlendOperation.add).index)
          ..add((equation?.sourceAlphaBlendFactor ?? BlendFactor.one).index)
          ..add(
            (equation?.destinationAlphaBlendFactor ?? BlendFactor.zero).index,
          )
          ..add((equation?.alphaBlendOperation ?? BlendOperation.add).index);
      }
      final variant = pipeline._variant(head.join(','), head);
      if (variant != _boundVariant) {
        _stream.op1(Op.setPipeline, variant);
        _boundVariant = variant;
      }
      _pipelineDirty = false;
    }
    _bindDefaults(pipeline.vertexShader);
    _bindDefaults(pipeline.fragmentShader);
    if (_depthDirty && _stencilFormat != 0) {
      _stream
        ..begin(Op.setDepthStencil)
        ..u32(_depthCompare.index)
        ..u32(_depthWrite ? 1 : 0)
        ..u32(_stencilFront != null || _stencilBack != null ? 1 : 0);
      _emitStencilFace(_stencilFront);
      _emitStencilFace(_stencilBack);
      _stream.end();
      _depthDirty = false;
    }
  }

  static final ColorBlendEquation _defaultBlend = ColorBlendEquation();

  @override
  void draw(int vertexCount, {int instanceCount = 1}) {
    if (vertexCount <= 0 || instanceCount <= 0) return;
    _prepareDraw();
    _stream
      ..begin(Op.draw)
      ..u32(_primitive.index)
      ..u32(vertexCount)
      ..u32(instanceCount)
      ..end();
  }

  @override
  void drawIndexed(int indexCount, {int instanceCount = 1}) {
    if (indexCount <= 0 || instanceCount <= 0) return;
    _prepareDraw();
    _stream
      ..begin(Op.drawIndexed)
      ..u32(_primitive.index)
      ..u32(indexCount)
      ..u32(instanceCount)
      ..end();
  }
}
