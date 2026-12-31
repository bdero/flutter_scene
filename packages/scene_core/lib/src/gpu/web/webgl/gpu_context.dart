part of '_webgl.dart';

/// Global graphics context. Lazily creates a shared `OffscreenCanvas` +
/// `WebGL2RenderingContext` the first time it's accessed; all resources
/// (buffers, textures, pipelines) live in this context.
///
/// Mirrors `package:flutter_gpu`'s `GpuContext`. The shim's web GpuContext
/// is `base class`-shaped for API parity but doesn't extend any
/// platform-specific native wrapper.
final class WebGlContext extends GpuContext {
  WebGlContext._createDefault() {
    if (!_openContext()) {
      throw StateError(
        'WebGL2 is not available. Cannot initialize flutter_gpu_shim.',
      );
    }
    _configure();
  }

  /// Opens a context on a canvas of its own and makes it the current one.
  /// False when the browser gives none.
  bool _openContext() {
    final canvas = web.OffscreenCanvas(1, 1);
    // antialias:false makes the default framebuffer single-sampled, so we
    // can blitFramebuffer single-sample render targets onto it for present.
    // preserveDrawingBuffer:true keeps the rendered contents available for
    // createImageFromTextureSource after the GL calls return.
    final attrs = web.WebGLContextAttributes(
      antialias: false,
      alpha: true,
      depth: false,
      stencil: false,
      powerPreference: 'high-performance',
      preserveDrawingBuffer: true,
    );
    // Lets a WebXR session bind this context's framebuffers without a later
    // makeXRCompatible() call, which can lose the context. Ignored by
    // browsers without WebXR.
    (attrs as JSObject).setProperty('xrCompatible'.toJS, true.toJS);
    final gl =
        canvas.getContext('webgl2', attrs) as web.WebGL2RenderingContext?;
    if (gl == null || gl.isContextLost()) return false;
    _canvas = canvas;
    _gl = gl;
    // A context this replaced may still be lost or restored later.
    void onLost(web.Event event) {
      if (identical(canvas, _canvas)) _onLost(event);
    }

    void onRestored(web.Event _) {
      if (identical(canvas, _canvas)) {
        unawaited(_recover());
      } else {
        // Nothing draws with it, and a page gets only so many.
        (gl.getExtension('WEBGL_lose_context') as _WebGLLoseContext?)
            ?.loseContext();
      }
    }

    canvas
      ..addEventListener('webglcontextlost', onLost.toJS)
      ..addEventListener('webglcontextrestored', onRestored.toJS);
    return true;
  }

  /// Enables the extensions and sets the state every context starts with.
  void _configure() {
    // Before any link: the browser sizes the driver's compile thread pool
    // when the page enables this, and with it a program's status can be
    // polled instead of waited on (WebGlRenderPipeline.isLinkComplete).
    _parallelShaderCompile =
        _gl.getExtension('KHR_parallel_shader_compile') != null;
    // Uploads are tightly packed, as flutter_gpu takes them. GL's default
    // row alignment of 4 would skew any r8 or rg8 texture whose rows are not
    // a multiple of four bytes.
    _gl.pixelStorei(web.WebGL2RenderingContext.UNPACK_ALIGNMENT, 1);
    // Limits are read again from each context, since a replacement can sit on
    // other hardware. They are kept through a loss, where the old limit is the
    // best guess and a query yields nothing.
    _knownMaxTextureSize = null;
    _knownSetupTextureUnit = null;
    _arrayLayers = null;
    _volumeSize = null;
    // Cache extensions we rely on for later phases.
    _gl.getExtension('EXT_color_buffer_float');
    float32Filterable = _gl.getExtension('OES_texture_float_linear') != null;
    // Anisotropic filtering. MAX_TEXTURE_MAX_ANISOTROPY_EXT = 0x84FF.
    _maxSupportedAnisotropy =
        _gl.getExtension('EXT_texture_filter_anisotropic') != null
        ? _integerParameter(0x84FF) ?? 1
        : 1;
    // Clip-space depth in [0, 1], as Metal and Vulkan rasterize it. The
    // bundles' GLES shaders end by remapping z to [-1, 1] for core GL, which
    // the loader strips while this is on (see stripClipSpaceDepthRemap); with
    // both, a float depth buffer stores clip depth directly, so reversed
    // depth keeps its precision. Without the extension the remap stays and
    // depth is 24-bit, which renders the same with standard precision.
    final clipControl =
        _gl.getExtension('EXT_clip_control') as _ExtClipControl?;
    if (clipControl != null) {
      // LOWER_LEFT_EXT keeps the default origin, ZERO_TO_ONE_EXT the range.
      clipControl.clipControlEXT(0x8CA1, 0x935F);
      _clipDepthZeroToOne = true;
    } else {
      _clipDepthZeroToOne = false;
    }
  }

  // What a restored context has to build again.
  final LiveObjects<WebGlShader> _liveShaders = LiveObjects();
  final LiveObjects<WebGlRenderPipeline> _livePipelines = LiveObjects();
  final LiveObjects<WebGlTexture> _liveTextures = LiveObjects();
  final LiveObjects<WebGlDeviceBuffer> _liveBuffers = LiveObjects();

  /// Losses inside [_lossWindow] that still ask for the context back. A page
  /// that keeps losing it is out of memory, and filling it again only repeats
  /// the loss.
  @visibleForTesting
  static int maxRecoveries = 3;
  static const Duration _lossWindow = Duration(minutes: 1);
  final List<DateTime> _recentLosses = [];

  // Counts losses, so a recovery stops when the context is lost again.
  int _lossCount = 0;

  /// How long to wait for a lost context before opening another. A crashed GPU
  /// process takes about a second to come back, and Safari never returns a
  /// context it closed because the page opened too many.
  @visibleForTesting
  static Duration replaceAfter = const Duration(seconds: 4);

  // TODO(context-recovery): the page's other contexts may be lost in turn when
  // this opens one past the browser's limit. Nothing reports that limit.
  void _replaceIfNotRestored() {
    final loss = _lossCount;
    Timer(replaceAfter, () {
      if (loss != _lossCount || !_gl.isContextLost()) return;
      // A hidden page gets its contexts back late, and has nothing to show.
      final hidden =
          globalContext.has('document') &&
          web.document.visibilityState == 'hidden';
      if (hidden || !_openContext()) {
        _replaceIfNotRestored();
        return;
      }
      _log('flutter_scene (WebGL2): opened another graphics context.');
      unawaited(_recover());
    });
  }

  void _onLost(web.Event event) {
    _lossCount++;
    final now = DateTime.now();
    _recentLosses
      ..removeWhere((time) => now.difference(time) > _lossWindow)
      ..add(now);
    final recover =
        recoverLostGraphicsContext && _recentLosses.length <= maxRecoveries;
    // Without this the browser never restores the context.
    if (recover) event.preventDefault();
    _log(
      'flutter_scene (WebGL2): the browser dropped the graphics context. '
      '${recover ? 'Scenes draw nothing until it returns it.' : 'Scenes draw nothing until the page reloads.'}',
    );
    contextLossNotifier.value = true;
    if (recover) _replaceIfNotRestored();
  }

  /// Rebuilds every live object on the current context. The wrappers stay the
  /// same objects, so whatever holds one needs no change.
  Future<void> _recover() async {
    final loss = _lossCount;
    bool isCurrent() => loss == _lossCount;

    _configure();
    _abandonCompletions();
    _framebufferCache.clear();
    _vaoCache.clear();
    // A compressed texture needs its extension enabled before it allocates.
    final families = _compressionSupport.keys.toList();
    _compressionSupport.clear();
    if (_norm16 != null) {
      _norm16 = _gl.getExtension('EXT_texture_norm16') != null;
    }
    families.forEach(supportsTextureCompression);
    _mipGenerator._revive();
    final textures = _liveTextures.all;
    final buffers = _liveBuffers.all;
    for (final shader in _liveShaders.all) {
      shader._revive();
    }
    for (final pipeline in _livePipelines.all) {
      pipeline._revive();
    }
    for (final texture in textures) {
      texture._revive();
    }
    for (final buffer in buffers) {
      buffer._revive();
    }

    // A few at a time, so the contents of a large scene are never all in
    // memory at once.
    final refills = [
      for (final buffer in buffers) () => buffer._refill(isCurrent),
      for (final texture in textures) () => texture._refill(isCurrent),
    ].iterator;
    Future<void> refillNext() async {
      while (isCurrent() && refills.moveNext()) {
        try {
          await refills.current();
        } catch (error, stack) {
          _reportRefillError(error, stack);
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) refillNext()]);
    if (!isCurrent()) return;
    final owners = [
      for (final buffer in buffers)
        if (buffer.isValid) ?buffer.restoreContents,
      for (final texture in textures)
        if (texture.isValid) ?texture.restoreContents,
    ];
    for (final restore in owners) {
      try {
        restore();
      } catch (error, stack) {
        _reportRefillError(error, stack);
      }
    }
    announceContextRestored();
    _log('flutter_scene (WebGL2): recovered the graphics context.');
  }

  static void _reportRefillError(Object error, StackTrace stack) =>
      reportEngineError(
        error,
        stack,
        context: 'while filling a resource on a restored graphics context',
      );

  static void _log(String message) {
    if (kDebugMode) debugPrint(message);
  }

  bool _clipDepthZeroToOne = false;

  bool _parallelShaderCompile = false;

  /// Whether clip-space depth spans `[0, 1]` (EXT_clip_control), so GLES
  /// shaders run without their `[-1, 1]` depth remap.
  bool get clipDepthZeroToOne => _clipDepthZeroToOne;

  // Not final: a context that never comes back is replaced.
  late web.OffscreenCanvas _canvas;
  late web.WebGL2RenderingContext _gl;

  final List<_WebGlCompletion> _completions = [];
  List<CompletionCallback> _unfencedCallbacks = [];
  Timer? _completionTimer;

  void _enqueueCompletion(CompletionCallback callback) {
    // Root-zone scheduling keeps a fake clock from capturing the shared poll.
    if (_unfencedCallbacks.isEmpty) {
      Zone.root.scheduleMicrotask(_fenceSubmissions);
    }
    _unfencedCallbacks.add(Zone.current.bindUnaryCallbackGuarded(callback));
  }

  /// Fails the submissions a lost context never finished.
  void _abandonCompletions() {
    final abandoned = [
      for (final pending in _completions) ...pending.callbacks,
    ];
    _completions.clear();
    for (final callback in abandoned) {
      callback(CompletionStatus.error);
    }
  }

  void _fenceSubmissions() {
    final callbacks = _unfencedCallbacks;
    _unfencedCallbacks = [];
    // Passes encoded in one turn share a fence after their last command.
    final sync = _gl.fenceSync(
      web.WebGL2RenderingContext.SYNC_GPU_COMMANDS_COMPLETE,
      0,
    );
    if (sync == null) {
      Zone.root.createTimer(Duration.zero, () {
        for (final callback in callbacks) {
          callback(CompletionStatus.error);
        }
      });
      return;
    }
    _completions.add(_WebGlCompletion(sync, callbacks));
    _gl.flush();
    _completionTimer ??= Zone.root.createTimer(Duration.zero, _pollCompletions);
  }

  void _pollCompletions() {
    _completionTimer = null;
    var completed = 0;
    final ready = <(_WebGlCompletion, CompletionStatus)>[];
    for (final pending in _completions) {
      // WebGL 2 sync objects signal only after returning to the event loop.
      final result = _gl.clientWaitSync(pending.sync, 0, 0);
      if (result == web.WebGL2RenderingContext.TIMEOUT_EXPIRED) break;
      _gl.deleteSync(pending.sync);
      final status =
          result == web.WebGL2RenderingContext.ALREADY_SIGNALED ||
              result == web.WebGL2RenderingContext.CONDITION_SATISFIED
          ? CompletionStatus.successful
          : CompletionStatus.error;
      ready.add((pending, status));
      completed++;
    }
    _completions.removeRange(0, completed);
    for (final (pending, status) in ready) {
      for (final callback in pending.callbacks) {
        callback(status);
      }
    }
    if (_completions.isNotEmpty) {
      _completionTimer ??= Zone.root.createTimer(
        const Duration(milliseconds: 1),
        _pollCompletions,
      );
    }
  }

  /// Cached vertex-array objects keyed by (pipeline, vertex streams, index
  /// buffer), in least-recently-used order; see WebGlRenderPass._applyVertexState.
  static const int _kMaxCachedVaos = 512;
  final Map<String, _CachedVao> _vaoCache = <String, _CachedVao>{};

  int _maxSupportedAnisotropy = 1;

  /// Whether 32-bit float textures can be sampled with linear filtering.
  /// Without it [WebGlRenderPass.bindTexture] samples them nearest, since a
  /// linear filter leaves them incomplete and they read as zero.
  @visibleForTesting
  bool float32Filterable = false;

  /// The device's maximum supported anisotropy (1 when the extension is
  /// unavailable, which disables anisotropic filtering).
  int get maxSupportedAnisotropy => _maxSupportedAnisotropy;

  /// The underlying `OffscreenCanvas`. Resized on demand by `snapshot`.
  web.OffscreenCanvas get canvas => _canvas;

  /// The underlying WebGL2 context. Exposed for advanced consumers and the
  /// shim's own internal tests.
  web.WebGL2RenderingContext get gl => _gl;

  @override
  PixelFormat get defaultColorFormat => PixelFormat.r8g8b8a8UNormInt;

  @override
  PixelFormat get defaultStencilFormat => PixelFormat.s8UInt;

  // Forward depth (shadow maps, masks) gains nothing from float, so only
  // _reversedDepthStencilFormat pays for it.
  @override
  PixelFormat get defaultDepthStencilFormat => PixelFormat.d24UnormS8Uint;

  @override
  int get minimumUniformByteAlignment => 256;

  @override
  bool get doesSupportOffscreenMSAA => true;

  // WebGL2 framebufferTexture2D accepts any allocated mip level.
  @override
  bool get doesSupportFramebufferRenderMipmap => true;

  // texStorage2D allocates complete mip chains; per-level overwrite plus
  // mipmap min filters sample correctly.
  @override
  bool get doesSupportManuallyMippedTextures => true;

  // TEXTURE_2D_ARRAY is core WebGL2, and the GLSL ES 3.00 bundles declare
  // sampler2DArray as written.
  @override
  bool get doesSupportTextureArrays => true;

  final Map<TextureCompressionFamily, bool> _compressionSupport = {};

  /// Reports block-compression support by probing (and enabling) the matching
  /// WebGL2 compressed-texture extension. Enabling it here makes the compressed
  /// internal formats valid for the `createTexture` / `overwrite` upload path.
  @override
  bool supportsTextureCompression(TextureCompressionFamily family) {
    return _compressionSupport.putIfAbsent(family, () {
      final name = switch (family) {
        TextureCompressionFamily.bc => 'WEBGL_compressed_texture_s3tc',
        TextureCompressionFamily.etc2 => 'WEBGL_compressed_texture_etc',
        TextureCompressionFamily.astc => 'WEBGL_compressed_texture_astc',
        // No WebGL extension exposes the ASTC HDR profile.
        TextureCompressionFamily.astcHdr => null,
      };
      return name != null && _gl.getExtension(name) != null;
    });
  }

  bool? _norm16;

  @override
  bool supports16BitTextureLinearFiltering(PixelFormat format) =>
      format.is16BitDataFormat && supportsTextureFormat(format);

  /// Narrows a family to the compressed formats this backend uploads.
  @override
  bool supportsTextureFormat(PixelFormat format) {
    if (format.isNormalized16Bit) {
      return _norm16 ??= _gl.getExtension('EXT_texture_norm16') != null;
    }
    if (format.is16BitDataFormat) return true;
    if (format.isCompressed && !_isCompressedFormat(format)) return false;
    return super.supportsTextureFormat(format);
  }

  /// Texture unit reserved for creation and upload binds, above any unit
  /// [RenderPass.bindTexture] assigns. GL texture bindings are global per
  /// unit, so a texture created or uploaded between a pass's binds and its
  /// draw (a lazily built placeholder, say) would otherwise replace the
  /// texture the pass bound on the active unit, a hazard Impeller's
  /// per-draw binding model does not have.
  int get _setupTextureUnit {
    final cached = _knownSetupTextureUnit;
    if (cached != null) return cached;
    final units = _integerParameter(
      web.WebGL2RenderingContext.MAX_COMBINED_TEXTURE_IMAGE_UNITS,
    );
    if (units == null || units <= 0) return 31;
    return _knownSetupTextureUnit = units - 1;
  }

  int? _knownSetupTextureUnit;

  /// The largest texture side the context allocates, or null when the query
  /// yields no number, as while the context is lost. Asked again then.
  int? get _maxTextureSize => _knownMaxTextureSize ??= _integerParameter(
    web.WebGL2RenderingContext.MAX_TEXTURE_SIZE,
  );
  int? _knownMaxTextureSize;

  /// WebGL2 promises 2048 where the query yields nothing.
  @override
  int get maxTextureSize => _maxTextureSize ?? 2048;

  /// Null where a lost context cannot answer and was never asked, so a texture
  /// made then is not held to the fallback.
  @override
  int? get enforcedMaxTextureSize => _maxTextureSize;

  @override
  int? get maxTextureArrayLayers => _arrayLayers ??= _integerParameter(
    web.WebGL2RenderingContext.MAX_ARRAY_TEXTURE_LAYERS,
  );
  int? _arrayLayers;

  @override
  int? get maxTexture3DSize => _volumeSize ??= _integerParameter(
    web.WebGL2RenderingContext.MAX_3D_TEXTURE_SIZE,
  );
  int? _volumeSize;

  /// An integer `getParameter` result, or null when it is not a number. Read
  /// as a JS value: under dart2wasm the result is not a Dart `num`, so an
  /// `is num` check silently takes the fallback.
  int? _integerParameter(int pname) {
    final JSAny? value = _gl.getParameter(pname);
    return value.isA<JSNumber>() ? (value as JSNumber).toDartInt : null;
  }

  late final _MipGenerator _mipGenerator = _MipGenerator(this);

  /// Binds [texture] on the reserved setup unit for creation or upload work.
  void _bindTextureForSetup(int target, web.WebGLTexture? texture) {
    _gl.activeTexture(web.WebGL2RenderingContext.TEXTURE0 + _setupTextureUnit);
    _gl.bindTexture(target, texture);
  }

  @override
  DeviceBuffer createDeviceBuffer(StorageMode storageMode, int sizeInBytes) {
    GpuValidation.createDeviceBuffer(
      sizeInBytes: sizeInBytes,
      transient: storageMode == StorageMode.deviceTransient,
    );
    return WebGlDeviceBuffer._initialize(this, storageMode, sizeInBytes);
  }

  /// Web-only. A host-visible buffer committed to ONE GL role: vertex
  /// (`index: false`) or index (`index: true`) data. Skips the staging mirror
  /// and the lazy first-bind upload a generic buffer needs; see
  /// [WebGlDeviceBuffer._initializeTyped]. [_createGeometryBuffers] is built from
  /// it, and so can a caller that manages its own [BufferView]s.
  ///
  /// The GL store is hinted STATIC_DRAW, which suits geometry written once at
  /// creation. A geometry uploaded repeatedly (CPU morph blending re-uploads
  /// on every weight change) allocates fresh buffers per upload rather than
  /// rewriting these. The renderer's instance-data pool does rewrite them,
  /// once per frame.
  // TODO(web-buffers): Reuse a geometry's buffers when it re-uploads at the
  // same size, instead of allocating a new pair and dropping the old one.
  // TODO(web-buffers): Hint the instance pool's buffers DYNAMIC_DRAW. Needs a
  // usage flag through createGeometryBuffers; measure on ANGLE's D3D11
  // backend, where the hint affects how buffers are stored.
  DeviceBuffer createTypedDeviceBuffer(int sizeInBytes, {required bool index}) {
    GpuValidation.createDeviceBuffer(
      sizeInBytes: sizeInBytes,
      transient: false,
    );
    return WebGlDeviceBuffer._initializeTyped(
      this,
      sizeInBytes,
      index
          ? web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER
          : web.WebGL2RenderingContext.ARRAY_BUFFER,
    );
  }

  @override
  DeviceBuffer createDeviceBufferWithCopy(ByteData data) {
    final buffer = WebGlDeviceBuffer._initialize(
      this,
      StorageMode.hostVisible,
      data.lengthInBytes,
    );
    buffer.overwrite(data);
    return buffer;
  }

  @override
  HostBuffer createHostBuffer({
    int blockLengthInBytes = HostBuffer.kDefaultBlockLengthInBytes,
  }) {
    return BumpHostBuffer(this, blockLengthInBytes: blockLengthInBytes);
  }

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
  }) {
    validate16BitTexture(
      format,
      storageMode,
      sampleCount: sampleCount,
      enableRenderTargetUsage: enableRenderTargetUsage,
      enableShaderReadUsage: enableShaderReadUsage,
      enableShaderWriteUsage: enableShaderWriteUsage,
    );
    final resolvedType =
        textureType ??
        (sampleCount == 1
            ? TextureType.texture2D
            : TextureType.texture2DMultisample);
    validateTextureSize(width, height, resolvedType, layerCount);
    return WebGlTexture._initialize(
      this,
      storageMode,
      format,
      width,
      height,
      sampleCount,
      resolvedType,
      enableRenderTargetUsage,
      enableShaderReadUsage,
      enableShaderWriteUsage,
      mipLevelCount,
      layerCount: layerCount,
    );
  }

  @override
  CommandBuffer createCommandBuffer() => WebGlCommandBuffer._(this);

  // Linked-program cache. Program linking is expensive and some callers
  // create a pipeline per draw per frame; native flutter_gpu absorbs that,
  // so the shim must too. Keyed by shader identity plus compile generation,
  // so a hot-reloaded shader relinks while untouched pairs stay cached.
  final Map<(WebGlShader, WebGlShader, int, int), WebGlRenderPipeline>
  _pipelineCache = {};

  @override
  RenderPipeline createRenderPipeline(
    Shader vertexShader,
    Shader fragmentShader, {
    VertexLayout? vertexLayout,
  }) {
    final vertex = vertexShader.webGl;
    final fragment = fragmentShader.webGl;
    GpuValidation.createRenderPipeline(
      vertexShaderStage: vertex.stage.name,
      fragmentShaderStage: fragment.stage.name,
    );
    if (vertexLayout != null) {
      // Custom layouts are rare (inline smoke pipelines); don't cache.
      return WebGlRenderPipeline._(
        this,
        vertex,
        fragment,
        vertexLayout: vertexLayout,
      );
    }
    final key = (vertex, fragment, vertex._generation, fragment._generation);
    final cached = _pipelineCache[key];
    if (cached != null) return cached;
    if (_pipelineCache.length >= 512) {
      // Far above any realistic working set; clearing keeps stale
      // hot-reload generations from accumulating without bookkeeping.
      for (final pipeline in _pipelineCache.values) {
        _gl.deleteProgram(pipeline._program);
      }
      _pipelineCache.clear();
    }
    return _pipelineCache[key] = WebGlRenderPipeline._(this, vertex, fragment);
  }

  // Framebuffer cache, keyed by the attachment textures, so the synchronous
  // checkFramebufferStatus round trip runs once per attachment combination
  // rather than every pass. Single-color passes use a record key to avoid
  // extra allocations; multi-color (MRT) passes use [_MultiAttachmentFboKey].
  // Releasing a texture drops its entries; the capacity only bounds targets
  // dropped without a release, and evicts the least recently used so a frame's
  // working set stays resident.
  static const _framebufferCacheCapacity = 256;
  final Map<Object, web.WebGLFramebuffer> _framebufferCache = {};

  web.WebGLFramebuffer _framebufferFor(
    Texture color,
    int mipLevel,
    int slice,
    Texture? depth,
    web.WebGLFramebuffer Function() create,
  ) {
    assert(
      color.isValid && (depth?.isValid ?? true),
      'A released Texture was used as a render target.',
    );
    return _framebufferForKey((color, mipLevel, slice, depth), create);
  }

  web.WebGLFramebuffer _multiFramebufferFor(
    List<ColorAttachment> colorAttachments,
    Texture? depth,
    web.WebGLFramebuffer Function() create,
  ) {
    assert(
      colorAttachments.every((a) => a.texture.isValid) &&
          (depth?.isValid ?? true),
      'A released Texture was used as a render target.',
    );
    final key = _MultiAttachmentFboKey([
      for (final a in colorAttachments) (a.texture, a.mipLevel, a.slice),
    ], depth);
    return _framebufferForKey(key, create);
  }

  web.WebGLFramebuffer _framebufferForKey(
    Object key,
    web.WebGLFramebuffer Function() create,
  ) {
    // Reinserting moves the entry to the end of the map's iteration order,
    // which keeps the first entry the least recently used.
    final cached = _framebufferCache.remove(key);
    if (cached != null) return _framebufferCache[key] = cached;
    if (_framebufferCache.length >= _framebufferCacheCapacity) {
      final oldest = _framebufferCache.keys.first;
      _gl.deleteFramebuffer(_framebufferCache.remove(oldest));
    }
    return _framebufferCache[key] = create();
  }

  /// Deletes the cached framebuffers that attach [texture].
  void _forgetFramebuffersOf(Texture texture) {
    _framebufferCache.removeWhere((key, fbo) {
      final matches = switch (key) {
        (Texture color, int _, int _, Texture? depth) =>
          identical(color, texture) || identical(depth, texture),
        _MultiAttachmentFboKey() => key.containsTexture(texture),
        _ => false,
      };
      if (!matches) return false;
      _gl.deleteFramebuffer(fbo);
      return true;
    });
  }

  /// Snapshot the underlying `OffscreenCanvas` into a `HostImage` for display
  /// in a Flutter widget. The canvas is resized if [width] / [height] differ
  /// from its current dimensions. Web-specific addition; not in flutter_gpu.
  Future<HostImage> snapshot({
    required int width,
    required int height,
    bool transferOwnership = false,
  }) async {
    if (_canvas.width != width) _canvas.width = width;
    if (_canvas.height != height) _canvas.height = height;
    return await webHostImages.fromTextureSource(
      _canvas as JSAny,
      width: width,
      height: height,
      transferOwnership: transferOwnership,
    );
  }

  /// Blit a single-sample [texture]'s contents onto the underlying
  /// `OffscreenCanvas`, resizing it to match. Shared by the present paths.
  void _blitTextureToCanvas(Texture texture) {
    if (texture.sampleCount != 1) {
      throw UnimplementedError(
        'Cannot present an MSAA texture directly; use its resolve texture.',
      );
    }
    if (_gl.isContextLost()) return;
    if (_canvas.width != texture.width) _canvas.width = texture.width;
    if (_canvas.height != texture.height) _canvas.height = texture.height;

    final readFbo =
        texture.webGl.externalFramebuffer ??
        _framebufferFor(
          texture,
          0,
          0,
          null,
          () => WebGlRenderPass._createFramebuffer(_gl, texture, 0, 0, null),
        );
    _gl.bindFramebuffer(web.WebGL2RenderingContext.READ_FRAMEBUFFER, readFbo);
    _gl.bindFramebuffer(web.WebGL2RenderingContext.DRAW_FRAMEBUFFER, null);
    // The blit runs outside any pass and GL keeps the last pass's scissor and
    // color mask, so a region copy (one eye of a shared target) would clip it.
    _gl.disable(web.WebGL2RenderingContext.SCISSOR_TEST);
    _gl.colorMask(true, true, true, true);
    // Flip vertically during the blit (dst Y runs height -> 0). WebGL2
    // rasterizes into FBO textures bottom-up, so the swapchain texture is
    // stored bottom-up; this flip presents it upright on the canvas. (The
    // engine's own backends store render-to-texture top-down, so flutter_scene
    // applies no Y compensation; this present-time flip is the shim absorbing
    // WebGL2's bottom-up FBO convention, equivalent to what Impeller's GLES
    // backend does in-engine.)
    _gl.blitFramebuffer(
      0,
      0,
      texture.width,
      texture.height,
      0,
      texture.height,
      texture.width,
      0,
      web.WebGL2RenderingContext.COLOR_BUFFER_BIT,
      web.WebGL2RenderingContext.NEAREST,
    );
    _gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, null);
  }

  /// Blit [texture] onto the OffscreenCanvas and transfer the result out as
  /// an `ImageBitmap`, for a consumer outside Flutter (another WebGL context,
  /// or a DOM canvas). Synchronous, like [snapshotTextureSync].
  web.ImageBitmap snapshotTextureBitmap(Texture texture) {
    _blitTextureToCanvas(texture);
    // The canvas of a lost context throws instead of handing out a frame.
    final source = _gl.isContextLost() ? _blankCanvas(texture) : _canvas;
    return source.transferToImageBitmap();
  }

  // A transparent canvas the size of [texture].
  static web.OffscreenCanvas _blankCanvas(Texture texture) =>
      web.OffscreenCanvas(texture.width, texture.height)..getContext('2d');

  /// Synchronously snapshot [texture] into a `HostImage`. Blits to the
  /// OffscreenCanvas, transfers the canvas content out as an ImageBitmap,
  /// and wraps it. `transferToImageBitmap` and `createImageFromImageBitmap`
  /// are both synchronous on CanvasKit and Skwasm, so this works inside a
  /// synchronous paint callback - which is what flutter_scene's
  /// `Texture.asHostImage()` -> `canvas.drawImageRect` path needs.
  HostImage snapshotTextureSync(Texture texture) =>
      webHostImages.fromImageBitmap(snapshotTextureBitmap(texture));

  /// Blit [texture] onto the OffscreenCanvas and return it as a `HostImage`
  /// via `createImageFromTextureSource` (async copy path).
  Future<HostImage> _presentTextureAsImage(
    Texture texture, {
    bool transferOwnership = false,
  }) async {
    _blitTextureToCanvas(texture);
    final source = _gl.isContextLost() ? _blankCanvas(texture) : _canvas;
    return await webHostImages.fromTextureSource(
      source as JSAny,
      width: texture.width,
      height: texture.height,
      transferOwnership: transferOwnership,
    );
  }
}

/// The default graphics context. Lazily initialized.
final WebGlContext webGlContext = WebGlContext._createDefault();

/// Blit [texture]'s contents onto the GpuContext's `OffscreenCanvas` and
/// return it as a `HostImage` for display in a Flutter widget. Web-only;
/// throws on native backends.
///
/// Bridge helper between offscreen-rendered Textures and Flutter widgets
/// until the swapchain / on-screen presentation story lands in Phase 5.
Future<HostImage> _presentTextureAsImage(
  Texture texture, {
  bool transferOwnership = false,
}) => webGlContext._presentTextureAsImage(
  texture,
  transferOwnership: transferOwnership,
);

/// Reads [lengthInBytes] bytes of [buffer] from [offsetInBytes] using WebGL2
/// `getBufferSubData` behind a fence sync so GPU writes settle first.
Future<Uint8List> _readBufferAsync(
  DeviceBuffer buffer, {
  int offsetInBytes = 0,
  required int lengthInBytes,
}) async {
  final glBuf = buffer.webGl;
  GpuValidation.readBuffer(
    offsetInBytes: offsetInBytes,
    lengthInBytes: lengthInBytes,
    bufferSizeInBytes: glBuf.sizeInBytes,
  );
  // WebGL2 reads from any offset, so only a debug build holds it to WebGPU's.
  assert(() {
    GpuValidation.readBufferOffset(offsetInBytes);
    return true;
  }());
  final gl = webGlContext._gl;
  if (gl.isContextLost()) {
    throw StateError('WebGL2 context was lost before buffer readback.');
  }
  final handle = glBuf._glOtherBuffer ?? glBuf._glElementBuffer;
  if (handle == null) {
    // Buffer has not been uploaded to GL yet; return staged bytes directly.
    return Uint8List.fromList(
      Uint8List.sublistView(
        glBuf._staging,
        offsetInBytes,
        offsetInBytes + lengthInBytes,
      ),
    );
  }
  final sync = gl.fenceSync(
    web.WebGL2RenderingContext.SYNC_GPU_COMMANDS_COMPLETE,
    0,
  );
  if (sync != null) {
    gl.flush();
    try {
      while (true) {
        if (gl.isContextLost()) {
          throw StateError('WebGL2 context was lost during buffer readback.');
        }
        final status = gl.clientWaitSync(sync, 0, 0);
        if (status == web.WebGL2RenderingContext.WAIT_FAILED) {
          throw StateError('WebGL2 clientWaitSync failed during readback.');
        }
        if (status != web.WebGL2RenderingContext.TIMEOUT_EXPIRED) {
          break;
        }
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      gl.deleteSync(sync);
    }
  }
  if (gl.isContextLost()) {
    throw StateError('WebGL2 context was lost during buffer readback.');
  }
  final target = glBuf._glOtherBuffer != null
      ? web.WebGL2RenderingContext.COPY_READ_BUFFER
      : web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER;
  final prev = gl.getParameter(
    target == web.WebGL2RenderingContext.COPY_READ_BUFFER
        ? web.WebGL2RenderingContext.COPY_READ_BUFFER_BINDING
        : web.WebGL2RenderingContext.ELEMENT_ARRAY_BUFFER_BINDING,
  );
  gl.bindBuffer(target, handle);
  try {
    final dst = JSUint8Array.withLength(lengthInBytes);
    gl.getBufferSubData(target, offsetInBytes, dst, 0, lengthInBytes);
    if (gl.isContextLost()) {
      throw StateError('WebGL2 context was lost during getBufferSubData.');
    }
    return Uint8List.fromList(dst.toDart);
  } finally {
    gl.bindBuffer(target, prev as web.WebGLBuffer?);
  }
}

/// Reads back one [mipLevel] and [slice] of [texture] via a temporary
/// framebuffer and `gl.readPixels`, tightly packed in the texture's native
/// [PixelFormat] layout matching WebGPU.
Future<Uint8List> _readTextureAsync(
  Texture texture, {
  int mipLevel = 0,
  int slice = 0,
}) async {
  final glTex = texture.webGl;
  GpuValidation.readTexture(
    mipLevel: mipLevel,
    mipLevelCount: glTex.mipLevelCount,
    slice: slice,
    sliceCount: glTex.sliceCount,
    sampleCount: glTex.sampleCount,
    depth: glTex.isDepthOrStencil,
  );
  final format = glTex.format;
  if (format.isCompressed ||
      format == PixelFormat.s8UInt ||
      format == PixelFormat.d24UnormS8Uint ||
      format == PixelFormat.d32FloatS8UInt) {
    throw UnsupportedError(
      'WebGL2 readTextureAsync does not support format $format.',
    );
  }
  final gl = webGlContext._gl;
  final w = (glTex.width >> mipLevel).clamp(1, glTex.width).toInt();
  final h = (glTex.height >> mipLevel).clamp(1, glTex.height).toInt();
  final pixelCount = w * h;
  final prevFbo =
      gl.getParameter(web.WebGL2RenderingContext.FRAMEBUFFER_BINDING)
          as web.WebGLFramebuffer?;
  final fbo = gl.createFramebuffer();
  if (fbo == null) {
    throw StateError('Failed to allocate temporary framebuffer for readback');
  }
  gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, fbo);
  try {
    if (glTex.textureType == TextureType.texture2DArray ||
        glTex.textureType == TextureType.texture3D) {
      gl.framebufferTextureLayer(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        web.WebGL2RenderingContext.COLOR_ATTACHMENT0,
        glTex.glTexture,
        mipLevel,
        slice,
      );
    } else {
      gl.framebufferTexture2D(
        web.WebGL2RenderingContext.FRAMEBUFFER,
        web.WebGL2RenderingContext.COLOR_ATTACHMENT0,
        glTex.glSliceTarget(slice),
        glTex.glTexture,
        mipLevel,
      );
    }
    final isFloat =
        format == PixelFormat.r16g16b16a16Float ||
        format == PixelFormat.r32Float ||
        format == PixelFormat.r32g32b32a32Float;
    if (isFloat) {
      final jsFloats = JSFloat32Array.withLength(pixelCount * 4);
      gl.readPixels(
        0,
        0,
        w,
        h,
        web.WebGL2RenderingContext.RGBA,
        web.WebGL2RenderingContext.FLOAT,
        jsFloats,
      );
      final rgba = jsFloats.toDart;
      switch (format) {
        case PixelFormat.r32g32b32a32Float:
          final out = Float32List.fromList(rgba);
          return Uint8List.view(
            out.buffer,
            out.offsetInBytes,
            out.lengthInBytes,
          );
        case PixelFormat.r32Float:
          final out = Float32List(pixelCount);
          for (var i = 0; i < pixelCount; i++) {
            out[i] = rgba[i * 4];
          }
          return Uint8List.view(
            out.buffer,
            out.offsetInBytes,
            out.lengthInBytes,
          );
        case PixelFormat.r16g16b16a16Float:
          final out = Uint16List(pixelCount * 4);
          for (var i = 0; i < pixelCount * 4; i++) {
            out[i] = floatToHalfBits(rgba[i]);
          }
          return Uint8List.view(
            out.buffer,
            out.offsetInBytes,
            out.lengthInBytes,
          );
        default:
          final out = Float32List.fromList(rgba);
          return Uint8List.view(
            out.buffer,
            out.offsetInBytes,
            out.lengthInBytes,
          );
      }
    }
    final jsPixels = JSUint8Array.withLength(pixelCount * 4);
    gl.readPixels(
      0,
      0,
      w,
      h,
      web.WebGL2RenderingContext.RGBA,
      web.WebGL2RenderingContext.UNSIGNED_BYTE,
      jsPixels,
    );
    final rgba = jsPixels.toDart;
    if (format == PixelFormat.r8UNormInt) {
      final out = Uint8List(pixelCount);
      for (var i = 0; i < pixelCount; i++) {
        out[i] = rgba[i * 4];
      }
      return out;
    }
    if (format == PixelFormat.a8UNormInt) {
      final out = Uint8List(pixelCount);
      for (var i = 0; i < pixelCount; i++) {
        out[i] = rgba[i * 4 + 3];
      }
      return out;
    }
    if (format == PixelFormat.r8g8UNormInt) {
      final out = Uint8List(pixelCount * 2);
      for (var i = 0; i < pixelCount; i++) {
        out[i * 2] = rgba[i * 4];
        out[i * 2 + 1] = rgba[i * 4 + 1];
      }
      return out;
    }
    return Uint8List.fromList(rgba);
  } finally {
    gl.bindFramebuffer(web.WebGL2RenderingContext.FRAMEBUFFER, prevFbo);
    gl.deleteFramebuffer(fbo);
  }
}

/// Writes mesh data into a buffer from [_createGeometryBuffers] (or an arena's).
/// [source] keeps its element type so the web backend can hand it to GL as-is;
/// see [DeviceBuffer.overwriteTypedData].
bool _writeGeometryData(
  DeviceBuffer buffer,
  TypedData source, {
  required int destinationOffsetInBytes,
}) => buffer.webGl.overwriteTypedData(
  source,
  destinationOffsetInBytes: destinationOffsetInBytes,
);

/// The depth-stencil format for passes that rasterize reversed depth (near
/// at 1, far at 0): float while EXT_clip_control puts clip depth in [0, 1],
/// else the context default, since under the `[-1, 1]` remap a float buffer
/// holds no more than 24 bits would.
PixelFormat get _reversedDepthStencilFormat => webGlContext.clipDepthZeroToOne
    ? PixelFormat.d32FloatS8UInt
    : webGlContext.defaultDepthStencilFormat;

/// The buffers one mesh upload needs: [vertexBytes] of vertex streams and
/// [indexBytes] of indices. On web they are two role-typed buffers, because
/// WebGL2 cannot share one buffer between the two roles and sharing one
/// [DeviceBuffer] costs a staging mirror and a second full upload.
/// [indexBaseOffset] is where the indices start inside [index].
({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
_createGeometryBuffers(int vertexBytes, int indexBytes) {
  final vertex = webGlContext.createTypedDeviceBuffer(
    vertexBytes,
    index: false,
  );
  return (
    vertex: vertex,
    // Non-indexed geometry never binds an index buffer; do not allocate one.
    index: indexBytes == 0
        ? vertex
        : webGlContext.createTypedDeviceBuffer(indexBytes, index: true),
    indexBaseOffset: 0,
  );
}

/// `EXT_clip_control`, which sets the clip-space origin and depth range.
extension type _ExtClipControl._(JSObject _) implements JSObject {
  external void clipControlEXT(int origin, int depth);
}

/// A cached VAO and the `(buffer id, offset)` each instance slot points at.
final class _CachedVao {
  _CachedVao(this.vao);

  final web.WebGLVertexArrayObject vao;
  final Map<int, (int, int)> _instanceBindings = {};

  bool matchesInstanceBinding(int slot, BufferView view) {
    final buffer = view.buffer.webGl;
    if (!buffer._valid || buffer._glOtherBuffer == null) return false;
    final previous = _instanceBindings[slot];
    return previous != null &&
        previous.$1 == buffer._id &&
        previous.$2 == view.offsetInBytes;
  }

  void recordInstanceBinding(int slot, BufferView view) {
    _instanceBindings[slot] = (view.buffer.webGl._id, view.offsetInBytes);
  }
}

/// Framebuffer cache key for multi-color-attachment (MRT) render targets.
final class _MultiAttachmentFboKey {
  _MultiAttachmentFboKey(this.colors, this.depth)
    : hashCode = Object.hash(Object.hashAll(colors), depth);

  final List<(Texture, int, int)> colors;
  final Texture? depth;

  @override
  final int hashCode;

  bool containsTexture(Texture texture) {
    if (identical(depth, texture)) return true;
    for (final (color, _, _) in colors) {
      if (identical(color, texture)) return true;
    }
    return false;
  }

  @override
  bool operator ==(Object other) {
    if (other is! _MultiAttachmentFboKey ||
        other.hashCode != hashCode ||
        !identical(other.depth, depth) ||
        other.colors.length != colors.length) {
      return false;
    }
    for (var i = 0; i < colors.length; i++) {
      final a = colors[i];
      final b = other.colors[i];
      if (!identical(a.$1, b.$1) || a.$2 != b.$2 || a.$3 != b.$3) {
        return false;
      }
    }
    return true;
  }
}
