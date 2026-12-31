part of '_webgl.dart';

// ---------------------------------------------------------------------------
// RenderPass: records bind / state / draw calls and immediately issues them
// against the GpuContext's GL2 context. Phase 1 is "draw a triangle" so most
// state setters are stubbed.
// ---------------------------------------------------------------------------

/// Appended to a missing-binding error, since a bundle from an earlier build
/// reflects the same way as a name the shader never declared.
const String _staleBundleHint =
    'If the app was just rebuilt, a cache in front of the server (a service '
    'worker, a CDN) may be serving a shader bundle from the previous build.';

final class WebGlRenderPass extends RenderPass {
  WebGlRenderPass._(this._gpuContext, this._target)
    : _flipY = !_target.colorAttachments.first.texture.webGl.isExternal {
    _bindFramebuffer();
    final gl = _gpuContext._gl;
    // A scissor is per pass too, and would clip the load action's clear.
    gl.disable(web.WebGL2RenderingContext.SCISSOR_TEST);
    _applyLoadActions();
    // Reset the fixed-function state that GL holds globally but Impeller
    // scopes per pass. Blend, depth, cull mode, and winding order otherwise
    // leak from the previous pass's last draw into a pass that doesn't set
    // them (e.g. the full-screen tonemap blit, which inherits whatever the
    // scene pass left bound). A mirrored (negative-determinant) node leaves
    // the winding flipped, which would then back-face cull the blit and blank
    // the frame. Mirrors Impeller's GLES backend, which re-initialises this
    // state at the start of every pass encode.
    gl.disable(web.WebGL2RenderingContext.BLEND);
    gl.disable(web.WebGL2RenderingContext.DEPTH_TEST);
    gl.depthMask(false);
    gl.disable(web.WebGL2RenderingContext.CULL_FACE);
    // Matches the cached clockwise default under this pass's flip.
    gl.frontFace(
      _flipY ? web.WebGL2RenderingContext.CCW : web.WebGL2RenderingContext.CW,
    );
    gl.disable(web.WebGL2RenderingContext.STENCIL_TEST);
  }

  final WebGlContext _gpuContext;
  final RenderTarget _target;

  // Whether this pass stores its target top-down by flipping clip-space Y,
  // the shim's convention for its own textures (Impeller's for
  // render-to-texture). False for an external target another system reads
  // with GL's bottom-left origin: the shaders then draw unflipped, the
  // winding is not mirrored, and viewport and scissor rectangles are
  // measured from the bottom, which is what Impeller's GLES backend does for
  // a wrapped framebuffer.
  final bool _flipY;

  // The bound color attachment's height, for converting a top-left viewport
  // or scissor into GL's bottom-left origin when not flipping.
  int _targetHeight = 0;

  WebGlRenderPipeline? _boundPipeline;
  web.WebGLVertexArrayObject? _vao;

  /// Vertex-stream bindings recorded since the last [clearBindings], applied
  /// through the VAO cache when the draw is issued: (view, slot, whether the
  /// stream is instance-rate).
  final List<(BufferView, int, bool)> _pendingVertexBindings = [];

  /// Uniform-block binding points, and texture units mapped to the GL target
  /// bound there, occupied since the last [clearBindings]. Recorded so the
  /// clear can release exactly what it handed out.
  final Set<int> _boundUniformBlocks = {};
  final Map<int, int> _boundTextureUnits = {};
  PrimitiveType _primitiveType = PrimitiveType.triangle;
  BufferView? _inlineVertexBufferView;

  BufferView? _indexBufferView;
  IndexType _indexType = IndexType.int32;

  web.WebGLFramebuffer? _fbo;

  // TODO(gpu-validation-ended-pass): refuse a call on a finished pass, as
  // WebGPU and the native backend do. Here it draws into whichever
  // framebuffer the next pass bound.
  bool _finished = false;

  bool _blendEnabled = false;
  (int, int)? _blendOperations;
  (BlendFactor, BlendFactor, BlendFactor, BlendFactor)? _blendFactors;
  bool _depthWriteEnabled = false;
  CompareFunction? _depthCompare;
  CullMode _cullMode = CullMode.none;
  WindingOrder _windingOrder = WindingOrder.clockwise;

  void _ensureVao() {
    final gl = _gpuContext._gl;
    _vao ??= gl.createVertexArray();
    gl.bindVertexArray(_vao);
  }

  // ---- framebuffer setup ---------------------------------------------------

  void _bindFramebuffer() {
    final gl = _gpuContext._gl;
    final colorAttachments = _target.colorAttachments;
    final depth = _target.depthStencilAttachment?.texture;
    if ((_target.depthStencilAttachment?.slice ?? 0) != 0) {
      throw UnsupportedError(
        'Rendering to a depth texture slice is not supported on the web backend',
      );
    }
    if ((_target.depthStencilAttachment?.mipLevel ?? 0) != 0) {
      throw UnsupportedError(
        'Rendering to a depth mip level is not supported on the web backend',
      );
    }

    if (colorAttachments.length == 1) {
      final colorAttachment = colorAttachments.first;
      final color = colorAttachment.texture;
      final mipLevel = colorAttachment.mipLevel;
      final slice = colorAttachment.slice;
      // A color slice selects a cube face or array layer; 2D slices are unsupported.
      if (slice != 0 &&
          color.textureType != TextureType.textureCube &&
          color.textureType != TextureType.texture2DArray) {
        throw UnsupportedError(
          'Rendering to a 2D texture slice is not supported on the web backend',
        );
      }

      // A wrapped external framebuffer is complete already; bind it as is. Its
      // depth is whatever the owner attached, so a depth attachment of ours
      // cannot join it.
      final external = color.webGl.externalFramebuffer;
      if (external != null) {
        if (depth != null) {
          throw UnsupportedError(
            'An external framebuffer brings its own depth attachment; render '
            'the scene into a flutter_scene texture and copy into it instead.',
          );
        }
        _fbo = external;
        _targetHeight = color.height;
        gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, external);
        gl.viewport(0, 0, color.width, color.height);
        return;
      }

      // Configured framebuffers (including the completeness check, a
      // synchronous GPU round trip) are cached per attachment combination.
      final fbo = _gpuContext._framebufferFor(
        color,
        mipLevel,
        slice,
        depth,
        () => _createFramebuffer(gl, color, mipLevel, slice, depth),
      );
      _fbo = fbo;
      _targetHeight = (color.height >> mipLevel).clamp(1, color.height).toInt();
      gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, fbo);
      gl.viewport(
        0,
        0,
        (color.width >> mipLevel).clamp(1, color.width).toInt(),
        _targetHeight,
      );
      return;
    }

    for (final att in colorAttachments) {
      if (att.texture.webGl.externalFramebuffer != null) {
        throw UnsupportedError(
          'Multiple color attachments cannot include an external framebuffer.',
        );
      }
      if (att.slice != 0 &&
          att.texture.textureType != TextureType.textureCube &&
          att.texture.textureType != TextureType.texture2DArray) {
        throw UnsupportedError(
          'Rendering to a 2D texture slice is not supported on the web backend',
        );
      }
    }

    final first = colorAttachments.first;
    final fbo = _gpuContext._multiFramebufferFor(
      colorAttachments,
      depth,
      () => _createMultiFramebuffer(gl, colorAttachments, depth),
    );
    _fbo = fbo;
    _targetHeight = (first.texture.height >> first.mipLevel)
        .clamp(1, first.texture.height)
        .toInt();
    gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, fbo);
    gl.viewport(
      0,
      0,
      (first.texture.width >> first.mipLevel)
          .clamp(1, first.texture.width)
          .toInt(),
      _targetHeight,
    );
  }

  static void _attachColor(
    web.WebGL2RenderingContext gl,
    int attachmentPoint,
    Texture color,
    int mipLevel,
    int slice,
  ) {
    if (color.textureType == TextureType.texture2DArray) {
      // A layer attaches through its z offset.
      gl.framebufferTextureLayer(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        attachmentPoint,
        color.webGl.glTexture,
        mipLevel,
        slice,
      );
    } else if (color.sampleCount == 1) {
      // For a cube the attachment target is the face; for 2D it is TEXTURE_2D.
      gl.framebufferTexture2D(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        attachmentPoint,
        color.webGl.glSliceTarget(slice),
        color.webGl.glTexture,
        mipLevel,
      );
    } else {
      assert(
        mipLevel == 0,
        'Multisampled attachments cannot target a mip level',
      );
      gl.framebufferRenderbuffer(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        attachmentPoint,
        web.WebGL2RenderingContext.RENDERBUFFER,
        color.webGl.glRenderbuffer,
      );
    }
  }

  static void _attachDepth(web.WebGL2RenderingContext gl, Texture? depth) {
    if (depth == null) return;
    if (depth.sampleCount == 1) {
      gl.framebufferTexture2D(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        web.WebGL2RenderingContext.DEPTH_STENCIL_ATTACHMENT,
        web.WebGL2RenderingContext.TEXTURE_2D,
        depth.webGl.glTexture,
        0,
      );
    } else {
      gl.framebufferRenderbuffer(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        web.WebGL2RenderingContext.DEPTH_STENCIL_ATTACHMENT,
        web.WebGL2RenderingContext.RENDERBUFFER,
        depth.webGl.glRenderbuffer,
      );
    }
  }

  static web.WebGLFramebuffer _createFramebuffer(
    web.WebGL2RenderingContext gl,
    Texture color,
    int mipLevel,
    int slice,
    Texture? depth,
  ) {
    final fbo = gl.createFramebuffer();
    if (fbo == null) {
      throw StateError('Failed to create WebGL framebuffer');
    }
    gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, fbo);
    _attachColor(
      gl,
      web.WebGL2RenderingContext.COLOR_ATTACHMENT0,
      color,
      mipLevel,
      slice,
    );
    _attachDepth(gl, depth);

    final status = gl.checkFramebufferStatus(
      web.WebGL2RenderingContext.FRAMEBUFFER,
    );
    // A lost context reports every framebuffer incomplete and ignores draws.
    if (status != web.WebGL2RenderingContext.FRAMEBUFFER_COMPLETE &&
        !gl.isContextLost()) {
      throw Exception(
        'Framebuffer incomplete (status 0x${status.toRadixString(16)})',
      );
    }
    return fbo;
  }

  static web.WebGLFramebuffer _createMultiFramebuffer(
    web.WebGL2RenderingContext gl,
    List<ColorAttachment> colorAttachments,
    Texture? depth,
  ) {
    final fbo = gl.createFramebuffer();
    if (fbo == null) {
      throw StateError('Failed to create WebGL framebuffer');
    }
    gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, fbo);
    final buffers = <JSNumber>[];
    for (var i = 0; i < colorAttachments.length; i++) {
      final att = colorAttachments[i];
      final point = web.WebGL2RenderingContext.COLOR_ATTACHMENT0 + i;
      _attachColor(gl, point, att.texture, att.mipLevel, att.slice);
      buffers.add(point.toJS);
    }
    gl.drawBuffers(buffers.toJS);
    _attachDepth(gl, depth);

    final status = gl.checkFramebufferStatus(
      web.WebGL2RenderingContext.FRAMEBUFFER,
    );
    // A lost context reports every framebuffer incomplete and ignores draws.
    if (status != web.WebGL2RenderingContext.FRAMEBUFFER_COMPLETE &&
        !gl.isContextLost()) {
      throw Exception(
        'Framebuffer incomplete (status 0x${status.toRadixString(16)})',
      );
    }
    return fbo;
  }

  static final Float32List _clearColorScratch = Float32List(4);

  void _applyLoadActions() {
    final gl = _gpuContext._gl;
    int clearMask = 0;

    final colorAttachments = _target.colorAttachments;
    if (colorAttachments.length == 1) {
      final color = colorAttachments.first;
      if (color.loadAction == LoadAction.clear) {
        gl.clearColor(
          color.clearValue.x,
          color.clearValue.y,
          color.clearValue.z,
          color.clearValue.w,
        );
        clearMask |= web.WebGL2RenderingContext.COLOR_BUFFER_BIT;
      }
    } else {
      for (var i = 0; i < colorAttachments.length; i++) {
        final color = colorAttachments[i];
        if (color.loadAction != LoadAction.clear) continue;
        _clearColorScratch[0] = color.clearValue.x;
        _clearColorScratch[1] = color.clearValue.y;
        _clearColorScratch[2] = color.clearValue.z;
        _clearColorScratch[3] = color.clearValue.w;
        gl.clearBufferfv(
          web.WebGL2RenderingContext.COLOR,
          i,
          _clearColorScratch.toJS,
        );
      }
    }
    final depth = _target.depthStencilAttachment;
    if (depth != null) {
      if (depth.depthLoadAction == LoadAction.clear) {
        // glClear(DEPTH) respects depthMask, which a prior draw may have
        // turned off; force it on so the clear actually writes.
        gl.depthMask(true);
        gl.clearDepth(depth.depthClearValue);
        clearMask |= web.WebGL2RenderingContext.DEPTH_BUFFER_BIT;
      }
      if (depth.stencilLoadAction == LoadAction.clear) {
        // Like depthMask, glClear(STENCIL) respects the stencil write mask.
        gl.stencilMask(0xFF);
        gl.clearStencil(depth.stencilClearValue);
        clearMask |= web.WebGL2RenderingContext.STENCIL_BUFFER_BIT;
      }
    }
    if (clearMask != 0) {
      gl.clear(clearMask);
    }
  }

  // ---- public API ----------------------------------------------------------

  @override
  void bindPipeline(RenderPipeline pipeline) {
    final gl = _gpuContext._gl;
    final webGlPipeline = pipeline.webGl.._ensureLinked();
    _boundPipeline = webGlPipeline;
    // A program that failed to build stays bound so the binds before the
    // draw resolve; the draw throws its error.
    if (webGlPipeline._linkError != null) return;
    gl.useProgram(webGlPipeline._program);
    // Programs are shared between passes with either Y convention, so the
    // flip is restated per bind.
    final yFlip = webGlPipeline._yFlipLocation;
    if (yFlip != null) gl.uniform1f(yFlip, _flipY ? -1.0 : 1.0);
    // Give every active uniform block a valid (zeroed) buffer up front, so a
    // block the caller never binds does not raise a used-but-unbound uniform
    // buffer error on this backend. Explicit bindUniform calls override it.
    webGlPipeline._bindDefaultUniformBlocks();
  }

  @override
  void bindVertexBuffer(BufferView bufferView, {int slot = 0}) {
    final pipeline = _boundPipeline;
    if (pipeline == null) {
      throw StateError('bindVertexBuffer called before bindPipeline');
    }

    final layout = pipeline.vertexLayout;
    if (layout == null && slot != 0) {
      throw RangeError.value(
        slot,
        'slot',
        'Slots other than 0 need an explicit pipeline VertexLayout',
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

    if (layout == null && pipeline.vertexShader.vertexInputs.isEmpty) {
      // Inline pipeline (no reflected attributes): configured at draw time
      // from the vertex count; not part of the cached-VAO path.
      _inlineVertexBufferView = bufferView;
      return;
    }
    _inlineVertexBufferView = null;

    var instanceRate = false;
    if (layout != null) {
      if (slot < 0 || slot >= layout.buffers.length) {
        throw RangeError.value(
          slot,
          'slot',
          'Pipeline VertexLayout declares ${layout.buffers.length} buffers',
        );
      }
      instanceRate = layout.buffers[slot].stepMode == VertexStepMode.instance;
    }
    // Deferred: applied (through the VAO cache) when the draw is issued.
    // Bindings persist across same-pipeline draws, so a re-bind replaces its
    // slot's entry rather than growing the list.
    final entry = (bufferView, slot, instanceRate);
    for (var i = 0; i < _pendingVertexBindings.length; i++) {
      if (_pendingVertexBindings[i].$2 == slot) {
        _pendingVertexBindings[i] = entry;
        return;
      }
    }
    _pendingVertexBindings.add(entry);
  }

  /// Points the bound VAO's attributes for one vertex stream at its buffer.
  /// [configureVao] also enables them and sets their divisor, which a new VAO
  /// needs once and a cached one keeps.
  void _applyVertexBinding(
    BufferView bufferView,
    int slot, {
    required bool configureVao,
  }) {
    final gl = _gpuContext._gl;
    final pipeline = _boundPipeline!;
    bufferView.buffer.webGl._bindForTarget(
      web.WebGL2RenderingContext.ARRAY_BUFFER,
    );

    final layout = pipeline.vertexLayout;
    if (layout != null) {
      // Explicit layout: the buffer's slot describes its stride, step mode,
      // and named attributes; the shader's reflection only supplies the
      // attribute locations.
      final buffer = layout.buffers[slot];
      final divisor = buffer.stepMode == VertexStepMode.instance ? 1 : 0;
      for (final attribute in buffer.attributes) {
        final input = pipeline.vertexShader.vertexInputByName(attribute.name);
        if (input == null) {
          throw StateError(
            'Vertex shader has no input named "${attribute.name}"',
          );
        }
        if (configureVao) {
          gl.enableVertexAttribArray(input.location);
        }
        final name = attribute.format.name;
        final unsigned = name.startsWith('uint');
        if (unsigned || name.startsWith('sint')) {
          // Integer inputs (`in uvec2`) need the I variant, which keeps the
          // values integral instead of converting them to float.
          gl.vertexAttribIPointer(
            input.location,
            attribute.format.componentCount,
            unsigned
                ? web.WebGL2RenderingContext.UNSIGNED_INT
                : web.WebGL2RenderingContext.INT,
            buffer.strideInBytes,
            bufferView.offsetInBytes + attribute.offsetInBytes,
          );
        } else {
          gl.vertexAttribPointer(
            input.location,
            attribute.format.componentCount,
            web.WebGL2RenderingContext.FLOAT,
            false,
            buffer.strideInBytes,
            bufferView.offsetInBytes + attribute.offsetInBytes,
          );
        }
        if (configureVao) {
          gl.vertexAttribDivisor(input.location, divisor);
        }
      }
      return;
    }

    final inputs = pipeline.vertexShader.vertexInputs;
    final stride = pipeline.vertexShader.vertexStride;
    for (final input in inputs) {
      if (configureVao) {
        gl.enableVertexAttribArray(input.location);
      }
      gl.vertexAttribPointer(
        input.location,
        input.componentCount,
        web.WebGL2RenderingContext.FLOAT,
        false,
        stride,
        bufferView.offsetInBytes + input.offsetInBytes,
      );
      if (configureVao) {
        // Divisor state lives in the VAO and may be left over from an
        // instanced layout; reset it for vertex-rate inputs.
        gl.vertexAttribDivisor(input.location, 0);
      }
    }
  }

  /// Binds the vertex (and, when [needsIndex] is set, index) state for the
  /// draw being issued, through a cached VAO.
  ///
  /// Vertex-attribute specification is the dominant per-draw GL traffic, and
  /// on the web every GL call is validated in the browser's GPU process, so
  /// re-specifying stable geometry streams per draw is expensive out of all
  /// proportion to the Dart-side cost. Geometry streams are stable per
  /// (pipeline, buffers, offsets), so their full attribute state is captured
  /// in a VAO once and re-bound with a single call thereafter.
  ///
  /// Instance-rate streams key only by slot, so a VAO enables them once and
  /// re-points one only when its buffer or offset changes.
  void _applyVertexState({required bool needsIndex}) {
    if (_inlineVertexBufferView != null) {
      _ensureVao();
      return;
    }
    final gl = _gpuContext._gl;
    final pipeline = _boundPipeline!;
    final key = StringBuffer()..write(pipeline._id);
    for (final (view, slot, instanceRate) in _pendingVertexBindings) {
      if (instanceRate) {
        key
          ..write('|i:')
          ..write(slot);
        continue;
      }
      key
        ..write('|')
        ..write(view.buffer.webGl._id)
        ..write(':')
        ..write(view.offsetInBytes)
        ..write(':')
        ..write(slot);
    }
    final indexView = needsIndex ? _indexBufferView : null;
    if (indexView != null) {
      key
        ..write('#')
        ..write(indexView.buffer.webGl._id)
        ..write(':')
        ..write(indexView.offsetInBytes);
    }
    final cacheKey = key.toString();
    final cache = _gpuContext._vaoCache;
    // Remove-and-reinsert keeps the map in least-recently-used order.
    final cached = cache.remove(cacheKey);
    if (cached != null) {
      cache[cacheKey] = cached;
      gl.bindVertexArray(cached.vao);
      for (final (view, slot, instanceRate) in _pendingVertexBindings) {
        if (!instanceRate) continue;
        if (cached.matchesInstanceBinding(slot, view)) continue;
        _applyVertexBinding(view, slot, configureVao: false);
        cached.recordInstanceBinding(slot, view);
      }
      return;
    }

    final vao = gl.createVertexArray();
    if (vao == null) {
      throw StateError('Failed to create WebGL vertex array');
    }
    gl.bindVertexArray(vao);
    final entry = _CachedVao(vao);
    for (final (view, slot, instanceRate) in _pendingVertexBindings) {
      _applyVertexBinding(view, slot, configureVao: true);
      if (instanceRate) {
        entry.recordInstanceBinding(slot, view);
      }
    }
    // ELEMENT_ARRAY_BUFFER binding is VAO state; capture it with the rest.
    indexView?.buffer.webGl._bindForTarget(
      web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER,
    );
    cache[cacheKey] = entry;
    if (cache.length > WebGlContext._kMaxCachedVaos) {
      final oldest = cache.keys.first;
      gl.deleteVertexArray(cache.remove(oldest)!.vao);
    }
  }

  @override
  void bindIndexBuffer(BufferView bufferView, IndexType indexType) {
    assert(() {
      GpuValidation.bindIndexBuffer(
        offsetInBytes: bufferView.offsetInBytes,
        lengthInBytes: bufferView.lengthInBytes,
        bufferSizeInBytes: bufferView.buffer.sizeInBytes,
        indexSizeInBytes: indexType == IndexType.int16 ? 2 : 4,
      );
      return true;
    }());
    // Deferred: ELEMENT_ARRAY_BUFFER binding is VAO state, applied (through
    // the VAO cache) when the draw is issued.
    _indexBufferView = bufferView;
    _indexType = indexType;
  }

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) {
    final pipeline = _boundPipeline;
    if (pipeline == null) {
      throw StateError('bindUniform called before bindPipeline');
    }
    final struct = slot.shader.webGl._uniformStructs[slot.uniformName];
    if (struct == null) {
      // Match the native backend, which throws when the shader has no uniform
      // slot of this name. Swallowing it silently binds nothing and the draw
      // reads stale uniform state, wrong only on web and only for some draw
      // orders. The lookup reads the shader's live reflection, so it stays
      // correct across hot reload.
      throw StateError(
        'Failed to bind uniform. This shader declares no uniform block named '
        '"${slot.uniformName}". A block binds by its type name, not its '
        'instance name, and a block nothing in the shader reads is optimized '
        'out by the compiler and reflects as absent. $_staleBundleHint',
      );
    }

    assert(() {
      // A block the linker dropped binds nothing, so its size is not held.
      final locations = pipeline._structLocations[struct.name];
      final live =
          pipeline._structBlockBindings.containsKey(struct.name) ||
          (locations != null && locations.any((l) => l != null));
      GpuValidation.bindUniform(
        name: slot.uniformName,
        offsetInBytes: bufferView.offsetInBytes,
        lengthInBytes: bufferView.lengthInBytes,
        bufferSizeInBytes: bufferView.buffer.sizeInBytes,
        offsetAlignment: _gpuContext.minimumUniformByteAlignment,
        blockSizeInBytes: live ? struct.sizeInBytes : 0,
      );
      return true;
    }());

    final gl = _gpuContext._gl;

    // GLSL ES 3.00 bundles expose the struct as a std140 uniform block;
    // attach the emplaced bytes directly as a buffer range. The emplaced
    // layout matches std140 (it is what the reflection metadata describes),
    // and HostBuffer offsets are 256-aligned, satisfying WebGL2's
    // UNIFORM_BUFFER_OFFSET_ALIGNMENT.
    final blockBinding = pipeline._structBlockBindings[struct.name];
    if (blockBinding != null) {
      final glBuffer = bufferView.buffer.webGl._ensureNonElementBuffer();
      // Bind at least the driver-reported block data size; the emplaced
      // length alone can be smaller than the driver's padded size, and a
      // too-small range makes the draw a no-op. DeviceBuffer pads its GL
      // data store so the extended range stays inside the buffer.
      var lengthInBytes = bufferView.lengthInBytes;
      final minBindSize = pipeline._structBlockBindSizes[struct.name];
      if (minBindSize != null && minBindSize > lengthInBytes) {
        lengthInBytes = minBindSize;
      }
      gl.bindBufferRange(
        web.WebGL2RenderingContext.UNIFORM_BUFFER,
        blockBinding,
        glBuffer,
        bufferView.offsetInBytes,
        lengthInBytes,
      );
      _boundUniformBlocks.add(blockBinding);
      return;
    }

    final floats = bufferView.buffer.webGl._stagingFloats;
    final base = bufferView.offsetInBytes;
    final locations = pipeline._structLocations[struct.name];
    for (var i = 0; i < struct.members.length; i++) {
      final loc = locations?[i];
      if (loc == null) continue; // optimized out by the linker
      final member = struct.members[i];
      _setUniformMember(gl, loc, member, floats, base + member.offsetInBytes);
    }
  }

  // Scratch for the rare matrix repack; grows to the largest repacked member
  // and is reused across draws.
  static Float32List _matrixScratch = Float32List(64);

  void _setUniformMember(
    web.WebGL2RenderingContext gl,
    web.WebGLUniformLocation loc,
    _UniformMember member,
    Float32List floats,
    int byteOffset,
  ) {
    final floatOffset = byteOffset >> 2;
    if (member.columns > 1) {
      // Matrix, possibly an array. In std140 each matrix column is aligned
      // to 16 bytes (a mat3 column is a vec3 padded to vec4); GL's
      // uniformMatrix*fv wants tightly-packed columns. The matrix count
      // comes from the total size, not arrayElements (which Impeller
      // overloads to mean column count for a standalone matrix).
      const columnStride = 16;
      final cols = member.columns;
      final rows = member.vecSize;
      final count = member.totalSizeInBytes ~/ (cols * columnStride);
      if (rows * 4 == columnStride) {
        // mat4 columns are already tight in std140; upload straight from the
        // staging view with no copy (the overwhelmingly common case).
        gl.uniformMatrix4fv(loc, false, floats.toJS, floatOffset, count * 16);
        return;
      }
      final tightLength = count * cols * rows;
      if (_matrixScratch.length < tightLength) {
        _matrixScratch = Float32List(tightLength);
      }
      final tight = _matrixScratch;
      var w = 0;
      for (var m = 0; m < count; m++) {
        for (var c = 0; c < cols; c++) {
          final col = floatOffset + (m * cols + c) * (columnStride >> 2);
          for (var r = 0; r < rows; r++) {
            tight[w++] = floats[col + r];
          }
        }
      }
      switch (cols) {
        case 2:
          gl.uniformMatrix2fv(loc, false, tight.toJS, 0, tightLength);
        case 3:
          gl.uniformMatrix3fv(loc, false, tight.toJS, 0, tightLength);
      }
    } else {
      // Vector / scalar, possibly an array. vec4 arrays are tightly packed
      // (16-byte elements); vec3/vec2/scalar arrays would have std140
      // padding, but flutter_scene's uniforms don't use those.
      final count = member.arrayElements == 0 ? 1 : member.arrayElements;
      final length = member.vecSize * count;
      switch (member.vecSize) {
        case 1:
          gl.uniform1fv(loc, floats.toJS, floatOffset, length);
        case 2:
          gl.uniform2fv(loc, floats.toJS, floatOffset, length);
        case 3:
          gl.uniform3fv(loc, floats.toJS, floatOffset, length);
        case 4:
          gl.uniform4fv(loc, floats.toJS, floatOffset, length);
      }
    }
  }

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    assert(texture.isValid, 'A released Texture was bound.');
    final pipeline = _boundPipeline;
    if (pipeline == null) {
      throw StateError('bindTexture called before bindPipeline');
    }
    final unit = pipeline._samplerUnits[slot.uniformName];
    if (unit == null) {
      // Match the native backend, which throws when the shader has no sampler
      // of this name. Swallowing it silently leaves the unit unbound and the
      // draw samples whatever texture that unit last held, wrong only on web
      // and varying with draw order. _samplerUnits comes from the shader's
      // live reflection, not GL introspection, so a reflected-but-unused
      // sampler still resolves and only a truly absent name throws.
      throw StateError(
        'Failed to bind texture. This shader declares no texture named '
        '"${slot.uniformName}". Check the sampler name spelling, and note '
        'that a sampler nothing in the shader reads is optimized out by the '
        'compiler and reflects as absent. $_staleBundleHint',
      );
    }
    assert(() {
      GpuValidation.bindTexture(
        name: slot.uniformName,
        sampleCount: texture.sampleCount,
        shaderReadable: texture.enableShaderReadUsage,
        passAttachment: isRenderTargetAttachment(_target, texture),
      );
      return true;
    }());

    final gl = _gpuContext._gl;
    final target = texture.webGl.glTarget;
    gl.activeTexture(web.WebGL2RenderingContext.TEXTURE0 + unit);
    gl.bindTexture(target, texture.webGl.glTexture);
    _boundTextureUnits[unit] = target;
    if (sampler != null) {
      // Sampler parameters are per-texture-object GL state; skip the ones
      // already applied to this texture. Per-draw texParameteri calls are
      // validated in the browser's GPU process and add up across draws.
      final minFilter = _glMinFilter(sampler, texture);
      if (texture.webGl._lastMinFilter != minFilter) {
        texture.webGl._lastMinFilter = minFilter;
        gl.texParameteri(
          target,
          web.WebGL2RenderingContext.TEXTURE_MIN_FILTER,
          minFilter,
        );
      }
      final magFilter =
          sampler.magFilter == MinMagFilter.nearest ||
              texture.webGl._nearestOnly
          ? web.WebGL2RenderingContext.NEAREST
          : web.WebGL2RenderingContext.LINEAR;
      if (texture.webGl._lastMagFilter != magFilter) {
        texture.webGl._lastMagFilter = magFilter;
        gl.texParameteri(
          target,
          web.WebGL2RenderingContext.TEXTURE_MAG_FILTER,
          magFilter,
        );
      }
      final wrapS = _glAddressMode(sampler.widthAddressMode);
      if (texture.webGl._lastWrapS != wrapS) {
        texture.webGl._lastWrapS = wrapS;
        gl.texParameteri(
          target,
          web.WebGL2RenderingContext.TEXTURE_WRAP_S,
          wrapS,
        );
      }
      final wrapT = _glAddressMode(sampler.heightAddressMode);
      if (texture.webGl._lastWrapT != wrapT) {
        texture.webGl._lastWrapT = wrapT;
        gl.texParameteri(
          target,
          web.WebGL2RenderingContext.TEXTURE_WRAP_T,
          wrapT,
        );
      }
      if (texture.textureType == TextureType.texture3D &&
          texture.webGl._lastWrapR != wrapT) {
        texture.webGl._lastWrapR = wrapT;
        gl.texParameteri(
          target,
          web.WebGL2RenderingContext.TEXTURE_WRAP_R,
          wrapT,
        );
      }
      final maxAniso = _gpuContext.maxSupportedAnisotropy;
      // Clear any anisotropy left by an earlier draw of the same texture.
      if (maxAniso > 1 &&
          (sampler.maxAnisotropy > 1 || texture.webGl._lastAnisotropy > 1)) {
        // EXT_texture_filter_anisotropic: TEXTURE_MAX_ANISOTROPY_EXT = 0x84FE.
        final anisotropy = sampler.maxAnisotropy.clamp(1, maxAniso).toDouble();
        if (texture.webGl._lastAnisotropy != anisotropy) {
          texture.webGl._lastAnisotropy = anisotropy;
          gl.texParameterf(target, 0x84FE, anisotropy);
        }
      }
    }
  }

  // The GL minification filter for [sampler]. Mipmap modes apply only when
  // the texture actually has mip levels, and only nearest ones when it cannot
  // be filtered; either mismatch leaves the texture incomplete and it samples
  // black.
  static int _glMinFilter(SamplerOptions sampler, Texture texture) {
    final nearestOnly = texture.webGl._nearestOnly;
    final nearest = sampler.minFilter == MinMagFilter.nearest || nearestOnly;
    if (texture.mipLevelCount <= 1) {
      return nearest
          ? web.WebGL2RenderingContext.NEAREST
          : web.WebGL2RenderingContext.LINEAR;
    }
    final mipFilter = nearestOnly ? MipFilter.nearest : sampler.mipFilter;
    return switch ((nearest, mipFilter)) {
      (true, MipFilter.nearest) =>
        web.WebGL2RenderingContext.NEAREST_MIPMAP_NEAREST,
      (true, MipFilter.linear) =>
        web.WebGL2RenderingContext.NEAREST_MIPMAP_LINEAR,
      (false, MipFilter.nearest) =>
        web.WebGL2RenderingContext.LINEAR_MIPMAP_NEAREST,
      (false, MipFilter.linear) =>
        web.WebGL2RenderingContext.LINEAR_MIPMAP_LINEAR,
    };
  }

  static int _glAddressMode(SamplerAddressMode mode) {
    switch (mode) {
      case SamplerAddressMode.clampToEdge:
        return web.WebGL2RenderingContext.CLAMP_TO_EDGE;
      case SamplerAddressMode.repeat:
        return web.WebGL2RenderingContext.REPEAT;
      case SamplerAddressMode.mirror:
        return web.WebGL2RenderingContext.MIRRORED_REPEAT;
    }
  }

  @override
  void clearBindings() {
    // Drops every per-draw resource binding, leaving the bound pipeline in
    // place (matching flutter_gpu, where the pipeline persists until the next
    // bindPipeline; the encoder skips rebinding a pipeline it already bound,
    // so nulling it here would leave later draws without one).
    //
    // Releasing the uniform blocks and texture units matters beyond tidiness.
    // They are GL context state rather than per-draw descriptors, so leaving
    // them attached lets a draw that should have rebound a slot read the
    // previous draw's resource and render correctly, which hides bind
    // lifetime bugs here that break on the native backends.
    final gl = _gpuContext._gl;
    if (_vao != null) {
      gl.bindVertexArray(null);
    }
    for (final binding in _boundUniformBlocks) {
      gl.bindBufferBase(
        web.WebGL2RenderingContext.UNIFORM_BUFFER,
        binding,
        null,
      );
    }
    _boundUniformBlocks.clear();
    for (final entry in _boundTextureUnits.entries) {
      gl.activeTexture(web.WebGL2RenderingContext.TEXTURE0 + entry.key);
      gl.bindTexture(entry.value, null);
    }
    _boundTextureUnits.clear();
    _inlineVertexBufferView = null;
    _indexBufferView = null;
    _pendingVertexBindings.clear();
  }

  @override
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) {
    // TODO(webgl2-mrt-blend): use OES_draw_buffers_indexed when
    // colorAttachmentIndex > 0 instead of ignoring per-attachment blend state.
    if (colorAttachmentIndex != 0) return;
    if (_blendEnabled == enable) return;
    _blendEnabled = enable;
    final gl = _gpuContext._gl;
    if (enable) {
      gl.enable(web.WebGL2RenderingContext.BLEND);
    } else {
      gl.disable(web.WebGL2RenderingContext.BLEND);
    }
  }

  @override
  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  }) {
    if (colorAttachmentIndex != 0) return;
    _applyBlendState(
      _glBlendOp(equation.colorBlendOperation),
      _glBlendOp(equation.alphaBlendOperation),
      equation.sourceColorBlendFactor,
      equation.destinationColorBlendFactor,
      equation.sourceAlphaBlendFactor,
      equation.destinationAlphaBlendFactor,
    );
  }

  /// Internal extension supporting `min` (`3`) and `max` (`4`) blend operators
  /// alongside standard `add` (`0`), `subtract` (`1`), and `reverseSubtract`
  /// (`2`).
  void setExtendedColorBlendEquation({
    required int colorOp,
    required int alphaOp,
    required BlendFactor srcColor,
    required BlendFactor dstColor,
    required BlendFactor srcAlpha,
    required BlendFactor dstAlpha,
    int colorAttachmentIndex = 0,
  }) {
    if (colorAttachmentIndex != 0) return;
    _applyBlendState(
      _glExtendedBlendOp(colorOp),
      _glExtendedBlendOp(alphaOp),
      srcColor,
      dstColor,
      srcAlpha,
      dstAlpha,
    );
  }

  void _applyBlendState(
    int glColorOp,
    int glAlphaOp,
    BlendFactor srcColor,
    BlendFactor dstColor,
    BlendFactor srcAlpha,
    BlendFactor dstAlpha,
  ) {
    final gl = _gpuContext._gl;
    if (_blendOperations?.$1 != glColorOp ||
        _blendOperations?.$2 != glAlphaOp) {
      gl.blendEquationSeparate(glColorOp, glAlphaOp);
      _blendOperations = (glColorOp, glAlphaOp);
    }
    if (_blendFactors?.$1 != srcColor ||
        _blendFactors?.$2 != dstColor ||
        _blendFactors?.$3 != srcAlpha ||
        _blendFactors?.$4 != dstAlpha) {
      gl.blendFuncSeparate(
        _glBlendFactor(srcColor),
        _glBlendFactor(dstColor),
        _glBlendFactor(srcAlpha),
        _glBlendFactor(dstAlpha),
      );
      _blendFactors = (srcColor, dstColor, srcAlpha, dstAlpha);
    }
  }

  @override
  void setDepthWriteEnable(bool enable) {
    if (_depthWriteEnabled == enable) return;
    _depthWriteEnabled = enable;
    final gl = _gpuContext._gl;
    // GL skips depth writes while DEPTH_TEST is off; mirror Impeller's ALWAYS
    // default when writes are enabled without an explicit compare operation.
    if (enable && _depthCompare == null) {
      _depthCompare = CompareFunction.always;
      gl.enable(web.WebGL2RenderingContext.DEPTH_TEST);
      gl.depthFunc(web.WebGL2RenderingContext.ALWAYS);
    }
    gl.depthMask(enable);
  }

  @override
  void setDepthCompareOperation(CompareFunction compareFunction) {
    if (_depthCompare == compareFunction) return;
    _depthCompare = compareFunction;
    final gl = _gpuContext._gl;
    // GL skips depth writes while the test is disabled, so `always` keeps
    // the test on with GL_ALWAYS, as Impeller's GLES backend does.
    gl.enable(web.WebGL2RenderingContext.DEPTH_TEST);
    gl.depthFunc(_glCompare(compareFunction));
  }

  StencilConfig _stencilFront = StencilConfig();
  StencilConfig _stencilBack = StencilConfig();
  int _stencilReference = 0;

  @override
  void setStencilReference(int referenceValue) {
    _stencilReference = referenceValue;
    _applyStencil();
  }

  @override
  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  }) {
    if (targetFace != StencilFace.back) _stencilFront = configuration;
    if (targetFace != StencilFace.front) _stencilBack = configuration;
    _applyStencil();
  }

  static bool _stencilInactive(StencilConfig c) =>
      c.compareFunction == CompareFunction.always &&
      c.stencilFailureOperation == StencilOperation.keep &&
      c.depthFailureOperation == StencilOperation.keep &&
      c.depthStencilPassOperation == StencilOperation.keep;

  // GL holds the stencil state globally; the test is only enabled while a
  // config can reject or write, as Impeller's GLES backend does.
  void _applyStencil() {
    final gl = _gpuContext._gl;
    if (_stencilInactive(_stencilFront) && _stencilInactive(_stencilBack)) {
      gl.disable(web.WebGL2RenderingContext.STENCIL_TEST);
      return;
    }
    gl.enable(web.WebGL2RenderingContext.STENCIL_TEST);
    for (final (face, config) in [
      (web.WebGL2RenderingContext.FRONT, _stencilFront),
      (web.WebGL2RenderingContext.BACK, _stencilBack),
    ]) {
      gl.stencilFuncSeparate(
        face,
        _glCompare(config.compareFunction),
        _stencilReference,
        config.readMask & 0xFF,
      );
      gl.stencilOpSeparate(
        face,
        _glStencilOp(config.stencilFailureOperation),
        _glStencilOp(config.depthFailureOperation),
        _glStencilOp(config.depthStencilPassOperation),
      );
      gl.stencilMaskSeparate(face, config.writeMask & 0xFF);
    }
  }

  static int _glStencilOp(StencilOperation op) => switch (op) {
    StencilOperation.keep => web.WebGL2RenderingContext.KEEP,
    StencilOperation.zero => web.WebGL2RenderingContext.ZERO,
    StencilOperation.setToReferenceValue => web.WebGL2RenderingContext.REPLACE,
    StencilOperation.incrementClamp => web.WebGL2RenderingContext.INCR,
    StencilOperation.decrementClamp => web.WebGL2RenderingContext.DECR,
    StencilOperation.invert => web.WebGL2RenderingContext.INVERT,
    StencilOperation.incrementWrap => web.WebGL2RenderingContext.INCR_WRAP,
    StencilOperation.decrementWrap => web.WebGL2RenderingContext.DECR_WRAP,
  };

  @override
  void setCullMode(CullMode cullMode) {
    if (_cullMode == cullMode) return;
    _cullMode = cullMode;
    final gl = _gpuContext._gl;
    switch (cullMode) {
      case CullMode.none:
        gl.disable(web.WebGL2RenderingContext.CULL_FACE);
      case CullMode.frontFace:
        gl.enable(web.WebGL2RenderingContext.CULL_FACE);
        gl.cullFace(web.WebGL2RenderingContext.FRONT);
      case CullMode.backFace:
        gl.enable(web.WebGL2RenderingContext.CULL_FACE);
        gl.cullFace(web.WebGL2RenderingContext.BACK);
    }
  }

  @override
  void setPolygonMode(PolygonMode polygonMode) {
    /* not implemented; WebGL2 has no glPolygonMode */
  }

  @override
  void setPrimitiveType(PrimitiveType primitiveType) {
    _primitiveType = primitiveType;
  }

  @override
  void setWindingOrder(WindingOrder windingOrder) {
    if (_windingOrder == windingOrder) return;
    _windingOrder = windingOrder;
    // Inverted relative to the requested order while flipping: the generated
    // GLES vertex shaders multiply gl_Position.y by `_impeller_y_flip = -1`,
    // which mirrors triangle winding while storing render targets top-down.
    final clockwise = windingOrder == WindingOrder.clockwise;
    _gpuContext._gl.frontFace(
      clockwise == _flipY
          ? web.WebGL2RenderingContext.CCW
          : web.WebGL2RenderingContext.CW,
    );
  }

  static int _glCompare(CompareFunction f) {
    switch (f) {
      case CompareFunction.never:
        return web.WebGL2RenderingContext.NEVER;
      case CompareFunction.always:
        return web.WebGL2RenderingContext.ALWAYS;
      case CompareFunction.less:
        return web.WebGL2RenderingContext.LESS;
      case CompareFunction.equal:
        return web.WebGL2RenderingContext.EQUAL;
      case CompareFunction.lessEqual:
        return web.WebGL2RenderingContext.LEQUAL;
      case CompareFunction.greater:
        return web.WebGL2RenderingContext.GREATER;
      case CompareFunction.notEqual:
        return web.WebGL2RenderingContext.NOTEQUAL;
      case CompareFunction.greaterEqual:
        return web.WebGL2RenderingContext.GEQUAL;
    }
  }

  static int _glBlendOp(BlendOperation op) {
    switch (op) {
      case BlendOperation.add:
        return web.WebGL2RenderingContext.FUNC_ADD;
      case BlendOperation.subtract:
        return web.WebGL2RenderingContext.FUNC_SUBTRACT;
      case BlendOperation.reverseSubtract:
        return web.WebGL2RenderingContext.FUNC_REVERSE_SUBTRACT;
    }
  }

  static int _glExtendedBlendOp(int opIndex) => switch (opIndex) {
    1 => web.WebGL2RenderingContext.FUNC_SUBTRACT,
    2 => web.WebGL2RenderingContext.FUNC_REVERSE_SUBTRACT,
    3 => web.WebGL2RenderingContext.MIN,
    4 => web.WebGL2RenderingContext.MAX,
    _ => web.WebGL2RenderingContext.FUNC_ADD,
  };

  static int _glBlendFactor(BlendFactor f) {
    switch (f) {
      case BlendFactor.zero:
        return web.WebGL2RenderingContext.ZERO;
      case BlendFactor.one:
        return web.WebGL2RenderingContext.ONE;
      case BlendFactor.sourceColor:
        return web.WebGL2RenderingContext.SRC_COLOR;
      case BlendFactor.oneMinusSourceColor:
        return web.WebGL2RenderingContext.ONE_MINUS_SRC_COLOR;
      case BlendFactor.sourceAlpha:
        return web.WebGL2RenderingContext.SRC_ALPHA;
      case BlendFactor.oneMinusSourceAlpha:
        return web.WebGL2RenderingContext.ONE_MINUS_SRC_ALPHA;
      case BlendFactor.destinationColor:
        return web.WebGL2RenderingContext.DST_COLOR;
      case BlendFactor.oneMinusDestinationColor:
        return web.WebGL2RenderingContext.ONE_MINUS_DST_COLOR;
      case BlendFactor.destinationAlpha:
        return web.WebGL2RenderingContext.DST_ALPHA;
      case BlendFactor.oneMinusDestinationAlpha:
        return web.WebGL2RenderingContext.ONE_MINUS_DST_ALPHA;
      case BlendFactor.sourceAlphaSaturated:
        return web.WebGL2RenderingContext.SRC_ALPHA_SATURATE;
      case BlendFactor.blendColor:
        return web.WebGL2RenderingContext.CONSTANT_COLOR;
      case BlendFactor.oneMinusBlendColor:
        return web.WebGL2RenderingContext.ONE_MINUS_CONSTANT_COLOR;
      case BlendFactor.blendAlpha:
        return web.WebGL2RenderingContext.CONSTANT_ALPHA;
      case BlendFactor.oneMinusBlendAlpha:
        return web.WebGL2RenderingContext.ONE_MINUS_CONSTANT_ALPHA;
    }
  }

  @override
  void setScissor(Scissor scissor) {
    assert(() {
      GpuValidation.setScissor(
        x: scissor.x,
        y: scissor.y,
        width: scissor.width,
        height: scissor.height,
      );
      return true;
    }());
    final gl = _gpuContext._gl;
    gl.enable(web.WebGL2RenderingContext.SCISSOR_TEST);
    gl.scissor(
      scissor.x,
      _glY(scissor.y, scissor.height),
      scissor.width,
      scissor.height,
    );
  }

  @override
  void setViewport(Viewport viewport) {
    assert(() {
      GpuValidation.setViewport(
        x: viewport.x,
        y: viewport.y,
        width: viewport.width,
        height: viewport.height,
      );
      return true;
    }());
    final gl = _gpuContext._gl;
    gl.viewport(
      viewport.x,
      _glY(viewport.y, viewport.height),
      viewport.width,
      viewport.height,
    );
    gl.depthRange(viewport.depthRange.zNear, viewport.depthRange.zFar);
  }

  // A top-left rectangle's y in GL terms. While flipping, the flipped image
  // puts the top at GL's bottom row, so the value passes through; an
  // unflipped external target counts from the bottom.
  int _glY(int y, int height) => _flipY ? y : _targetHeight - y - height;

  void _configureInlineVertexBuffer(int vertexCount) {
    final pipeline = _boundPipeline;
    final bufferView = _inlineVertexBufferView;
    if (pipeline == null || bufferView == null) return;
    final gl = _gpuContext._gl;
    final location = gl.getAttribLocation(pipeline._program, 'position');
    if (location < 0) {
      throw Exception(
        'RenderPipeline has no `position` attribute and no reflected '
        'vertex inputs. Use a ShaderLibrary built from a bundle for '
        'pipelines with non-trivial vertex layouts.',
      );
    }
    final perVertex = bufferView.lengthInBytes ~/ vertexCount;
    final components = perVertex ~/ 4;
    bufferView.buffer.webGl._bindForTarget(
      web.WebGL2RenderingContext.ARRAY_BUFFER,
    );
    gl.enableVertexAttribArray(location);
    gl.vertexAttribPointer(
      location,
      components,
      web.WebGL2RenderingContext.FLOAT,
      false,
      perVertex,
      bufferView.offsetInBytes,
    );
  }

  /// Checks what the draw reads from each bound vertex buffer. An indexed
  /// draw passes no [vertexCount], since its indices decide the vertices.
  bool _debugValidateVertexRanges(int? vertexCount, int instanceCount) {
    // An inline stream takes its stride from the vertex count.
    if (_inlineVertexBufferView != null) return true;
    final pipeline = _boundPipeline!;
    final layout = pipeline.vertexLayout;
    for (var i = 0; i < _pendingVertexBindings.length; i++) {
      final (view, slot, instanceRate) = _pendingVertexBindings[i];
      final count = instanceRate ? instanceCount : vertexCount;
      if (count == null) continue;
      var stride = 0;
      var elementSize = 0;
      if (layout == null) {
        // The reflected layout reads slot 0 alone.
        if (slot != 0) continue;
        stride = pipeline.vertexShader.vertexStride;
        for (final input in pipeline.vertexShader.vertexInputs) {
          final end = input.offsetInBytes + input.componentCount * 4;
          if (end > elementSize) elementSize = end;
        }
      } else {
        // A stream left over from another pipeline's layout.
        if (slot >= layout.buffers.length) continue;
        final buffer = layout.buffers[slot];
        stride = buffer.strideInBytes;
        for (final attribute in buffer.attributes) {
          final end =
              attribute.offsetInBytes + attribute.format.bytesPerElement;
          if (end > elementSize) elementSize = end;
        }
      }
      GpuValidation.drawVertexRange(
        slot: slot,
        count: count,
        perInstance: instanceRate,
        strideInBytes: stride,
        elementSizeInBytes: elementSize,
        availableBytes: view.buffer.sizeInBytes - view.offsetInBytes,
      );
    }
    return true;
  }

  @override
  void draw(int vertexCount, {int instanceCount = 1}) {
    final gl = _gpuContext._gl;
    final pipeline = _boundPipeline;
    if (pipeline == null) {
      throw StateError('draw called before bindPipeline');
    }
    final linkError = pipeline._linkError;
    if (linkError != null) throw linkError;
    assert(() {
      GpuValidation.draw(
        vertexCount: vertexCount,
        instanceCount: instanceCount,
      );
      return true;
    }());
    if (vertexCount == 0 || instanceCount == 0) return;
    assert(_debugValidateVertexRanges(vertexCount, instanceCount));
    _applyVertexState(needsIndex: false);
    _configureInlineVertexBuffer(vertexCount);
    if (instanceCount != 1) {
      gl.drawArraysInstanced(
        _glPrimitiveType(_primitiveType),
        0,
        vertexCount,
        instanceCount,
      );
    } else {
      gl.drawArrays(_glPrimitiveType(_primitiveType), 0, vertexCount);
    }
  }

  @override
  void drawIndexed(int indexCount, {int instanceCount = 1}) {
    final gl = _gpuContext._gl;
    final pipeline = _boundPipeline;
    if (pipeline == null) {
      throw StateError('drawIndexed called before bindPipeline');
    }
    final linkError = pipeline._linkError;
    if (linkError != null) throw linkError;
    if (_inlineVertexBufferView != null) {
      throw StateError('Indexed inline pipelines require reflected attributes');
    }
    assert(() {
      GpuValidation.drawIndexed(
        indexCount: indexCount,
        instanceCount: instanceCount,
      );
      return true;
    }());
    if (indexCount == 0 || instanceCount == 0) return;
    final indexView = _indexBufferView;
    if (indexView == null) {
      throw StateError('drawIndexed called before bindIndexBuffer');
    }
    assert(() {
      GpuValidation.drawIndexRange(
        indexCount: indexCount,
        indexSizeInBytes: _indexType == IndexType.int16 ? 2 : 4,
        availableBytes: indexView.buffer.sizeInBytes - indexView.offsetInBytes,
      );
      return _debugValidateVertexRanges(null, instanceCount);
    }());
    _applyVertexState(needsIndex: true);
    final glIndexType = _indexType == IndexType.int16
        ? web.WebGL2RenderingContext.UNSIGNED_SHORT
        : web.WebGL2RenderingContext.UNSIGNED_INT;
    if (instanceCount != 1) {
      gl.drawElementsInstanced(
        _glPrimitiveType(_primitiveType),
        indexCount,
        glIndexType,
        indexView.offsetInBytes,
        instanceCount,
      );
    } else {
      gl.drawElements(
        _glPrimitiveType(_primitiveType),
        indexCount,
        glIndexType,
        indexView.offsetInBytes,
      );
    }
  }

  /// Called by CommandBuffer when the pass ends (a new pass begins, or the
  /// buffer is submitted). Resolves MSAA color attachments into their
  /// resolve textures.
  void _finish() {
    if (_finished) return;
    _finished = true;
    final gl = _gpuContext._gl;
    if (_vao != null) {
      gl.bindVertexArray(null);
      gl.deleteVertexArray(_vao);
      _vao = null;
    }
    for (var i = 0; i < _target.colorAttachments.length; i++) {
      final att = _target.colorAttachments[i];
      final resolve = att.resolveTexture;
      final needsResolve =
          att.texture.sampleCount > 1 &&
          resolve != null &&
          (att.storeAction == StoreAction.multisampleResolve ||
              att.storeAction == StoreAction.storeAndMultisampleResolve);
      if (needsResolve) {
        _resolveColor(gl, att.texture, resolve, attachmentIndex: i);
      }
    }
  }

  void _resolveColor(
    web.WebGL2RenderingContext gl,
    Texture msaa,
    Texture resolve, {
    int attachmentIndex = 0,
  }) {
    final resolveFbo =
        resolve.webGl.externalFramebuffer ??
        _gpuContext._framebufferFor(
          resolve,
          0,
          0,
          null,
          () => _createFramebuffer(gl, resolve, 0, 0, null),
        );
    gl.bindFramebuffer(web.WebGL2RenderingContext.READ_FRAMEBUFFER, _fbo);
    if (attachmentIndex > 0) {
      gl.readBuffer(
        web.WebGL2RenderingContext.COLOR_ATTACHMENT0 + attachmentIndex,
      );
    }
    gl.bindFramebuffer(web.WebGL2RenderingContext.DRAW_FRAMEBUFFER, resolveFbo);
    // Scissor and color write masks apply to blitFramebuffer in WebGL2.
    gl.disable(web.WebGL2RenderingContext.SCISSOR_TEST);
    gl.colorMask(true, true, true, true);
    gl.blitFramebuffer(
      0,
      0,
      msaa.width,
      msaa.height,
      0,
      0,
      resolve.width,
      resolve.height,
      web.WebGL2RenderingContext.COLOR_BUFFER_BIT,
      web.WebGL2RenderingContext.NEAREST,
    );
    if (attachmentIndex > 0) {
      gl.readBuffer(web.WebGL2RenderingContext.COLOR_ATTACHMENT0);
    }
    gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, null);
  }

  static int _glPrimitiveType(PrimitiveType p) {
    switch (p) {
      case PrimitiveType.triangle:
        return web.WebGL2RenderingContext.TRIANGLES;
      case PrimitiveType.triangleStrip:
        return web.WebGL2RenderingContext.TRIANGLE_STRIP;
      case PrimitiveType.line:
        return web.WebGL2RenderingContext.LINES;
      case PrimitiveType.lineStrip:
        return web.WebGL2RenderingContext.LINE_STRIP;
      case PrimitiveType.point:
        return web.WebGL2RenderingContext.POINTS;
    }
  }
}
