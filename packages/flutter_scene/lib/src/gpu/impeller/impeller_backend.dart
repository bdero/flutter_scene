/// Impeller's implementation of the GPU interface, over `package:flutter_gpu`.
///
/// Flutter GPU is a handle on Impeller's own context, so every class here
/// wraps one Flutter GPU object and forwards to it. Values the engine passes
/// in (attachments, samplers, views) keep their Flutter GPU twin in their
/// `backendData` slot and are brought up to date in place on each use, so a
/// steady frame allocates nothing here beyond what Flutter GPU itself does.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu/gpu.dart' as fg;

import 'package:scene_core/src/gpu/api/_gpu.dart';
import 'package:scene_core/src/gpu/shared/encoded_image_types.dart';
import 'package:scene_core/src/gpu/shared/external_target.dart';
import 'package:scene_core/src/gpu/shared/gpu_capabilities.dart';
import 'package:scene_core/src/gpu/shared/gpu_compute_limits.dart';
import 'package:scene_core/src/gpu/shared/shader_library_sources.dart';
import 'package:scene_core/src/gpu/shared/texture_size_search.dart';

/// A backend that draws through Flutter GPU.
GpuBackend createImpellerBackend() => _ImpellerBackend();

// ---------------------------------------------------------------------------
// Enum tables. Built by name, so an engine whose enum lacks a value this
// package knows (or has grown one it does not) maps what both sides share.
// ---------------------------------------------------------------------------

List<T?> _byName<S extends Enum, T extends Enum>(List<S> from, List<T> to) {
  final names = <String, T>{for (final value in to) value.name: value};
  return [for (final value in from) names[value.name]];
}

Never _unmapped(Enum value) => throw UnsupportedError(
  'This Flutter GPU runtime has no ${value.runtimeType}.${value.name}.',
);

final _storageTo = _byName(StorageMode.values, fg.StorageMode.values);
final _storageFrom = _byName(fg.StorageMode.values, StorageMode.values);
final _formatTo = _byName(PixelFormat.values, fg.PixelFormat.values);
final _formatFrom = _byName(fg.PixelFormat.values, PixelFormat.values);
final _textureTypeTo = _byName(TextureType.values, fg.TextureType.values);
final _textureTypeFrom = _byName(fg.TextureType.values, TextureType.values);
final _compressionTo = _byName(
  TextureCompressionFamily.values,
  fg.TextureCompressionFamily.values,
);
final _blendFactorTo = _byName(BlendFactor.values, fg.BlendFactor.values);
final _blendOpTo = _byName(BlendOperation.values, fg.BlendOperation.values);
final _loadTo = _byName(LoadAction.values, fg.LoadAction.values);
final _storeTo = _byName(StoreAction.values, fg.StoreAction.values);
final _minMagTo = _byName(MinMagFilter.values, fg.MinMagFilter.values);
final _mipTo = _byName(MipFilter.values, fg.MipFilter.values);
final _addressTo = _byName(
  SamplerAddressMode.values,
  fg.SamplerAddressMode.values,
);
final _indexTypeTo = _byName(IndexType.values, fg.IndexType.values);
final _primitiveTo = _byName(PrimitiveType.values, fg.PrimitiveType.values);
final _cullTo = _byName(CullMode.values, fg.CullMode.values);
final _windingTo = _byName(WindingOrder.values, fg.WindingOrder.values);
final _polygonTo = _byName(PolygonMode.values, fg.PolygonMode.values);
final _compareTo = _byName(CompareFunction.values, fg.CompareFunction.values);
final _stencilOpTo = _byName(
  StencilOperation.values,
  fg.StencilOperation.values,
);
final _stencilFaceTo = _byName(StencilFace.values, fg.StencilFace.values);
final _vertexFormatTo = _byName(VertexFormat.values, fg.VertexFormat.values);
final _stepModeTo = _byName(VertexStepMode.values, fg.VertexStepMode.values);

fg.StorageMode _storage(StorageMode v) => _storageTo[v.index] ?? _unmapped(v);
fg.PixelFormat _format(PixelFormat v) => _formatTo[v.index] ?? _unmapped(v);
fg.BlendFactor _blendFactor(BlendFactor v) =>
    _blendFactorTo[v.index] ?? _unmapped(v);
fg.BlendOperation _blendOp(BlendOperation v) =>
    _blendOpTo[v.index] ?? _unmapped(v);
fg.LoadAction _load(LoadAction v) => _loadTo[v.index] ?? _unmapped(v);
fg.StoreAction _store(StoreAction v) => _storeTo[v.index] ?? _unmapped(v);
fg.CompareFunction _compare(CompareFunction v) =>
    _compareTo[v.index] ?? _unmapped(v);
fg.StencilOperation _stencilOp(StencilOperation v) =>
    _stencilOpTo[v.index] ?? _unmapped(v);

// Both layered texture APIs postdate this package's floor. The layered paths
// reach that API by name and report no support on an engine without it.
// TODO(min-flutter-3.50): call the Flutter GPU members directly once the
// minimum Flutter version is 3.50 or newer.
// TODO(flutter-gpu-texture3d): no engine has 3D textures yet. When
// flutter/flutter#197355 merges, check the names this file reaches for
// (TextureType.texture3D, doesSupportTexture3D, maxTexture3DSize, the depth
// argument of createTexture and Texture.depth) against what landed and run the
// volume tests on that engine. Call them directly once it is the minimum.
final fg.TextureType? _fgTexture2DArray =
    _textureTypeTo[TextureType.texture2DArray.index];
final fg.TextureType? _fgTexture3D =
    _textureTypeTo[TextureType.texture3D.index];

// ---------------------------------------------------------------------------
// Downcasts. Every value that crosses the interface is one of this backend's
// own in a build that selected it.
// ---------------------------------------------------------------------------

extension on Texture {
  fg.Texture get raw => (this as ImpellerTexture).raw;
}

extension on DeviceBuffer {
  fg.DeviceBuffer get raw => (this as ImpellerDeviceBuffer).raw;
}

extension on Shader {
  fg.Shader get raw => (this as ImpellerShader).raw;
}

extension on UniformSlot {
  fg.UniformSlot get raw => (this as ImpellerUniformSlot).raw;
}

fg.BufferView _view(BufferView view) =>
    (view.backendData ??= fg.BufferView(
          view.buffer.raw,
          offsetInBytes: view.offsetInBytes,
          lengthInBytes: view.lengthInBytes,
        ))
        as fg.BufferView;

fg.SamplerOptions _sampler(SamplerOptions options) {
  var twin = options.backendData as fg.SamplerOptions?;
  if (twin == null) options.backendData = twin = fg.SamplerOptions();
  return twin
    ..minFilter = _minMagTo[options.minFilter.index]!
    ..magFilter = _minMagTo[options.magFilter.index]!
    ..mipFilter = _mipTo[options.mipFilter.index]!
    ..widthAddressMode = _addressTo[options.widthAddressMode.index]!
    ..heightAddressMode = _addressTo[options.heightAddressMode.index]!
    ..maxAnisotropy = options.maxAnisotropy;
}

fg.ColorAttachment _colorAttachment(ColorAttachment attachment) {
  final texture = attachment.texture.raw;
  var twin = attachment.backendData as fg.ColorAttachment?;
  if (twin == null) {
    attachment.backendData = twin = fg.ColorAttachment(texture: texture);
  }
  return twin
    ..loadAction = _load(attachment.loadAction)
    ..storeAction = _store(attachment.storeAction)
    ..clearValue = attachment.clearValue
    ..texture = texture
    ..mipLevel = attachment.mipLevel
    ..slice = attachment.slice
    ..resolveTexture = attachment.resolveTexture?.raw;
}

fg.DepthStencilAttachment _depthStencilAttachment(
  DepthStencilAttachment attachment,
) {
  final texture = attachment.texture.raw;
  var twin = attachment.backendData as fg.DepthStencilAttachment?;
  if (twin == null) {
    attachment.backendData = twin = fg.DepthStencilAttachment(texture: texture);
  }
  return twin
    ..depthLoadAction = _load(attachment.depthLoadAction)
    ..depthStoreAction = _store(attachment.depthStoreAction)
    ..depthClearValue = attachment.depthClearValue
    ..stencilLoadAction = _load(attachment.stencilLoadAction)
    ..stencilStoreAction = _store(attachment.stencilStoreAction)
    ..stencilClearValue = attachment.stencilClearValue
    ..texture = texture
    ..mipLevel = attachment.mipLevel
    ..slice = attachment.slice;
}

fg.RenderTarget _renderTarget(RenderTarget target) {
  final depthStencil = target.depthStencilAttachment;
  return fg.RenderTarget(
    colorAttachments: [
      for (final color in target.colorAttachments) _colorAttachment(color),
    ],
    depthStencilAttachment: depthStencil == null
        ? null
        : _depthStencilAttachment(depthStencil),
  );
}

fg.VertexLayout _vertexLayout(VertexLayout layout) => fg.VertexLayout(
  buffers: [
    for (final buffer in layout.buffers)
      fg.VertexBuffer(
        strideInBytes: buffer.strideInBytes,
        stepMode:
            _stepModeTo[buffer.stepMode.index] ?? _unmapped(buffer.stepMode),
        attributes: [
          for (final attribute in buffer.attributes)
            fg.VertexAttribute(
              name: attribute.name,
              format:
                  _vertexFormatTo[attribute.format.index] ??
                  _unmapped(attribute.format),
              offsetInBytes: attribute.offsetInBytes,
            ),
        ],
      ),
  ],
);

// ---------------------------------------------------------------------------
// Resources.
// ---------------------------------------------------------------------------

/// A Flutter GPU context.
final class ImpellerGpuContext extends GpuContext {
  ImpellerGpuContext(this.raw);

  final fg.GpuContext raw;

  @override
  PixelFormat get defaultColorFormat =>
      _formatFrom[raw.defaultColorFormat.index]!;

  @override
  PixelFormat get defaultStencilFormat =>
      _formatFrom[raw.defaultStencilFormat.index]!;

  @override
  PixelFormat get defaultDepthStencilFormat =>
      _formatFrom[raw.defaultDepthStencilFormat.index]!;

  @override
  int get minimumUniformByteAlignment => raw.minimumUniformByteAlignment;

  @override
  bool get doesSupportOffscreenMSAA => raw.doesSupportOffscreenMSAA;

  @override
  bool get doesSupportFramebufferRenderMipmap =>
      raw.doesSupportFramebufferRenderMipmap;

  @override
  bool get doesSupportManuallyMippedTextures =>
      raw.doesSupportManuallyMippedTextures;

  /// False on engines older than Flutter 3.50, and where the backend has
  /// none.
  @override
  bool get doesSupportTextureArrays {
    if (_fgTexture2DArray == null) return false;
    try {
      return (raw as dynamic).doesSupportTextureArrays as bool;
    } on NoSuchMethodError {
      return false;
    }
  }

  // Each limit arrives with its own engine change, so each is read alone, and
  // a texture kind is never taken as supported from its enum value alone.
  static int? _limit(int Function() read) {
    try {
      return read();
    } on NoSuchMethodError {
      return null;
    }
  }

  // TODO(flutter-gpu-array-layers): no engine reports this yet, so it is null
  // wherever arrays exist. When flutter/flutter#197361 merges, check the
  // getter's name against what landed.
  @override
  late final int? maxTextureArrayLayers = doesSupportTextureArrays
      ? _limit(() => (raw as dynamic).maxTextureArrayLayers as int)
      : 0;

  bool get doesSupportTexture3D {
    if (_fgTexture3D == null) return false;
    try {
      return (raw as dynamic).doesSupportTexture3D as bool;
    } on NoSuchMethodError {
      return false;
    }
  }

  @override
  late final int? maxTexture3DSize = doesSupportTexture3D
      ? _limit(() => (raw as dynamic).maxTexture3DSize as int)
      : 0;

  // Flutter GPU reports the limit from 3.53. Older engines refuse a texture
  // past it without saying what it is, so there this tries textures one texel
  // high, once. Impeller logs each refusal, and devices that take 8192 refuse
  // none.
  // TODO(max-texture-size): drop the search once the Flutter floor is 3.53.
  @override
  late final int maxTextureSize =
      _reportedMaxTextureSize ??
      searchMaxTextureSize((side) {
        try {
          raw.createTexture(_storage(StorageMode.devicePrivate), side, 1);
          return true;
        } on Exception {
          return false;
        }
      });

  // The largest side a render pass can attach, or null where Flutter GPU does
  // not say.
  int? get _reportedMaxTextureSize {
    try {
      final context = raw as dynamic;
      final width = context.maxRenderTargetWidth as int;
      final height = context.maxRenderTargetHeight as int;
      final side = width < height ? width : height;
      return side > 0 ? side : null;
    } on NoSuchMethodError {
      return null;
    }
  }

  @override
  DeviceBuffer createDeviceBuffer(StorageMode storageMode, int sizeInBytes) =>
      ImpellerDeviceBuffer(
        raw.createDeviceBuffer(_storage(storageMode), sizeInBytes),
      );

  @override
  DeviceBuffer createDeviceBufferWithCopy(ByteData data) =>
      ImpellerDeviceBuffer(raw.createDeviceBufferWithCopy(data));

  // The engine's transients ride its own arenas, so this is the shared bump
  // allocator over this context's buffers, not Flutter GPU's.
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
    validate16BitTexture(
      format,
      storageMode,
      sampleCount: sampleCount,
      enableRenderTargetUsage: enableRenderTargetUsage,
      enableShaderReadUsage: enableShaderReadUsage,
      enableShaderWriteUsage: enableShaderWriteUsage,
    );
    if (textureType == TextureType.texture2DArray ||
        textureType == TextureType.texture3D) {
      final volume = textureType == TextureType.texture3D;
      final type = volume ? _fgTexture3D : _fgTexture2DArray;
      // Support is checked before size, whose error for a missing kind says
      // less.
      if (volume) {
        if (!doesSupportTexture3D) {
          throw UnsupportedError(
            'Native 3D textures are not exposed by this Flutter GPU runtime; '
            'check Texture3D.isSupported or use Texture2DArray with '
            '<volume3d.glsl>.',
          );
        }
        if (enableShaderWriteUsage) {
          throw UnsupportedError('Flutter GPU volumes are sample-only.');
        }
        validateTextureSize(width, height, textureType, layerCount);
        // Flutter GPU keeps array layers and volume depth independent.
        final texture = (raw as dynamic).createTexture(
          _storage(storageMode),
          width,
          height,
          format: _format(format),
          textureType: type,
          enableRenderTargetUsage: enableRenderTargetUsage,
          enableShaderReadUsage: enableShaderReadUsage,
          sampleCount: sampleCount,
          mipLevelCount: mipLevelCount,
          depth: layerCount,
        );
        return ImpellerTexture(texture as fg.Texture);
      }
      if (type == null) {
        throw UnsupportedError(
          '2D-array textures need Flutter 3.50 or newer on native platforms.',
        );
      }
      validateTextureSize(width, height, textureType, layerCount);
      final texture = (raw as dynamic).createTexture(
        _storage(storageMode),
        width,
        height,
        format: _format(format),
        textureType: type,
        enableRenderTargetUsage: enableRenderTargetUsage,
        enableShaderReadUsage: enableShaderReadUsage,
        enableShaderWriteUsage: enableShaderWriteUsage,
        mipLevelCount: mipLevelCount,
        layerCount: layerCount,
      );
      return ImpellerTexture(texture as fg.Texture);
    }
    validateTextureSize(width, height, textureType, layerCount);
    return ImpellerTexture(
      raw.createTexture(
        _storage(storageMode),
        width,
        height,
        format: _format(format),
        sampleCount: sampleCount,
        textureType: textureType == null
            ? null
            : _textureTypeTo[textureType.index] ?? _unmapped(textureType),
        enableRenderTargetUsage: enableRenderTargetUsage,
        enableShaderReadUsage: enableShaderReadUsage,
        enableShaderWriteUsage: enableShaderWriteUsage,
        mipLevelCount: mipLevelCount,
      ),
    );
  }

  @override
  bool supportsTextureFormat(PixelFormat format) {
    if (!format.is16BitDataFormat) return super.supportsTextureFormat(format);
    // Null on an engine whose Flutter GPU has no format of this name.
    final mapped = _formatTo[format.index];
    return mapped != null && raw.supportsTextureFormat(mapped);
  }

  // TODO(flutter-gpu-16bit-formats): no engine has this query yet, so every
  // 16-bit format samples nearest here. Once flutter/flutter#197330 lands,
  // match the name it ships with and call it directly when the Flutter floor
  // reaches that release.
  @override
  bool supports16BitTextureLinearFiltering(PixelFormat format) {
    if (!format.is16BitDataFormat || !supportsTextureFormat(format)) {
      return false;
    }
    try {
      return (raw as dynamic).supports16BitTextureLinearFiltering(
            _format(format),
          )
          as bool;
    } on NoSuchMethodError {
      return false;
    }
  }

  @override
  bool supportsTextureCompression(TextureCompressionFamily family) {
    final mapped = _compressionTo[family.index];
    return mapped != null && raw.supportsTextureCompression(mapped);
  }

  @override
  CommandBuffer createCommandBuffer() => ImpellerCommandBuffer(raw);

  @override
  RenderPipeline createRenderPipeline(
    Shader vertexShader,
    Shader fragmentShader, {
    VertexLayout? vertexLayout,
  }) => ImpellerRenderPipeline(
    raw.createRenderPipeline(
      vertexShader.raw,
      fragmentShader.raw,
      vertexLayout: vertexLayout == null ? null : _vertexLayout(vertexLayout),
    ),
    vertexShader,
    fragmentShader,
  );
}

/// A Flutter GPU device buffer.
final class ImpellerDeviceBuffer extends DeviceBuffer {
  ImpellerDeviceBuffer(this.raw);

  final fg.DeviceBuffer raw;

  @override
  StorageMode get storageMode => _storageFrom[raw.storageMode.index]!;

  @override
  int get sizeInBytes => raw.sizeInBytes;

  @override
  bool get isValid => raw.isValid == true;

  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) =>
      raw.overwrite(
        sourceBytes,
        destinationOffsetInBytes: destinationOffsetInBytes,
      );

  // TODO(flutter-gpu-flush): Flutter GPU forwards a -1 length as SIZE_MAX,
  // which Impeller GLES rejects, leaving the buffer unuploaded
  // (flutter/flutter#194152). Drop the mapping once the fix ships in stable.
  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) => raw.flush(
    offsetInBytes: offsetInBytes,
    lengthInBytes: lengthInBytes < 0
        ? sizeInBytes - offsetInBytes
        : lengthInBytes,
  );
}

/// A Flutter GPU texture.
final class ImpellerTexture extends Texture {
  ImpellerTexture(this.raw);

  final fg.Texture raw;

  @override
  StorageMode get storageMode => _storageFrom[raw.storageMode.index]!;

  @override
  PixelFormat get format => _formatFrom[raw.format.index]!;

  @override
  int get width => raw.width;

  @override
  int get height => raw.height;

  @override
  int get sampleCount => raw.sampleCount;

  @override
  TextureType get textureType => _textureTypeFrom[raw.textureType.index]!;

  @override
  bool get enableRenderTargetUsage => raw.enableRenderTargetUsage;

  @override
  bool get enableShaderReadUsage => raw.enableShaderReadUsage;

  @override
  bool get enableShaderWriteUsage => raw.enableShaderWriteUsage;

  @override
  int get mipLevelCount => raw.mipLevelCount;

  @override
  int get layerCount {
    final type = raw.textureType;
    if (type == _fgTexture3D) return (raw as dynamic).depth as int;
    if (type == _fgTexture2DArray) return (raw as dynamic).layerCount as int;
    return 1;
  }

  @override
  bool get isValid => raw.isValid == true;

  @override
  int get sliceCount => raw.sliceCount;

  // Flutter GPU reports sizes per level, not per texel. Exact for the
  // uncompressed formats the engine asks about.
  @override
  int get bytesPerTexel {
    final texels = raw.width * raw.height;
    return texels == 0 ? 0 : raw.getBaseMipLevelSizeInBytes() ~/ texels;
  }

  @override
  int getMipLevelSizeInBytes(int mipLevel) =>
      raw.getMipLevelSizeInBytes(mipLevel);

  @override
  int getBaseMipLevelSizeInBytes() => raw.getBaseMipLevelSizeInBytes();

  @override
  void overwrite(ByteData sourceBytes, {int mipLevel = 0, int slice = 0}) =>
      raw.overwrite(sourceBytes, mipLevel: mipLevel, slice: slice);

  @override
  ui.Image asHostImage() => raw.asImage();
}

/// A slot in a Flutter GPU shader.
final class ImpellerUniformSlot extends UniformSlot {
  ImpellerUniformSlot(this.shader, this.raw);

  @override
  final ImpellerShader shader;

  final fg.UniformSlot raw;

  @override
  String get uniformName => raw.uniformName;

  @override
  int? get sizeInBytes => raw.sizeInBytes;

  @override
  int? getMemberOffsetInBytes(String memberName) =>
      raw.getMemberOffsetInBytes(memberName);
}

/// A Flutter GPU shader.
final class ImpellerShader extends Shader {
  ImpellerShader(this.raw);

  final fg.Shader raw;

  @override
  ShaderStage get stage => throw UnsupportedError(
    'Flutter GPU does not report a shader stage. Read it from the bundle.',
  );

  // Not cached. A slot resolves its indices lazily and a shader hot reload
  // leaves them stale, so the engine caches slots where it knows a shader's
  // generation, as it did when these were Flutter GPU's own objects.
  @override
  UniformSlot getUniformSlot(String uniformName) =>
      ImpellerUniformSlot(this, raw.getUniformSlot(uniformName));
}

/// A Flutter GPU shader library.
final class ImpellerShaderLibrary extends ShaderLibrary {
  ImpellerShaderLibrary._(this.raw);

  static final Expando<ImpellerShaderLibrary> _wrappers = Expando();

  /// The one wrapper for [raw]. Flutter GPU returns the same library for the
  /// same asset, and the engine keys its reflection cache on identity.
  static ImpellerShaderLibrary of(fg.ShaderLibrary raw) =>
      _wrappers[raw] ??= ImpellerShaderLibrary._(raw);

  final fg.ShaderLibrary raw;
  final Map<String, ImpellerShader> _shaders = {};

  // A hot reload refreshes Flutter GPU's shaders in place, so a wrapper stays
  // good for as long as the library hands back the same shader.
  @override
  Shader? operator [](String shaderName) {
    final shader = raw[shaderName];
    if (shader == null) return null;
    final cached = _shaders[shaderName];
    if (cached != null && identical(cached.raw, shader)) return cached;
    return _shaders[shaderName] = ImpellerShader(shader);
  }
}

/// A Flutter GPU render pipeline.
final class ImpellerRenderPipeline extends RenderPipeline {
  ImpellerRenderPipeline(this.raw, this.vertexShader, this.fragmentShader);

  final fg.RenderPipeline raw;

  @override
  final Shader vertexShader;

  @override
  final Shader fragmentShader;
}

enum _OpenPass { none, render, blit }

/// A Flutter GPU command buffer.
///
/// Engines before Flutter 3.53 keep every pass open until submit, and Metal
/// and Vulkan reject a second open pass. There this submits the open pass and
/// records the next one into a fresh buffer, matching newer engines, which end
/// the open pass themselves.
final class ImpellerCommandBuffer extends CommandBuffer {
  ImpellerCommandBuffer(this._context) : _raw = _context.createCommandBuffer();

  final fg.GpuContext _context;
  fg.CommandBuffer _raw;
  _OpenPass _open = _OpenPass.none;

  /// The buffer the next pass records into.
  fg.CommandBuffer get raw => _raw;

  // TODO(flutter-gpu-pass-ending): drop the split once the engine floor is
  // Flutter 3.53 (flutter/flutter#194167).
  /// Whether the engine ends a pass when the next one is recorded, known after
  /// the first render pass. Unknown counts as no, which costs a new engine at
  /// most one extra submit.
  static bool? _endsPasses;

  void _split() {
    beforeCommandBufferSplit?.call();
    _raw.submit();
    _raw = _context.createCommandBuffer();
    _open = _OpenPass.none;
  }

  @override
  RenderPass createRenderPass(RenderTarget renderTarget) {
    if (_open != _OpenPass.none && _endsPasses != true) _split();
    final pass = _raw.createRenderPass(_renderTarget(renderTarget));
    _endsPasses ??= _hasPassEnd(pass);
    _open = _OpenPass.render;
    return ImpellerRenderPass(pass);
  }

  static bool _hasPassEnd(fg.RenderPass pass) {
    try {
      return (pass as dynamic).end != null;
    } on NoSuchMethodError {
      return false;
    }
  }

  @override
  void copyBufferToTexture(BufferView source, TextureRegion destination) {
    // Older engines batch consecutive copies into one blit pass.
    if (_open == _OpenPass.render && _endsPasses != true) _split();
    _open = _OpenPass.blit;
    _raw.copyBufferToTexture(
      _view(source),
      fg.TextureRegion(
        destination.texture.raw,
        x: destination.x,
        y: destination.y,
        width: destination.width,
        height: destination.height,
        mipLevel: destination.mipLevel,
        slice: destination.slice,
      ),
    );
  }

  /// Impeller submits to one queue in order, so the completion of the last
  /// buffer covers any split before it.
  @override
  void submit({CompletionCallback? completionCallback}) {
    _open = _OpenPass.none;
    if (completionCallback == null) {
      _raw.submit();
      return;
    }
    _raw.submit(
      completionCallback: (bool success) => completionCallback(
        success ? CompletionStatus.successful : CompletionStatus.error,
      ),
    );
  }
}

/// A Flutter GPU render pass.
final class ImpellerRenderPass extends RenderPass {
  ImpellerRenderPass(this.raw);

  final fg.RenderPass raw;

  // TODO(min-flutter-3.53): drop this cache once the engine floor is Flutter
  // 3.53, whose setters compare before marking the pipeline changed
  // (flutter/flutter#197190).
  // The depth state [raw] was last given. Before 3.53 the next draw after any
  // depth setter looks the pipeline up again, even for the same value.
  bool? _depthWrite;
  CompareFunction? _depthCompare;

  @override
  void bindPipeline(RenderPipeline pipeline) =>
      raw.bindPipeline((pipeline as ImpellerRenderPipeline).raw);

  @override
  void bindVertexBuffer(BufferView bufferView, {int slot = 0}) =>
      raw.bindVertexBuffer(_view(bufferView), slot: slot);

  @override
  void bindIndexBuffer(BufferView bufferView, IndexType indexType) =>
      raw.bindIndexBuffer(_view(bufferView), _indexTypeTo[indexType.index]!);

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) =>
      raw.bindUniform(slot.raw, _view(bufferView));

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) => raw.bindTexture(
    slot.raw,
    texture.raw,
    sampler: sampler == null ? null : _sampler(sampler),
  );

  @override
  void clearBindings() => raw.clearBindings();

  @override
  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) => raw
      .setColorBlendEnable(enable, colorAttachmentIndex: colorAttachmentIndex);

  @override
  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  }) {
    var twin = equation.backendData as fg.ColorBlendEquation?;
    if (twin == null) equation.backendData = twin = fg.ColorBlendEquation();
    twin
      ..colorBlendOperation = _blendOp(equation.colorBlendOperation)
      ..sourceColorBlendFactor = _blendFactor(equation.sourceColorBlendFactor)
      ..destinationColorBlendFactor = _blendFactor(
        equation.destinationColorBlendFactor,
      )
      ..alphaBlendOperation = _blendOp(equation.alphaBlendOperation)
      ..sourceAlphaBlendFactor = _blendFactor(equation.sourceAlphaBlendFactor)
      ..destinationAlphaBlendFactor = _blendFactor(
        equation.destinationAlphaBlendFactor,
      );
    raw.setColorBlendEquation(twin, colorAttachmentIndex: colorAttachmentIndex);
  }

  @override
  void setDepthWriteEnable(bool enable) {
    if (_depthWrite == enable) return;
    raw.setDepthWriteEnable(enable);
    _depthWrite = enable;
  }

  @override
  void setDepthCompareOperation(CompareFunction compareFunction) {
    if (_depthCompare == compareFunction) return;
    raw.setDepthCompareOperation(_compare(compareFunction));
    _depthCompare = compareFunction;
  }

  @override
  void setStencilReference(int referenceValue) =>
      raw.setStencilReference(referenceValue);

  @override
  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  }) {
    var twin = configuration.backendData as fg.StencilConfig?;
    if (twin == null) configuration.backendData = twin = fg.StencilConfig();
    twin
      ..compareFunction = _compare(configuration.compareFunction)
      ..stencilFailureOperation = _stencilOp(
        configuration.stencilFailureOperation,
      )
      ..depthFailureOperation = _stencilOp(configuration.depthFailureOperation)
      ..depthStencilPassOperation = _stencilOp(
        configuration.depthStencilPassOperation,
      )
      ..readMask = configuration.readMask
      ..writeMask = configuration.writeMask;
    raw.setStencilConfig(twin, targetFace: _stencilFaceTo[targetFace.index]!);
  }

  @override
  void setCullMode(CullMode cullMode) =>
      raw.setCullMode(_cullTo[cullMode.index]!);

  @override
  void setPolygonMode(PolygonMode polygonMode) =>
      raw.setPolygonMode(_polygonTo[polygonMode.index]!);

  @override
  void setPrimitiveType(PrimitiveType primitiveType) =>
      raw.setPrimitiveType(_primitiveTo[primitiveType.index]!);

  @override
  void setWindingOrder(WindingOrder windingOrder) =>
      raw.setWindingOrder(_windingTo[windingOrder.index]!);

  @override
  void setScissor(Scissor scissor) {
    var twin = scissor.backendData as fg.Scissor?;
    if (twin == null) scissor.backendData = twin = fg.Scissor();
    twin
      ..x = scissor.x
      ..y = scissor.y
      ..width = scissor.width
      ..height = scissor.height;
    raw.setScissor(twin);
  }

  @override
  void setViewport(Viewport viewport) {
    var twin = viewport.backendData as fg.Viewport?;
    if (twin == null) viewport.backendData = twin = fg.Viewport();
    twin
      ..x = viewport.x
      ..y = viewport.y
      ..width = viewport.width
      ..height = viewport.height;
    twin.depthRange
      ..zNear = viewport.depthRange.zNear
      ..zFar = viewport.depthRange.zFar;
    raw.setViewport(twin);
  }

  @override
  void draw(int vertexCount, {int instanceCount = 1}) =>
      raw.draw(vertexCount, instanceCount: instanceCount);

  @override
  void drawIndexed(int indexCount, {int instanceCount = 1}) =>
      raw.drawIndexed(indexCount, instanceCount: instanceCount);
}

// ---------------------------------------------------------------------------
// Compute. It arrived in Flutter GPU with Flutter 3.53, after this package's
// floor, so these reach that API by name and report no compute on an older
// engine.
// TODO(min-flutter-3.53): call the Flutter GPU members directly once the
// minimum Flutter version is 3.53 or newer.
// ignore_for_file: avoid_dynamic_calls
// ---------------------------------------------------------------------------

final class _ImpellerComputePipeline extends GpuComputePipeline {
  _ImpellerComputePipeline(this.raw, this.shader);

  final Object raw;

  @override
  final Shader shader;
}

final class _ImpellerStorageBufferSlot extends GpuStorageBufferSlot {
  _ImpellerStorageBufferSlot(this.raw, this.shader);

  final Object raw;

  @override
  final Shader shader;

  @override
  String get storageBufferName => (raw as dynamic).storageBufferName as String;

  @override
  int get sizeInBytes => (raw as dynamic).sizeInBytes as int;

  @override
  int get runtimeArrayStrideInBytes =>
      (raw as dynamic).runtimeArrayStrideInBytes as int;
}

final class _ImpellerComputePass extends GpuComputePass {
  _ImpellerComputePass(this.raw);

  final dynamic raw;

  @override
  void bindPipeline(GpuComputePipeline pipeline) =>
      raw.bindPipeline((pipeline as _ImpellerComputePipeline).raw);

  @override
  void bindStorageBuffer(GpuStorageBufferSlot slot, BufferView bufferView) =>
      raw.bindStorageBuffer(
        (slot as _ImpellerStorageBufferSlot).raw,
        _view(bufferView),
      );

  @override
  void bindUniform(UniformSlot slot, BufferView bufferView) =>
      raw.bindUniform(slot.raw, _view(bufferView));

  @override
  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) => raw.bindTexture(
    slot.raw,
    texture.raw,
    sampler: sampler == null ? null : _sampler(sampler),
  );

  // TODO(flutter-gpu-storage-texture): bind directly once package:flutter_gpu
  // exposes ComputePass.bindStorageTexture.
  @override
  void bindStorageTexture(
    UniformSlot slot,
    Texture texture, {
    int mipLevel = 0,
  }) {
    try {
      raw.bindStorageTexture(slot.raw, texture.raw, mipLevel: mipLevel);
    } on NoSuchMethodError {
      throw UnsupportedError(
        'Writable storage textures require a backend where '
        'supportsStorageTextures is true.',
      );
    }
  }

  @override
  void clearBindings() => raw.clearBindings();

  @override
  void dispatch(
    int workgroupCountX, [
    int workgroupCountY = 1,
    int workgroupCountZ = 1,
  ]) => raw.dispatch(workgroupCountX, workgroupCountY, workgroupCountZ);

  // TODO(flutter-gpu-indirect-dispatch): call directly once package:flutter_gpu
  // exposes ComputePass.dispatchIndirect.
  @override
  void dispatchIndirect(DeviceBuffer indirectBuffer, {int offsetInBytes = 0}) {
    try {
      raw.dispatchIndirect(indirectBuffer.raw, offsetInBytes: offsetInBytes);
    } on NoSuchMethodError {
      throw UnsupportedError(
        'Indirect compute dispatch requires a backend where '
        'supportsIndirectDispatch is true.',
      );
    }
  }

  @override
  void end() => raw.end();
}

// ---------------------------------------------------------------------------
// Host.
// ---------------------------------------------------------------------------

/// Flutter GPU's integration with the Flutter host.
///
/// Flutter GPU is a handle on Impeller's own context rather than an external
/// renderer, so textures cross in both directions without a copy.
final class _ImpellerGpuHost extends GpuHost {
  const _ImpellerGpuHost(this._backend);

  final _ImpellerBackend _backend;

  @override
  GpuCapabilities get capabilities => GpuCapabilities(
    textureToImage: true,
    imageToTexture: _wrapsImages,
    // Native uses Texture.asImage directly; the present path is a web concept.
    presentAsImage: false,
    compute: _backend.supportsCompute,
    // Flutter GPU allocates every texture itself; wrapping a swapchain image
    // a runtime owns is proposed as flutter/flutter#192059.
    externalColorTargets: false,
    // Texture.asImage wraps the texture itself.
    liveTextureImages: true,
    multipleColorAttachments: _drawsSeveralColorTargets,
  );

  /// Flutter GPU keeps Impeller's device private, so there is none here.
  @override
  Object? get nativeGraphicsContext => null;

  /// Not available on this backend; Impeller has no platform image object to
  /// hand to another context.
  @override
  Object? textureToPlatformImage(Texture texture) => null;

  /// Not available here; a DOM canvas is a web concept.
  @override
  void presentToCanvas(Texture texture, Object canvas) {
    throw UnsupportedError('presentToCanvas is only implemented on web.');
  }

  /// Not supported on this backend; see [GpuCapabilities.externalColorTargets].
  @override
  Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  }) {
    throw UnsupportedError(
      'Flutter GPU cannot render into a texture it did not allocate yet '
      '(flutter/flutter#192059). Render into a flutter_scene texture and copy '
      'it, or check GpuCapabilities.externalColorTargets first.',
    );
  }

  // Impeller's GLES backend leaks about one image-sized texture every frame
  // a wrapped image is drawn, by Flutter or through the wrap (measured on a
  // Mali-G57: GL memory grew 100 MB a second until the app was killed;
  // Vulkan and the same image uploaded stayed flat). GLES is the native
  // backend without compute, so callers read back and upload there instead.
  // TODO(gles-wrap-leak): drop this once flutter/flutter#195989 is fixed, and
  // until then ask for the running backend rather than inferring it from
  // compute.
  bool get _wrapsImages => _backend.supportsCompute;

  // Impeller's GLES backend aborts on a pipeline with more than one color
  // attachment. Inferred from compute as above, so engines too old to report
  // compute take the single-target paths on every backend.
  // TODO(gles-multiple-targets): ask for the running backend once Flutter
  // GPU reports it, and drop this once Impeller's GLES backend takes several.
  bool get _drawsSeveralColorTargets => _backend.supportsCompute;

  /// Hands [texture] to Flutter as a `ui.Image`, without a copy.
  @override
  ui.Image textureToImage(Texture texture) => texture.raw.asImage();

  @override
  HostImage cloneImage(HostImage image) => (image as ui.Image).clone();

  @override
  void disposeImage(HostImage image) => (image as ui.Image).dispose();

  @override
  Future<ByteData?> readImage(
    HostImage image, {
    HostImageFormat format = HostImageFormat.rawRgba,
  }) => (image as ui.Image).toByteData(
    format: switch (format) {
      HostImageFormat.rawRgba => ui.ImageByteFormat.rawRgba,
      HostImageFormat.rawStraightRgba => ui.ImageByteFormat.rawStraightRgba,
      HostImageFormat.png => ui.ImageByteFormat.png,
    },
  );

  @override
  (int, int) imageSize(HostImage image) {
    final uiImage = image as ui.Image;
    return (uiImage.width, uiImage.height);
  }

  /// Null rather than throwing, because "this image cannot be wrapped" is a
  /// routine answer callers are expected to handle by reading back instead.
  /// Resolving the context is part of that, since asking for one where Impeller
  /// is disabled throws.
  @override
  Texture? imageToTexture(HostImage image) {
    if (!_wrapsImages) return null;
    try {
      return ImpellerTexture(
        fg.Texture.fromImage(fg.gpuContext, image as ui.Image),
      );
    } on Exception {
      // Deferred images from toImageSync have not rasterized yet, software
      // rendering produces no GPU texture at all, and a context is unavailable
      // entirely when Impeller is off.
      return null;
    }
  }

  /// Not supported here; native callers use [textureToImage].
  @override
  Future<ui.Image> present(Texture texture, {bool transferOwnership = false}) {
    throw UnimplementedError(
      'present is only implemented on web. On native, use '
      'gpuHost.textureToImage().',
    );
  }

  // TODO(gpu-release): flutter_gpu has no explicit release, so native memory
  // still waits for the collector. Call it here once the API exists upstream.
  @override
  void releaseTexture(Texture texture) {}

  // TODO(gpu-release): see releaseTexture.
  @override
  void releaseBuffer(DeviceBuffer buffer) {}

  @override
  Texture adoptBackendTexture(Object backendTexture) {
    if (backendTexture is! fg.Texture) {
      throw ArgumentError.value(
        backendTexture,
        'backendTexture',
        'Expected a package:flutter_gpu Texture.',
      );
    }
    return ImpellerTexture(backendTexture);
  }

  @override
  Object? backendTextureOf(Texture texture) => texture.raw;
}

// ---------------------------------------------------------------------------
// The backend.
// ---------------------------------------------------------------------------

final class _ImpellerBackend extends GpuBackend {
  @override
  String get name => 'impeller';

  ImpellerGpuContext? _context;
  late final _ImpellerGpuHost _host = _ImpellerGpuHost(this);

  /// Flutter GPU needs nothing beyond the engine.
  @override
  Future<void> initialize() async {}

  // Asking for the context where Impeller is disabled throws, every time.
  @override
  ImpellerGpuContext get context =>
      _context ??= ImpellerGpuContext(fg.gpuContext);

  @override
  GpuHost get host => _host;

  @override
  Texture textureFromImage(GpuContext gpuContext, HostImage image) =>
      ImpellerTexture(
        fg.Texture.fromImage(
          (gpuContext as ImpellerGpuContext).raw,
          image as ui.Image,
        ),
      );

  @override
  bool get supportsTexture3D =>
      _fgTexture3D != null && context.doesSupportTexture3D;

  /// Defers to flutter_gpu's `ShaderLibrary.fromAsset`. `Future.value` adopts
  /// its result whether that is a library or a future of one.
  @override
  Future<ShaderLibrary?> loadShaderLibraryAsync(String assetName) async {
    final raw = await Future.value(fg.ShaderLibrary.fromAsset(assetName));
    if (raw == null) return null;
    final library = ImpellerShaderLibrary.of(raw);
    registerShaderLibrarySource(
      library,
      ShaderLibrarySource(assetKey: assetName),
    );
    return library;
  }

  @override
  Future<ShaderLibrary?> loadShaderLibraryFromBytesAsync(ByteData bytes) async {
    final raw = await Future.value(fg.ShaderLibrary.fromBytes(bytes));
    if (raw == null) return null;
    final library = ImpellerShaderLibrary.of(raw);
    registerShaderLibrarySource(library, ShaderLibrarySource(bytes: bytes));
    return library;
  }

  /// Wraps flutter_gpu's synchronous in-place `ShaderLibrary.reinitialize`.
  @override
  Future<void> reinitializeShaderLibraryAsync(String assetKey) {
    fg.ShaderLibrary.reinitialize(assetKey);
    bumpShaderLibraryGeneration(assetKey);
    return Future.value();
  }

  /// Refreshes a bytes-loaded [library] in place, preserving shader identity
  /// (reflection offsets and pipeline-cache keys stay valid).
  @override
  Future<String?> reinitializeShaderLibraryFromBytesAsync(
    ShaderLibrary library,
    ByteData bytes,
  ) {
    registerShaderLibrarySource(library, ShaderLibrarySource(bytes: bytes));
    return Future.value(
      (library as ImpellerShaderLibrary).raw.reinitializeFromBytes(bytes),
    );
  }

  /// Flutter GPU has no way to build a shader from GLSL source.
  @override
  ShaderLibrary compileShaderLibraryInline(
    Map<String, ({String source, ShaderStage stage})> shaders,
  ) {
    throw UnimplementedError(
      'compileShaderLibraryInline is only implemented on web. On native '
      'targets, load shaders with loadShaderLibraryAsync.',
    );
  }

  /// The web backends decode and upload an encoded image in their own
  /// context. This one has no such path, so the caller decodes through
  /// `dart:ui`.
  @override
  Future<Texture?> createTextureFromEncodedImage(
    Uint8List encoded, {
    MipContent content = MipContent.color,
    bool mipmaps = true,
    int? maxMipLevels,
    int? maxSize,
  }) async => null;

  @override
  Future<ui.Image> presentTextureAsImage(
    Texture texture, {
    bool transferOwnership = false,
  }) {
    throw UnimplementedError(
      'presentTextureAsImage is only implemented on web. On native, use '
      'Texture.asHostImage().',
    );
  }

  /// Native keeps the context default, which is float on Metal.
  // TODO(float-depth): Vulkan and GLES default to D24S8, which reversed depth
  // cannot improve. Take d32FloatS8UInt where Flutter GPU reports it
  // attachable (supportsTextureFormat accepts every format today) and, on
  // GLES, once Impeller takes [0, 1] clip depth through GL_EXT_clip_control.
  @override
  PixelFormat get reversedDepthStencilFormat =>
      context.defaultDepthStencilFormat;

  /// Native has no per-role restriction, so this is one shared buffer,
  /// indices after vertices.
  @override
  ({DeviceBuffer vertex, DeviceBuffer index, int indexBaseOffset})
  createGeometryBuffers(int vertexBytes, int indexBytes) {
    final buffer = context.createDeviceBuffer(
      StorageMode.hostVisible,
      vertexBytes + indexBytes,
    );
    return (vertex: buffer, index: buffer, indexBaseOffset: vertexBytes);
  }

  /// The web backends use [source]'s element type. Here bytes are bytes.
  @override
  bool writeGeometryData(
    DeviceBuffer buffer,
    TypedData source, {
    required int destinationOffsetInBytes,
  }) => buffer.overwrite(
    source is ByteData ? source : ByteData.sublistView(source),
    destinationOffsetInBytes: destinationOffsetInBytes,
  );

  @override
  Surface createSurface({required int width, required int height}) {
    throw UnimplementedError(
      'Surface is only implemented on web. On native targets, draw the '
      'texture through gpuHost.textureToImage.',
    );
  }

  bool? _supportsCompute;

  /// False on engines older than Flutter 3.53 and on OpenGL ES.
  @override
  bool get supportsCompute {
    final known = _supportsCompute;
    if (known != null) return known;
    final ImpellerGpuContext gpuContext;
    try {
      gpuContext = context;
    } on Exception {
      // No context where Impeller is off; ask again once there is one.
      return false;
    }
    try {
      return _supportsCompute =
          (gpuContext.raw as dynamic).supportsCompute as bool;
    } on NoSuchMethodError {
      return _supportsCompute = false;
    }
  }

  @override
  GpuComputeLimits get computeLimits {
    if (!supportsCompute) return GpuComputeLimits.none;
    final dynamic raw = context.raw;
    (int, int, int) extent(dynamic e) => (e.x as int, e.y as int, e.z as int);
    return GpuComputeLimits(
      maxWorkgroupInvocations: raw.maxComputeWorkgroupInvocations as int,
      maxWorkgroupSize: extent(raw.maxComputeWorkgroupSize),
      maxWorkgroupCount: extent(raw.maxComputeWorkgroupCount),
      maxSharedMemoryBytes: raw.maxComputeSharedMemorySizeInBytes as int,
      minStorageBufferOffsetAlignment:
          raw.minimumStorageBufferByteAlignment as int,
    );
  }

  static Never _noNativeCompute() => throw UnsupportedError(
    'Compute needs Flutter 3.53 or newer on Metal or Vulkan. Check '
    'supportsCompute first.',
  );

  @override
  GpuComputePipeline createComputePipeline(Shader computeShader) {
    if (!supportsCompute) _noNativeCompute();
    return _ImpellerComputePipeline(
      (context.raw as dynamic).createComputePipeline(computeShader.raw)
          as Object,
      computeShader,
    );
  }

  @override
  GpuComputePass createComputePass(CommandBuffer commandBuffer) {
    if (!supportsCompute) _noNativeCompute();
    return _ImpellerComputePass(
      ((commandBuffer as ImpellerCommandBuffer).raw as dynamic)
          .createComputePass(),
    );
  }

  @override
  GpuStorageBufferSlot getStorageBufferSlot(Shader shader, String name) {
    if (!supportsCompute) _noNativeCompute();
    return _ImpellerStorageBufferSlot(
      (shader.raw as dynamic).getStorageBufferSlot(name) as Object,
      shader,
    );
  }

  // TODO(flutter-gpu-render-storage-buffer): query RenderPass.bindStorageBuffer
  // directly once package:flutter_gpu exposes storage-buffer bindings on
  // RenderPass, and report supportsRenderStorageBuffers from it.
  @override
  void bindRenderPassStorageBuffer(
    RenderPass pass,
    GpuStorageBufferSlot slot,
    BufferView bufferView,
  ) {
    try {
      ((pass as ImpellerRenderPass).raw as dynamic).bindStorageBuffer(
        (slot as _ImpellerStorageBufferSlot).raw,
        _view(bufferView),
      );
    } on NoSuchMethodError {
      throw UnsupportedError(
        'RenderPass storage buffer bindings require a backend that supports '
        'supportsRenderStorageBuffers (or bind the StorageBuffer as a vertex '
        'stream instead).',
      );
    }
  }

  /// Readback runs through `Texture.asHostImage()` and `toByteData(rawRgba)`,
  /// which supports only 8-bit UNorm 2D formats at mip level 0 and slice 0.
  // TODO(flutter-gpu-buffer-readback): wire CommandBuffer.copyTextureToBuffer
  // and DeviceBuffer readback once package:flutter_gpu exposes host buffer
  // reads, so float formats and arbitrary mip and slice levels read back too,
  // and report supportsBufferReadback from it.
  // TODO(gles-readback): on GLES before Flutter 3.53, ui.Image.toByteData reads
  // on the IO thread and can observe stale bytes (flutter/flutter#195927); route
  // GLES through a PictureRecorder blit workaround when targeting older engines.
  @override
  bool get supportsTextureReadback => true;

  // TODO(flutter-gpu-indirect-draw): call directly once package:flutter_gpu
  // exposes RenderPass.drawIndirect and RenderPass.drawIndexedIndirect, and
  // report supportsIndirectDraw from it.
  @override
  void drawIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) {
    try {
      ((pass as ImpellerRenderPass).raw as dynamic).drawIndirect(
        indirectBuffer.raw,
        offsetInBytes: offsetInBytes,
      );
    } on NoSuchMethodError {
      throw UnsupportedError(
        'Indirect draws require a backend where supportsIndirectDraw is true.',
      );
    }
  }

  @override
  void drawIndexedIndirectPass(
    RenderPass pass,
    DeviceBuffer indirectBuffer, {
    int offsetInBytes = 0,
  }) {
    try {
      ((pass as ImpellerRenderPass).raw as dynamic).drawIndexedIndirect(
        indirectBuffer.raw,
        offsetInBytes: offsetInBytes,
      );
    } on NoSuchMethodError {
      throw UnsupportedError(
        'Indexed indirect draws require a backend where supportsIndirectDraw '
        'is true.',
      );
    }
  }

  // TODO(flutter-gpu-buffer-readback): implement a vertex-stream RGBA8 blit
  // fallback or use DeviceBuffer host readback once flutter_gpu exposes it.
  @override
  Future<Uint8List> readBufferAsync(
    DeviceBuffer buffer, {
    int offsetInBytes = 0,
    required int lengthInBytes,
  }) async {
    throw UnsupportedError(
      'Async GPU buffer readback is not yet available on native Impeller '
      '(supportsBufferReadback is false).',
    );
  }

  /// Reads [texture] through `Texture.asHostImage()` and packs it tightly into
  /// the texture's own [PixelFormat] byte layout, matching WebGPU.
  @override
  Future<Uint8List> readTextureAsync(
    Texture texture, {
    int mipLevel = 0,
    int slice = 0,
  }) async {
    if (mipLevel != 0 || slice != 0) {
      throw UnsupportedError(
        'Native readTextureAsync currently supports only mipLevel 0 and '
        'slice 0.',
      );
    }
    final format = texture.format;
    if (format != PixelFormat.r8g8b8a8UNormInt &&
        format != PixelFormat.r8g8b8a8UNormIntSRGB &&
        format != PixelFormat.b8g8r8a8UNormInt &&
        format != PixelFormat.b8g8r8a8UNormIntSRGB &&
        format != PixelFormat.r8UNormInt &&
        format != PixelFormat.r8g8UNormInt &&
        format != PixelFormat.a8UNormInt) {
      throw UnsupportedError(
        'Native readTextureAsync via Texture.asHostImage() supports only 8-bit '
        'UNorm formats (got $format).',
      );
    }
    final image = texture.raw.asImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        throw StateError('Texture.asHostImage().toByteData() returned null.');
      }
      final rgba = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final pixelCount = texture.width * texture.height;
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
      if (format == PixelFormat.b8g8r8a8UNormInt ||
          format == PixelFormat.b8g8r8a8UNormIntSRGB) {
        final out = Uint8List(pixelCount * 4);
        for (var i = 0; i < pixelCount; i++) {
          final p = i * 4;
          out[p] = rgba[p + 2];
          out[p + 1] = rgba[p + 1];
          out[p + 2] = rgba[p];
          out[p + 3] = rgba[p + 3];
        }
        return out;
      }
      return rgba;
    } finally {
      image.dispose();
    }
  }
}
