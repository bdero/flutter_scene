part of 'webgpu_backend.dart';

/// The WebGPU [GpuContext], over an acquired [WebGpuDevice].
final class _WebGpuContext extends GpuContext {
  _WebGpuContext(this.device);

  final WebGpuDevice device;

  late final _SamplerCache samplers = _SamplerCache(device);
  final _BuildQueue _offFrameBuilds = _BuildQueue();
  int _buildsInDraw = 0;
  int _buildsOffFrame = 0;
  late final _MipGenerator mipGenerator = _MipGenerator(this);
  late final WebGpuPresenter presenter = WebGpuPresenter(
    device,
    submitBuffer: (commandBuffer) =>
        flushPendingSubmits(trailing: commandBuffer),
  );

  /// Whether 32-bit float targets blend, and filter when sampled.
  late final bool float32Blendable = device.hasFeature('float32-blendable');
  late final bool float32Filterable = device.hasFeature('float32-filterable');

  /// Scratch for `setBindGroup`'s dynamic offsets, JS-backed so passing it
  /// costs no copy.
  final JSUint32Array dynamicOffsetsJs = JSUint32Array.withLength(64);
  late final Uint32List dynamicOffsets = dynamicOffsetsJs.toDart;

  /// Synchronous per-draw scratch buffers for unboxed bind-group and variant
  /// cache lookups.
  Uint32List groupKeyScratch = Uint32List(64);
  final GpuSampleLanes sampleLanesScratch = GpuSampleLanes();

  /// Pooled per-pass binding tables (usually depth 1 since a command buffer
  /// encodes one render pass at a time).
  final List<
    PassBindingTable<_WebGpuDeviceBuffer, _WebGpuTexture, SamplerOptions>
  >
  _bindingTablePool = [];

  PassBindingTable<_WebGpuDeviceBuffer, _WebGpuTexture, SamplerOptions>
  acquireBindingTable() => _bindingTablePool.isNotEmpty
      ? _bindingTablePool.removeLast()
      : PassBindingTable();

  void releaseBindingTable(
    PassBindingTable<_WebGpuDeviceBuffer, _WebGpuTexture, SamplerOptions> table,
  ) {
    table.resetForPool();
    _bindingTablePool.add(table);
  }

  Uint32List growGroupKeyScratch(int minLength) {
    var next = groupKeyScratch.length;
    while (next < minLength) {
      next *= 2;
    }
    return groupKeyScratch = Uint32List(next);
  }

  _WebGpuDeviceBuffer? _zeroUniforms;
  _WebGpuDeviceBuffer? _unboundStorageScratch;

  /// A zeroed buffer of at least [size] bytes, bound to a uniform block the
  /// renderer never binds, which reads zeros as on WebGL2.
  _WebGpuDeviceBuffer zeroUniformBuffer(int size) {
    final current = _zeroUniforms;
    if (current != null && current.sizeInBytes >= size) return current;
    return _zeroUniforms = _WebGpuDeviceBuffer.geometry(
      this,
      size < 4096 ? 4096 : size,
    );
  }

  /// Dedicated scratch storage buffer bound to unbound render-stage storage
  /// blocks so writable blocks never corrupt [zeroUniformBuffer].
  _WebGpuDeviceBuffer unboundStorageScratchBuffer(int size) {
    final current = _unboundStorageScratch;
    if (current != null && current.sizeInBytes >= size) return current;
    return _unboundStorageScratch = _WebGpuDeviceBuffer.storage(
      this,
      StorageMode.devicePrivate,
      size < 4096 ? 4096 : size,
    );
  }

  static const int _maxReadbackStagingEntries = 8;
  static const int _maxReadbackStagingBufferBytes = 8 * 1024 * 1024;
  static const int _maxReadbackStagingPoolBytes = 16 * 1024 * 1024;
  final List<({GPUBuffer buffer, int size})> _readbackStagingPool = [];
  int _readbackStagingPoolBytes = 0;

  /// Acquires a pooled MAP_READ | COPY_DST staging buffer of at least [size]
  /// bytes, avoiding steady-state per-frame GPU buffer allocation on readback.
  ({GPUBuffer buffer, int size}) acquireReadbackStaging(int size) {
    final aligned = _align4(size);
    var bestIndex = -1;
    var bestSize = 0;
    for (var i = 0; i < _readbackStagingPool.length; i++) {
      final candidate = _readbackStagingPool[i];
      if (candidate.size >= aligned &&
          (bestIndex < 0 || candidate.size < bestSize)) {
        bestIndex = i;
        bestSize = candidate.size;
      }
    }
    if (bestIndex >= 0) {
      final picked = _readbackStagingPool.removeAt(bestIndex);
      _readbackStagingPoolBytes -= picked.size;
      return picked;
    }
    final buffer = device.device.createBuffer(
      GPUBufferDescriptor(
        size: aligned,
        usage: GPUBufferUsage.mapRead | GPUBufferUsage.copyDst,
      ),
    );
    return (buffer: buffer, size: aligned);
  }

  /// Returns an unmapped staging buffer to the pool, capping both entry count
  /// and total pooled bytes so large one-off readbacks do not stay pinned.
  void releaseReadbackStaging(({GPUBuffer buffer, int size}) entry) {
    if (entry.size > _maxReadbackStagingBufferBytes) {
      entry.buffer.destroy();
      return;
    }
    while (_readbackStagingPool.isNotEmpty &&
        (_readbackStagingPool.length >= _maxReadbackStagingEntries ||
            _readbackStagingPoolBytes + entry.size >
                _maxReadbackStagingPoolBytes)) {
      final evicted = _readbackStagingPool.removeAt(0);
      _readbackStagingPoolBytes -= evicted.size;
      evicted.buffer.destroy();
    }
    _readbackStagingPool.add(entry);
    _readbackStagingPoolBytes += entry.size;
  }

  _WebGpuTexture? _blank2d;
  _WebGpuTexture? _blankCube;
  _WebGpuTexture? _blank2dArray;
  _WebGpuTexture? _blank3d;

  /// An opaque black texture of [viewDimension], bound to a texture the
  /// renderer never binds; GL samples an unbound unit the same way.
  _WebGpuTexture blankTexture(String viewDimension) => switch (viewDimension) {
    'cube' => _blankCube ??= _createBlankTexture(TextureType.textureCube),
    '2d-array' => _blank2dArray ??= _createBlankTexture(
      TextureType.texture2DArray,
    ),
    '3d' => _blank3d ??= _createBlankTexture(TextureType.texture3D),
    _ => _blank2d ??= _createBlankTexture(TextureType.texture2D),
  };

  _WebGpuTexture _createBlankTexture(TextureType textureType) {
    final texture = createTexture(
      StorageMode.hostVisible,
      1,
      1,
      textureType: textureType,
      enableRenderTargetUsage: false,
    );
    for (var slice = 0; slice < texture.sliceCount; slice++) {
      texture.overwrite(ByteData(4)..setUint8(3, 255), slice: slice);
    }
    return texture as _WebGpuTexture;
  }

  /// Bind group layouts by their canonical entries.
  final Map<String, _BindingLayout> bindingLayouts = {};

  @override
  PixelFormat get defaultColorFormat => PixelFormat.r8g8b8a8UNormInt;

  @override
  PixelFormat get defaultStencilFormat => PixelFormat.s8UInt;

  @override
  PixelFormat get defaultDepthStencilFormat => PixelFormat.d24UnormS8Uint;

  /// Float depth where the device has it. WebGPU clip depth is already
  /// `[0, 1]`, so reversed depth keeps its precision with no extension.
  PixelFormat get reversedDepthStencilFormat =>
      device.hasFeature('depth32float-stencil8')
      ? PixelFormat.d32FloatS8UInt
      : PixelFormat.d24UnormS8Uint;

  @override
  late final int minimumUniformByteAlignment =
      device.device.limits.minUniformBufferOffsetAlignment;

  // WebGPU guarantees minUniformBufferOffsetAlignment is a power of two.
  late final int _uniformAlignmentMask = () {
    final alignment = minimumUniformByteAlignment;
    assert(alignment > 0 && (alignment & (alignment - 1)) == 0);
    return alignment - 1;
  }();

  @override
  bool get doesSupportOffscreenMSAA => true;

  @override
  bool get doesSupportFramebufferRenderMipmap => true;

  @override
  bool get doesSupportManuallyMippedTextures => true;

  @override
  late final int maxTextureSize = device.device.limits.maxTextureDimension2D;

  @override
  int get maxTextureWidth => maxTextureSize;
  @override
  int get maxTextureHeight => maxTextureSize;
  @override
  late final int maxTexture3DSize = device.device.limits.maxTextureDimension3D;
  @override
  late final int maxTextureArrayLayers =
      device.device.limits.maxTextureArrayLayers;

  late final GpuComputeLimits computeLimits = () {
    final limits = device.device.limits;
    final count = limits.maxComputeWorkgroupsPerDimension;
    return GpuComputeLimits(
      maxWorkgroupInvocations: limits.maxComputeInvocationsPerWorkgroup,
      maxWorkgroupSize: (
        limits.maxComputeWorkgroupSizeX,
        limits.maxComputeWorkgroupSizeY,
        limits.maxComputeWorkgroupSizeZ,
      ),
      maxWorkgroupCount: (count, count, count),
      maxSharedMemoryBytes: limits.maxComputeWorkgroupStorageSize,
      minStorageBufferOffsetAlignment: limits.minStorageBufferOffsetAlignment,
    );
  }();

  /// Scratch word storage for ByteData uploads on dart2wasm, avoiding a fresh
  /// Uint32List allocation on every write up to [_kMaxUploadScratchWords].
  static const int _kMaxUploadScratchWords = 65536;
  Uint32List _uploadScratchWords = Uint32List(1024);
  ByteData? _uploadScratchByteData;

  /// Copies [source] into a 4-byte-aligned word list JS can take as is,
  /// reusing scratch storage for bounded writes.
  JSObject copyTypedDataToJs(TypedData source, {bool padTo4 = false}) {
    final length = source.lengthInBytes;
    if (!kIsWasm && (!padTo4 || (length & 3) == 0)) {
      return source.buffer.asUint8List(source.offsetInBytes, length).toJS;
    }
    final wordCount = (length + 3) >> 2;
    if (wordCount <= _kMaxUploadScratchWords) {
      if (_uploadScratchWords.length < wordCount) {
        var next = _uploadScratchWords.length;
        while (next < wordCount) {
          next <<= 1;
        }
        if (next > _kMaxUploadScratchWords) next = _kMaxUploadScratchWords;
        _uploadScratchWords = Uint32List(next);
        _uploadScratchByteData = null;
      }
      final scratch = _uploadScratchWords;
      // Zero the trailing partial word if length is not 4-byte aligned.
      if ((length & 3) != 0) {
        scratch[wordCount - 1] = 0;
      }
      if (kIsWasm) {
        final byteData = _uploadScratchByteData ??= ByteData.sublistView(
          scratch,
        );
        _WebGpuDeviceBuffer._copyWords(scratch, byteData, 0, source, length);
      } else {
        scratch.buffer.asUint8List().setRange(
          0,
          length,
          source.buffer.asUint8List(source.offsetInBytes, length),
        );
      }
      return Uint32List.sublistView(scratch, 0, wordCount).toJS;
    }
    final words = Uint32List(wordCount);
    if (kIsWasm) {
      _WebGpuDeviceBuffer._copyWords(
        words,
        ByteData.sublistView(words),
        0,
        source,
        length,
      );
    } else {
      words.buffer.asUint8List().setRange(
        0,
        length,
        source.buffer.asUint8List(source.offsetInBytes, length),
      );
    }
    return words.toJS;
  }

  /// Reusable JS attachment and descriptor dictionaries for steady-state 1-
  /// and 2-color render passes. Separate slots hold with/without optional
  /// WebIDL fields so a non-nullable member is never written as null.
  final List<GPUColorDict> _clearColors = [
    GPUColorDict(r: 0, g: 0, b: 0, a: 0),
    GPUColorDict(r: 0, g: 0, b: 0, a: 0),
  ];
  final List<GPURenderPassColorAttachment?> _plainColorAttachments = [
    null,
    null,
  ];
  final List<GPURenderPassColorAttachment?> _resolveColorAttachments = [
    null,
    null,
  ];
  JSArray<GPURenderPassColorAttachment>? _oneColorArray;
  JSArray<GPURenderPassColorAttachment>? _twoColorArray;
  GPURenderPassDepthStencilAttachment? _depthStencilAttachment;
  GPURenderPassDepthStencilAttachment? _depthOnlyAttachment;
  GPURenderPassDepthStencilAttachment? _stencilOnlyAttachment;
  GPURenderPassDescriptor? _passDescriptorNoDepth;
  GPURenderPassDescriptor? _passDescriptorWithDepth;

  @override
  DeviceBuffer createDeviceBuffer(StorageMode storageMode, int sizeInBytes) =>
      _WebGpuDeviceBuffer._(
        this,
        storageMode,
        sizeInBytes,
        shadowed: storageMode == StorageMode.hostVisible,
      );

  @override
  DeviceBuffer createDeviceBufferWithCopy(ByteData data) {
    final buffer = _WebGpuDeviceBuffer._(
      this,
      StorageMode.hostVisible,
      data.lengthInBytes,
      shadowed: true,
    );
    buffer.overwrite(data);
    return buffer;
  }

  @override
  HostBuffer createHostBuffer({
    int blockLengthInBytes = HostBuffer.kDefaultBlockLengthInBytes,
  }) => BumpHostBuffer(this, blockLengthInBytes: blockLengthInBytes);

  @override
  Texture createTexture(
    StorageMode storageMode,
    int width,
    int height, {
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
    int sampleCount = 1,
    TextureType? textureType,
    bool enableRenderTargetUsage = true,
    bool enableShaderReadUsage = true,
    bool enableShaderWriteUsage = false,
    int mipLevelCount = 1,
    int layerCount = 1,
  }) => _WebGpuTexture._(
    this,
    storageMode,
    width,
    height,
    format: format,
    sampleCount: sampleCount,
    textureType:
        textureType ??
        (sampleCount == 1
            ? TextureType.texture2D
            : TextureType.texture2DMultisample),
    enableRenderTargetUsage: enableRenderTargetUsage,
    enableShaderReadUsage: enableShaderReadUsage,
    enableShaderWriteUsage: enableShaderWriteUsage,
    mipLevelCount: mipLevelCount,
    layerCount: layerCount,
  );

  @override
  bool supportsTextureFormat(PixelFormat format) {
    if (!format.is16BitDataFormat) return super.supportsTextureFormat(format);
    final feature = _formats[format]!.feature;
    return feature == null || device.hasFeature(feature);
  }

  @override
  bool supports16BitTextureLinearFiltering(PixelFormat format) =>
      format.is16BitDataFormat && _formats[format]!.filterable;

  // Every WebGPU device has 2D arrays.
  @override
  bool get doesSupportTextureArrays => true;

  @override
  bool supportsTextureCompression(TextureCompressionFamily family) =>
      switch (family) {
        TextureCompressionFamily.bc => device.hasFeature(_bc),
        TextureCompressionFamily.etc2 => device.hasFeature(_etc2),
        TextureCompressionFamily.astc => device.hasFeature(_astc),
        // WebGPU exposes no HDR ASTC profile.
        TextureCompressionFamily.astcHdr => false,
      };

  /// The bind group layout for [entries], shared by every pipeline whose
  /// entries match, so their bind groups are interchangeable.
  _BindingLayout _bindingLayoutFor(List<Map<String, Object?>> entries) {
    final key = jsonEncode(entries);
    final cached = bindingLayouts[key];
    if (cached != null) return cached;
    final layout = device.device.createBindGroupLayout(
      _obj({'entries': entries}),
    );
    final pipelineLayout = device.device.createPipelineLayout(
      _obj({
        'bindGroupLayouts': [layout],
      }),
    );
    return bindingLayouts[key] = _BindingLayout(key, layout, pipelineLayout, [
      for (final e in entries)
        (
          binding: e['binding']! as int,
          kind: e.containsKey('buffer')
              ? (switch ((e['buffer'] as Map?)?['type']) {
                  'read-only-storage' || 'storage' => _EntryKind.storage,
                  _ => _EntryKind.uniform,
                })
              : e.containsKey('texture')
              ? _EntryKind.texture
              : _EntryKind.sampler,
          dynamic: (e['buffer'] as Map?)?['hasDynamicOffset'] == true,
          nonFiltering: (e['sampler'] as Map?)?['type'] == 'non-filtering',
          viewDimension: (e['texture'] as Map?)?['viewDimension'] as String?,
        ),
    ]);
  }

  final List<GPUCommandBuffer> _pendingSubmits = [];
  final List<GPUBuffer> _deferredBufferDestroys = [];
  final List<GPUTexture> _deferredTextureDestroys = [];
  int _openCommandBuffers = 0;
  bool _submitFlushScheduled = false;

  void _onCommandBufferOpened() {
    _openCommandBuffers++;
  }

  void _onCommandBufferClosed() {
    if (_openCommandBuffers > 0) _openCommandBuffers--;
  }

  /// Destroys [buffer] immediately when no command buffers are open or queued,
  /// otherwise right after the next [flushPendingSubmits] once all open
  /// encoders have been submitted so queued commands remain valid.
  void destroyBuffer(GPUBuffer buffer) {
    if (_pendingSubmits.isEmpty && _openCommandBuffers == 0) {
      buffer.destroy();
    } else {
      _deferredBufferDestroys.add(buffer);
    }
  }

  /// Destroys [texture] immediately when no command buffers are open or queued,
  /// otherwise right after the next [flushPendingSubmits] once all open
  /// encoders have been submitted so queued commands remain valid.
  void destroyTexture(GPUTexture texture) {
    if (_pendingSubmits.isEmpty && _openCommandBuffers == 0) {
      texture.destroy();
    } else {
      _deferredTextureDestroys.add(texture);
    }
  }

  void _flushDeferredDestroys() {
    if (_openCommandBuffers > 0 || _pendingSubmits.isNotEmpty) return;
    if (_deferredBufferDestroys.isNotEmpty) {
      for (final buffer in _deferredBufferDestroys) {
        buffer.destroy();
      }
      _deferredBufferDestroys.clear();
    }
    if (_deferredTextureDestroys.isNotEmpty) {
      for (final texture in _deferredTextureDestroys) {
        texture.destroy();
      }
      _deferredTextureDestroys.clear();
    }
  }

  /// Queues [commandBuffer] for submission. Consecutive command buffers
  /// coalesce into one `queue.submit` call, flushing automatically before any
  /// queue write, readback, present blit, or end of the current microtask turn.
  void enqueueCommandBuffer(GPUCommandBuffer commandBuffer) {
    _pendingSubmits.add(commandBuffer);
    if (_submitFlushScheduled) return;
    _submitFlushScheduled = true;
    scheduleMicrotask(() {
      _submitFlushScheduled = false;
      flushPendingSubmits();
    });
  }

  /// Submits all queued command buffers (plus an optional [trailing] buffer)
  /// in one `queue.submit` call.
  void flushPendingSubmits({GPUCommandBuffer? trailing}) {
    if (_pendingSubmits.isEmpty) {
      if (trailing != null) {
        device.device.queue.submit([trailing].toJS);
      }
      _flushDeferredDestroys();
      return;
    }
    if (trailing != null) {
      _pendingSubmits.add(trailing);
    }
    try {
      // Submit before clearing: on JS/DDC, List.toJS aliases the Dart list.
      device.device.queue.submit(_pendingSubmits.toJS);
    } finally {
      _pendingSubmits.clear();
      _flushDeferredDestroys();
    }
  }

  final List<CompletionCallback> _pendingCallbacks = [];

  /// Coalesces completion callbacks from synchronous `queue.submit` calls
  /// behind one FIFO `queue.onSubmittedWorkDone()` fence per microtask turn.
  void enqueueSubmissionCallback(CompletionCallback callback) {
    final firstInTurn = _pendingCallbacks.isEmpty;
    _pendingCallbacks.add(callback);
    if (!firstInTurn) return;
    scheduleMicrotask(() {
      flushPendingSubmits();
      final batch = _pendingCallbacks.toList(growable: false);
      _pendingCallbacks.clear();
      device.device.queue.onSubmittedWorkDone().toDart.then(
        (_) {
          for (final cb in batch) {
            cb(CompletionStatus.successful);
          }
        },
        onError: (Object _) {
          for (final cb in batch) {
            cb(CompletionStatus.error);
          }
        },
      );
    });
  }

  @override
  CommandBuffer createCommandBuffer() => _WebGpuCommandBuffer(this);

  @override
  RenderPipeline createRenderPipeline(
    Shader vertexShader,
    Shader fragmentShader, {
    VertexLayout? vertexLayout,
  }) => _WebGpuRenderPipeline(
    this,
    vertexShader as _WebGpuShader,
    fragmentShader as _WebGpuShader,
    vertexLayout,
  );
}
