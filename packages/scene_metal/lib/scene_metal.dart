/// Apple Silicon backend for Scene on the standalone Dart VM.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:apple_metal/apple_metal.dart';
import 'package:apple_metal/raw.dart'
    as raw
    show CAMetalLayer, ObjCBlock_ffiVoid_idMTLCommandBuffer;
import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:objective_c/objective_c.dart' as objc;
import 'package:scene_core/gpu_backend.dart';
import 'package:scene_core/host.dart';
import 'package:scene_core/shader_bundle.dart' as bundle;

part 'src/resources.dart';
part 'src/optimizations.dart';
part 'src/shaders.dart';
part 'src/commands.dart';
part 'src/native_commands.dart';
part 'src/compute.dart';
part 'src/multi_draw.dart';
part 'src/host.dart';
part 'src/window.dart';

/// Installs Scene's file and image host and a single Metal command queue.
/// Call once before Scene.preload() or creating GPU resources.
/// The experimental [optimizations] are opt-in. Pass [MetalOptimization.values]
/// to exercise the same paths as the standalone showcase.
MetalBackend installMetal({
  required Directory root,
  required Directory engine,
  Directory? shaderDirectory,
  Iterable<MetalOptimization> optimizations = const [],
}) {
  final files = _Files(root, engine, shaderDirectory);
  installSceneHost(_Host(files));
  final backend = MetalBackend._(
    files,
    Set<MetalOptimization>.unmodifiable(optimizations),
  );
  installGpuBackend(backend);
  return backend;
}

final class MetalBackend extends GpuBackend with _MetalCompute {
  MetalBackend._(this.assets, Set<MetalOptimization> options)
    : _context = _Context(options);
  final AssetSource assets;
  final _libraries = <String, _Library>{};
  @override
  final _Context _context;

  /// Applies the optional interactive priority only until [produce] returns.
  /// Wrap animation, update and submission here, then await completion outside.
  T runFrame<T>(T Function() produce) =>
      _context.options.contains(MetalOptimization.qos)
      ? _interactive(produce)
      : produce();
  @override
  GpuContext get context => _context;
  @override
  late final host = _Images(_context);
  @override
  Future<void> initialize() async {}
  String get deviceName => _context.device.name;

  /// Capture render, compute and blit submissions made synchronously by [encode].
  /// Read [MetalGpuTiming.elapsed] after the frame's completion future fires.
  ({T result, MetalGpuTiming timing}) timeGpuWork<T>(T Function() encode) {
    if (_context.timing != null) {
      throw StateError('Cannot nest GPU timing scopes');
    }
    final timing = MetalGpuTiming._();
    _context.timing = timing;
    try {
      return (result: objc.autoReleasePool(encode), timing: timing);
    } finally {
      _context.timing = null;
    }
  }

  @override
  PixelFormat get reversedDepthStencilFormat => .d32FloatS8UInt;
  @override
  Future<ShaderLibrary> loadShaderLibraryAsync(String assetName) async =>
      _libraries[assetName] ??= _Library(
        _context,
        await assets.load(assetName),
        assetKey: assetName,
      );
  @override
  Future<ShaderLibrary> loadShaderLibraryFromBytesAsync(ByteData bytes) async =>
      _Library(_context, bytes);
  @override
  Future<void> reinitializeShaderLibraryAsync(String assetKey) async {
    _libraries[assetKey]?.reload(
      await assets.load(assetKey),
      assetKey: assetKey,
    );
    bumpShaderLibraryGeneration(assetKey);
  }

  @override
  Future<String?> reinitializeShaderLibraryFromBytesAsync(
    ShaderLibrary library,
    ByteData bytes,
  ) async {
    (library as _Library).reload(bytes);
    return null;
  }

  @override
  ShaderLibrary compileShaderLibraryInline(
    Map<String, ({String source, ShaderStage stage})> shaders,
  ) => throw UnsupportedError('Metal requires a metal_desktop shader bundle');
  @override
  ({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
  createGeometryBuffers(int vertexBytes, int indexBytes) => (
    vertex: context.createDeviceBuffer(.hostVisible, vertexBytes),
    index: context.createDeviceBuffer(.hostVisible, indexBytes),
    indexBaseOffset: 0,
  );
  @override
  bool writeGeometryData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) => buffer.overwrite(
    ByteData.sublistView(source),
    destinationOffsetInBytes: destinationOffsetInBytes,
  );
  @override
  bool get supportsTextureReadback => true;
  @override
  Future<Uint8List> readTextureAsync(
    Texture texture, {
    int mipLevel = 0,
    int slice = 0,
  }) async => (texture as _Texture).read(mipLevel, slice);
  @override
  Texture textureFromImage(GpuContext gpuContext, HostImage image) =>
      host.imageToTexture(image)!;
  @override
  Future<Texture?> createTextureFromEncodedImage(
    Uint8List encoded, {
    MipContent content = MipContent.color,
    bool mipmaps = true,
    int? maxMipLevels,
    int? maxSize,
  }) async {
    // Let Scene's decoder build color-correct mip chains for this path.
    if (mipmaps) return null;
    return host.imageToTexture(_decode(encoded, maxSize: maxSize));
  }

  @override
  Future<HostImage> presentTextureAsImage(
    Texture texture, {
    bool transferOwnership = false,
  }) => host.present(texture, transferOwnership: transferOwnership);
  @override
  Surface createSurface({required int width, required int height}) =>
      throw UnsupportedError('Use ExternalRenderTarget.texture on macOS');
  @override
  void discardCommandBuffer(CommandBuffer commandBuffer) =>
      (commandBuffer as _Commands).endPass();
}
