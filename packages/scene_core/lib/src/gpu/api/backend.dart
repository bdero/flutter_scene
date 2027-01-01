part of '_gpu.dart';

// The GPU interface as backend-neutral classes, and the entry points that
// forward to the active backend. The members are exactly what flutter_scene
// calls, so a backend is complete when these are.

/// Builds against the WebGPU backend instead of WebGL2.
///
/// Const, so the backend left out is tree-shaken. A conditional import cannot
/// make this choice: the web compilers ignore environment tests in import
/// conditions.
///
/// The smallest build: one backend's code and nothing to decide when the
/// page starts. [selectWebBackendAtRuntime] is the build that carries both.
const bool useWebGpuBackend = bool.fromEnvironment('flutter_scene.webgpu');

/// Builds with both web backends and picks one when the page starts
/// (`--dart-define=flutter_scene.web_backend=auto`): WebGPU where the
/// browser hands out an adapter and the device comes up, WebGL2 otherwise.
///
/// Each backend is a deferred library, so a page fetches the code of the one
/// it runs. The build needs the WGSL the WebGPU backend loads as well as the
/// GLSL. Nothing may touch the GPU before [initializeGpuBackend] completes,
/// which is where the choice is made.
const bool selectWebBackendAtRuntime =
    String.fromEnvironment('flutter_scene.web_backend') == 'auto';

/// Everything a backend provides beyond its resource classes.
abstract base class GpuBackend {
  /// Readies the backend; WebGPU acquires its device here. Must complete
  /// before [context] is read.
  Future<void> initialize();

  /// Whether [initialize] has completed and capability getters like
  /// [supportsCompute] reflect the real device.
  bool get isInitialized => true;

  /// Whether GPU commands run while a pass is encoded, as WebGL2's do, and
  /// not when its command buffer is submitted.
  bool get executesImmediately => false;

  /// What [gpuBackendName] reports for this backend.
  String get name => 'custom';

  GpuContext get context;
  GpuHost get host;

  Texture textureFromImage(GpuContext gpuContext, HostImage image);

  /// Whether the active context creates 3D volumetric textures.
  bool get supportsTexture3D => true;

  Future<ShaderLibrary?> loadShaderLibraryAsync(String assetName);
  Future<ShaderLibrary?> loadShaderLibraryFromBytesAsync(ByteData bytes);
  Future<void> reinitializeShaderLibraryAsync(String assetKey);
  Future<String?> reinitializeShaderLibraryFromBytesAsync(
    ShaderLibrary library,
    ByteData bytes,
  );
  ShaderLibrary compileShaderLibraryInline(
    Map<String, ({String source, ShaderStage stage})> shaders,
  );

  Future<Texture?> createTextureFromEncodedImage(
    Uint8List encoded, {
    MipContent content = MipContent.color,
    bool mipmaps = true,
    int? maxMipLevels,
    int? maxSize,
  });

  /// Uploads [image] directly into a new RGBA8 straight-alpha GPU texture when
  /// this backend can upload [image] without a CPU readback (browser
  /// `ImageBitmap` / canvas on WebGL2 and WebGPU).
  ///
  /// Returns null when the backend has no direct path for [image]. When
  /// [generateMipmaps] is true, builds the mip chain immediately on the GPU
  /// with [content]; when false and [mipLevelCount] > 1, allocates the mip
  /// chain for the caller to populate (for example at frame time via
  /// `generateTextureMipmaps`). [opaque] says every pixel has alpha 1, which
  /// lets a backend skip work that only matters for translucent pixels.
  Future<Texture?> uploadHostImage(
    HostImage image, {
    int mipLevelCount = 1,
    bool generateMipmaps = false,
    MipContent content = MipContent.color,
    bool enableRenderTargetUsage = true,
    bool opaque = false,
  }) async => null;

  Future<HostImage> presentTextureAsImage(
    Texture texture, {
    bool transferOwnership = false,
  });
  PixelFormat get reversedDepthStencilFormat;
  ({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
  createGeometryBuffers(int vertexBytes, int indexBytes);
  bool writeGeometryData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  });

  DeviceBuffer createStorageDeviceBuffer(
    StorageMode storageMode,
    int sizeInBytes,
  ) => context.createDeviceBuffer(storageMode, sizeInBytes);

  bool writeStorageData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) => writeGeometryData(
    buffer,
    source,
    destinationOffsetInBytes: destinationOffsetInBytes,
  );

  /// Releases resources tracked for an abandoned [commandBuffer] that will
  /// never be submitted (for example after a pass throws).
  void discardCommandBuffer(CommandBuffer commandBuffer) {}

  Surface createSurface({required int width, required int height});

  /// See the top-level [isPipelineReady]. True by default, for a backend that
  /// cannot tell.
  bool isPipelineReady(RenderPipeline pipeline) => true;

  /// See the top-level [pipelineBuildsInDraw].
  int get pipelineBuildsInDraw => 0;

  /// See the top-level [pipelineBuildsOffFrame].
  int get pipelineBuildsOffFrame => 0;

  /// Whether this backend runs compute shaders. A backend without compute
  /// leaves the compute members below throwing.
  bool get supportsCompute => false;

  GpuComputeLimits get computeLimits => GpuComputeLimits.none;

  GpuComputePipeline createComputePipeline(Shader computeShader) =>
      _noCompute();

  GpuComputePass createComputePass(CommandBuffer commandBuffer) => _noCompute();

  GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) =>
      _noCompute();

  bool get supportsStorageTextures => false;

  bool get supportsRenderStorageBuffers => false;

  void bindRenderPassStorageBuffer(
    RenderPass pass,
    GpuStorageBufferSlot slot,
    BufferView bufferView,
  ) => _noCompute();

  bool get supportsIndirectDraw => false;
  bool get supportsIndirectDispatch => false;
  bool get supportsBufferReadback => false;
  bool get supportsTextureReadback => false;

  void drawIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) => _noCompute();

  void drawIndexedIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) => _noCompute();

  Future<Uint8List> readBufferAsync(
    DeviceBuffer buffer, {
    int offsetInBytes = 0,
    required int lengthInBytes,
  }) => _noCompute();

  Future<Uint8List> readTextureAsync(
    Texture texture, {
    int mipLevel = 0,
    int slice = 0,
  }) => _noCompute();

  static Never _noCompute() => throw UnsupportedError(
    'Compute is unsupported on this backend; WebGL2 has none. Check '
    'supportsCompute first.',
  );
}

GpuBackend? _installedBackend;

// A browser's backends come with the engine, so they create themselves. On
// every other platform the host installs one.
GpuBackend get _backend => _installedBackend ??= selectWebBackendAtRuntime
    ? throw StateError(
        'This build picks its GPU backend when the page starts, and nothing '
        'has picked one yet. Await Scene.preload() (or '
        'Scene.initializeStaticResources()) before creating GPU resources.',
      )
    : createPlatformGpuBackend();

/// Whether a GPU backend is in place, either installed by the host or built
/// in to this platform.
bool get isGpuBackendInstalled =>
    _installedBackend != null || hasBuiltInGpuBackend;

/// Makes [backend] the one the engine draws through. A host calls this at
/// startup, before the engine creates a GPU resource.
void installGpuBackend(GpuBackend backend) => _installedBackend = backend;

/// Readies the selected backend. `Scene.initializeStaticResources` awaits it
/// before anything touches [gpuContext].
///
/// A build that picks its web backend at run time
/// ([selectWebBackendAtRuntime]) does so here, on the first call.
Future<void> initializeGpuBackend() {
  if (_awaitsBackendChoice) {
    // Each candidate is installed while it starts, since a backend reaches
    // the entry points here as it does, and taken back out if it fails.
    return _selectingBackend ??=
        selectPlatformGpuBackend((backend) => _installedBackend = backend).then(
          (_) => _selectingBackend = null,
          onError: (Object error, StackTrace stack) {
            // A later call may retry, as Scene.initializeStaticResources
            // does.
            _installedBackend = null;
            _selectingBackend = null;
            Error.throwWithStackTrace(error, stack);
          },
        );
  }
  return _backend.initialize();
}

Future<void>? _selectingBackend;

// Whether this build picks its backend at run time and has yet to settle on
// one. An entry point that is asynchronous anyway waits for the choice,
// since a first candidate may give way to another.
bool get _awaitsBackendChoice =>
    selectWebBackendAtRuntime &&
    (_selectingBackend != null || _installedBackend == null);

/// Whether the selected backend has finished initializing. False before a
/// build that picks its backend at run time has picked.
bool get isGpuBackendInitialized =>
    _awaitsBackendChoice ? false : _backend.isInitialized;

/// Whether the active backend runs GPU commands while a pass is encoded
/// ([GpuBackend.executesImmediately]).
bool get gpuExecutesImmediately => _backend.executesImmediately;

/// The backend the engine draws through: `webgl2` or `webgpu` on the web,
/// and `impeller` under Flutter everywhere else.
///
/// Says which one a web build that picks its backend when the page starts
/// (`--dart-define=flutter_scene.web_backend=auto`) ended up on. Read it
/// once `Scene.preload` or `Scene.initializeStaticResources` has completed.
///
/// {@category Rendering}
String get gpuBackendName => _backend.name;

/// The active backend's context.
GpuContext get gpuContext => _backend.context;

/// The active backend's host integration.
GpuHost get gpuHost => _backend.host;

/// The active context's texture size limits.
///
/// {@category Rendering}
GpuTextureLimits get textureLimits => GpuTextureLimits(
  maxSize2D: gpuContext.maxTextureSize,
  maxArrayLayers: supportsTextureArrays ? gpuContext.maxTextureArrayLayers : 0,
  maxSize3D: supportsTexture3D ? gpuContext.maxTexture3DSize : 0,
);

/// Whether the active context creates 2D-array textures.
bool get supportsTextureArrays => gpuContext.doesSupportTextureArrays;

/// Whether the active context samples textures of [format], so an app can
/// choose between compressed and encoded assets before loading either.
/// Check optional 16-bit formats and block compression on the active device.
///
/// {@category Rendering}
bool supportsTextureFormat(PixelFormat format) =>
    gpuContext.supportsTextureFormat(format);

/// Whether a sample-only 16-bit format supports linear filtering.
/// A device may only support nearest sampling for a given format.
bool supports16BitTextureLinearFiltering(PixelFormat format) =>
    gpuContext.supports16BitTextureLinearFiltering(format);

/// A [width] x [height] 2D-array texture of [layerCount] layers.
Texture createTexture2DArray(
  StorageMode storageMode,
  int width,
  int height,
  int layerCount, {
  PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  int mipLevelCount = 1,
}) => gpuContext.createTexture(
  storageMode,
  width,
  height,
  format: format,
  textureType: TextureType.texture2DArray,
  enableRenderTargetUsage: false,
  mipLevelCount: mipLevelCount,
  layerCount: layerCount,
);

/// Whether [texture] is a 2D-array texture.
bool isTexture2DArray(Texture texture) =>
    texture.textureType == TextureType.texture2DArray;

/// The layers of a 2D-array [texture], or 1 for every other kind.
int textureLayerCount(Texture texture) => texture.layerCount;

/// Whether the active context creates 3D volumetric textures.
bool get supportsTexture3D => _backend.supportsTexture3D;

/// Creates a [width] x [height] x [depth] 3D volumetric texture.
Texture createTexture3D(
  StorageMode storageMode,
  int width,
  int height,
  int depth, {
  PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  bool enableShaderWriteUsage = false,
}) => gpuContext.createTexture(
  storageMode,
  width,
  height,
  format: format,
  textureType: TextureType.texture3D,
  enableRenderTargetUsage: false,
  enableShaderWriteUsage: enableShaderWriteUsage,
  layerCount: depth,
);

/// Whether [texture] is a 3D volumetric texture.
bool isTexture3D(Texture texture) =>
    texture.textureType == TextureType.texture3D;

/// The depth slices of a 3D [texture], or 1 for every other kind.
int textureDepth(Texture texture) =>
    texture.textureType == TextureType.texture3D ? texture.layerCount : 1;

abstract base class GpuContext {
  PixelFormat get defaultColorFormat;
  PixelFormat get defaultStencilFormat;
  PixelFormat get defaultDepthStencilFormat;
  int get minimumUniformByteAlignment;
  bool get doesSupportOffscreenMSAA;
  bool get doesSupportFramebufferRenderMipmap;
  bool get doesSupportManuallyMippedTextures;
  bool get doesSupportTextureArrays;

  /// A side a 2D texture can have, the longest where the backend reports it.
  /// A backend that has to find it by trying answers no more than 8192, and
  /// rounds a smaller limit down to a multiple of 256.
  int get maxTextureSize;

  /// The 2D side [validateTextureSize] enforces, or null to leave an oversize
  /// texture to the driver. Not [maxTextureSize] where that is a fallback or
  /// was found by trying.
  int? get enforcedMaxTextureSize => null;

  /// The most layers a 2D-array texture can have, 0 without array textures,
  /// or null where the backend does not report it.
  int? get maxTextureArrayLayers => null;

  /// The longest side a 3D texture can have, 0 without 3D textures, or null
  /// where the backend does not report it.
  int? get maxTexture3DSize => null;

  /// Check known allocation limits before calling the driver. Volumes have
  /// a separate limit on all three axes. Their Z extent travels through the
  /// shared interface as [layerCount].
  void validateTextureSize(
    int width,
    int height,
    TextureType? type,
    int layerCount,
  ) {
    void check(int value, int? limit, String name) {
      if (value < 1 || (limit != null && value > limit)) {
        throw RangeError.range(value, 1, limit, name);
      }
    }

    final volume = type == TextureType.texture3D;
    if (volume || type == TextureType.texture2DArray) {
      final limit = volume ? maxTexture3DSize : maxTextureArrayLayers;
      if (limit == 0) {
        throw UnsupportedError('This device does not support $type.');
      }
      check(layerCount, limit, volume ? 'depth' : 'layerCount');
      if (volume) {
        check(width, limit, 'width');
        check(height, limit, 'height');
        return;
      }
    }
    final side = enforcedMaxTextureSize;
    check(width, side, 'width');
    check(height, side, 'height');
  }

  DeviceBuffer createDeviceBuffer(StorageMode storageMode, int sizeInBytes);
  DeviceBuffer createDeviceBufferWithCopy(ByteData data);
  HostBuffer createHostBuffer({
    int blockLengthInBytes = HostBuffer.kDefaultBlockLengthInBytes,
  });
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
  });
  bool supportsTextureCompression(TextureCompressionFamily family);

  /// Whether textures of [format] can be created and sampled. A compressed
  /// format follows its family; a backend that uploads only part of a family
  /// narrows it.
  bool supportsTextureFormat(PixelFormat format) {
    if (format.is16BitDataFormat) return false;
    final family = format.compressionFamily;
    return family == null || supportsTextureCompression(family);
  }

  /// Backends opt in separately for each filterable 16-bit format.
  bool supports16BitTextureLinearFiltering(PixelFormat format) => false;

  /// Enforce the portable subset before asking a driver to allocate.
  void validate16BitTexture(
    PixelFormat format,
    StorageMode storageMode, {
    required int sampleCount,
    required bool enableRenderTargetUsage,
    required bool enableShaderReadUsage,
    required bool enableShaderWriteUsage,
  }) {
    if (!format.is16BitDataFormat) return;
    if (sampleCount != 1 ||
        enableRenderTargetUsage ||
        !enableShaderReadUsage ||
        enableShaderWriteUsage ||
        storageMode == StorageMode.deviceTransient) {
      throw ArgumentError(
        '$format requires a single-sample, sample-only texture.',
      );
    }
    if (!supportsTextureFormat(format)) {
      throw UnsupportedError('This device cannot sample $format.');
    }
  }

  /// Creates a surface whose presented frames Flutter draws as a `HostImage`.
  GpuImageSurface createImageSurface(
    int width,
    int height, {
    PixelFormat? format,
  }) => GpuImageSurface._(this, width, height, format ?? defaultColorFormat);
  CommandBuffer createCommandBuffer();
  RenderPipeline createRenderPipeline(
    Shader vertexShader,
    Shader fragmentShader, {
    VertexLayout? vertexLayout,
  });
}

abstract base class DeviceBuffer {
  StorageMode get storageMode;
  int get sizeInBytes;
  bool get isValid;
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0});
  void flush({int offsetInBytes = 0, int lengthInBytes = -1});

  /// Asks for the writes that follow to survive a lost graphics context. For
  /// data written once. Does nothing on a backend that cannot lose one.
  void retainContents() {}

  /// Writes this buffer again on a restored context, for an owner that keeps
  /// the data itself.
  void Function()? restoreContents;
}

abstract base class HostBuffer {
  static const int kDefaultBlockLengthInBytes = 1024000;
  int get blockLengthInBytes;
  int get frameCount;
  BufferView emplace(ByteData bytes);
  void reset();
}

abstract base class Texture {
  Texture();

  factory Texture.fromImage(GpuContext gpuContext, HostImage image) =>
      _backend.textureFromImage(gpuContext, image);

  /// The mip count the engine requests for a full chain.
  static int fullMipCount(int width, int height) {
    if (width < 1 || height < 1) return 1;
    final smallest = width < height ? width : height;
    final count = smallest.bitLength - 1;
    return count > 0 ? count : 1;
  }

  StorageMode get storageMode;
  PixelFormat get format;
  int get width;
  int get height;
  int get sampleCount;
  TextureType get textureType;
  bool get enableRenderTargetUsage;
  bool get enableShaderReadUsage;
  bool get enableShaderWriteUsage;
  int get mipLevelCount;

  /// The layers of a [TextureType.texture2DArray]; 1 for every other type.
  int get layerCount;
  bool get isValid;

  /// The slices [overwrite] addresses: 6 cube faces or the layers of an
  /// array.
  int get sliceCount;
  int get bytesPerTexel;
  int getMipLevelSizeInBytes(int mipLevel);
  int getBaseMipLevelSizeInBytes();
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0});
  HostImage asHostImage();

  /// Fills this texture again on a restored context, for contents the backend
  /// does not keep (drawn on the GPU, or rewritten at run time).
  void Function()? restoreContents;
}

abstract base class UniformSlot {
  Shader get shader;
  String get uniformName;
  int? get sizeInBytes;
  int? getMemberOffsetInBytes(String memberName);
}

abstract base class Shader {
  ShaderStage get stage;
  UniformSlot getUniformSlot(String uniformName);
}

abstract base class RenderPipeline {
  Shader get vertexShader;
  Shader get fragmentShader;
}

/// Called before a backend submits part of a logical command buffer early.
/// Staged writes must reach the device before that pass can read them. The
/// logical submit still owns completion and the lifetime of its buffers. The
/// renderer's submission tracker installs it.
///
/// TODO(flutter-gpu-pass-ending): drop with the split once the engine floor
/// is Flutter 3.53.
void Function()? beforeCommandBufferSplit;

abstract base class CommandBuffer {
  RenderPass createRenderPass(RenderTarget renderTarget);

  /// Copies tightly packed texels from [source] into [destination], after
  /// every pass recorded before it. Fill [source] first, since a backend may
  /// copy as this is called.
  void copyBufferToTexture(BufferView source, TextureRegion destination);
  void submit({CompletionCallback? completionCallback});
}

abstract base class RenderPass {
  void bindPipeline(RenderPipeline pipeline);
  void bindVertexBuffer(BufferView bufferView, {int slot = 0});
  void bindIndexBuffer(BufferView bufferView, IndexType indexType);
  void bindUniform(UniformSlot slot, BufferView bufferView);
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  });
  void clearBindings();
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0});
  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  });
  void setDepthWriteEnable(bool enable);
  void setDepthCompareOperation(CompareFunction compareFunction);
  void setStencilReference(int referenceValue);
  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  });
  void setCullMode(CullMode cullMode);
  void setPolygonMode(PolygonMode polygonMode);
  void setPrimitiveType(PrimitiveType primitiveType);
  void setWindingOrder(WindingOrder windingOrder);
  void setScissor(Scissor scissor);
  void setViewport(Viewport viewport);
  void draw(int vertexCount, {int instanceCount = 1});
  void drawIndexed(int indexCount, {int instanceCount = 1});
}

abstract base class ShaderLibrary {
  /// Loads the shader bundle at [assetName]. Same as
  /// [loadShaderLibraryAsync].
  static Future<ShaderLibrary?> fromAsset(String assetName) =>
      loadShaderLibraryAsync(assetName);

  /// Loads a shader bundle from [bytes]. Same as
  /// [loadShaderLibraryFromBytesAsync].
  static Future<ShaderLibrary?> fromBytes(ByteData bytes) =>
      loadShaderLibraryFromBytesAsync(bytes);

  /// Mirrors flutter_gpu's in-place hot reload. Fires the asynchronous
  /// recompile and returns; await [reinitializeShaderLibraryAsync] when
  /// ordering matters.
  static void reinitialize(String assetKey) {
    unawaited(reinitializeShaderLibraryAsync(assetKey));
  }

  Shader? operator [](String shaderName);
}

/// An offscreen drawing surface whose frames reach Flutter as images.
abstract base class Surface {
  Surface.base();

  factory Surface({required int width, required int height}) =>
      _backend.createSurface(width: width, height: height);

  int get width;
  int get height;
  abstract bool isLost;
  abstract void Function()? onContextLost;
  abstract void Function()? onContextRestored;
  void clearToColor(double r, double g, double b, double a);
  FutureOr<HostImage> snapshot({bool transferOwnership = false});
  bool forceContextLoss();
  bool forceContextRestore();
  void dispose();
}

/// The active backend's integration with the Flutter host.
abstract base class GpuHost {
  const GpuHost();

  GpuCapabilities get capabilities;

  /// Whether the display reports a range past standard white, so extended
  /// range output has something to show. False where it cannot be asked.
  bool get displayHasExtendedRange => false;

  /// Hands [texture] to the host as an image it can draw.
  HostImage textureToImage(Texture texture);

  /// Another handle on [image], to be disposed separately.
  HostImage cloneImage(HostImage image);

  /// Frees [image].
  void disposeImage(HostImage image);

  /// The pixels of [image] in [format], or null when the host cannot read
  /// them.
  Future<ByteData?> readImage(
    HostImage image, {
    HostImageFormat format = HostImageFormat.rawRgba,
  });

  /// The size of [image] in pixels.
  (int width, int height) imageSize(HostImage image);

  /// Wraps a Flutter-rendered [image]'s backing texture, or null when this
  /// backend cannot adopt it.
  Texture? imageToTexture(HostImage image);

  /// Presents [texture] through the backend's own offscreen canvas path.
  Future<HostImage> present(Texture texture, {bool transferOwnership = false});

  /// Frees [texture]'s GPU memory now instead of when it is collected.
  ///
  /// [texture] must not be used again. Work already submitted is unaffected.
  void releaseTexture(Texture texture);

  /// Frees [buffer]'s GPU memory now instead of when it is collected.
  ///
  /// [buffer] must not be used again. Work already submitted is unaffected.
  void releaseBuffer(DeviceBuffer buffer);

  /// The platform graphics context behind this backend (the
  /// `WebGL2RenderingContext` on WebGL2), for a runtime that must bind it.
  Object? get nativeGraphicsContext;

  /// A snapshot of [texture] as a platform image another graphics context can
  /// consume (an `ImageBitmap` on the web), or null where the backend has no
  /// such object.
  Object? textureToPlatformImage(Texture texture);

  /// Shows [texture] on [canvas], an `HTMLCanvasElement` outside Flutter's
  /// own canvas, upright and at the texture's size.
  ///
  /// A half-float texture is shown in extended range where
  /// [GpuCapabilities.extendedRangeCanvas] holds. A canvas keeps the way its
  /// first frame was shown, so one that started in standard range shows a
  /// later float frame clipped to it.
  void presentToCanvas(Texture texture, Object canvas);

  /// Wraps a platform color target this backend can draw into but did not
  /// allocate. See [GpuCapabilities.externalColorTargets].
  Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  });

  /// Wraps a texture made by the library this backend draws with (a
  /// `package:flutter_gpu` `Texture` on native), sharing its storage.
  Texture adoptBackendTexture(Object backendTexture) => throw UnsupportedError(
    'This backend cannot adopt a texture it did not create.',
  );

  /// The object [texture] wraps in the library this backend draws with (a
  /// `package:flutter_gpu` `Texture` on native), or null where there is none
  /// to hand out.
  Object? backendTextureOf(Texture texture) => null;
}

Future<ShaderLibrary?> loadShaderLibraryAsync(String assetName) =>
    _awaitsBackendChoice
    ? initializeGpuBackend().then(
        (_) => _backend.loadShaderLibraryAsync(assetName),
      )
    : _backend.loadShaderLibraryAsync(assetName);

Future<ShaderLibrary?> loadShaderLibraryFromBytesAsync(ByteData bytes) =>
    _awaitsBackendChoice
    ? initializeGpuBackend().then(
        (_) => _backend.loadShaderLibraryFromBytesAsync(bytes),
      )
    : _backend.loadShaderLibraryFromBytesAsync(bytes);

Future<void> reinitializeShaderLibraryAsync(String assetKey) =>
    _awaitsBackendChoice
    ? initializeGpuBackend().then(
        (_) => _backend.reinitializeShaderLibraryAsync(assetKey),
      )
    : _backend.reinitializeShaderLibraryAsync(assetKey);

Future<String?> reinitializeShaderLibraryFromBytesAsync(
  ShaderLibrary library,
  ByteData bytes,
) => _backend.reinitializeShaderLibraryFromBytesAsync(library, bytes);

ShaderLibrary compileShaderLibraryInline(
  Map<String, ({String source, ShaderStage stage})> shaders,
) => _backend.compileShaderLibraryInline(shaders);

Future<Texture?> createTextureFromEncodedImage(
  Uint8List encoded, {
  MipContent content = MipContent.color,
  bool mipmaps = true,
  int? maxMipLevels,
  int? maxSize,
}) => _backend.createTextureFromEncodedImage(
  encoded,
  content: content,
  mipmaps: mipmaps,
  maxMipLevels: maxMipLevels,
  maxSize: maxSize,
);

/// Uploads [image] directly into a new RGBA8 straight-alpha GPU texture when
/// the active backend supports direct host-image upload without CPU readback,
/// or returns null otherwise.
Future<Texture?> uploadHostImage(
  HostImage image, {
  int mipLevelCount = 1,
  bool generateMipmaps = false,
  MipContent content = MipContent.color,
  bool enableRenderTargetUsage = true,
  bool opaque = false,
}) => _backend.uploadHostImage(
  image,
  mipLevelCount: mipLevelCount,
  generateMipmaps: generateMipmaps,
  content: content,
  enableRenderTargetUsage: enableRenderTargetUsage,
  opaque: opaque,
);

Future<HostImage> presentTextureAsImage(
  Texture texture, {
  bool transferOwnership = false,
}) => _backend.presentTextureAsImage(
  texture,
  transferOwnership: transferOwnership,
);

PixelFormat get reversedDepthStencilFormat =>
    _backend.reversedDepthStencilFormat;

({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
createGeometryBuffers(int vertexBytes, int indexBytes) =>
    _backend.createGeometryBuffers(vertexBytes, indexBytes);

bool writeGeometryData(
  DeviceBuffer buffer,
  TypedData source, {
  required int destinationOffsetInBytes,
}) => _backend.writeGeometryData(
  buffer,
  source,
  destinationOffsetInBytes: destinationOffsetInBytes,
);

DeviceBuffer createStorageDeviceBuffer(
  StorageMode storageMode,
  int sizeInBytes,
) => _backend.createStorageDeviceBuffer(storageMode, sizeInBytes);

bool writeStorageData(
  DeviceBuffer buffer,
  TypedData source, {
  required int destinationOffsetInBytes,
}) => _backend.writeStorageData(
  buffer,
  source,
  destinationOffsetInBytes: destinationOffsetInBytes,
);

/// Notifies the backend that [commandBuffer] is being discarded without
/// submission (for example after an error mid-frame).
void discardCommandBuffer(CommandBuffer commandBuffer) =>
    _backend.discardCommandBuffer(commandBuffer);

/// Whether [pipeline] is built, so its first draw will not wait on a shader
/// compile. On WebGL2 with `KHR_parallel_shader_compile` this polls the
/// program's link, and on WebGPU it is false while a build a draw put off
/// (see [deferUnbuiltPipelines]) is running. Elsewhere it is always true.
bool isPipelineReady(RenderPipeline pipeline) =>
    _backend.isPipelineReady(pipeline);

/// How many pipelines the backend has built inside a draw, each of which
/// stalled its frame for the build. Zero on a backend that cannot tell.
int get pipelineBuildsInDraw => _backend.pipelineBuildsInDraw;

/// How many pipelines the backend has built off the frame for draws that
/// were put off (see [deferUnbuiltPipelines]).
int get pipelineBuildsOffFrame => _backend.pipelineBuildsOffFrame;

/// While true, a draw whose pipeline the backend has yet to build may start
/// the build off the frame and throw [PipelinePending] in place of drawing.
///
/// Set only around a draw the caller can skip and draw again in a later
/// frame. A backend that cannot build a pipeline off the frame ignores it and
/// builds inside the draw as usual. Until the build finishes,
/// [isPipelineReady] is false for the pipeline.
bool deferUnbuiltPipelines = false;

/// Thrown from a draw the backend put off because its pipeline is still
/// building (see [deferUnbuiltPipelines]), before anything is encoded.
final class PipelinePending implements Exception {
  const PipelinePending();

  @override
  String toString() => 'The pipeline for this draw is still building.';
}

/// Whether the active backend runs compute shaders. WebGL2 never does. WebGPU
/// does once [initializeGpuBackend] completes, unless the build's shader
/// bundles cannot describe compute.
bool get supportsCompute => _backend.supportsCompute;

/// The active backend's compute limits.
GpuComputeLimits get computeLimits => _backend.computeLimits;

/// A pipeline that runs [computeShader]. Check [supportsCompute] first.
GpuComputePipeline createComputePipeline(Shader computeShader) =>
    _backend.createComputePipeline(computeShader);

/// Begins a compute pass on [commandBuffer], ending its open pass.
GpuComputePass createComputePass(CommandBuffer commandBuffer) =>
    _backend.createComputePass(commandBuffer);

/// The storage buffer whose block is named [name] in [shader].
GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) =>
    _backend.getStorageBufferSlot(shader, name);

/// Whether compute shaders can write directly to storage textures.
bool get supportsStorageTextures => _backend.supportsStorageTextures;

/// Whether render passes can bind read-only storage buffers to vertex/fragment
/// shaders.
bool get supportsRenderStorageBuffers => _backend.supportsRenderStorageBuffers;

/// Binds a read-only storage buffer to [pass] for a vertex/fragment shader.
void bindRenderPassStorageBuffer(
  RenderPass pass,
  GpuStorageBufferSlot slot,
  BufferView bufferView,
) => _backend.bindRenderPassStorageBuffer(pass, slot, bufferView);

/// Whether render passes support GPU-driven indirect draws.
bool get supportsIndirectDraw => _backend.supportsIndirectDraw;

/// Whether compute passes support GPU-driven indirect dispatch.
bool get supportsIndirectDispatch => _backend.supportsIndirectDispatch;

/// Whether GPU buffers can be read back asynchronously into CPU memory.
bool get supportsBufferReadback => _backend.supportsBufferReadback;

/// Whether GPU textures can be read back asynchronously into CPU memory.
bool get supportsTextureReadback => _backend.supportsTextureReadback;

/// Encodes a non-indexed indirect draw reading a 16-byte `DrawIndirectArgs`
/// struct from [indirectBuffer] at [offsetInBytes].
void drawIndirectPass(
  RenderPass pass,
  DeviceBuffer indirectBuffer, {
  int offsetInBytes = 0,
}) => _backend.drawIndirectPass(
  pass,
  indirectBuffer,
  offsetInBytes: offsetInBytes,
);

/// Encodes an indexed indirect draw reading a 20-byte
/// `DrawIndexedIndirectArgs` struct from [indirectBuffer] at [offsetInBytes].
void drawIndexedIndirectPass(
  RenderPass pass,
  DeviceBuffer indirectBuffer, {
  int offsetInBytes = 0,
}) => _backend.drawIndexedIndirectPass(
  pass,
  indirectBuffer,
  offsetInBytes: offsetInBytes,
);

/// Asynchronously reads [lengthInBytes] bytes from [buffer] starting at
/// [offsetInBytes].
Future<Uint8List> readBufferAsync(
  DeviceBuffer buffer, {
  int offsetInBytes = 0,
  required int lengthInBytes,
}) => _backend.readBufferAsync(
  buffer,
  offsetInBytes: offsetInBytes,
  lengthInBytes: lengthInBytes,
);

/// Asynchronously reads one [mipLevel] and [slice] of [texture].
Future<Uint8List> readTextureAsync(
  Texture texture, {
  int mipLevel = 0,
  int slice = 0,
}) => _backend.readTextureAsync(texture, mipLevel: mipLevel, slice: slice);

/// A compute pipeline built from one compute shader.
abstract base class GpuComputePipeline {
  Shader get shader;
}

/// A storage buffer a compute shader declares.
abstract base class GpuStorageBufferSlot {
  Shader get shader;
  String get storageBufferName;

  /// The block size, counting a trailing runtime-sized array as empty.
  int get sizeInBytes;

  /// The stride of the block's trailing runtime-sized array, or 0.
  int get runtimeArrayStrideInBytes;
}

/// A pass that dispatches compute shaders. Bindings persist across
/// dispatches, and each dispatch sees every earlier write.
abstract base class GpuComputePass {
  void bindPipeline(GpuComputePipeline pipeline);
  void bindStorageBuffer(GpuStorageBufferSlot slot, BufferView bufferView);
  void bindUniform(UniformSlot slot, BufferView bufferView);
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  });
  void bindStorageTexture(
    UniformSlot slot,
    Texture texture, {
    int mipLevel = 0,
  });
  void clearBindings();

  /// Dispatches workgroups, not invocations.
  void dispatch(
    int workgroupCountX, [
    int workgroupCountY = 1,
    int workgroupCountZ = 1,
  ]);

  /// Dispatches workgroups using a 12-byte `DispatchIndirectArgs` struct in
  /// [indirectBuffer] at [offsetInBytes].
  void dispatchIndirect(DeviceBuffer indirectBuffer, {int offsetInBytes = 0});
  void end();
}
