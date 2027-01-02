/// The native GPU backend. It implements scene_core's internal GPU interface
/// by encoding each command buffer as a word stream a graphics shim runs.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io' show Platform, exit, stderr;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:scene_input/scene_input.dart';
// The backend implements the engine's internal seam, as flutter_scene does.
import 'package:scene3d/scene.dart' show Scene;
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/view_presenter.dart';
// ignore: implementation_imports
import 'package:scene_core/src/generated_assets/generated_asset_fetch.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/shared/compiled_shaders.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/shared/shader_library_sources.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

import 'ffi.dart';
import 'key_map.g.dart';
import 'native_image.dart';
import 'spirv.dart';
import 'stream.dart';

part 'backend_commands.dart';
part 'backend_input.dart';
part 'backend_resources.dart';
part 'backend_shaders.dart';
part 'backend_window.dart';

const int _errorCapacity = 1024;

/// The shim's device, with the callbacks the GPU's threads post back
/// through.
final class NativeDevice {
  NativeDevice._(this.handle) : _api = snApi() {
    _completion = NativeCallable<NativeCompletion>.listener(_onCompletion)
      ..keepIsolateAlive = false;
    _readback = NativeCallable<NativeReadback>.listener(_onReadback)
      ..keepIsolateAlive = false;
  }

  /// Opens the default device. Throws when the machine has none.
  factory NativeDevice.open() {
    final version = snAbiVersion();
    if (version != abiVersion) {
      throw StateError(
        'The graphics shim speaks ABI $version and this build of '
        'scene_native speaks $abiVersion. Rebuild the app.',
      );
    }
    final handle = snDeviceCreate();
    if (handle == nullptr) {
      throw UnsupportedError('No GPU device is available on this machine.');
    }
    return NativeDevice._(handle);
  }

  final Pointer<Void> handle;

  final int _api;

  /// The graphics API the shim drives, `metal`, `vulkan` or `d3d11`.
  String get api => switch (_api) {
    apiVulkan => 'vulkan',
    apiD3D11 => 'd3d11',
    _ => 'metal',
  };

  /// The buffer index of vertex stream [slot]. Metal's streams and uniform
  /// blocks share one index space, and the compiler numbers blocks from
  /// zero, so streams count down from the top. The others keep them apart.
  int _streamIndex(int slot) => _api == apiMetal ? 30 - slot : slot;

  /// Whether a buffer's memory is a copy the shim uploads, which Direct3D
  /// needs since its buffers cannot stay mapped.
  bool get _copiesBuffers => _api == apiD3D11;

  final List<NativeBuffer> _written = [];

  // Hands the shim every range written since the last upload.
  void _syncBuffers() {
    if (_written.isEmpty) return;
    final words = malloc<Uint32>(_written.length * 3);
    var count = 0;
    for (final buffer in _written) {
      final start = buffer._writtenStart;
      final end = buffer._writtenEnd;
      buffer._writtenStart = buffer._writtenEnd = -1;
      if (buffer._released) continue;
      words[count++] = buffer._id;
      words[count++] = start;
      words[count++] = end - start;
    }
    _written.clear();
    snBufferSync(handle, words, count);
    malloc.free(words);
  }

  final Pointer<Utf8> _error = malloc<Uint8>(_errorCapacity).cast();
  late final NativeCallable<NativeCompletion> _completion;
  late final NativeCallable<NativeReadback> _readback;
  final Map<int, void Function(bool)> _completions = {};
  final Map<int, Completer<Uint8List>> _readbacks = {};
  final List<WordWriter> _idleStreams = [];
  int _token = 0;
  NativeBuffer? _zeros;
  final Map<TextureType, NativeTexture> _blackTextures = {};

  /// A buffer of at least [size] zero bytes, bound where a shader reads a
  /// uniform block nothing was bound to.
  NativeBuffer _zeroBuffer(int size) {
    final current = _zeros;
    if (current != null && current.sizeInBytes >= size) return current;
    // A new GPU buffer is zero filled.
    return _zeros = NativeBuffer._create(
      this,
      StorageMode.hostVisible,
      size < 65536 ? 65536 : size,
    );
  }

  /// One opaque black texel of [type], bound where a shader samples a
  /// texture nothing was bound to.
  NativeTexture _blackTexture(TextureType type) => _blackTextures[type] ??= () {
    final texture = NativeTexture._create(
      this,
      StorageMode.hostVisible,
      1,
      1,
      textureType: type,
      enableRenderTargetUsage: false,
    );
    final texel = ByteData(4)..setUint8(3, 255);
    for (var slice = 0; slice < texture.sliceCount; slice++) {
      texture.overwrite(texel, slice: slice);
    }
    return texture;
  }();

  /// The device's name, such as `Apple M3 Max`.
  String get name {
    snDeviceName(handle, _error, _errorCapacity);
    return _error.toDartString();
  }

  String get _lastError => _error.toDartString();

  WordWriter _takeStream() =>
      _idleStreams.isEmpty ? WordWriter() : _idleStreams.removeLast();

  void _giveStream(WordWriter stream) {
    stream.clear();
    _idleStreams.add(stream);
  }

  // The isolate stays alive only while the GPU owes it a callback.
  void _keepAlive() {
    final pending = _completions.isNotEmpty || _readbacks.isNotEmpty;
    _completion.keepIsolateAlive = pending;
    _readback.keepIsolateAlive = pending;
  }

  void _submit(WordWriter stream, void Function(bool ok)? done) {
    final token = ++_token;
    _syncBuffers();
    final status = snSubmit(
      handle,
      stream.words,
      stream.length,
      // Nothing calls back when nobody waits, so a submit made as the
      // isolate ends leaves no callback to arrive after it is gone.
      done == null ? nullptr : _completion.nativeFunction,
      token,
      _error,
      _errorCapacity,
    );
    if (status != 0) {
      throw StateError('The GPU refused a command buffer. $_lastError');
    }
    if (done == null) return;
    _completions[token] = done;
    _keepAlive();
  }

  /// Hands [arm] a callback and a token, and calls [done] when the shim
  /// calls it back. Returns the token.
  int _awaitCallback(
    void Function(Pointer<NativeFunction<NativeCompletion>> callback, int token)
    arm,
    void Function(bool ok) done,
  ) {
    final token = ++_token;
    _completions[token] = done;
    _keepAlive();
    arm(_completion.nativeFunction, token);
    return token;
  }

  // Drops a callback the shim will now never make.
  void _forget(int token) {
    _completions.remove(token);
    _keepAlive();
  }

  void _onCompletion(int token, int status) {
    final done = _completions.remove(token);
    _keepAlive();
    done?.call(status == 0);
  }

  Future<Uint8List> _readTexture(NativeTexture texture, int mip, int slice) {
    final token = ++_token;
    final status = snTextureRead(
      handle,
      texture._id,
      mip,
      slice,
      _readback.nativeFunction,
      token,
    );
    if (status != 0) {
      throw UnsupportedError(
        'A ${texture.format} texture cannot be read back (status $status).',
      );
    }
    final completer = Completer<Uint8List>();
    _readbacks[token] = completer;
    _keepAlive();
    return completer.future;
  }

  void _onReadback(int token, Pointer<Uint8> bytes, int length, int status) {
    final completer = _readbacks.remove(token);
    _keepAlive();
    if (status != 0 || bytes == nullptr) {
      completer?.completeError(StateError('A texture readback failed.'));
      return;
    }
    final copy = Uint8List.fromList(bytes.asTypedList(length));
    snFree(bytes.cast());
    completer?.complete(copy);
  }
}

/// The GPU backend `installNativeHost` installs.
final class NativeGpuBackend extends GpuBackend {
  NativeDevice? _device;
  NativeContext? _context;
  late final NativeGpuHost _host = NativeGpuHost._(this);

  /// The open device. Throws before [initialize].
  NativeDevice get device =>
      _device ??
      (throw StateError(
        'The native GPU backend is not initialized. Await Scene.preload() '
        'first.',
      ));

  @override
  Future<void> initialize() async {
    if (_device != null) return;
    final device = NativeDevice.open();
    _device = device;
    _context = NativeContext._(device);
  }

  @override
  bool get isInitialized => _device != null;

  @override
  String get name => _device?.api ?? 'metal';

  @override
  GpuContext get context {
    device;
    return _context!;
  }

  @override
  GpuHost get host => _host;

  @override
  Texture textureFromImage(GpuContext gpuContext, HostImage image) {
    final source = image as NativeImage;
    final texture = source.texture;
    if (texture != null) return texture;
    final created = NativeTexture._create(
      device,
      StorageMode.hostVisible,
      source.width,
      source.height,
      format: PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: false,
    );
    created.overwrite(ByteData.sublistView(source.pixels!));
    return created;
  }

  final Map<String, NativeShaderLibrary> _libraries = {};

  @override
  Future<ShaderLibrary?> loadShaderLibraryAsync(String assetName) async {
    final cached = _libraries[assetName];
    if (cached != null) return cached;
    final bytes = await loadGeneratedAsset(assetName);
    final library = NativeShaderLibrary._(device, bytes, assetKey: assetName);
    _libraries[assetName] = library;
    registerShaderLibrarySource(
      library,
      ShaderLibrarySource(assetKey: assetName),
    );
    return library;
  }

  @override
  Future<ShaderLibrary?> loadShaderLibraryFromBytesAsync(ByteData bytes) async {
    final library = NativeShaderLibrary._(device, bytes);
    registerShaderLibrarySource(library, ShaderLibrarySource(bytes: bytes));
    return library;
  }

  @override
  Future<void> reinitializeShaderLibraryAsync(String assetKey) async {
    final library = _libraries[assetKey];
    if (library == null) return;
    library._reload(await loadGeneratedAsset(assetKey));
    bumpShaderLibraryGeneration(assetKey);
  }

  @override
  Future<String?> reinitializeShaderLibraryFromBytesAsync(
    ShaderLibrary library,
    ByteData bytes,
  ) async {
    (library as NativeShaderLibrary)._reload(bytes);
    registerShaderLibrarySource(library, ShaderLibrarySource(bytes: bytes));
    return null;
  }

  @override
  ShaderLibrary compileShaderLibraryInline(
    Map<String, ({String source, ShaderStage stage})> shaders,
  ) => throw UnsupportedError(
    'compileShaderLibraryInline is only implemented on web. Load a compiled '
    'shader bundle with loadShaderLibraryAsync.',
  );

  // The host decodes, so the engine builds color-correct mip chains itself.
  // TODO(native-image-decode): decode and generate mips on the GPU here.
  @override
  Future<Texture?> createTextureFromEncodedImage(
    Uint8List encoded, {
    MipContent content = MipContent.color,
    bool mipmaps = true,
    int? maxMipLevels,
    int? maxSize,
  }) async => null;

  @override
  Future<HostImage> presentTextureAsImage(
    Texture texture, {
    bool transferOwnership = false,
  }) => throw UnsupportedError(
    'The native backend has no image present path. Read the texture back '
    'with readTextureAsync.',
  );

  @override
  PixelFormat get reversedDepthStencilFormat => PixelFormat.d32FloatS8UInt;

  @override
  ({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
  createGeometryBuffers(int vertexBytes, int indexBytes) => (
    vertex: context.createDeviceBuffer(StorageMode.hostVisible, vertexBytes),
    index: context.createDeviceBuffer(StorageMode.hostVisible, indexBytes),
    indexBaseOffset: 0,
  );

  @override
  bool writeGeometryData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) => (buffer as NativeBuffer)._write(source, destinationOffsetInBytes);

  @override
  Surface createSurface({required int width, required int height}) =>
      throw UnsupportedError('The native backend has no offscreen Surface.');

  @override
  bool get supportsTextureReadback => true;

  @override
  Future<Uint8List> readTextureAsync(
    Texture texture, {
    int mipLevel = 0,
    int slice = 0,
  }) => device._readTexture(texture as NativeTexture, mipLevel, slice);
}

/// The context behind [NativeGpuBackend].
final class NativeContext extends GpuContext {
  NativeContext._(this._device);

  final NativeDevice _device;

  // Offscreen targets are RGBA so a readback needs no channel swap.
  @override
  PixelFormat get defaultColorFormat => PixelFormat.r8g8b8a8UNormInt;

  @override
  PixelFormat get defaultStencilFormat => PixelFormat.s8UInt;

  @override
  PixelFormat get defaultDepthStencilFormat => PixelFormat.d32FloatS8UInt;

  // TODO(native-uniform-alignment): Apple GPUs accept far smaller offsets.
  // Measure and lower this, which shrinks every transient arena.
  @override
  int get minimumUniformByteAlignment => 256;

  @override
  bool get doesSupportOffscreenMSAA => true;

  @override
  bool get doesSupportFramebufferRenderMipmap => true;

  @override
  bool get doesSupportManuallyMippedTextures => true;

  @override
  bool get doesSupportTextureArrays => true;

  // TODO(native-texture-limits): read these from the device's feature set.
  @override
  int get maxTextureSize => 16384;

  @override
  int? get enforcedMaxTextureSize => 16384;

  @override
  int? get maxTextureArrayLayers => 2048;

  @override
  int? get maxTexture3DSize => 2048;

  @override
  DeviceBuffer createDeviceBuffer(StorageMode storageMode, int sizeInBytes) =>
      NativeBuffer._create(_device, storageMode, sizeInBytes);

  @override
  DeviceBuffer createDeviceBufferWithCopy(ByteData data) =>
      NativeBuffer._create(_device, StorageMode.hostVisible, data.lengthInBytes)
        ..overwrite(data);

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
  }) {
    validateTextureSize(width, height, textureType, layerCount);
    return NativeTexture._create(
      _device,
      storageMode,
      width,
      height,
      format: format,
      sampleCount: sampleCount,
      textureType: textureType,
      enableRenderTargetUsage: enableRenderTargetUsage,
      enableShaderReadUsage: enableShaderReadUsage,
      enableShaderWriteUsage: enableShaderWriteUsage,
      mipLevelCount: mipLevelCount,
      layerCount: layerCount,
    );
  }

  // TODO(native-compressed-textures): report ASTC, ETC2 and BC by querying
  // the device.
  @override
  bool supportsTextureCompression(TextureCompressionFamily family) => false;

  @override
  CommandBuffer createCommandBuffer() => NativeCommandBuffer._(_device);

  @override
  RenderPipeline createRenderPipeline(
    Shader vertexShader,
    Shader fragmentShader, {
    VertexLayout? vertexLayout,
  }) => NativeRenderPipeline._(
    _device,
    vertexShader as NativeShader,
    fragmentShader as NativeShader,
    vertexLayout,
  );
}

/// How the native backend meets the host. A window or a headless process
/// has no image type of its own, so images are [NativeImage]s.
final class NativeGpuHost extends GpuHost {
  NativeGpuHost._(this._backend);

  final NativeGpuBackend _backend;

  @override
  GpuCapabilities get capabilities => const GpuCapabilities(
    textureToImage: true,
    imageToTexture: false,
    presentAsImage: false,
    compute: false,
    liveTextureImages: true,
  );

  @override
  HostImage textureToImage(Texture texture) =>
      NativeImage.ofTexture(texture as NativeTexture);

  @override
  HostImage cloneImage(HostImage image) => image;

  @override
  void disposeImage(HostImage image) {}

  @override
  Future<ByteData?> readImage(
    HostImage image, {
    HostImageFormat format = HostImageFormat.rawRgba,
  }) => (image as NativeImage).read(_backend, format);

  @override
  (int width, int height) imageSize(HostImage image) {
    final source = image as NativeImage;
    return (source.width, source.height);
  }

  @override
  Texture? imageToTexture(HostImage image) => (image as NativeImage).texture;

  @override
  Future<HostImage> present(
    Texture texture, {
    bool transferOwnership = false,
  }) => throw UnsupportedError('The native backend has no image present path.');

  @override
  void releaseTexture(Texture texture) => (texture as NativeTexture)._release();

  @override
  void releaseBuffer(DeviceBuffer buffer) =>
      (buffer as NativeBuffer)._release();

  @override
  Object? get nativeGraphicsContext => null;

  @override
  Object? textureToPlatformImage(Texture texture) => null;

  @override
  void presentToCanvas(Texture texture, Object canvas) =>
      throw UnsupportedError('presentToCanvas is a browser path.');

  // TODO(native-window): wrap a drawable's texture here once a window exists.
  @override
  Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  }) => throw UnsupportedError(
    'The native backend cannot wrap an external color target yet.',
  );
}
