/// The WebGPU implementation of the web GPU shim, selected with
/// `--dart-define=flutter_scene.webgpu=true`.
library;

import 'package:scene_core/src/base/assets.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:web/web.dart' as web;

import '../../generated_assets/generated_asset_fetch_web.dart';
import '../../generated_assets/generated_asset_lookup.dart'
    show engineComputeSidecarLeftOut, loadGeneratedAssetIndex;
import '../shared/context_loss.dart';
import '../shared/encoded_image_types.dart';
import '../shared/external_target.dart';
import '../shared/gpu_capabilities.dart';
import '../shared/gpu_compute_limits.dart';
import '../shared/gpu_pass_cache.dart';
import '../shared/gpu_sample_types.dart';
import '../shared/gpu_validation.dart';
import '../shared/gpu_validation_targets.dart';
import '../shared/shader_library_sources.dart';
import '../shared/wgsl_bindings.dart'
    show WgslBindingMap, parseWgslDeclarations;
import '../shared/wgsl_sidecar_index.dart';
import '../api/_gpu.dart';
import '../web/bitmap_presentation.dart';
import '../web/host_images.dart';
import 'webgpu_device.dart';
import 'webgpu_interop.dart';
import 'webgpu_presenter.dart';

part 'buffer.dart';
part 'compute.dart';
part 'context.dart';
part 'encoded_image.dart';
part 'formats.dart';
part 'host.dart';
part 'mips.dart';
part 'pipeline.dart';
part 'readback.dart';
part 'render_pass.dart';
part 'samplers.dart';
part 'shader_library.dart';
part 'texture.dart';

/// The WebGPU backend.
GpuBackend createWebGpuBackend() => _WebGpuBackend();

/// A WebGPU descriptor dictionary. Creation-time only; per-draw paths use
/// typed interop instead of converting a map.
JSObject _obj(Map<String, Object?> fields) => fields.jsify()! as JSObject;

/// A WebGPU sequence, such as an extent or origin.
JSObject _arr(List<Object?> items) => items.jsify()! as JSObject;

/// Prints WebGPU errors no error scope caught, which otherwise reach only the
/// browser console. The first few, since one bad draw repeats every frame.
void _reportUncapturedErrors(WebGpuDevice gpuDevice) {
  var reported = 0;
  (gpuDevice.device as web.EventTarget).addEventListener(
    'uncapturederror',
    (web.Event event) {
      if (gpuDevice.isLost || reported++ >= 20) return;
      final error = event.getProperty<JSObject?>('error'.toJS);
      final message = error?.getProperty<JSString?>('message'.toJS)?.toDart;
      debugPrint(
        'flutter_scene (WebGPU): ${message ?? 'unknown error'}'
        '${reported == 20 ? ' (further errors not printed)' : ''}',
      );
    }.toJS,
  );
}

final class _WebGpuBackend extends GpuBackend {
  _WebGpuContext? _context;

  Future<void>? _initializing;

  /// Acquires the device once; concurrent and later callers share the same
  /// request.
  @override
  Future<void> initialize() =>
      _initializing ??= _acquire().catchError((Object error) {
        // A later call may retry, as Scene.initializeStaticResources does.
        _initializing = null;
        throw error;
      });

  Future<void> _acquire() async {
    // Started first, so the index loads while the device is requested.
    final computeLeftOut = _engineComputeLeftOut();
    // Forced, so a software adapter is accepted rather than silently
    // rendering nothing; the auto mode that prefers WebGL2 there is
    // TODO(webgpu-runtime-selection).
    final probe = await WebGpuDevice.request(allowFallbackAdapter: true);
    final gpuDevice =
        probe.device ??
        (throw StateError(
          '$probe. Build without --dart-define=flutter_scene.webgpu=true '
          'to use WebGL2.',
        ));
    final supportsCompute = !await computeLeftOut;
    if (gpuDevice.isLost) {
      throw StateError(
        'WebGPU device was lost during initialization'
        '${gpuDevice.lostReason == null ? '' : ' (${gpuDevice.lostReason})'}.',
      );
    }
    final context = _WebGpuContext(gpuDevice);
    // Work on a lost device is a no-op, so frames go blank rather than throw,
    // as on the other backends.
    // TODO(webgpu-device-loss): recreate the device and its resources.
    gpuDevice.addLostListener((reason, message) {
      if (kDebugMode) {
        debugPrint(
          'flutter_scene (WebGPU): device lost '
          '(reason=$reason${message.isEmpty ? '' : ': $message'})',
        );
      }
      contextLossNotifier.value = true;
    });
    _context = context;
    _supportsCompute = supportsCompute;
    _initialized = true;
    if (kDebugMode) {
      debugPrint('flutter_scene: WebGPU backend, $probe');
      if (!_supportsCompute) {
        debugPrint(
          'flutter_scene (WebGPU): compute is off, since this build\'s shader '
          'bundles reflect no storage buffers. Flutter 3.51 and newer do.',
        );
      }
      _reportUncapturedErrors(gpuDevice);
    }
  }

  /// Whether the build shipped the engine's compute shaders without the WGSL
  /// sidecar this backend runs them from.
  static Future<bool> _engineComputeLeftOut() async {
    try {
      return engineComputeSidecarLeftOut(await loadGeneratedAssetIndex());
    } catch (_) {
      return false;
    }
  }

  bool _supportsCompute = false;
  bool _initialized = false;

  @override
  bool get isInitialized => _initialized;

  @override
  String get name => 'webgpu';

  /// The context once the device is acquired, for entry points that are
  /// asynchronous anyway and so may run before startup finishes.
  Future<_WebGpuContext> _ready() async {
    await initialize();
    return context;
  }

  @override
  _WebGpuContext get context =>
      _context ??
      (throw StateError(
        'The WebGPU backend was used before its device was acquired. Await '
        'Scene.initializeStaticResources() (or initializeGpuBackend()) '
        'before creating GPU resources.',
      ));

  @override
  late final GpuHost host = _WebGpuHost(this);

  @override
  Texture textureFromImage(GpuContext gpuContext, HostImage image) =>
      throw Exception(
        'Texture.fromImage could not wrap the image because it is not backed '
        'by a compatible GPU texture. The web backend cannot share textures '
        'with the framework; read the image back and upload it instead.',
      );

  @override
  Future<ShaderLibrary?> loadShaderLibraryAsync(String assetName) async =>
      _loadShaderLibraryAsync(await _ready(), assetName);

  /// Takes the bytes of a WGSL sidecar, which is all this backend reads of a
  /// bundle.
  @override
  Future<ShaderLibrary?> loadShaderLibraryFromBytesAsync(
    ByteData bytes,
  ) async => _loadShaderLibraryFromBytes(await _ready(), _sidecarIn(bytes));

  @override
  Future<void> reinitializeShaderLibraryAsync(String assetKey) async =>
      _reinitializeShaderLibraryAsync(await _ready(), assetKey);

  @override
  Future<String?> reinitializeShaderLibraryFromBytesAsync(
    ShaderLibrary library,
    ByteData bytes,
  ) async => _reinitializeShaderLibraryFromBytes(
    await _ready(),
    library as _WebGpuShaderLibrary,
    _sidecarIn(bytes),
  );

  // A bundle starts with a file identifier, and a sidecar is a JSON object.
  static Uint8List _sidecarIn(ByteData bytes) {
    if (bytes.lengthInBytes > 0 && bytes.getUint8(0) == 0x7B) {
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    }
    throw UnsupportedError(
      'The WebGPU backend compiles shaders from WGSL, which a shader bundle '
      'does not hold. Give it the bytes of the sidecar built with the bundle, '
      'or load the bundle by asset key with loadShaderLibraryAsync.',
    );
  }

  @override
  ShaderLibrary compileShaderLibraryInline(
    Map<String, ({String source, ShaderStage stage})> shaders,
  ) => throw UnsupportedError(
    'Inline GLSL needs a GLSL to WGSL translator at runtime, which the WebGPU '
    'backend does not ship. Build the shaders into a bundle instead.',
  );

  @override
  Future<Texture?> createTextureFromEncodedImage(
    Uint8List encoded, {
    MipContent content = MipContent.color,
    bool mipmaps = true,
    int? maxMipLevels,
    int? maxSize,
  }) async => _createTextureFromEncodedImage(
    await _ready(),
    encoded,
    content: content,
    mipmaps: mipmaps,
    maxMipLevels: maxMipLevels,
    maxSize: maxSize,
  );

  @override
  Future<Texture?> uploadHostImage(
    HostImage image, {
    int mipLevelCount = 1,
    bool generateMipmaps = false,
    MipContent content = MipContent.color,
    bool enableRenderTargetUsage = true,
    bool opaque = false,
  }) async => _uploadHostImage(
    context,
    image,
    mipLevelCount: mipLevelCount,
    generateMipmaps: generateMipmaps,
    content: content,
    enableRenderTargetUsage: enableRenderTargetUsage,
  );

  @override
  Future<HostImage> presentTextureAsImage(
    Texture texture, {
    bool transferOwnership = false,
  }) async => _textureToImageSync(texture as _WebGpuTexture);

  @override
  PixelFormat get reversedDepthStencilFormat =>
      context.reversedDepthStencilFormat;

  /// One buffer for both: WebGPU, unlike WebGL2, binds one buffer as vertices
  /// and indices alike. The index range starts 4-byte aligned, which every
  /// index format's offset rule accepts.
  @override
  ({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
  createGeometryBuffers(int vertexBytes, int indexBytes) {
    final indexBaseOffset = _align4(vertexBytes);
    final buffer = _WebGpuDeviceBuffer.geometry(
      context,
      indexBaseOffset + indexBytes,
    );
    return (vertex: buffer, index: buffer, indexBaseOffset: indexBaseOffset);
  }

  @override
  bool writeGeometryData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) =>
      (buffer as _WebGpuDeviceBuffer)._write(source, destinationOffsetInBytes);

  @override
  DeviceBuffer createStorageDeviceBuffer(
    StorageMode storageMode,
    int sizeInBytes,
  ) => _WebGpuDeviceBuffer.storage(context, storageMode, sizeInBytes);

  @override
  bool writeStorageData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) =>
      (buffer as _WebGpuDeviceBuffer)._write(source, destinationOffsetInBytes);

  @override
  void discardCommandBuffer(CommandBuffer commandBuffer) =>
      (commandBuffer as _WebGpuCommandBuffer)._discard();

  @override
  Surface createSurface({required int width, required int height}) =>
      _WebGpuSurface(WebGpuPresenter(context.device), width, height);

  @override
  bool isPipelineReady(RenderPipeline pipeline) =>
      (pipeline as _WebGpuRenderPipeline).isReady;

  @override
  int get pipelineBuildsInDraw => _context?._buildsInDraw ?? 0;

  @override
  int get pipelineBuildsOffFrame => _context?._buildsOffFrame ?? 0;

  /// False until the device is acquired, and when the build's shader bundles
  /// cannot describe compute (see [engineComputeSidecarLeftOut]).
  @override
  bool get supportsCompute => _supportsCompute;

  @override
  GpuComputeLimits get computeLimits => context.computeLimits;

  @override
  GpuComputePipeline createComputePipeline(Shader computeShader) =>
      _WebGpuComputePipeline(context, computeShader as _WebGpuShader);

  @override
  GpuComputePass createComputePass(CommandBuffer commandBuffer) =>
      (commandBuffer as _WebGpuCommandBuffer)._createComputePass();

  @override
  GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) =>
      (shader as _WebGpuShader).getStorageBufferSlot(name);

  // TODO(webgpu-storage-texture-reflection): return true once the WGSL sidecar
  // reflects image2D/image3D storage texture bindings from compiled shaders.
  @override
  bool get supportsStorageTextures => false;

  @override
  bool get supportsRenderStorageBuffers => true;

  @override
  void bindRenderPassStorageBuffer(
    RenderPass pass,
    GpuStorageBufferSlot slot,
    BufferView bufferView,
  ) => (pass as _WebGpuRenderPass).bindStorageBuffer(slot, bufferView);

  @override
  bool get supportsIndirectDraw => true;

  @override
  bool get supportsIndirectDispatch => true;

  @override
  bool get supportsBufferReadback => true;

  @override
  bool get supportsTextureReadback => true;

  @override
  void drawIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) => (pass as _WebGpuRenderPass).drawIndirect(
    indirectBuffer,
    offsetInBytes: offsetInBytes,
  );

  @override
  void drawIndexedIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) => (pass as _WebGpuRenderPass).drawIndexedIndirect(
    indirectBuffer,
    offsetInBytes: offsetInBytes,
  );

  @override
  Future<Uint8List> readBufferAsync(
    DeviceBuffer buffer, {
    int offsetInBytes = 0,
    required int lengthInBytes,
  }) => webGpuReadBuffer(buffer, offset: offsetInBytes, length: lengthInBytes);

  @override
  Future<Uint8List> readTextureAsync(
    Texture texture, {
    int mipLevel = 0,
    int slice = 0,
  }) => webGpuReadTexture(texture, mipLevel: mipLevel, slice: slice);
}
