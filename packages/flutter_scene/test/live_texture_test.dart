// Behavioral tests for LiveTexture and Texture2D.fromImage's direct upload
// path using an installed in-memory GpuBackend double.
//
// ignore_for_file: implementation_imports
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_core/src/gpu/shared/encoded_image_types.dart';
import 'package:scene_core/src/gpu/shared/external_target.dart';
import 'package:scene_core/src/gpu/shared/gpu_capabilities.dart';
import 'package:scene_3d/scene.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show FmatHintKind, FmatType;
import 'package:scene_3d/src/material/material.dart'
    show
        MaterialMutationListener,
        addMaterialMutationListener,
        placeholderSampler,
        removeMaterialMutationListener;
import 'package:scene_3d/src/render/mip_sampling_probe.dart'
    show platformMipSamplingWorks;
import 'package:scene_3d/src/render/render_graph.dart'
    show TransientTextureDescriptor, TransientTexturePool;

class _FakeImage {
  _FakeImage(
    this.width,
    this.height, {
    Uint8List? straightRgba,
    this.directUploadable = false,
  }) : straightRgba = straightRgba ?? Uint8List(width * height * 4);

  final int width;
  final int height;
  final Uint8List straightRgba;
  final bool directUploadable;
  bool disposed = false;
}

final class _FakeTexture extends gpu.Texture {
  _FakeTexture({
    required this.storageMode,
    required this.width,
    required this.height,
    required this.format,
    required this.mipLevelCount,
    required this.enableRenderTargetUsage,
    this.fromDirectUpload = false,
    this.fromZeroCopyWrap = false,
    this.throwOnOverwrite = false,
  });

  @override
  final gpu.StorageMode storageMode;
  @override
  final gpu.PixelFormat format;
  @override
  final int width;
  @override
  final int height;
  @override
  int get sampleCount => 1;
  @override
  gpu.TextureType get textureType => gpu.TextureType.texture2D;
  @override
  final bool enableRenderTargetUsage;
  @override
  bool get enableShaderReadUsage => true;
  @override
  bool get enableShaderWriteUsage => false;
  @override
  final int mipLevelCount;
  @override
  int get layerCount => 1;
  @override
  int get sliceCount => 1;
  @override
  int get bytesPerTexel => 4;

  final bool fromDirectUpload;
  final bool fromZeroCopyWrap;
  final bool throwOnOverwrite;

  bool released = false;
  ByteData? lastOverwrittenBytes;
  int overwriteCount = 0;

  @override
  bool get isValid => !released;

  @override
  int getMipLevelSizeInBytes(int mipLevel) {
    final w = (width >> mipLevel).clamp(1, width);
    final h = (height >> mipLevel).clamp(1, height);
    return w * h * 4;
  }

  @override
  int getBaseMipLevelSizeInBytes() => getMipLevelSizeInBytes(0);

  @override
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0}) {
    if (throwOnOverwrite) {
      throw StateError('simulated overwrite failure');
    }
    overwriteCount++;
    lastOverwrittenBytes = sourceBytes;
  }

  @override
  gpu.HostImage asHostImage() => throw UnimplementedError();
}

final class _FakeGpuContext extends gpu.GpuContext {
  bool supportMips = true;
  bool supportTextureArrays = false;
  bool throwOnNextOverwrite = false;
  final List<_FakeTexture> createdTextures = [];

  @override
  gpu.PixelFormat get defaultColorFormat => gpu.PixelFormat.r8g8b8a8UNormInt;
  @override
  gpu.PixelFormat get defaultStencilFormat => gpu.PixelFormat.s8UInt;
  @override
  gpu.PixelFormat get defaultDepthStencilFormat =>
      gpu.PixelFormat.d24UnormS8Uint;
  @override
  int get minimumUniformByteAlignment => 16;
  @override
  bool get doesSupportOffscreenMSAA => false;
  @override
  bool get doesSupportFramebufferRenderMipmap => supportMips;
  @override
  bool get doesSupportManuallyMippedTextures => supportMips;
  @override
  bool get doesSupportTextureArrays => supportTextureArrays;
  @override
  int get maxTextureSize => 8192;

  @override
  gpu.Texture createTexture(
    gpu.StorageMode storageMode,
    int width,
    int height, {
    gpu.PixelFormat format = gpu.PixelFormat.r8g8b8a8UNormInt,
    int sampleCount = 1,
    gpu.TextureType? textureType,
    bool enableRenderTargetUsage = true,
    bool enableShaderReadUsage = true,
    bool enableShaderWriteUsage = false,
    int mipLevelCount = 1,
    int layerCount = 1,
  }) {
    final failOverwrite = throwOnNextOverwrite;
    throwOnNextOverwrite = false;
    final texture = _FakeTexture(
      storageMode: storageMode,
      width: width,
      height: height,
      format: format,
      mipLevelCount: mipLevelCount,
      enableRenderTargetUsage: enableRenderTargetUsage,
      throwOnOverwrite: failOverwrite,
    );
    createdTextures.add(texture);
    return texture;
  }

  @override
  gpu.DeviceBuffer createDeviceBuffer(
    gpu.StorageMode storageMode,
    int sizeInBytes,
  ) => throw UnimplementedError();
  @override
  gpu.DeviceBuffer createDeviceBufferWithCopy(ByteData data) =>
      throw UnimplementedError();
  @override
  gpu.HostBuffer createHostBuffer({
    int blockLengthInBytes = gpu.HostBuffer.kDefaultBlockLengthInBytes,
  }) => throw UnimplementedError();
  @override
  bool supportsTextureCompression(gpu.TextureCompressionFamily family) => false;
  @override
  gpu.CommandBuffer createCommandBuffer() => throw UnimplementedError();
  @override
  gpu.RenderPipeline createRenderPipeline(
    gpu.Shader vertexShader,
    gpu.Shader fragmentShader, {
    gpu.VertexLayout? vertexLayout,
  }) => throw UnimplementedError();
}

final class _FakeGpuHost extends gpu.GpuHost {
  bool canWrapImage = true;
  int imageToTextureCalls = 0;
  int readImageCalls = 0;
  final List<gpu.HostImageFormat> readFormats = [];
  final List<_FakeTexture> releasedTextures = [];
  Completer<ByteData?>? pendingRead;

  @override
  GpuCapabilities get capabilities => GpuCapabilities(
    textureToImage: false,
    imageToTexture: canWrapImage,
    presentAsImage: false,
    compute: false,
  );

  @override
  (int, int) imageSize(gpu.HostImage image) {
    final fake = image as _FakeImage;
    return (fake.width, fake.height);
  }

  @override
  gpu.Texture? imageToTexture(gpu.HostImage image) {
    imageToTextureCalls++;
    if (!canWrapImage) return null;
    final fake = image as _FakeImage;
    return _FakeTexture(
      storageMode: gpu.StorageMode.devicePrivate,
      width: fake.width,
      height: fake.height,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      mipLevelCount: 1,
      enableRenderTargetUsage: false,
      fromZeroCopyWrap: true,
    );
  }

  @override
  Future<ByteData?> readImage(
    gpu.HostImage image, {
    gpu.HostImageFormat format = gpu.HostImageFormat.rawRgba,
  }) async {
    readImageCalls++;
    readFormats.add(format);
    final gate = pendingRead;
    if (gate != null) {
      pendingRead = null;
      return gate.future;
    }
    final fake = image as _FakeImage;
    return ByteData.sublistView(Uint8List.fromList(fake.straightRgba));
  }

  @override
  void disposeImage(gpu.HostImage image) {
    (image as _FakeImage).disposed = true;
  }

  @override
  void releaseTexture(gpu.Texture texture) {
    final fake = texture as _FakeTexture;
    fake.released = true;
    releasedTextures.add(fake);
  }

  @override
  void releaseBuffer(gpu.DeviceBuffer buffer) {}
  @override
  gpu.HostImage textureToImage(gpu.Texture texture) =>
      throw UnimplementedError();
  @override
  gpu.HostImage cloneImage(gpu.HostImage image) => image;
  @override
  Future<gpu.HostImage> present(
    gpu.Texture texture, {
    bool transferOwnership = false,
  }) => throw UnimplementedError();
  @override
  Object? get nativeGraphicsContext => null;
  @override
  Object? textureToPlatformImage(gpu.Texture texture) => null;
  @override
  void presentToCanvas(gpu.Texture texture, Object canvas) {}
  @override
  gpu.Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    gpu.PixelFormat format = gpu.PixelFormat.r8g8b8a8UNormInt,
  }) => throw UnimplementedError();
}

final class _FakeGpuBackend extends gpu.GpuBackend {
  final _FakeGpuContext fakeContext = _FakeGpuContext();
  final _FakeGpuHost fakeHost = _FakeGpuHost();

  int uploadHostImageCalls = 0;
  int textureFromImageCalls = 0;
  bool? lastUploadGenerateMipmaps;
  int? lastUploadMipLevelCount;

  @override
  Future<void> initialize() async {}
  @override
  gpu.GpuContext get context => fakeContext;
  @override
  gpu.GpuHost get host => fakeHost;

  @override
  gpu.Texture textureFromImage(gpu.GpuContext gpuContext, gpu.HostImage image) {
    textureFromImageCalls++;
    final wrapped = fakeHost.imageToTexture(image);
    if (wrapped == null) {
      throw Exception('Cannot wrap image');
    }
    return wrapped;
  }

  @override
  Future<gpu.Texture?> uploadHostImage(
    gpu.HostImage image, {
    int mipLevelCount = 1,
    bool generateMipmaps = false,
    MipContent content = MipContent.color,
    bool enableRenderTargetUsage = true,
    bool opaque = false,
  }) async {
    uploadHostImageCalls++;
    lastUploadGenerateMipmaps = generateMipmaps;
    lastUploadMipLevelCount = mipLevelCount;
    final fake = image as _FakeImage;
    if (!fake.directUploadable) return null;
    final maxLevels = gpu.Texture.fullMipCount(fake.width, fake.height);
    final levels = mipLevelCount.clamp(1, maxLevels);
    return _FakeTexture(
      storageMode: gpu.StorageMode.hostVisible,
      width: fake.width,
      height: fake.height,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      mipLevelCount: levels,
      enableRenderTargetUsage: enableRenderTargetUsage,
      fromDirectUpload: true,
    );
  }

  @override
  Future<gpu.ShaderLibrary?> loadShaderLibraryAsync(String assetName) =>
      throw UnimplementedError();
  @override
  Future<gpu.ShaderLibrary?> loadShaderLibraryFromBytesAsync(ByteData bytes) =>
      throw UnimplementedError();
  @override
  Future<void> reinitializeShaderLibraryAsync(String assetKey) =>
      throw UnimplementedError();
  @override
  Future<String?> reinitializeShaderLibraryFromBytesAsync(
    gpu.ShaderLibrary library,
    ByteData bytes,
  ) => throw UnimplementedError();
  @override
  gpu.ShaderLibrary compileShaderLibraryInline(
    Map<String, ({String source, gpu.ShaderStage stage})> shaders,
  ) => throw UnimplementedError();
  @override
  Future<gpu.Texture?> createTextureFromEncodedImage(
    Uint8List encoded, {
    MipContent content = MipContent.color,
    bool mipmaps = true,
    int? maxMipLevels,
    int? maxSize,
  }) async => null;
  @override
  Future<gpu.HostImage> presentTextureAsImage(
    gpu.Texture texture, {
    bool transferOwnership = false,
  }) => throw UnimplementedError();
  @override
  gpu.PixelFormat get reversedDepthStencilFormat =>
      gpu.PixelFormat.d24UnormS8Uint;
  @override
  ({gpu.DeviceBuffer vertex, gpu.DeviceBuffer index, int indexBaseOffset})
  createGeometryBuffers(int vertexBytes, int indexBytes) =>
      throw UnimplementedError();
  @override
  bool writeGeometryData(
    gpu.DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) => throw UnimplementedError();
  @override
  gpu.Surface createSurface({required int width, required int height}) =>
      throw UnimplementedError();
}

final class _RecordingRenderPass extends gpu.RenderPass {
  final List<
    ({gpu.UniformSlot slot, gpu.Texture texture, gpu.SamplerOptions? sampler})
  >
  boundTextures = [];

  @override
  bool bindTexture(
    gpu.UniformSlot slot,
    gpu.Texture texture, {
    gpu.SamplerOptions? sampler,
  }) {
    boundTextures.add((slot: slot, texture: texture, sampler: sampler));
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeUniformSlot extends gpu.UniformSlot {
  _FakeUniformSlot(this.name);

  final String name;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeShader extends gpu.Shader {
  @override
  gpu.UniformSlot getUniformSlot(String name) => _FakeUniformSlot(name);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _NoopTransientWriter implements TransientWriter {
  @override
  gpu.BufferView emplace(ByteData bytes) => throw UnimplementedError();
}

final class _RecordingMutationListener implements MaterialMutationListener {
  int count = 0;

  @override
  void onMaterialMutated() => count++;
}

void main() {
  late _FakeGpuBackend backend;

  setUp(() {
    backend = _FakeGpuBackend();
    gpu.installGpuBackend(backend);
    // Drain any leftover pending mipmaps from previous tests.
    LiveTexture.flushPendingMipmaps((_) {});
  });

  group('LiveTexture', () {
    test(
      'starts empty, updates TextureSource, notifies listeners, and releases replaced textures',
      () async {
        final live = LiveTexture();
        expect(live.sampledTexture, isNull);
        expect(live.texture, isNull);
        expect(live.width, 0);
        expect(live.height, 0);
        expect(live.updateCount, 0);
        expect(live.isDisposed, isFalse);
        expect(live.sampledSampler.minFilter, gpu.MinMagFilter.linear);
        expect(
          live.sampledSampler.widthAddressMode,
          gpu.SamplerAddressMode.clampToEdge,
        );
        expect(live.sampledSampler.mipFilter, gpu.MipFilter.nearest);

        var notifications = 0;
        live.addListener(() => notifications++);

        final img1 = _FakeImage(8, 4);
        await live.update(img1);
        final tex1 = live.sampledTexture as _FakeTexture?;
        expect(tex1, isNotNull);
        expect(live.width, 8);
        expect(live.height, 4);
        expect(live.updateCount, 1);
        expect(notifications, 1);
        expect(img1.disposed, isFalse);

        final img2 = _FakeImage(16, 16);
        await live.update(img2);
        final tex2 = live.sampledTexture as _FakeTexture?;
        expect(tex2, isNotNull);
        expect(identical(tex1, tex2), isFalse);
        expect(tex1!.released, isTrue);
        expect(tex2!.released, isFalse);
        expect(live.width, 16);
        expect(live.height, 16);
        expect(live.updateCount, 2);
        expect(notifications, 2);
        expect(img1.disposed, isFalse);
        expect(img2.disposed, isFalse);

        live.dispose();
        expect(live.isDisposed, isTrue);
        expect(live.sampledTexture, isNull);
        expect(tex2.released, isTrue);
        expect(backend.fakeHost.releasedTextures, [tex1, tex2]);
        expect(img2.disposed, isFalse);

        // Idempotent disposal does not release again.
        live.dispose();
        expect(backend.fakeHost.releasedTextures, [tex1, tex2]);

        await expectLater(live.update(img1), throwsStateError);
      },
    );

    test('wraps opaque unmipped native image with zero copy', () async {
      final live = LiveTexture();
      final img = _FakeImage(16, 16);

      await live.update(img, opaque: true);
      final tex = live.sampledTexture as _FakeTexture;
      expect(tex.fromZeroCopyWrap, isTrue);
      expect(backend.fakeHost.imageToTextureCalls, 1);
      expect(backend.fakeHost.readImageCalls, 0);
      expect(live.debugMipmapsDirty, isFalse);

      live.dispose();
    });

    test(
      'reads back straight alpha when translucent even if native wrap is available',
      () async {
        final live = LiveTexture();
        final pixels = Uint8List.fromList([
          200, 100, 50, 128, // straight alpha pixel
          0, 255, 0, 64,
        ]);
        final img = _FakeImage(2, 1, straightRgba: pixels);

        await live.update(img, opaque: false);
        final tex = live.sampledTexture as _FakeTexture;
        expect(tex.fromZeroCopyWrap, isFalse);
        expect(backend.fakeHost.imageToTextureCalls, 0);
        expect(backend.fakeHost.readImageCalls, 1);
        expect(backend.fakeHost.readFormats, [
          gpu.HostImageFormat.rawStraightRgba,
        ]);
        expect(tex.lastOverwrittenBytes!.buffer.asUint8List(), pixels);

        live.dispose();
      },
    );

    test(
      'uses direct GPU upload when backend supports it without CPU readback',
      () async {
        backend.fakeHost.canWrapImage = false;
        final live = LiveTexture();
        final img = _FakeImage(32, 32, directUploadable: true);

        await live.update(img);
        final tex = live.sampledTexture as _FakeTexture;
        expect(tex.fromDirectUpload, isTrue);
        expect(backend.uploadHostImageCalls, 1);
        expect(backend.lastUploadGenerateMipmaps, isFalse);
        expect(backend.fakeHost.readImageCalls, 0);

        live.dispose();
      },
    );

    test(
      'queues frame-time mipmap generation when sampling requests mipmaps',
      () async {
        final previousProbe = platformMipSamplingWorks;
        platformMipSamplingWorks = true;
        addTearDown(() => platformMipSamplingWorks = previousProbe);

        final live = LiveTexture(
          sampling: const TextureSampling(mipmaps: true, maxMipmapLevels: 3),
        );
        final img1 = _FakeImage(16, 16, directUploadable: true);
        final img2 = _FakeImage(16, 16, directUploadable: true);

        // Even with opaque: true, mipmaps prevent single-mip zero-copy wrap.
        await live.update(img1, opaque: true);
        final tex1 = live.sampledTexture as _FakeTexture;
        expect(tex1.fromZeroCopyWrap, isFalse);
        expect(tex1.mipLevelCount, 3);
        expect(tex1.enableRenderTargetUsage, isTrue);
        expect(backend.lastUploadGenerateMipmaps, isFalse);
        expect(live.debugMipmapsDirty, isTrue);
        expect(LiveTexture.hasPendingMipmaps, isTrue);

        // A second update before the frame renders replaces tex1 and only
        // flushes tex2 once.
        await live.update(img2, opaque: true);
        final tex2 = live.sampledTexture as _FakeTexture;
        expect(tex1.released, isTrue);

        final generated = <gpu.Texture>[];
        LiveTexture.flushPendingMipmaps(generated.add);
        expect(generated, [tex2]);
        expect(live.debugMipmapsDirty, isFalse);
        expect(LiveTexture.hasPendingMipmaps, isFalse);

        // Disposing while dirty clears pending mipmaps cleanly.
        await live.update(img1);
        expect(LiveTexture.hasPendingMipmaps, isTrue);
        live.dispose();
        expect(LiveTexture.hasPendingMipmaps, isFalse);
        generated.clear();
        LiveTexture.flushPendingMipmaps(generated.add);
        expect(generated, isEmpty);
      },
    );

    test(
      'discards stale async readback when superseded by newer update or dispose',
      () async {
        backend.fakeHost.canWrapImage = false;
        final live = LiveTexture();

        final slowRead = Completer<ByteData?>();
        backend.fakeHost.pendingRead = slowRead;
        final img1 = _FakeImage(4, 4);
        final firstUpdate = live.update(img1);

        // Newer direct update finishes immediately while first readback is in flight.
        final img2 = _FakeImage(8, 8, directUploadable: true);
        await live.update(img2);
        final tex2 = live.sampledTexture as _FakeTexture;
        expect(live.updateCount, 1);

        // Now resolve the stale readback; it must be ignored.
        slowRead.complete(ByteData(4 * 4 * 4));
        await firstUpdate;
        expect(identical(live.sampledTexture, tex2), isTrue);
        expect(live.updateCount, 1);
        expect(backend.fakeContext.createdTextures, isEmpty);

        // Dispose while another async readback is in flight.
        final slowRead2 = Completer<ByteData?>();
        backend.fakeHost.pendingRead = slowRead2;
        final pendingUpdate = live.update(img1);
        live.dispose();
        slowRead2.complete(ByteData(4 * 4 * 4));
        await pendingUpdate;
        expect(live.sampledTexture, isNull);
        expect(backend.fakeContext.createdTextures, isEmpty);
      },
    );

    test('rejects non-positive image dimensions', () async {
      final live = LiveTexture();
      await expectLater(live.update(_FakeImage(0, 4)), throwsArgumentError);
      await expectLater(live.update(_FakeImage(4, 0)), throwsArgumentError);
      live.dispose();
    });

    test(
      're-queues both failing and remaining textures when mipmap generation throws',
      () async {
        final previousProbe = platformMipSamplingWorks;
        platformMipSamplingWorks = true;
        addTearDown(() => platformMipSamplingWorks = previousProbe);

        backend.fakeHost.canWrapImage = false;
        final liveA = LiveTexture(
          sampling: const TextureSampling(mipmaps: true),
        );
        final liveB = LiveTexture(
          sampling: const TextureSampling(mipmaps: true),
        );
        addTearDown(() {
          liveA.dispose();
          liveB.dispose();
        });

        await liveA.update(_FakeImage(4, 4, directUploadable: true));
        await liveB.update(_FakeImage(8, 8, directUploadable: true));
        final texA = liveA.sampledTexture!;
        final texB = liveB.sampledTexture!;

        var attempts = 0;
        expect(
          () => LiveTexture.flushPendingMipmaps((texture) {
            attempts++;
            if (attempts == 1) throw StateError('transient mip error');
          }),
          throwsStateError,
        );
        expect(liveA.debugMipmapsDirty, isTrue);
        expect(liveB.debugMipmapsDirty, isTrue);
        expect(LiveTexture.hasPendingMipmaps, isTrue);

        final retried = <gpu.Texture>[];
        LiveTexture.flushPendingMipmaps(retried.add);
        expect(retried, equals([texA, texB]));
        expect(liveA.debugMipmapsDirty, isFalse);
        expect(liveB.debugMipmapsDirty, isFalse);
        expect(LiveTexture.hasPendingMipmaps, isFalse);
      },
    );

    test('caches sampledSampler until sampling changes', () {
      final live = LiveTexture();
      addTearDown(live.dispose);
      final initial = live.sampledSampler;
      expect(identical(live.sampledSampler, initial), isTrue);

      live.sampling = const TextureSampling(mipmaps: true);
      final updated = live.sampledSampler;
      expect(identical(updated, initial), isFalse);
      expect(identical(live.sampledSampler, updated), isTrue);
    });

    test(
      'TransientTexturePool.pruneUnusedScoped evicts stale resize sizes while keeping steady sizes',
      () {
        final pool = TransientTexturePool(framesInFlight: 2);
        addTearDown(pool.clear);

        // Steady size across frames: allocates once per ring slot and releases nothing.
        final steadyAllocated = <_FakeTexture>[];
        for (var frame = 0; frame < 4; frame++) {
          pool.beginFrame();
          final tex =
              pool.acquireScoped(
                    const TransientTextureDescriptor.color(
                      width: 16,
                      height: 16,
                      format: gpu.PixelFormat.r8g8b8a8UNormInt,
                      debugName: 'mip_stage',
                    ),
                  )
                  as _FakeTexture;
          pool.releaseScoped(tex);
          pool.pruneUnusedScoped();
          if (!steadyAllocated.contains(tex)) steadyAllocated.add(tex);
        }
        expect(steadyAllocated.length, 2);
        expect(steadyAllocated.every((t) => !t.released), isTrue);

        // Continuously resizing across frames: stale sizes age out after
        // framesInFlight (2) frames and are eagerly released.
        final resized = <_FakeTexture>[];
        for (var i = 0; i < 6; i++) {
          final size = 20 + i * 4;
          pool.beginFrame();
          final tex =
              pool.acquireScoped(
                    TransientTextureDescriptor.color(
                      width: size,
                      height: size,
                      format: gpu.PixelFormat.r8g8b8a8UNormInt,
                      debugName: 'mip_stage',
                    ),
                  )
                  as _FakeTexture;
          pool.releaseScoped(tex);
          pool.pruneUnusedScoped();
          resized.add(tex);
        }
        // The steady 16x16 pair plus the first four resized sizes (indices 0..3)
        // have aged >= 2 frames and must be released; only the last two sizes
        // (indices 4..5, 36x36 and 40x40) remain resident.
        expect(steadyAllocated.every((t) => t.released), isTrue);
        for (var i = 0; i < 4; i++) {
          expect(resized[i].released, isTrue, reason: 'size index $i');
        }
        expect(resized[4].released, isFalse);
        expect(resized[5].released, isFalse);
        expect(pool.residentBytes, (36 * 36 + 40 * 40) * 4);
      },
    );

    test(
      'MaterialParameters.setTextureSource resolves LiveTexture dynamically across updates without re-binding',
      () async {
        backend.fakeHost.canWrapImage = false;
        final live = LiveTexture();
        addTearDown(live.dispose);

        final params = MaterialParameters.withLayout(
          blockName: 'MaterialParams',
          blockSizeBytes: 0,
          parameters: const {},
          samplers: const {'base_color_texture': FmatHintKind.defaultWhite},
        );
        // Bind once before the first frame arrives (matching clearcoat /
        // transmission PhysicalMaterialVariant preparation).
        params.setTextureSource('base_color_texture', live);

        final pass = _RecordingRenderPass();
        final shader = _FakeShader();
        final transients = _NoopTransientWriter();

        // Draw 0 (before first frame): binds placeholder texture safely.
        params.bind(pass, shader, transients);
        expect(pass.boundTextures, hasLength(1));
        expect(pass.boundTextures.last.texture, isNot(isNull));
        expect(
          identical(pass.boundTextures.last.sampler, placeholderSampler),
          isTrue,
        );
        expect(params.getTexture('base_color_texture'), isNull);

        // Push frame 1: next draw binds frame 1 without re-binding the material.
        await live.update(_FakeImage(4, 4, directUploadable: true));
        final tex1 = live.sampledTexture as _FakeTexture;
        params.bind(pass, shader, transients);
        expect(identical(pass.boundTextures.last.texture, tex1), isTrue);
        expect(
          identical(pass.boundTextures.last.sampler, live.sampledSampler),
          isTrue,
        );
        expect(
          identical(params.getTexture('base_color_texture'), tex1),
          isTrue,
        );

        // Push frame 2 (releases frame 1): next draw binds frame 2, never tex1.
        await live.update(_FakeImage(8, 8, directUploadable: true));
        final tex2 = live.sampledTexture as _FakeTexture;
        expect(tex1.released, isTrue);
        expect(identical(tex2, tex1), isFalse);
        params.bind(pass, shader, transients);
        expect(identical(pass.boundTextures.last.texture, tex2), isTrue);
        expect(
          identical(params.getTexture('base_color_texture'), tex2),
          isTrue,
        );

        // Changing sampling is observed on the next bind without re-binding.
        live.sampling = const TextureSampling(
          minFilter: gpu.MinMagFilter.nearest,
          magFilter: gpu.MinMagFilter.nearest,
        );
        params.bind(pass, shader, transients);
        expect(
          identical(pass.boundTextures.last.sampler, live.sampledSampler),
          isTrue,
        );
      },
    );

    test(
      'notifies material mutation on update, sampling change, and dispose',
      () async {
        backend.fakeHost.canWrapImage = false;
        final listener = _RecordingMutationListener();
        addMaterialMutationListener(listener);
        addTearDown(() => removeMaterialMutationListener(listener));

        final live = LiveTexture();
        var liveNotifications = 0;
        live.addListener(() => liveNotifications++);

        await live.update(_FakeImage(4, 4, directUploadable: true));
        expect(listener.count, 1);
        expect(liveNotifications, 1);

        live.sampling = const TextureSampling(
          minFilter: gpu.MinMagFilter.nearest,
        );
        expect(listener.count, 2);
        expect(liveNotifications, 2);

        live.dispose();
        expect(listener.count, 3);
      },
    );

    test(
      'async readback re-evaluates sampling.mipmaps after await and releases texture if overwrite throws',
      () async {
        final previousProbe = platformMipSamplingWorks;
        platformMipSamplingWorks = true;
        addTearDown(() => platformMipSamplingWorks = previousProbe);

        backend.fakeHost.canWrapImage = false;
        final live = LiveTexture();
        addTearDown(live.dispose);

        final readCompleter = Completer<ByteData?>();
        backend.fakeHost.pendingRead = readCompleter;
        final future = live.update(_FakeImage(8, 8));

        // Flip mipmaps on while async readImage is in flight.
        live.sampling = const TextureSampling(mipmaps: true);
        readCompleter.complete(ByteData(8 * 8 * 4));
        await future;

        final tex = live.sampledTexture as _FakeTexture;
        expect(tex.mipLevelCount, greaterThan(1));
        expect(live.debugMipmapsDirty, isTrue);

        // If overwrite throws, the freshly created texture must be released.
        backend.fakeHost.pendingRead = null;
        backend.fakeContext.throwOnNextOverwrite = true;
        final beforeCount = backend.fakeContext.createdTextures.length;
        await expectLater(live.update(_FakeImage(4, 4)), throwsStateError);
        expect(backend.fakeContext.createdTextures.length, beforeCount + 1);
        expect(backend.fakeContext.createdTextures.last.released, isTrue);
        // Previous texture stays intact.
        expect(identical(live.sampledTexture, tex), isTrue);
        expect(tex.released, isFalse);
      },
    );

    test(
      'MaterialParameters.setTextureSource validates texture type at bind time when source starts empty',
      () async {
        backend.fakeHost.canWrapImage = false;
        backend.fakeContext.supportTextureArrays = true;
        final live = LiveTexture();
        addTearDown(live.dispose);

        final params = MaterialParameters.withLayout(
          blockName: 'MaterialParams',
          blockSizeBytes: 0,
          parameters: const {},
          samplers: const {'layers': FmatHintKind.defaultWhite},
          samplerTypes: const {'layers': FmatType.sampler2DArray},
        );
        // Initially empty: defers type check until a frame arrives.
        params.setTextureSource('layers', live);

        await live.update(_FakeImage(4, 4, directUploadable: true));
        expect(
          () => params.bind(
            _RecordingRenderPass(),
            _FakeShader(),
            _NoopTransientWriter(),
          ),
          throwsArgumentError,
        );
      },
    );
  });

  group('Texture2D.fromImage direct upload', () {
    test('uses uploadHostImage with GPU mips and skips readImage', () async {
      backend.fakeHost.canWrapImage = false;
      final img = _FakeImage(16, 16, directUploadable: true);

      final texture = await Texture2D.fromImage(
        img,
        sampling: const TextureSampling(mipmaps: true, maxMipmapLevels: 3),
      );
      final fakeTex = texture.gpuTexture as _FakeTexture;
      expect(fakeTex.fromDirectUpload, isTrue);
      expect(fakeTex.mipLevelCount, 3);
      expect(backend.uploadHostImageCalls, 1);
      expect(backend.lastUploadGenerateMipmaps, isTrue);
      expect(backend.fakeHost.readImageCalls, 0);
    });
  });

  // Impeller's GLES backend leaks every frame once an image has been wrapped,
  // so the host turns wrapping off there (GpuCapabilities.imageToTexture).
  // Texture2D must ask the host rather than wrap through Texture.fromImage.
  group(
    'Texture2D.fromImage wraps a host image only where the host allows',
    () {
      test(
        'an opaque unmipped image is read back where wrapping is off',
        () async {
          backend.fakeHost.canWrapImage = false;
          final img = _FakeImage(8, 8);

          final texture = await Texture2D.fromImage(
            img,
            sampling: const TextureSampling(mipmaps: false),
            opaque: true,
          );

          final fakeTex = texture.gpuTexture as _FakeTexture;
          expect(fakeTex.fromZeroCopyWrap, isFalse);
          expect(backend.textureFromImageCalls, 0);
          expect(backend.fakeHost.readImageCalls, 1);
        },
      );

      test(
        'an opaque unmipped image is wrapped where wrapping is on',
        () async {
          final img = _FakeImage(8, 8);

          final texture = await Texture2D.fromImage(
            img,
            sampling: const TextureSampling(mipmaps: false),
            opaque: true,
          );

          final fakeTex = texture.gpuTexture as _FakeTexture;
          expect(fakeTex.fromZeroCopyWrap, isTrue);
          expect(backend.fakeHost.imageToTextureCalls, 1);
          expect(backend.fakeHost.readImageCalls, 0);
        },
      );
    },
  );
}
